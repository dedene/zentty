import Foundation

/// One row of Antigravity CLI's `conversation_summaries.db` (`conversation_summaries` table).
struct AgyConversationRow: Equatable, Sendable {
    let id: String
    let title: String?
    let cwd: String?
    let updatedAtMs: Int64?
    let isChild: Bool
}

struct AgyConversationCatalogSnapshot: Equatable, Sendable {
    let rows: [String: AgyConversationRow]

    var childIDs: Set<String> {
        Set(rows.values.lazy.filter(\.isChild).map(\.id))
    }
}

struct AgyConversationCatalogLookup: Equatable, Sendable {
    let snapshot: AgyConversationCatalogSnapshot?
    let problem: AgentHistorySourceProblem?
}

/// Reads Antigravity CLI's `conversation_summaries.db` read-only and caches the snapshot by the
/// stat identities of the database and its `-wal`. Mirrors `CodexThreadCatalog`: a missing or
/// incompatible database falls back to transcript-only metadata (`.metadataFromTranscripts`).
final class AgyConversationCatalog: @unchecked Sendable {
    static let databaseFileName = "conversation_summaries.db"
    private static let requiredColumns: Set<String> = ["conversation_id"]

    let databasePath: String
    let snapshotCopyPolicy: ExternalSnapshotCopyPolicy

    private struct CacheKey: Equatable {
        let database: AgentHistoryFileIdentity
        let wal: AgentHistoryFileIdentity?
    }

    private let lock = NSLock()
    private var cacheKey: CacheKey?
    private var cached: AgyConversationCatalogLookup?
    private var lastGoodSnapshot: AgyConversationCatalogSnapshot?

    init(rootPath: String, snapshotCopyPolicy: ExternalSnapshotCopyPolicy = .standard) {
        databasePath = (rootPath as NSString).appendingPathComponent(Self.databaseFileName)
        self.snapshotCopyPolicy = snapshotCopyPolicy
    }

    func lookup() -> AgyConversationCatalogLookup {
        lock.lock()
        defer { lock.unlock() }

        guard let database = AgentHistoryFileIdentity.stat(path: databasePath) else {
            cacheKey = nil
            cached = nil
            lastGoodSnapshot = nil
            return AgyConversationCatalogLookup(snapshot: nil, problem: .metadataFromTranscripts)
        }
        let key = CacheKey(database: database, wal: AgentHistoryFileIdentity.stat(path: databasePath + "-wal"))
        if key == cacheKey, let cached {
            return cached
        }

        let lookup: AgyConversationCatalogLookup
        do {
            if let snapshot = try readSnapshot() {
                lastGoodSnapshot = snapshot
                lookup = AgyConversationCatalogLookup(snapshot: snapshot, problem: nil)
            } else {
                lastGoodSnapshot = nil
                lookup = AgyConversationCatalogLookup(snapshot: nil, problem: .metadataFromTranscripts)
            }
            cacheKey = key
            cached = lookup
        } catch {
            let problem = Self.problem(for: error)
            AgentHistoryLog.indexer.info(
                "Antigravity conversation catalog read failed: \(String(describing: problem), privacy: .public)"
            )
            cacheKey = nil
            cached = nil
            return AgyConversationCatalogLookup(snapshot: lastGoodSnapshot, problem: problem)
        }
        return lookup
    }

    // MARK: - Reading

    private func readSnapshot() throws -> AgyConversationCatalogSnapshot? {
        try AgentHistoryDatabase.readExternalSnapshot(
            url: URL(fileURLWithPath: databasePath),
            copyPolicy: snapshotCopyPolicy
        ) { database in
            guard try database.tableExists("conversation_summaries") else {
                return nil
            }
            let columns = try database.columns(of: "conversation_summaries")
            guard Self.requiredColumns.isSubset(of: columns) else {
                return nil
            }
            func column(_ name: String) -> String {
                columns.contains(name) ? "\"\(name)\"" : "NULL"
            }

            var childIDs = Set<String>()
            if try database.tableExists("conversation_parents"),
               try database.columns(of: "conversation_parents").contains("conversation_id") {
                for raw in try database.query("SELECT conversation_id FROM conversation_parents", map: { $0.optionalString(0) }) {
                    if let raw, let id = AgentHistoryAgent.agy.normalizedSessionID(raw) {
                        childIDs.insert(id)
                    }
                }
            }

            let sql = """
                SELECT conversation_id,
                  \(column("title")),
                  \(column("workspace_uris")),
                  \(column("last_modified_time")),
                  \(column("parent_conversation_id")),
                  \(column("nesting_depth"))
                FROM conversation_summaries
                """
            var rows: [String: AgyConversationRow] = [:]
            try database.query(sql) { row in
                guard let rawID = row.optionalString(0),
                      let id = AgentHistoryAgent.agy.normalizedSessionID(rawID) else {
                    return
                }
                let parentID = Self.text(row, 4)
                let nestingDepth = row.optionalInt64(5) ?? 0
                let isChild = childIDs.contains(id) || parentID != nil || nestingDepth > 0
                rows[id] = AgyConversationRow(
                    id: id,
                    title: Self.text(row, 1),
                    cwd: Self.firstWorkspacePath(from: Self.text(row, 2)),
                    updatedAtMs: Self.parseTimestampMs(Self.text(row, 3)),
                    isChild: isChild
                )
            }
            return AgyConversationCatalogSnapshot(rows: rows)
        }
    }

    private static func text(_ row: AgentHistoryRow, _ column: Int32) -> String? {
        guard let value = row.optionalString(column)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }

    /// `workspace_uris` is a JSON array such as `["file:///Users/dev/project"]`.
    static func firstWorkspacePath(from rawJSON: String?) -> String? {
        guard let rawJSON,
              let data = rawJSON.data(using: .utf8),
              let uris = try? JSONSerialization.jsonObject(with: data) as? [String] else {
            return nil
        }
        for raw in uris {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("/") {
                return trimmed
            }
            if let url = URL(string: trimmed), url.isFileURL, url.path.hasPrefix("/") {
                return url.path
            }
        }
        return nil
    }

    /// Parses SQLite/Go datetime strings like `2026-11-12 15:12:36.963908+00:00` or standard ISO-8601.
    static func parseTimestampMs(_ raw: String?) -> Int64? {
        guard let raw else { return nil }
        if let direct = AgentHistoryTimestamp.milliseconds(iso8601: raw) {
            return direct
        }
        // Replace the space between date and time with `T` for Go/SQLite `YYYY-MM-DD HH:MM:SS.ffffff+00:00`.
        if let space = raw.firstIndex(of: " ") {
            var iso = raw
            iso.replaceSubrange(space...space, with: "T")
            if let parsed = AgentHistoryTimestamp.milliseconds(iso8601: iso) {
                return parsed
            }
        }
        return nil
    }

    private static func problem(for error: Error) -> AgentHistorySourceProblem {
        guard let error = error as? AgentHistoryDatabaseError else {
            return .unreadableDatabase(code: 0)
        }
        switch error.kind {
        case .busy:
            return .busy
        case .cantOpen, .readOnly:
            return .permissionDenied
        default:
            return .unreadableDatabase(code: error.code)
        }
    }
}
