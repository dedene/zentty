import Darwin
import Foundation

/// Kiro CLI V3 sessions under `<root>/sessions/<bucket>/<session id>/`.
///
/// Each session directory is one `.directory` unit keyed `sessions/<bucket>/<id>`. Its identity is
/// `messages.jsonl`'s stat with `mtimeNs = max(messages.jsonl, session.json)`; the cursor's byte
/// offset is into `messages.jsonl` and its `watermark` is the `session.json` mtime seen at the
/// last ingest, so a metadata-only change (such as a newly generated title) re-reads `session.json`.
///
/// - `session.json` gives metadata: `id`, `title`, `workspacePaths` / `rootPaths`, `modelId`,
///   `effortLevel`, `createdAt`, `lastModifiedAt`.
/// - `messages.jsonl` gives messages and tool artifacts (`KiroHistorySource+Records.swift`).
final class KiroHistorySource: AgentHistorySource, @unchecked Sendable {
    static let messagesFileName = "messages.jsonl"
    static let summaryFileName = "session.json"
    /// `session.json` is a few KB; anything far larger is not a Kiro session summary.
    static let maxSummaryBytes = 1 << 20

    let root: AgentHistorySourceRoot
    let adapterVersion = 1
    /// `ingest` rejects a session without a usable cwd while any folder is excluded.
    let holdsBackSessionsWithoutFolder = true
    var agent: AgentHistoryAgent { .kiro }

    private let sessionsPath: String

    init(root: AgentHistorySourceRoot) {
        self.root = root
        self.sessionsPath = root.path + "/sessions"
    }

    var watchPaths: [String] {
        [sessionsPath]
    }

    // MARK: - Discovery

    func discoverUnits() throws -> [AgentHistoryUnit] {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: sessionsPath, isDirectory: &isDirectory), isDirectory.boolValue else {
            return []
        }
        var units: [AgentHistoryUnit] = []
        for bucket in try fileManager.contentsOfDirectory(atPath: sessionsPath) where !bucket.hasPrefix(".") {
            let bucketPath = sessionsPath + "/" + bucket
            guard let entries = try? fileManager.contentsOfDirectory(atPath: bucketPath) else {
                continue
            }
            for entry in entries where !entry.hasPrefix(".") {
                guard
                    let nativeID = agent.normalizedSessionID(entry),
                    let identity = Self.unitIdentity(directory: bucketPath + "/" + entry)
                else {
                    continue
                }
                units.append(AgentHistoryUnit(
                    key: "sessions/\(bucket)/\(entry)",
                    path: bucketPath + "/" + entry,
                    kind: .directory,
                    identity: identity,
                    nativeSessionID: nativeID
                ))
            }
        }
        return units
    }

    func eventTarget(forCanonicalPath path: String) -> AgentHistoryEventTarget? {
        for prefix in sessionsPrefixes where path.hasPrefix(prefix) {
            let components = path.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
            guard components.count == 2 || components.count == 3 else {
                return nil
            }
            if components.count == 3,
               components[2] != Self.messagesFileName,
               components[2] != Self.summaryFileName {
                return nil
            }
            guard !components[0].isEmpty, agent.normalizedSessionID(String(components[1])) != nil else {
                return nil
            }
            return .unit("sessions/\(components[0])/\(components[1])")
        }
        return nil
    }

    func estimatedSessionCount() -> Int? {
        (try? discoverUnits())?.count
    }

    private var sessionsPrefixes: [String] {
        var prefixes = [sessionsPath + "/"]
        if let resolved = realpath(sessionsPath, nil) {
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
        let messagesPath = unit.path + "/" + Self.messagesFileName
        let generic = AgentHistoryUnitChangeClassifier.classify(cursor: cursor, current: unit.identity) {
            AgentHistoryFileFingerprint.compute(path: messagesPath, endOffset: cursor?.byteOffset ?? 0)
        }
        guard generic == .unchanged, let cursor, !cursor.isRejected else {
            return generic
        }
        if let summary = AgentHistoryFileIdentity.stat(path: unit.path + "/" + Self.summaryFileName),
           summary.mtimeNs > (cursor.watermark ?? Int64.min) {
            return .append(fromOffset: cursor.byteOffset, nextSeq: cursor.nextSeq)
        }
        return .unchanged
    }

    func refreshUnit(_ unit: AgentHistoryUnit) -> AgentHistoryUnit {
        AgentHistoryUnit(
            key: unit.key,
            path: unit.path,
            kind: unit.kind,
            identity: Self.unitIdentity(directory: unit.path),
            nativeSessionID: unit.nativeSessionID
        )
    }

    /// `messages.jsonl`'s stat with the newer of its and `session.json`'s mtime; nil without
    /// `messages.jsonl`.
    static func unitIdentity(directory: String) -> AgentHistoryFileIdentity? {
        guard let messages = AgentHistoryFileIdentity.stat(path: directory + "/" + messagesFileName) else {
            return nil
        }
        let summaryMtime = AgentHistoryFileIdentity.stat(path: directory + "/" + summaryFileName)?.mtimeNs ?? messages.mtimeNs
        return AgentHistoryFileIdentity(
            dev: messages.dev,
            ino: messages.ino,
            size: messages.size,
            mtimeNs: max(messages.mtimeNs, summaryMtime)
        )
    }

    // MARK: - Ingest

    func ingest(
        unit: AgentHistoryUnit,
        cursor: AgentHistoryCursor?,
        mode: AgentHistoryIngestMode,
        context: AgentHistoryIngestContext
    ) throws -> AgentHistoryIngestBatch {
        let directory = unit.path
        let messagesPath = directory + "/" + Self.messagesFileName
        let identity = Self.unitIdentity(directory: directory)
        let summaryMtime = AgentHistoryFileIdentity.stat(path: directory + "/" + Self.summaryFileName)?.mtimeNs
        let base = cursor ?? AgentHistoryCursor(sourceID: 0, unitKey: unit.key)

        let startOffset: Int64
        let firstSeq: Int
        var state: KiroCursorState
        switch mode {
        case .fromStart:
            startOffset = 0
            firstSeq = 0
            state = KiroCursorState()
        case let .fromOffset(offset, nextSeq):
            startOffset = max(offset, 0)
            firstSeq = max(nextSeq, 0)
            state = KiroCursorState.decode(cursor?.adapterState)
        }

        var batch = AgentHistoryIngestBatch(cursor: base, hasMore: false)
        batch.cursor = base.advanced(
            identity: identity,
            byteOffset: startOffset,
            nextSeq: firstSeq,
            fingerprint: AgentHistoryFileFingerprint.compute(path: messagesPath, endOffset: startOffset),
            adapterState: state.encoded()
        )
        batch.cursor.watermark = summaryMtime

        guard let nativeID = unit.nativeSessionID.flatMap(agent.normalizedSessionID) else {
            let raw = unit.nativeSessionID ?? unit.key
            batch.diagnostics.skippedSessions[raw] = .invalidSessionID
            return batch
        }
        guard let summary = KiroSessionSummary.load(path: directory + "/" + Self.summaryFileName) else {
            batch.diagnostics.skippedSessions[nativeID] = .unreadable(Self.summaryFileName)
            return batch
        }
        if summary.isSubagent {
            batch.diagnostics.skippedSessions[nativeID] = .child
            batch.removedNativeIDs = [nativeID]
            let end = identity?.size ?? startOffset
            batch.cursor.byteOffset = end
            batch.cursor.fingerprint = AgentHistoryFileFingerprint.compute(path: messagesPath, endOffset: end)
            return batch
        }

        let cwd = summary.cwd.map { AgentHistoryPath.canonical($0) }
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
        session.model = AgentRootMetadataResolver.normalizedModel(summary.model)
        session.effort = summary.effort
        session.transcriptPath = messagesPath
        session.createdAtMs = summary.createdAtMs
        session.updatedAtMs = summary.lastModifiedAtMs

        var builder = AgentHistoryBatchBuilder(session: session, firstSeq: firstSeq, context: context)
        if let title = summary.title, title.caseInsensitiveCompare("New Session") != .orderedSame {
            builder.noteTitle(title, kind: .generated)
        }

        let fallbackMs = summary.createdAtMs ?? identity.map { $0.mtimeNs / 1_000_000 } ?? 0
        var reader = KiroMessagesReader(
            builder: builder,
            state: state,
            pathBase: session.repoRoot ?? cwd,
            fallbackAtMs: fallbackMs
        )
        let progress = try reader.read(path: messagesPath, from: startOffset, context: context)
        builder = reader.builder
        state = reader.state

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
            fingerprint: AgentHistoryFileFingerprint.compute(path: messagesPath, endOffset: progress.committedOffset),
            adapterState: state.encoded()
        )
        batch.cursor.watermark = summaryMtime
        return batch
    }
}

/// The parts of Kiro V3's `session.json` the adapter uses.
struct KiroSessionSummary: Equatable {
    var cwd: String?
    var title: String?
    var model: String?
    var effort: String?
    var createdAtMs: Int64?
    var lastModifiedAtMs: Int64?
    var isSubagent: Bool

    static func load(path: String) -> KiroSessionSummary? {
        guard
            let identity = AgentHistoryFileIdentity.stat(path: path),
            identity.size <= KiroHistorySource.maxSummaryBytes,
            let data = FileManager.default.contents(atPath: path),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }
        return KiroSessionSummary(object: object)
    }

    init(object: [String: Any]) {
        let workspacePaths = (object["workspacePaths"] as? [String]) ?? []
        let rootPaths = (object["rootPaths"] as? [String]) ?? []
        cwd = (workspacePaths + rootPaths)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { $0.hasPrefix("/") }
        title = Self.string(object["title"])
        model = Self.string(object["modelId"])
        effort = Self.string(object["effortLevel"])?.lowercased()
        createdAtMs = Self.string(object["createdAt"]).flatMap { AgentHistoryTimestamp.milliseconds(iso8601: $0) }
        lastModifiedAtMs = Self.string(object["lastModifiedAt"]).flatMap { AgentHistoryTimestamp.milliseconds(iso8601: $0) }
        let parentID = Self.string(object["parentSessionId"]) ?? Self.string(object["parent_session_id"])
        let role = Self.string(object["agentRole"]) ?? Self.string(object["sessionKind"])
        isSubagent = parentID != nil || role?.lowercased() == "subagent"
    }

    private static func string(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        return text
    }
}

/// Per-session cursor state persisted in `cursor.adapterState`.
struct KiroCursorState: Codable, Equatable {
    var promptCount = 0
    var lastTimestampMs: Int64?
    var pendingCommitCallIDs: [String] = []

    static let maxPendingCommitCalls = 32

    static func decode(_ data: Data?) -> KiroCursorState {
        guard let data, let state = try? JSONDecoder().decode(KiroCursorState.self, from: data) else {
            return KiroCursorState()
        }
        return state
    }

    func encoded() -> Data? {
        try? JSONEncoder().encode(self)
    }
}
