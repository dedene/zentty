import Foundation
import SQLite3
import XCTest
@testable import Zentty

final class AgyHistorySourceTests: XCTestCase {

    private var temporaryDirectories: [URL] = []

    override func tearDownWithError() throws {
        for directory in temporaryDirectories {
            try? FileManager.default.removeItem(at: directory)
        }
        temporaryDirectories = []
        try super.tearDownWithError()
    }

    private func makeRoot() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agy-history-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        temporaryDirectories.append(dir)
        return dir
    }

    private func writeTranscript(
        in root: URL,
        conversationID: String,
        lines: [[String: Any]]
    ) throws -> URL {
        let logsDir = root
            .appendingPathComponent("brain", isDirectory: true)
            .appendingPathComponent(conversationID, isDirectory: true)
            .appendingPathComponent(".system_generated", isDirectory: true)
            .appendingPathComponent("logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)

        var jsonl = Data()
        for line in lines {
            jsonl.append(try JSONSerialization.data(withJSONObject: line))
            jsonl.append(0x0A)
        }
        let file = logsDir.appendingPathComponent("transcript.jsonl")
        try jsonl.write(to: file)
        return file
    }

    private func writeCatalog(
        in root: URL,
        rows: [(id: String, title: String, workspaceURIs: String, updatedAt: String, parentID: String)]
    ) throws {
        let dbPath = root.appendingPathComponent(AgyConversationCatalog.databaseFileName).path
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbPath, &db), SQLITE_OK)
        defer { sqlite3_close(db) }

        let createSQL = """
            CREATE TABLE conversation_summaries (
                conversation_id TEXT PRIMARY KEY,
                title TEXT NOT NULL DEFAULT '',
                workspace_uris TEXT NOT NULL DEFAULT '[]',
                last_modified_time TEXT NOT NULL DEFAULT '',
                parent_conversation_id TEXT NOT NULL DEFAULT '',
                nesting_depth INTEGER NOT NULL DEFAULT 0
            );
            """
        XCTAssertEqual(sqlite3_exec(db, createSQL, nil, nil, nil), SQLITE_OK)

        let insertSQL = """
            INSERT INTO conversation_summaries
            (conversation_id, title, workspace_uris, last_modified_time, parent_conversation_id, nesting_depth)
            VALUES (?, ?, ?, ?, ?, ?);
            """
        var stmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, insertSQL, -1, &stmt, nil), SQLITE_OK)
        defer { sqlite3_finalize(stmt) }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for row in rows {
            sqlite3_reset(stmt)
            sqlite3_bind_text(stmt, 1, row.id, -1, transient)
            sqlite3_bind_text(stmt, 2, row.title, -1, transient)
            sqlite3_bind_text(stmt, 3, row.workspaceURIs, -1, transient)
            sqlite3_bind_text(stmt, 4, row.updatedAt, -1, transient)
            sqlite3_bind_text(stmt, 5, row.parentID, -1, transient)
            sqlite3_bind_int(stmt, 6, row.parentID.isEmpty ? 0 : 1)
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        }
    }

    private func makeContext(excludedFolders: [String] = []) -> AgentHistoryIngestContext {
        AgentHistoryIngestContext(
            admission: AgentHistoryAdmission(
                exclusions: AgentHistoryExclusionMatcher(folders: excludedFolders),
                tombstones: []
            ),
            repositories: RepositoryIdentityCache()
        )
    }

    func test_ingests_conversation_with_catalog_metadata_and_strips_user_request_tags() throws {
        let root = try makeRoot()
        let parentID = "dd86e431-6307-4930-9d01-94c67fc08b05"
        let childID = "11111111-2222-3333-4444-555555555555"

        try writeCatalog(in: root, rows: [
            (parentID, "Add Kiro Support", #"["file:///Users/dev/project"]"#, "2026-12-11 17:52:50.123000+00:00", ""),
            (childID, "Subagent Research", #"["file:///Users/dev/project"]"#, "2026-12-11 17:53:00.000000+00:00", parentID),
        ])
        _ = try writeTranscript(in: root, conversationID: parentID, lines: [
            [
                "step_index": 0,
                "source": "USER_EXPLICIT",
                "type": "USER_INPUT",
                "created_at": "2026-12-11T16:52:50Z",
                "content": "<USER_REQUEST>\nHelp me add Kiro support\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\ntime\n</ADDITIONAL_METADATA>",
            ],
            [
                "step_index": 1,
                "source": "MODEL",
                "type": "PLANNER_RESPONSE",
                "created_at": "2026-12-11T16:52:55Z",
                "model": "gemini-4-neon-high",
                "thinking": "Internal thoughts only",
                "tool_calls": [
                    ["name": "run_command", "args": ["CommandLine": #""swift test""#]],
                    ["name": "edit_file", "args": ["Path": #""/Users/dev/project/Sources/App.swift""#]],
                ],
            ],
            [
                "step_index": 2,
                "source": "MODEL",
                "type": "PLANNER_RESPONSE",
                "created_at": "2026-12-11T16:53:10Z",
                "model": "gemini-4-neon-high",
                "content": "Done! Opened https://github.com/org/repo/pull/99",
            ],
        ])
        _ = try writeTranscript(in: root, conversationID: childID, lines: [
            [
                "step_index": 0,
                "source": "USER_EXPLICIT",
                "type": "USER_INPUT",
                "created_at": "2026-12-11T16:53:00Z",
                "content": "child prompt",
            ],
        ])

        let source = AgyHistorySource(root: AgentHistorySourceRoot(agent: .agy, path: root.path, isDefault: true))
        let units = try source.discoverUnits().sorted { $0.key < $1.key }
        XCTAssertEqual(units.count, 2)

        let parentUnit = try XCTUnwrap(units.first { $0.nativeSessionID == parentID })
        let parentBatch = try source.ingest(unit: parentUnit, cursor: nil, mode: .fromStart, context: makeContext())
        let session = try XCTUnwrap(parentBatch.sessions.first)
        XCTAssertEqual(session.nativeID, parentID)
        XCTAssertEqual(session.title, "Add Kiro Support")
        XCTAssertEqual(session.titleKind, .generated)
        XCTAssertEqual(session.cwd, "/Users/dev/project")
        XCTAssertEqual(parentBatch.messages.map(\.role), [.user, .agent])
        XCTAssertEqual(parentBatch.messages[0].text, "Help me add Kiro support")
        XCTAssertEqual(parentBatch.messages[1].text, "Done! Opened https://github.com/org/repo/pull/99")

        let artifactsByKind = Dictionary(grouping: parentBatch.artifacts, by: \.kind)
        XCTAssertEqual(artifactsByKind[.command]?.map(\.value), ["swift test"])
        XCTAssertEqual(artifactsByKind[.path]?.map(\.value), ["Sources/App.swift"])
        XCTAssertEqual(artifactsByKind[.pr]?.map(\.value), ["https://github.com/org/repo/pull/99"])

        // Child subagent conversation is skipped and tombstoned out of the index.
        let childUnit = try XCTUnwrap(units.first { $0.nativeSessionID == childID })
        let childBatch = try source.ingest(unit: childUnit, cursor: nil, mode: .fromStart, context: makeContext())
        XCTAssertTrue(childBatch.sessions.isEmpty)
        XCTAssertEqual(childBatch.diagnostics.skippedSessions[childID], .child)
        XCTAssertEqual(childBatch.removedNativeIDs, [childID])
    }

    func test_resume_command_builder_builds_agy_conversation_command() {
        let source = AgentHistoryResumeSource(
            sessionRowID: 1,
            agent: .agy,
            nativeSessionID: "dd86e431-6307-4930-9d01-94c67fc08b05",
            title: "Session",
            workingDirectory: "/Users/dev/project",
            repoRoot: nil,
            mainRepoRoot: nil,
            branch: nil,
            model: "gemini-4-neon-high",
            effort: nil,
            generation: nil,
            sourceRoot: nil
        )
        XCTAssertEqual(
            AgentHistoryResumeCommandBuilder.command(for: source),
            "agy --conversation dd86e431-6307-4930-9d01-94c67fc08b05"
        )
    }
}
