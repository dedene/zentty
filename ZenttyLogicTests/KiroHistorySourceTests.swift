import Foundation
import XCTest
@testable import Zentty

final class KiroHistorySourceTests: XCTestCase {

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
            .appendingPathComponent("kiro-history-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        temporaryDirectories.append(dir)
        return dir
    }

    private func writeSession(
        in root: URL,
        bucket: String = "1b6750fc1f19e11a",
        sessionID: String = "sess_93b913ac-a394-48ae-a4eb-6073c6816b01",
        summary: [String: Any],
        lines: [[String: Any]]
    ) throws -> URL {
        let sessionDir = root
            .appendingPathComponent("sessions", isDirectory: true)
            .appendingPathComponent(bucket, isDirectory: true)
            .appendingPathComponent(sessionID, isDirectory: true)
        try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)

        let summaryData = try JSONSerialization.data(withJSONObject: summary, options: [.prettyPrinted])
        try summaryData.write(to: sessionDir.appendingPathComponent("session.json"))

        var jsonl = Data()
        for line in lines {
            jsonl.append(try JSONSerialization.data(withJSONObject: line))
            jsonl.append(0x0A)
        }
        try jsonl.write(to: sessionDir.appendingPathComponent("messages.jsonl"))
        return sessionDir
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

    func test_discovers_and_ingests_kiro_v3_session_filtering_reasoning_and_extracting_artifacts() throws {
        let root = try makeRoot()
        let sessionID = "sess_93b913ac-a394-48ae-a4eb-6073c6816b01"
        _ = try writeSession(
            in: root,
            sessionID: sessionID,
            summary: [
                "id": sessionID,
                "title": "Fix Auth Flow",
                "workspacePaths": ["/Users/dev/project"],
                "createdAt": "2026-12-11T18:04:46.558Z",
                "lastModifiedAt": "2026-12-11T18:08:25.574Z",
                "modelId": "claude-sonnet-4.6",
                "effortLevel": "high",
            ],
            lines: [
                [
                    "id": "m1",
                    "timestamp": "2026-12-11T18:05:00.000Z",
                    "payload": ["type": "user", "content": "Fix the login redirect bug"],
                ],
                [
                    "id": "m2",
                    "timestamp": "2026-12-11T18:05:01.000Z",
                    "payload": ["type": "assistant", "operationType": "Reasoning", "content": "Internal chain of thought"],
                ],
                [
                    "id": "m3",
                    "timestamp": "2026-12-11T18:05:02.000Z",
                    "payload": [
                        "type": "tool_call",
                        "toolCallId": "call_write_1",
                        "toolName": "fs_write",
                        "args": ["path": "/Users/dev/project/Sources/Auth.swift", "text": "// fixed"],
                    ],
                ],
                [
                    "id": "m4",
                    "timestamp": "2026-12-11T18:05:03.000Z",
                    "payload": [
                        "type": "tool_call",
                        "toolCallId": "call_commit_1",
                        "toolName": "execute_bash",
                        "args": ["command": "git commit -m 'fix auth'"],
                    ],
                ],
                [
                    "id": "m5",
                    "timestamp": "2026-12-11T18:05:04.000Z",
                    "payload": [
                        "type": "tool_result",
                        "toolCallId": "call_commit_1",
                        "content": "[main 1a2b3c4] fix auth\n 1 file changed",
                    ],
                ],
                [
                    "id": "m6",
                    "timestamp": "2026-12-11T18:05:05.000Z",
                    "payload": [
                        "type": "assistant",
                        "operationType": "Say",
                        "content": "Fixed in https://github.com/org/repo/pull/42",
                    ],
                ],
            ]
        )

        let source = KiroHistorySource(root: AgentHistorySourceRoot(agent: .kiro, path: root.path, isDefault: true))
        let units = try source.discoverUnits()
        XCTAssertEqual(units.count, 1)
        XCTAssertEqual(units[0].nativeSessionID, sessionID)

        let batch = try source.ingest(unit: units[0], cursor: nil, mode: .fromStart, context: makeContext())
        XCTAssertEqual(batch.sessions.count, 1)
        let session = try XCTUnwrap(batch.sessions.first)
        XCTAssertEqual(session.nativeID, sessionID)
        XCTAssertEqual(session.title, "Fix Auth Flow")
        XCTAssertEqual(session.titleKind, .generated)
        XCTAssertEqual(session.cwd, "/Users/dev/project")
        XCTAssertEqual(session.effort, "high")

        // Only user + Say assistant messages; Reasoning is excluded.
        XCTAssertEqual(batch.messages.map(\.role), [.user, .agent])
        XCTAssertEqual(batch.messages[0].text, "Fix the login redirect bug")
        XCTAssertEqual(batch.messages[1].text, "Fixed in https://github.com/org/repo/pull/42")

        let artifactsByKind = Dictionary(grouping: batch.artifacts, by: \.kind)
        XCTAssertEqual(artifactsByKind[.path]?.map(\.value), ["Sources/Auth.swift"])
        XCTAssertEqual(artifactsByKind[.command]?.map(\.value), ["git commit -m 'fix auth'"])
        XCTAssertEqual(artifactsByKind[.commit]?.map(\.value), ["1a2b3c4"])
        XCTAssertEqual(artifactsByKind[.pr]?.map(\.value), ["https://github.com/org/repo/pull/42"])
    }

    func test_ignores_placeholder_new_session_title_and_falls_back_to_first_prompt() throws {
        let root = try makeRoot()
        _ = try writeSession(
            in: root,
            summary: [
                "id": "sess_93b913ac-a394-48ae-a4eb-6073c6816b01",
                "title": "New Session",
                "workspacePaths": ["/Users/dev/project"],
            ],
            lines: [
                [
                    "id": "m1",
                    "timestamp": "2026-12-11T18:05:00.000Z",
                    "payload": ["type": "user", "content": "Explain the retry policy"],
                ],
            ]
        )

        let source = KiroHistorySource(root: AgentHistorySourceRoot(agent: .kiro, path: root.path, isDefault: true))
        let units = try source.discoverUnits()
        let batch = try source.ingest(unit: units[0], cursor: nil, mode: .fromStart, context: makeContext())
        XCTAssertEqual(batch.sessions.first?.title, "Explain the retry policy")
        XCTAssertEqual(batch.sessions.first?.titleKind, .firstPrompt)
    }

    func test_root_locator_ignores_zentty_runtime_kiro_home_overlay() throws {
        let home = try makeRoot()
        let realKiro = home.appendingPathComponent(".kiro", isDirectory: true)
        try FileManager.default.createDirectory(at: realKiro, withIntermediateDirectories: true)

        let locator = AgentHistoryRootLocator(
            environment: ["KIRO_HOME": "/Users/test/.config/zentty/run/launch/kiro/pane-1/home"],
            homeDirectory: home
        )
        let roots = locator.kiroRoots()
        XCTAssertEqual(roots.count, 1)
        XCTAssertEqual(roots[0].agent, .kiro)
        XCTAssertTrue(roots[0].isDefault)
    }

    func test_resume_command_builder_builds_kiro_command_with_model_and_effort() throws {
        let source = AgentHistoryResumeSource(
            sessionRowID: 1,
            agent: .kiro,
            nativeSessionID: "sess_93b913ac-a394-48ae-a4eb-6073c6816b01",
            title: "Session",
            workingDirectory: "/Users/dev/project",
            repoRoot: nil,
            mainRepoRoot: nil,
            branch: nil,
            model: "claude-sonnet-4.6",
            effort: "high",
            generation: nil,
            sourceRoot: nil
        )
        XCTAssertEqual(
            AgentHistoryResumeCommandBuilder.command(for: source),
            "kiro-cli chat --resume-id sess_93b913ac-a394-48ae-a4eb-6073c6816b01 --model claude-sonnet-4.6 --effort high"
        )
    }
}
