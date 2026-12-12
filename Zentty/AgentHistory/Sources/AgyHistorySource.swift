import Darwin
import Foundation

/// Antigravity CLI (`agy`) conversations under `<root>/brain/<conversation-id>/.system_generated/logs/transcript.jsonl`,
/// enriched with title, workspace folder, and subagent hierarchy metadata from
/// `<root>/conversation_summaries.db`.
///
/// Each conversation transcript is one `.jsonl` unit keyed `brain/<id>`. The cursor's `watermark`
/// records the `conversation_summaries.db` (and `-wal`) mtime seen at the last ingest so title or
/// parent updates re-apply metadata even when `transcript.jsonl` did not grow.
final class AgyHistorySource: AgentHistorySource, @unchecked Sendable {
    static let brainDirectoryName = "brain"
    static let transcriptRelativePath = ".system_generated/logs/transcript.jsonl"

    let root: AgentHistorySourceRoot
    let adapterVersion = 1
    let holdsBackSessionsWithoutFolder = true
    var agent: AgentHistoryAgent { .agy }

    private let brainPath: String
    private let catalog: AgyConversationCatalog

    init(
        root: AgentHistorySourceRoot,
        snapshotCopyPolicy: ExternalSnapshotCopyPolicy = .standard
    ) {
        self.root = root
        self.brainPath = root.path + "/" + Self.brainDirectoryName
        self.catalog = AgyConversationCatalog(rootPath: root.path, snapshotCopyPolicy: snapshotCopyPolicy)
    }

    var watchPaths: [String] {
        [brainPath, root.path]
    }

    // MARK: - Discovery

    func discoverUnits() throws -> [AgentHistoryUnit] {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: brainPath, isDirectory: &isDirectory), isDirectory.boolValue else {
            return []
        }
        var units: [AgentHistoryUnit] = []
        for entry in try fileManager.contentsOfDirectory(atPath: brainPath) where !entry.hasPrefix(".") {
            guard let nativeID = agent.normalizedSessionID(entry) else {
                continue
            }
            let transcriptPath = brainPath + "/" + entry + "/" + Self.transcriptRelativePath
            guard let identity = AgentHistoryFileIdentity.stat(path: transcriptPath) else {
                continue
            }
            units.append(AgentHistoryUnit(
                key: "\(Self.brainDirectoryName)/\(entry)",
                path: transcriptPath,
                kind: .jsonl,
                identity: identity,
                nativeSessionID: nativeID
            ))
        }
        return units
    }

    func eventTarget(forCanonicalPath path: String) -> AgentHistoryEventTarget? {
        if path == catalog.databasePath || path == catalog.databasePath + "-wal" {
            return .database(catalog.databasePath)
        }
        for prefix in brainPrefixes where path.hasPrefix(prefix) {
            let remainder = path.dropFirst(prefix.count)
            let components = remainder.split(separator: "/", omittingEmptySubsequences: false)
            guard let first = components.first,
                  agent.normalizedSessionID(String(first)) != nil else {
                return nil
            }
            if components.count == 1 || remainder.hasSuffix("/" + Self.transcriptRelativePath) {
                return .unit("\(Self.brainDirectoryName)/\(first)")
            }
            return nil
        }
        return nil
    }

    func estimatedSessionCount() -> Int? {
        (try? discoverUnits())?.count
    }

    private var brainPrefixes: [String] {
        var prefixes = [brainPath + "/"]
        if let resolved = realpath(brainPath, nil) {
            let real = String(cString: resolved) + "/"
            free(resolved)
            if real != prefixes[0] {
                prefixes.append(real)
            }
        }
        return prefixes
    }

    // MARK: - Change classification

    func classifyChange(unit: AgentHistoryUnit, cursor: AgentHistoryCursor?) -> AgentHistoryUnitChange {
        let generic = AgentHistoryUnitChangeClassifier.classify(cursor: cursor, current: unit.identity) {
            AgentHistoryFileFingerprint.compute(path: unit.path, endOffset: cursor?.byteOffset ?? 0)
        }
        guard generic == .unchanged, let cursor, !cursor.isRejected else {
            return generic
        }
        if let catalogMtime = currentCatalogMtimeNs(), catalogMtime > (cursor.watermark ?? Int64.min) {
            return .append(fromOffset: cursor.byteOffset, nextSeq: cursor.nextSeq)
        }
        return .unchanged
    }

    private func currentCatalogMtimeNs() -> Int64? {
        let dbMtime = AgentHistoryFileIdentity.stat(path: catalog.databasePath)?.mtimeNs
        let walMtime = AgentHistoryFileIdentity.stat(path: catalog.databasePath + "-wal")?.mtimeNs
        switch (dbMtime, walMtime) {
        case let (a?, b?):
            return max(a, b)
        case let (a?, nil):
            return a
        case let (nil, b?):
            return b
        case (nil, nil):
            return nil
        }
    }

    // MARK: - Ingest

    func ingest(
        unit: AgentHistoryUnit,
        cursor: AgentHistoryCursor?,
        mode: AgentHistoryIngestMode,
        context: AgentHistoryIngestContext
    ) throws -> AgentHistoryIngestBatch {
        let transcriptPath = unit.path
        let identity = AgentHistoryFileIdentity.stat(path: transcriptPath)
        let catalogMtime = currentCatalogMtimeNs()
        let base = cursor ?? AgentHistoryCursor(sourceID: 0, unitKey: unit.key)

        let startOffset: Int64
        let firstSeq: Int
        var state: AgyCursorState
        switch mode {
        case .fromStart:
            startOffset = 0
            firstSeq = 0
            state = AgyCursorState()
        case let .fromOffset(offset, nextSeq):
            startOffset = max(offset, 0)
            firstSeq = max(nextSeq, 0)
            state = AgyCursorState.decode(cursor?.adapterState)
        }

        var batch = AgentHistoryIngestBatch(cursor: base, hasMore: false)
        batch.cursor = base.advanced(
            identity: identity,
            byteOffset: startOffset,
            nextSeq: firstSeq,
            fingerprint: AgentHistoryFileFingerprint.compute(path: transcriptPath, endOffset: startOffset),
            adapterState: state.encoded()
        )
        batch.cursor.watermark = catalogMtime

        guard let nativeID = unit.nativeSessionID.flatMap(agent.normalizedSessionID) else {
            let raw = unit.nativeSessionID ?? unit.key
            batch.diagnostics.skippedSessions[raw] = .invalidSessionID
            return batch
        }

        let catalogLookup = catalog.lookup()
        batch.problem = catalogLookup.problem
        let row = catalogLookup.snapshot?.rows[nativeID]

        if row?.isChild == true {
            batch.diagnostics.skippedSessions[nativeID] = .child
            batch.removedNativeIDs = [nativeID]
            let end = identity?.size ?? startOffset
            batch.cursor.byteOffset = end
            batch.cursor.fingerprint = AgentHistoryFileFingerprint.compute(path: transcriptPath, endOffset: end)
            return batch
        }

        let cwd = row?.cwd.map { AgentHistoryPath.canonical($0) }
        var decision = context.admission.decide(agent: agent, nativeID: nativeID, cwd: cwd)
        if decision == .admit, cwd == nil, !context.admission.exclusions.isEmpty {
            decision = .excludedFolder
        }
        guard decision == .admit else {
            batch.rejected[nativeID] = decision
            return batch
        }

        var session = AgentHistorySessionDraft(nativeID: nativeID)
        session.cwd = cwd
        if let cwd, let repository = context.repositories.identity(for: cwd) {
            session.repoRoot = repository.repoRoot
            session.mainRepoRoot = repository.mainRepoRoot
        }
        session.transcriptPath = transcriptPath
        session.updatedAtMs = row?.updatedAtMs

        var builder = AgentHistoryBatchBuilder(session: session, firstSeq: firstSeq, context: context)
        if let title = row?.title {
            builder.noteTitle(title, kind: .generated)
        }

        let fallbackMs = row?.updatedAtMs ?? identity.map { $0.mtimeNs / 1_000_000 } ?? 0
        var reader = AgyTranscriptReader(
            builder: builder,
            state: state,
            pathBase: session.repoRoot ?? cwd,
            fallbackAtMs: fallbackMs
        )
        let progress = try reader.read(path: transcriptPath, from: startOffset, context: context)
        builder = reader.builder
        state = reader.state

        if builder.session.model == nil, let lastModel = state.lastModel {
            builder.session.model = AgentRootMetadataResolver.normalizedModel(lastModel)
        }

        let (messages, artifacts) = builder.drafts()
        batch.sessions = [builder.session]
        batch.messages = messages
        batch.artifacts = artifacts
        if mode == .fromStart {
            batch.replaceContentOf = [nativeID]
        }
        batch.diagnostics.malformedLines = progress.malformedLines
        batch.diagnostics.oversizedLines = progress.oversizedLines
        batch.hasMore = progress.hasMore
        batch.cursor = base.advanced(
            identity: identity,
            byteOffset: progress.committedOffset,
            nextSeq: builder.nextSeq,
            fingerprint: AgentHistoryFileFingerprint.compute(path: transcriptPath, endOffset: progress.committedOffset),
            adapterState: state.encoded()
        )
        batch.cursor.watermark = catalogMtime
        return batch
    }
}

/// Per-conversation cursor state persisted in `cursor.adapterState`.
struct AgyCursorState: Codable, Equatable {
    var promptCount = 0
    var lastTimestampMs: Int64?
    var lastModel: String?

    static func decode(_ data: Data?) -> AgyCursorState {
        guard let data, let state = try? JSONDecoder().decode(AgyCursorState.self, from: data) else {
            return AgyCursorState()
        }
        return state
    }

    func encoded() -> Data? {
        try? JSONEncoder().encode(self)
    }
}
