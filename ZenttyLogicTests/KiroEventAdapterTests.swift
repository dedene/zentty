import Foundation
import XCTest
@testable import Zentty

final class KiroEventAdapterTests: XCTestCase {

    private var storeURL: URL!
    private var sessionStore: ClaudeHookSessionStore!

    private let baseEnvironment: [String: String] = [
        "ZENTTY_WINDOW_ID": "window-1",
        "ZENTTY_WORKLANE_ID": "worklane-1",
        "ZENTTY_PANE_ID": "pane-1",
        "ZENTTY_PANE_TOKEN": "token-1",
        "ZENTTY_KIRO_PID": "4242",
    ]

    override func setUpWithError() throws {
        try super.setUpWithError()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kiro-adapter-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        storeURL = dir.appendingPathComponent("sessions.json")
        sessionStore = ClaudeHookSessionStore(stateURL: storeURL)
    }

    override func tearDownWithError() throws {
        if let dir = storeURL?.deletingLastPathComponent() {
            try? FileManager.default.removeItem(at: dir)
        }
        try super.tearDownWithError()
    }

    private func jsonData(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    func test_session_start_attaches_pid_without_demoting_running_state() throws {
        let sessionID = "sess_95d05be0-57a3-452f-a7d7-cc67771558ca"

        // On Kiro V3 turn 1, UserPromptSubmit and SessionStart fire concurrently
        // and SessionStart can arrive second.
        let promptPayloads = try AgentEventBridge.kiroAdapter(
            data: jsonData([
                "hook_event_name": "UserPromptSubmit",
                "session_id": sessionID,
                "cwd": "/tmp/project",
                "prompt": "echo hi",
            ]),
            environment: baseEnvironment,
            sessionStore: sessionStore
        )
        XCTAssertEqual(promptPayloads.first?.state, .running)
        XCTAssertEqual(promptPayloads.first?.toolName, "Kiro")
        XCTAssertEqual(promptPayloads.first?.sessionID, sessionID)

        let startPayloads = try AgentEventBridge.kiroAdapter(
            data: jsonData([
                "hook_event_name": "SessionStart",
                "session_id": sessionID,
                "cwd": "/tmp/project",
            ]),
            environment: baseEnvironment,
            sessionStore: sessionStore
        )
        // Only PID attach — no `.starting` lifecycle payload that would overwrite `.running`.
        XCTAssertEqual(startPayloads.count, 1)
        XCTAssertEqual(startPayloads[0].signalKind, .pid)
        XCTAssertEqual(startPayloads[0].pid, 4242)
        XCTAssertEqual(startPayloads[0].pidEvent, .attach)
        XCTAssertEqual(startPayloads[0].sessionID, sessionID)
    }

    func test_permission_request_emits_approval_and_post_tool_use_resumes() throws {
        let sessionID = "sess_95d05be0-57a3-452f-a7d7-cc67771558ca"

        _ = try AgentEventBridge.kiroAdapter(
            data: jsonData([
                "hook_event_name": "PreToolUse",
                "session_id": sessionID,
                "cwd": "/tmp/project",
                "tool_name": "execute_bash",
                "tool_input": ["command": "rm -rf /tmp/foo"],
            ]),
            environment: baseEnvironment,
            sessionStore: sessionStore
        )

        let approvalPayloads = try AgentEventBridge.kiroAdapter(
            data: jsonData([
                "hook_event_name": "PermissionRequest",
                "session_id": sessionID,
                "cwd": "/tmp/project",
                "tool_name": "execute_bash",
                "tool_input": ["command": "rm -rf /tmp/foo"],
            ]),
            environment: baseEnvironment,
            sessionStore: sessionStore
        )
        XCTAssertEqual(approvalPayloads.count, 1)
        XCTAssertEqual(approvalPayloads[0].state, .needsInput)
        XCTAssertEqual(approvalPayloads[0].interactionKind, .approval)
        XCTAssertEqual(approvalPayloads[0].text, "Kiro wants to run execute_bash: rm -rf /tmp/foo")

        let postPayloads = try AgentEventBridge.kiroAdapter(
            data: jsonData([
                "hook_event_name": "PostToolUse",
                "session_id": sessionID,
                "cwd": "/tmp/project",
                "tool_name": "execute_bash",
                "tool_response": "Exit Code: 0",
            ]),
            environment: baseEnvironment,
            sessionStore: sessionStore
        )
        XCTAssertEqual(postPayloads.count, 1)
        XCTAssertEqual(postPayloads[0].state, .running)
        XCTAssertEqual(postPayloads[0].lifecycleEvent, .toolActivity)
    }

    func test_pre_tool_use_question_tool_emits_question_needs_input() throws {
        let sessionID = "sess_95d05be0-57a3-452f-a7d7-cc67771558ca"
        let payloads = try AgentEventBridge.kiroAdapter(
            data: jsonData([
                "hook_event_name": "PreToolUse",
                "session_id": sessionID,
                "cwd": "/tmp/project",
                "tool_name": "ask_user",
                "tool_input": ["question": "Which environment should I deploy to?"],
            ]),
            environment: baseEnvironment,
            sessionStore: sessionStore
        )
        XCTAssertEqual(payloads.count, 1)
        XCTAssertEqual(payloads[0].state, .needsInput)
        XCTAssertEqual(payloads[0].interactionKind, .question)
        XCTAssertEqual(payloads[0].text, "Which environment should I deploy to?")
    }

    func test_stop_and_session_end_transitions() throws {
        let sessionID = "sess_95d05be0-57a3-452f-a7d7-cc67771558ca"

        _ = try AgentEventBridge.kiroAdapter(
            data: jsonData([
                "hook_event_name": "SessionStart",
                "session_id": sessionID,
                "cwd": "/tmp/project",
            ]),
            environment: baseEnvironment,
            sessionStore: sessionStore
        )

        let stopPayloads = try AgentEventBridge.kiroAdapter(
            data: jsonData([
                "hook_event_name": "Stop",
                "session_id": sessionID,
                "cwd": "/tmp/project",
                "running_jobs": [],
            ]),
            environment: baseEnvironment,
            sessionStore: sessionStore
        )
        XCTAssertEqual(stopPayloads.count, 1)
        XCTAssertEqual(stopPayloads[0].state, .idle)
        XCTAssertEqual(stopPayloads[0].toolName, "Kiro")

        let endPayloads = try AgentEventBridge.kiroAdapter(
            data: jsonData([
                "hook_event_name": "SessionEnd",
                "session_id": sessionID,
                "cwd": "/tmp/project",
                "reason": "client_disconnect",
            ]),
            environment: baseEnvironment,
            sessionStore: sessionStore
        )
        XCTAssertEqual(endPayloads.count, 2)
        XCTAssertEqual(endPayloads[0].signalKind, .lifecycle)
        XCTAssertNil(endPayloads[0].state)
        XCTAssertEqual(endPayloads[1].signalKind, .pid)
        XCTAssertEqual(endPayloads[1].pidEvent, .clear)
    }

    func test_falls_back_to_default_event_name_and_kiro_session_id_env() throws {
        var env = baseEnvironment
        env["KIRO_SESSION_ID"] = "sess_11111111-2222-3333-4444-555555555555"

        let payloads = try AgentEventBridge.kiroAdapter(
            data: Data(),
            defaultEventName: "Stop",
            environment: env,
            sessionStore: sessionStore
        )
        XCTAssertEqual(payloads.count, 1)
        XCTAssertEqual(payloads[0].state, .idle)
        XCTAssertEqual(payloads[0].sessionID, "sess_11111111-2222-3333-4444-555555555555")
    }
}
