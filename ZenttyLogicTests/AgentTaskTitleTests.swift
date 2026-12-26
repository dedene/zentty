import XCTest
@testable import Zentty

final class AgentTaskTitleResponseTests: XCTestCase {
    func test_parses_keep_in_any_case() {
        XCTAssertEqual(AgentTaskTitleResponse.parse("KEEP"), .keep)
        XCTAssertEqual(AgentTaskTitleResponse.parse("keep.\n"), .keep)
    }

    func test_parses_title_and_strips_decoration() {
        XCTAssertEqual(AgentTaskTitleResponse.parse("Goldfish name suggestion\n"), .retitle("Goldfish name suggestion"))
        XCTAssertEqual(AgentTaskTitleResponse.parse("\"List Belgian rivers.\""), .retitle("List Belgian rivers"))
        XCTAssertEqual(AgentTaskTitleResponse.parse("Title: Fix login redirect"), .retitle("Fix login redirect"))
        XCTAssertEqual(AgentTaskTitleResponse.parse("\n\n**Plan release notes**\n"), .retitle("Plan release notes"))
        XCTAssertNil(AgentTaskTitleResponse.parse("Plan release notes\nextra"), "more than one line breaks the contract")
    }

    func test_reads_the_last_answer_tag_and_ignores_reasoning_around_it() {
        XCTAssertEqual(
            AgentTaskTitleResponse.parse("Hi Peter.\nThis is a new task.\n<answer>List Belgian rivers</answer>"),
            .retitle("List Belgian rivers")
        )
        XCTAssertEqual(AgentTaskTitleResponse.parse("<answer>KEEP</answer>"), .keep)
        XCTAssertEqual(
            AgentTaskTitleResponse.parse("<answer>Draft</answer> wait, correcting: <ANSWER>Goldfish name suggestion</ANSWER>"),
            .retitle("Goldfish name suggestion")
        )
        XCTAssertNil(AgentTaskTitleResponse.parse("<answer></answer>"))
    }

    func test_chatty_or_keep_led_replies_never_become_titles() {
        XCTAssertEqual(AgentTaskTitleResponse.parse("Hi Peter.\nKEEP"), .keep)
        XCTAssertEqual(AgentTaskTitleResponse.parse("KEEP - same task"), .keep)
        XCTAssertEqual(AgentTaskTitleResponse.parse("KEEP (still the login fix)"), .keep)
        XCTAssertNil(AgentTaskTitleResponse.parse("Hi Peter.\nList Belgian rivers"))
        XCTAssertNil(AgentTaskTitleResponse.parse("Sure, here is the title:"))
        XCTAssertEqual(AgentTaskTitleResponse.parse("Keep sidebar collapsed"), .retitle("Keep sidebar collapsed"))
    }

    func test_rejects_unusable_replies() {
        XCTAssertNil(AgentTaskTitleResponse.parse(""))
        XCTAssertNil(AgentTaskTitleResponse.parse("   \n "))
        XCTAssertNil(AgentTaskTitleResponse.parse("..."))
        XCTAssertNil(AgentTaskTitleResponse.parse(
            "Sure, here is a much longer explanation of what the new task appears to be about"
        ))
    }
}

final class AgentTaskTitlePromptTests: XCTestCase {
    func test_message_strips_status_glyph_and_flattens_prompts() {
        let message = AgentTaskTitlePrompt.message(for: request(
            currentTitle: "✳ Binary search tree",
            previousPrompt: "Explain a BST",
            prompt: "Different topic:\n\nname my goldfish"
        ))

        XCTAssertEqual(message, """
            Current title: Binary search tree
            Previous request: Explain a BST
            Newest request: Different topic: name my goldfish
            """)
    }

    func test_message_without_title_or_history() {
        let message = AgentTaskTitlePrompt.message(for: request(currentTitle: nil, previousPrompt: nil, prompt: "Hi"))

        XCTAssertEqual(message, "Current title: (none)\nNewest request: Hi")
    }

    func test_long_prompt_is_clipped() {
        let message = AgentTaskTitlePrompt.message(for: request(
            currentTitle: "Task",
            previousPrompt: nil,
            prompt: String(repeating: "a", count: 5_000)
        ))

        XCTAssertLessThan(message.count, AgentTaskTitlePrompt.maximumPromptLength + 100)
        XCTAssertTrue(message.hasSuffix("…"))
    }

    func test_claude_arguments_run_haiku_without_tools_hooks_or_sessions() {
        let arguments = AgentTaskTitleRetitler.arguments(
            for: request(tool: .claude),
            lastMessageURL: URL(fileURLWithPath: "/tmp/last.txt")
        )

        XCTAssertEqual(arguments.first, "-p")
        XCTAssertEqual(value(after: "--model", in: arguments), "haiku")
        XCTAssertEqual(value(after: "--effort", in: arguments), "low")
        XCTAssertEqual(value(after: "--tools", in: arguments), "")
        XCTAssertEqual(value(after: "--setting-sources", in: arguments), "")
        XCTAssertTrue(arguments.contains("--strict-mcp-config"))
        XCTAssertTrue(arguments.contains("--no-session-persistence"))
        XCTAssertEqual(value(after: "--system-prompt", in: arguments), AgentTaskTitlePrompt.instructions)
        XCTAssertFalse(arguments.contains { $0.contains("Newest request") }, "prompt text goes on stdin, not argv")
        XCTAssertTrue(AgentTaskTitleRetitler.standardInput(for: request(tool: .claude)).contains("Newest request: Hi"))
    }

    func test_codex_arguments_run_luna_ephemerally_without_user_config() {
        let arguments = AgentTaskTitleRetitler.arguments(
            for: request(tool: .codex),
            lastMessageURL: URL(fileURLWithPath: "/tmp/last.txt")
        )

        XCTAssertEqual(arguments.first, "exec")
        XCTAssertEqual(value(after: "--model", in: arguments), "gpt-6-luna")
        XCTAssertEqual(value(after: "--sandbox", in: arguments), "read-only")
        XCTAssertEqual(value(after: "--output-last-message", in: arguments), "/tmp/last.txt")
        XCTAssertTrue(arguments.contains("--ephemeral"))
        XCTAssertTrue(arguments.contains("--ignore-user-config"))
        XCTAssertTrue(arguments.contains("--skip-git-repo-check"))
        XCTAssertEqual(arguments.last, "-", "codex exec reads the request from stdin")
        let developerInstructions = arguments.first { $0.hasPrefix("developer_instructions=") }
        XCTAssertEqual(developerInstructions, "developer_instructions=\"\(AgentTaskTitlePrompt.instructions)\"")
        XCTAssertTrue(arguments.contains("project_doc_max_bytes=0"))
        XCTAssertFalse(arguments.contains { $0.contains("Newest request") })
    }

    func test_environment_drops_pane_routing_and_nesting_markers() {
        let environment = AgentTaskTitleRetitler.sanitizedEnvironment([
            "PATH": "/usr/bin",
            "HOME": "/Users/test",
            "ZENTTY_PANE_TOKEN": "secret",
            "ZENTTY_CLI_BIN": "/tmp/zentty",
            "CLAUDECODE": "1",
            "CLAUDE_CODE_ENTRYPOINT": "cli",
        ])

        XCTAssertEqual(environment, ["PATH": "/usr/bin", "HOME": "/Users/test"])
    }

    func test_process_environment_tops_up_user_and_basics_without_overriding_the_pane() {
        let environment = AgentTaskTitleRetitler.processEnvironment(
            launchEnvironment: ["HOME": "/Users/test", "PATH": "/opt/bin", "ZENTTY_PANE_ID": "pane"],
            appEnvironment: ["HOME": "/tmp/app-home", "TMPDIR": "/tmp/t/", "LANG": "nl_BE.UTF-8", "SECRET": "x"],
            userName: "test"
        )

        XCTAssertEqual(environment, [
            "HOME": "/Users/test",
            "PATH": "/opt/bin",
            "TMPDIR": "/tmp/t/",
            "LANG": "nl_BE.UTF-8",
            "USER": "test",
            "LOGNAME": "test",
        ])
    }

    private func value(after flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else {
            return nil
        }
        return arguments[index + 1]
    }

    private func request(
        tool: AgentTaskTitleTool = .claude,
        currentTitle: String? = "Task",
        previousPrompt: String? = nil,
        prompt: String = "Hi"
    ) -> AgentTaskTitleRequest {
        AgentTaskTitleRequest(
            launch: AgentTaskTitleLaunch(tool: tool, executablePath: "/usr/local/bin/agent", environment: [:]),
            currentTitle: currentTitle,
            previousPrompt: previousPrompt,
            prompt: prompt
        )
    }
}

final class AgentTaskTitleMailboxTests: XCTestCase {
    func test_records_launch_only_for_supported_tools_that_proceed() {
        let mailbox = AgentTaskTitleMailbox()
        let paneID = PaneID("pane-1")

        mailbox.recordLaunch(request: bootstrapRequest(tool: .gemini), paneID: paneID, decision: .proceed)
        XCTAssertNil(mailbox.launch(paneID: paneID, tool: .claude))

        mailbox.recordLaunch(request: bootstrapRequest(tool: .claude), paneID: paneID, decision: .off)
        XCTAssertNil(mailbox.launch(paneID: paneID, tool: .claude))

        mailbox.recordLaunch(request: bootstrapRequest(tool: .claude), paneID: paneID, decision: .proceed)
        let launch = mailbox.launch(paneID: paneID, tool: .claude)
        XCTAssertEqual(launch?.executablePath, "/usr/local/bin/real-agent")
        XCTAssertEqual(launch?.environment["PATH"], "/usr/bin")
        XCTAssertNil(launch?.environment["ZENTTY_PANE_ID"])
        XCTAssertNil(mailbox.launch(paneID: paneID, tool: .codex))
    }

    func test_prompt_is_handed_out_once_and_only_for_its_session() {
        let mailbox = AgentTaskTitleMailbox()
        let paneID = PaneID("pane-1")

        mailbox.depositPrompt(from: promptPayload(paneID: paneID, sessionID: "s1", text: "Fix login"))
        XCTAssertEqual(mailbox.takePrompt(paneID: paneID, sessionID: "s1"), "Fix login")
        XCTAssertNil(mailbox.takePrompt(paneID: paneID, sessionID: "s1"))

        mailbox.depositPrompt(from: promptPayload(paneID: paneID, sessionID: "old", text: "Stale"))
        XCTAssertNil(mailbox.takePrompt(paneID: paneID, sessionID: "new"), "another session's prompt is dropped")
        XCTAssertNil(mailbox.takePrompt(paneID: paneID, sessionID: "old"))
    }

    func test_prompts_deposited_in_a_burst_come_out_in_order() {
        let mailbox = AgentTaskTitleMailbox()
        let paneID = PaneID("pane-1")

        mailbox.depositPrompt(from: promptPayload(paneID: paneID, sessionID: "s1", text: "First"))
        mailbox.depositPrompt(from: promptPayload(paneID: paneID, sessionID: "s1", text: "Second"))

        XCTAssertEqual(mailbox.takePrompt(paneID: paneID, sessionID: "s1"), "First")
        XCTAssertEqual(mailbox.takePrompt(paneID: paneID, sessionID: "s1"), "Second")
    }

    func test_nested_launch_of_another_tool_keeps_the_pane_agent_launch() {
        let mailbox = AgentTaskTitleMailbox()
        let paneID = PaneID("pane-1")

        mailbox.recordLaunch(request: bootstrapRequest(tool: .claude), paneID: paneID, decision: .proceed)
        mailbox.recordLaunch(request: bootstrapRequest(tool: .codex), paneID: paneID, decision: .proceed)

        XCTAssertNotNil(mailbox.launch(paneID: paneID, tool: .claude))
        XCTAssertNotNil(mailbox.launch(paneID: paneID, tool: .codex))

        mailbox.forgetPane(paneID)
        XCTAssertNil(mailbox.launch(paneID: paneID, tool: .claude))
    }

    func test_ignores_payloads_that_do_not_submit_a_prompt() {
        let mailbox = AgentTaskTitleMailbox()
        let paneID = PaneID("pane-1")
        var payload = promptPayload(paneID: paneID, sessionID: "s1", text: "Fix login")
        payload.submitsUserPrompt = false

        mailbox.depositPrompt(from: payload)

        XCTAssertNil(mailbox.takePrompt(paneID: paneID, sessionID: "s1"))
    }

    private func bootstrapRequest(tool: AgentBootstrapTool) -> AgentIPCRequest {
        AgentIPCRequest(
            kind: .bootstrap,
            arguments: [],
            standardInput: nil,
            environment: [
                "ZENTTY_REAL_BINARY": "/usr/local/bin/real-agent",
                "ZENTTY_PANE_ID": "pane-1",
                "PATH": "/usr/bin",
            ],
            expectsResponse: true,
            tool: tool
        )
    }
}

@MainActor
final class WorklaneStoreAgentTaskTitleTests: XCTestCase {
    private var mailbox: AgentTaskTitleMailbox!
    private var resolver: StubTaskTitleResolver!
    private var enabled = true

    override func setUp() {
        super.setUp()
        mailbox = AgentTaskTitleMailbox()
        resolver = StubTaskTitleResolver(decision: .retitle("Name the goldfish"))
        enabled = true
    }

    func test_second_prompt_refreshes_title_and_first_prompt_is_left_to_the_agent() async throws {
        let (store, paneID) = try makeStore()

        submit("Explain a binary search tree", store: store, paneID: paneID)
        XCTAssertNil(store.pendingAgentTaskTitleRequests[paneID], "the agent names the first task itself")

        let titled = expectation(description: "task title applied")
        titled.assertForOverFulfill = false
        let subscription = store.subscribe { [weak store] _ in
            if store?.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.agentTaskTitle != nil {
                titled.fulfill()
            }
        }
        defer { store.unsubscribe(subscription) }
        submit("Different topic: name my goldfish", store: store, paneID: paneID)
        await fulfillment(of: [titled], timeout: 5)

        let request = try XCTUnwrap(resolver.requests.last)
        XCTAssertEqual(resolver.requests.count, 1)
        XCTAssertEqual(request.launch.tool, .claude)
        XCTAssertEqual(request.launch.executablePath, "/usr/local/bin/claude")
        XCTAssertEqual(request.previousPrompt, "Explain a binary search tree")
        XCTAssertEqual(request.prompt, "Different topic: name my goldfish")

        let worklane = try XCTUnwrap(store.activeWorklane)
        let pane = try XCTUnwrap(worklane.paneStripState.panes.first { $0.id == paneID })
        let auxiliaryState = try XCTUnwrap(worklane.auxiliaryStateByPaneID[paneID])
        XCTAssertEqual(auxiliaryState.presentation.agentTaskTitle, "Name the goldfish")
        XCTAssertEqual(auxiliaryState.presentation.identityText, "Name the goldfish")
        XCTAssertEqual(
            PaneDisplayIdentityResolver.primaryLabel(
                pane: pane,
                presentation: auxiliaryState.presentation,
                metadata: auxiliaryState.metadata
            ),
            "Name the goldfish"
        )
        XCTAssertNil(pane.customTitle, "a refreshed title never takes the manual-name slot")
    }

    func test_keep_decision_leaves_the_title_alone() async throws {
        resolver = StubTaskTitleResolver(decision: .keep)
        let (store, paneID) = try makeStore()

        submit("Fix login", store: store, paneID: paneID)
        submit("Also add a test for it", store: store, paneID: paneID)
        await store.pendingAgentTaskTitleTasks[paneID]?.value

        XCTAssertEqual(resolver.requests.count, 1)
        XCTAssertNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.agentTaskTitle)
    }

    func test_disabled_setting_makes_no_model_calls() throws {
        enabled = false
        let (store, paneID) = try makeStore()

        submit("One", store: store, paneID: paneID)
        submit("Two", store: store, paneID: paneID)

        XCTAssertNil(store.pendingAgentTaskTitleRequests[paneID])
        XCTAssertNil(mailbox.takePrompt(paneID: paneID, sessionID: nil), "the prompt is still consumed")
    }

    func test_a_newer_prompt_cancels_the_running_call() async throws {
        let hanging = HangingTaskTitleResolver()
        let (store, paneID) = try makeStore(resolve: { request in await hanging.resolve(request) })

        submit("One", store: store, paneID: paneID)
        submit("Two", store: store, paneID: paneID)
        let firstTask = try XCTUnwrap(store.pendingAgentTaskTitleTasks[paneID])
        await hanging.waitUntilCalled()
        submit("Three", store: store, paneID: paneID)
        await firstTask.value

        XCTAssertTrue(hanging.observedCancellation, "the superseded call must be told to stop its process")
        store.forgetAgentTaskTitleState(paneID: paneID)
    }

    func test_switching_the_setting_off_clears_titles_and_blocks_late_results() async throws {
        let (store, paneID) = try makeStore()
        submit("One", store: store, paneID: paneID)
        submit("Two", store: store, paneID: paneID)
        await store.pendingAgentTaskTitleTasks[paneID]?.value
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.agentTaskTitle, "Name the goldfish")

        enabled = false
        store.clearAgentTaskTitles()
        XCTAssertNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.agentTaskTitle)

        store.applyAgentTaskTitle("Late result", tool: .claude, sessionID: "claude-session", paneID: paneID)
        XCTAssertNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.agentTaskTitle)
    }

    func test_manually_named_pane_makes_no_model_calls() throws {
        let (store, paneID) = try makeStore()
        store.setPaneCustomTitle("Release prep", on: paneID)

        submit("One", store: store, paneID: paneID)
        submit("Two", store: store, paneID: paneID)

        XCTAssertNil(store.pendingAgentTaskTitleRequests[paneID])
    }

    func test_new_session_starts_counting_again() throws {
        let (store, paneID) = try makeStore()

        submit("One", sessionID: "s1", store: store, paneID: paneID)
        submit("Two", sessionID: "s2", store: store, paneID: paneID)

        XCTAssertNil(store.pendingAgentTaskTitleRequests[paneID])
    }

    private func makeStore(
        resolve: WorklaneStore.AgentTaskTitleResolver? = nil
    ) throws -> (WorklaneStore, PaneID) {
        let resolver = resolver!
        let store = WorklaneStore(
            readyStatusDebounceInterval: 0,
            agentTaskTitlesEnabledProvider: { [unowned self] in enabled },
            agentTaskTitleResolver: resolve ?? { request in await resolver.resolve(request) },
            agentTaskTitleMailbox: mailbox,
            agentTaskTitleDebounceNanoseconds: 0
        )
        store.knownNonRepositoryPaths.insert("/tmp/project")
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        mailbox.recordLaunch(
            request: AgentIPCRequest(
                kind: .bootstrap,
                arguments: [],
                standardInput: nil,
                environment: ["ZENTTY_REAL_BINARY": "/usr/local/bin/claude"],
                expectsResponse: true,
                tool: .claude
            ),
            paneID: paneID,
            decision: .proceed
        )
        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "✳ Binary search tree",
                currentWorkingDirectory: "/tmp/project",
                processName: "claude",
                gitBranch: "main"
            )
        )
        return (store, paneID)
    }

    private func submit(
        _ prompt: String,
        sessionID: String = "claude-session",
        store: WorklaneStore,
        paneID: PaneID
    ) {
        let payload = promptPayload(
            worklaneID: store.activeWorklaneID,
            paneID: paneID,
            sessionID: sessionID,
            text: prompt
        )
        mailbox.depositPrompt(from: payload)
        store.applyAgentStatusPayload(payload)
    }
}

private final class StubTaskTitleResolver: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [AgentTaskTitleRequest] = []
    private let decision: AgentTaskTitleDecision?

    init(decision: AgentTaskTitleDecision?) {
        self.decision = decision
    }

    var requests: [AgentTaskTitleRequest] {
        lock.withLock { recorded }
    }

    func resolve(_ request: AgentTaskTitleRequest) async -> AgentTaskTitleDecision? {
        lock.withLock { recorded.append(request) }
        return decision
    }
}

/// Never answers on its own; records whether the caller cancelled it.
private final class HangingTaskTitleResolver: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var called = false
    private var calledContinuation: CheckedContinuation<Void, Never>?

    var observedCancellation: Bool {
        lock.withLock { cancelled }
    }

    func resolve(_ request: AgentTaskTitleRequest) async -> AgentTaskTitleDecision? {
        let continuation = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            called = true
            defer { calledContinuation = nil }
            return calledContinuation
        }
        continuation?.resume()
        do {
            try await Task.sleep(nanoseconds: 30_000_000_000)
        } catch {
            lock.withLock { cancelled = true }
        }
        return nil
    }

    func waitUntilCalled() async {
        await withCheckedContinuation { continuation in
            let alreadyCalled = lock.withLock { () -> Bool in
                if called { return true }
                calledContinuation = continuation
                return false
            }
            if alreadyCalled { continuation.resume() }
        }
    }
}

private func promptPayload(
    worklaneID: WorklaneID = WorklaneID("worklane-main"),
    paneID: PaneID,
    sessionID: String,
    text: String
) -> AgentStatusPayload {
    var payload = AgentStatusPayload(
        worklaneID: worklaneID,
        paneID: paneID,
        signalKind: .lifecycle,
        state: .running,
        origin: .explicitHook,
        toolName: "Claude Code",
        text: nil,
        lifecycleEvent: nil,
        confidence: .explicit,
        sessionID: sessionID,
        artifactKind: nil,
        artifactLabel: nil,
        artifactURL: nil
    )
    payload.carriesRootMetadata = true
    payload.submitsUserPrompt = true
    payload.userPromptText = text
    return payload
}
