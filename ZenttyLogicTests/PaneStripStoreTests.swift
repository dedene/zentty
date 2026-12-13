import Darwin
import XCTest
@testable import Zentty

@MainActor
final class PaneStripStoreTests: XCTestCase {
    @MainActor
    private final class ManualReadyStatusHandle: WorklaneStoreScheduledHandle {
        private(set) var isCancelled = false
        private let operation: @MainActor () -> Void

        init(operation: @escaping @MainActor () -> Void) {
            self.operation = operation
        }

        func cancel() {
            isCancelled = true
        }

        func run() {
            guard !isCancelled else { return }
            isCancelled = true
            operation()
        }
    }

    @MainActor
    private final class ManualReadyStatusScheduler {
        private var handles: [ManualReadyStatusHandle] = []

        func schedule(
            interval _: TimeInterval,
            operation: @escaping @MainActor () -> Void
        ) -> any WorklaneStoreScheduledHandle {
            let handle = ManualReadyStatusHandle(operation: operation)
            handles.append(handle)
            return handle
        }

        func runLatest(file: StaticString = #filePath, line: UInt = #line) {
            guard let handle = handles.popLast() else {
                XCTFail("Expected a pending ready-status callback", file: file, line: line)
                return
            }
            handle.run()
        }
    }

    private func makeStoreWithAgentState(
        toolName: String?,
        state: PaneAgentState?
    ) -> WorklaneStore {
        let store = WorklaneStore()
        let worklaneID = store.activeWorklane?.id ?? WorklaneID("worklane-main")
        let paneID = store.activeWorklane?.paneStripState.focusedPaneID ?? PaneID("pane-main")
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: worklaneID,
                paneID: paneID,
                state: state,
                origin: .explicitHook,
                toolName: toolName,
                text: nil,
                confidence: .explicit,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        return store
    }

    private func makeStoreWithAgentPresentation(
        recognizedTool: AgentTool?,
        runtimePhase: PanePresentationPhase
    ) -> WorklaneStore {
        let paneID = PaneID("pane")
        var presentation = PanePresentationState()
        presentation.recognizedTool = recognizedTool
        presentation.runtimePhase = runtimePhase
        let worklane = WorklaneState(
            id: WorklaneID("worklane"),
            title: "Worklane",
            paneStripState: PaneStripState(panes: [PaneState(id: paneID, title: "Agent")]),
            auxiliaryStateByPaneID: [
                paneID: PaneAuxiliaryState(presentation: presentation)
            ]
        )
        return WorklaneStore(worklanes: [worklane])
    }

    private func makeSinglePaneWorklane(id: String) -> WorklaneState {
        let paneID = PaneID("pane-\(id)")
        return WorklaneState(
            id: WorklaneID(id),
            title: id,
            paneStripState: PaneStripState(
                panes: [
                    PaneState(id: paneID, title: id),
                ],
                focusedPaneID: paneID
            )
        )
    }

    func test_store_starts_with_single_main_worklane_and_first_active() {
        let store = WorklaneStore()

        XCTAssertEqual(store.worklanes.count, 1)
        XCTAssertNotNil(store.activeWorklane)
        XCTAssertEqual(store.activeWorklane?.id, store.worklanes.first?.id)
        XCTAssertEqual(store.activeWorklane?.paneStripState.panes.count, 1)
        XCTAssertEqual(
            store.activeWorklane?.paneStripState.panes.first?.sessionRequest.workingDirectory,
            NSHomeDirectory()
        )
    }

    func test_command_running_keeps_then_clears_non_codex_restored_agent_restore_draft() throws {
        let paneID = PaneID("pane-agent")
        let worklaneID = WorklaneID("main")
        let draft = PaneRestoreDraft(
            paneID: "pane-agent",
            kind: .agentResume,
            toolName: "Claude Code",
            sessionID: "237d8c32-2a27-4850-8da8-3a110f13682c",
            workingDirectory: "/tmp/project",
            trackedPID: 4242
        )
        let worklane = WorklaneState(
            id: worklaneID,
            title: nil,
            paneStripState: PaneStripState(
                panes: [
                    PaneState(id: paneID, title: "Claude")
                ],
                focusedPaneID: paneID
            ),
            nextPaneNumber: 2,
            auxiliaryStateByPaneID: [
                paneID: PaneAuxiliaryState(
                    raw: PaneRawState(
                        shellContext: PaneShellContext(
                            scope: .local,
                            path: "/tmp/project",
                            home: "/Users/peter",
                            user: "peter",
                            host: nil
                        ),
                        restoredAgentRestoreDraft: draft,
                        restoredAgentAutoResumePending: true
                    ),
                    presentation: PanePresentationState(cwd: "/tmp/project")
                )
            ]
        )
        let store = WorklaneStore(
            worklanes: [worklane],
            activeWorklaneID: worklaneID,
            readyStatusDebounceInterval: 0
        )
        let shellRunningPayload = AgentStatusPayload(
            worklaneID: worklaneID,
            paneID: paneID,
            signalKind: .shellState,
            state: nil,
            shellActivityState: .commandRunning,
            origin: .shell,
            toolName: "Claude Code",
            text: nil,
            artifactKind: nil,
            artifactLabel: nil,
            artifactURL: nil
        )

        store.applyAgentStatusPayload(shellRunningPayload)

        var auxiliary = try XCTUnwrap(store.worklanes[0].auxiliaryStateByPaneID[paneID])
        XCTAssertEqual(auxiliary.raw.restoredAgentRestoreDraft, draft)
        XCTAssertFalse(auxiliary.raw.restoredAgentAutoResumePending)

        store.applyAgentStatusPayload(shellRunningPayload)

        auxiliary = try XCTUnwrap(store.worklanes[0].auxiliaryStateByPaneID[paneID])
        XCTAssertNil(auxiliary.raw.restoredAgentRestoreDraft)
        XCTAssertFalse(auxiliary.raw.restoredAgentAutoResumePending)
    }

    func test_codex_restored_agent_restore_draft_survives_repeated_codex_command_without_replacement_identity() throws {
        let paneID = PaneID("pane-agent")
        let worklaneID = WorklaneID("main")
        let draft = PaneRestoreDraft(
            paneID: "pane-agent",
            kind: .agentResume,
            toolName: "Codex",
            sessionID: "019e4548-2fab-7542-9d5b-378a5da96fa5",
            workingDirectory: "/tmp/project",
            trackedPID: 4242
        )
        let worklane = WorklaneState(
            id: worklaneID,
            title: nil,
            paneStripState: PaneStripState(
                panes: [
                    PaneState(id: paneID, title: "Codex")
                ],
                focusedPaneID: paneID
            ),
            nextPaneNumber: 2,
            auxiliaryStateByPaneID: [
                paneID: PaneAuxiliaryState(
                    raw: PaneRawState(
                        shellContext: PaneShellContext(
                            scope: .local,
                            path: "/tmp/project",
                            home: "/Users/peter",
                            user: "peter",
                            host: nil
                        ),
                        restoredAgentRestoreDraft: draft,
                        restoredAgentAutoResumePending: true
                    ),
                    presentation: PanePresentationState(cwd: "/tmp/project")
                )
            ]
        )
        let store = WorklaneStore(
            worklanes: [worklane],
            activeWorklaneID: worklaneID,
            readyStatusDebounceInterval: 0
        )
        let shellRunningPayload = AgentStatusPayload(
            worklaneID: worklaneID,
            paneID: paneID,
            signalKind: .shellState,
            state: nil,
            shellActivityState: .commandRunning,
            shellCommand: "codex resume 019e4548-2fab-7542-9d5b-378a5da96fa5",
            origin: .shell,
            toolName: "Codex",
            text: nil,
            artifactKind: nil,
            artifactLabel: nil,
            artifactURL: nil
        )

        store.applyAgentStatusPayload(shellRunningPayload)
        store.applyAgentStatusPayload(shellRunningPayload)

        let auxiliary = try XCTUnwrap(store.worklanes[0].auxiliaryStateByPaneID[paneID])
        XCTAssertEqual(auxiliary.raw.restoredAgentRestoreDraft, draft)
        XCTAssertFalse(auxiliary.raw.restoredAgentAutoResumePending)
    }

    func test_codex_restored_agent_restore_draft_clears_after_non_codex_command() throws {
        let paneID = PaneID("pane-agent")
        let worklaneID = WorklaneID("main")
        let draft = PaneRestoreDraft(
            paneID: "pane-agent",
            kind: .agentResume,
            toolName: "Codex",
            sessionID: "019e4548-2fab-7542-9d5b-378a5da96fa5",
            workingDirectory: "/tmp/project",
            trackedPID: 4242
        )
        let worklane = WorklaneState(
            id: worklaneID,
            title: nil,
            paneStripState: PaneStripState(
                panes: [
                    PaneState(id: paneID, title: "Codex")
                ],
                focusedPaneID: paneID
            ),
            nextPaneNumber: 2,
            auxiliaryStateByPaneID: [
                paneID: PaneAuxiliaryState(
                    raw: PaneRawState(
                        shellContext: PaneShellContext(
                            scope: .local,
                            path: "/tmp/project",
                            home: "/Users/peter",
                            user: "peter",
                            host: nil
                        ),
                        restoredAgentRestoreDraft: draft,
                        restoredAgentAutoResumePending: true
                    ),
                    presentation: PanePresentationState(cwd: "/tmp/project")
                )
            ]
        )
        let store = WorklaneStore(
            worklanes: [worklane],
            activeWorklaneID: worklaneID,
            readyStatusDebounceInterval: 0
        )
        let codexRunningPayload = AgentStatusPayload(
            worklaneID: worklaneID,
            paneID: paneID,
            signalKind: .shellState,
            state: nil,
            shellActivityState: .commandRunning,
            shellCommand: "codex resume 019e4548-2fab-7542-9d5b-378a5da96fa5",
            origin: .shell,
            toolName: "Codex",
            text: nil,
            artifactKind: nil,
            artifactLabel: nil,
            artifactURL: nil
        )
        let nonCodexRunningPayload = AgentStatusPayload(
            worklaneID: worklaneID,
            paneID: paneID,
            signalKind: .shellState,
            state: nil,
            shellActivityState: .commandRunning,
            shellCommand: "ls",
            origin: .shell,
            toolName: nil,
            text: nil,
            artifactKind: nil,
            artifactLabel: nil,
            artifactURL: nil
        )

        store.applyAgentStatusPayload(codexRunningPayload)
        store.applyAgentStatusPayload(nonCodexRunningPayload)

        let auxiliary = try XCTUnwrap(store.worklanes[0].auxiliaryStateByPaneID[paneID])
        XCTAssertNil(auxiliary.raw.restoredAgentRestoreDraft)
        XCTAssertFalse(auxiliary.raw.restoredAgentAutoResumePending)
    }

    func test_codex_restored_agent_restore_draft_clears_after_live_replacement_identity_exists() throws {
        let paneID = PaneID("pane-agent")
        let worklaneID = WorklaneID("main")
        let livePID = Int32(getpid())
        let draft = PaneRestoreDraft(
            paneID: "pane-agent",
            kind: .agentResume,
            toolName: "Codex",
            sessionID: "019e4548-2fab-7542-9d5b-378a5da96fa5",
            workingDirectory: "/tmp/project",
            trackedPID: 4242
        )
        let worklane = WorklaneState(
            id: worklaneID,
            title: nil,
            paneStripState: PaneStripState(
                panes: [
                    PaneState(id: paneID, title: "Codex")
                ],
                focusedPaneID: paneID
            ),
            nextPaneNumber: 2,
            auxiliaryStateByPaneID: [
                paneID: PaneAuxiliaryState(
                    raw: PaneRawState(
                        shellContext: PaneShellContext(
                            scope: .local,
                            path: "/tmp/project",
                            home: "/Users/peter",
                            user: "peter",
                            host: nil
                        ),
                        agentStatus: PaneAgentStatus(
                            tool: .codex,
                            state: .running,
                            text: nil,
                            artifactLink: nil,
                            updatedAt: Date(),
                            trackedPID: livePID,
                            workingDirectory: "/tmp/project",
                            sessionID: "019e4b24-6389-7ea2-95ec-27b4e2c000b6"
                        ),
                        restoredAgentRestoreDraft: draft
                    ),
                    presentation: PanePresentationState(cwd: "/tmp/project")
                )
            ]
        )
        let store = WorklaneStore(
            worklanes: [worklane],
            activeWorklaneID: worklaneID,
            readyStatusDebounceInterval: 0
        )
        let shellRunningPayload = AgentStatusPayload(
            worklaneID: worklaneID,
            paneID: paneID,
            signalKind: .shellState,
            state: nil,
            shellActivityState: .commandRunning,
            shellCommand: "codex resume 019e4548-2fab-7542-9d5b-378a5da96fa5",
            origin: .shell,
            toolName: "Codex",
            text: nil,
            artifactKind: nil,
            artifactLabel: nil,
            artifactURL: nil
        )

        store.applyAgentStatusPayload(shellRunningPayload)

        let auxiliary = try XCTUnwrap(store.worklanes[0].auxiliaryStateByPaneID[paneID])
        XCTAssertNil(auxiliary.raw.restoredAgentRestoreDraft)
        XCTAssertFalse(auxiliary.raw.restoredAgentAutoResumePending)
    }

    func test_has_running_agent_pane_is_true_for_recognized_running_agent() {
        let store = makeStoreWithAgentState(
            toolName: "Codex",
            state: .running
        )

        XCTAssertTrue(store.hasRunningAgentPane)
    }

    func test_has_running_agent_pane_is_true_for_title_derived_running_agent() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Working ⠋ zentty",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        XCTAssertTrue(store.hasRunningAgentPane)
    }

    func test_has_running_agent_pane_is_false_for_non_running_agent_states() {
        for state in [PaneAgentState.starting, .needsInput, .idle, .unresolvedStop] {
            let store = makeStoreWithAgentState(
                toolName: "Codex",
                state: state
            )

            XCTAssertFalse(store.hasRunningAgentPane, "Expected \(state.rawValue) not to caffeinate")
        }
    }

    func test_has_running_agent_pane_is_false_for_unrecognized_running_presentation() {
        let store = makeStoreWithAgentPresentation(
            recognizedTool: nil,
            runtimePhase: .running
        )

        XCTAssertFalse(store.hasRunningAgentPane)
    }

    func test_has_running_agent_pane_ignores_auxiliary_state_without_live_pane() {
        let livePaneID = PaneID("live")
        let stalePaneID = PaneID("stale")
        var runningPresentation = PanePresentationState()
        runningPresentation.recognizedTool = .codex
        runningPresentation.runtimePhase = .running
        let worklane = WorklaneState(
            id: WorklaneID("worklane"),
            title: "Worklane",
            paneStripState: PaneStripState(panes: [PaneState(id: livePaneID, title: "Live")]),
            auxiliaryStateByPaneID: [
                stalePaneID: PaneAuxiliaryState(presentation: runningPresentation)
            ]
        )
        let store = WorklaneStore(worklanes: [worklane])

        XCTAssertFalse(store.hasRunningAgentPane)
    }

    func test_default_worklane_shell_session_uses_opaque_runtime_ids_in_environment() throws {
        let store = WorklaneStore()
        let worklane = try XCTUnwrap(store.activeWorklane)
        let pane = try XCTUnwrap(worklane.paneStripState.focusedPane)
        let request = pane.sessionRequest

        XCTAssertTrue(worklane.id.rawValue.hasPrefix("wl_"))
        XCTAssertTrue(pane.id.rawValue.hasPrefix("pn_"))
        XCTAssertEqual(request.environmentVariables["ZENTTY_WORKLANE_ID"], worklane.id.rawValue)
        XCTAssertEqual(request.environmentVariables["ZENTTY_PANE_ID"], pane.id.rawValue)
    }

    func test_separate_default_stores_generate_distinct_runtime_ids() throws {
        let firstStore = WorklaneStore()
        let secondStore = WorklaneStore()

        let firstWorklaneID = try XCTUnwrap(firstStore.activeWorklane?.id)
        let secondWorklaneID = try XCTUnwrap(secondStore.activeWorklane?.id)
        let firstPaneID = try XCTUnwrap(firstStore.activeWorklane?.paneStripState.focusedPaneID)
        let secondPaneID = try XCTUnwrap(secondStore.activeWorklane?.paneStripState.focusedPaneID)

        XCTAssertNotEqual(firstWorklaneID, secondWorklaneID)
        XCTAssertNotEqual(firstPaneID, secondPaneID)
    }

    func test_payload_for_another_store_does_not_update_this_store() throws {
        let sourceStore = WorklaneStore()
        let targetStore = WorklaneStore()

        let sourceWorklaneID = try XCTUnwrap(sourceStore.activeWorklane?.id)
        let sourcePaneID = try XCTUnwrap(sourceStore.activeWorklane?.paneStripState.focusedPaneID)
        let targetPaneID = try XCTUnwrap(targetStore.activeWorklane?.paneStripState.focusedPaneID)
        let originalPath = targetStore.activeWorklane?.auxiliaryStateByPaneID[targetPaneID]?.shellContext?.path

        targetStore.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: sourceWorklaneID,
                paneID: sourcePaneID,
                signalKind: .paneContext,
                state: nil,
                paneContext: PaneShellContext(
                    scope: .local,
                    path: "/tmp/foreign-store",
                    home: "/Users/peter",
                    user: "peter",
                    host: "mbp"
                ),
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(targetStore.activeWorklane?.auxiliaryStateByPaneID[targetPaneID]?.shellContext?.path, originalPath)
    }

    func test_payload_with_stale_window_id_updates_store_that_owns_pane_id() throws {
        let pane = PaneState(id: PaneID("pn_moved"), title: "agent")
        let worklane = WorklaneState(
            id: WorklaneID("wl_current"),
            title: "Moved",
            paneStripState: PaneStripState(panes: [pane], focusedPaneID: pane.id)
        )
        let store = WorklaneStore(
            windowID: WindowID("wd_current"),
            worklanes: [worklane],
            activeWorklaneID: worklane.id
        )

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                windowID: WindowID("wd_old"),
                worklaneID: WorklaneID("wl_old"),
                paneID: pane.id,
                signalKind: .paneContext,
                state: nil,
                paneContext: PaneShellContext(
                    scope: .local,
                    path: "/tmp/moved",
                    home: "/Users/peter",
                    user: "peter",
                    host: nil
                ),
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[pane.id]?.shellContext?.path, "/tmp/moved")
    }

    func test_select_worklane_switches_active_worklane_without_resetting_other_worklane_state() throws {
        let store = WorklaneStore()
        store.createWorklane()

        let worklane2ID = try XCTUnwrap(store.worklanes.last?.id)
        let mainID = try XCTUnwrap(store.worklanes.first?.id)
        store.selectWorklane(id: worklane2ID)
        store.send(.splitAfterFocusedPane)
        XCTAssertEqual(store.activeWorklane?.paneStripState.panes.map(\.title), ["shell", "pane 1"])

        store.selectWorklane(id: mainID)
        XCTAssertNil(store.activeWorklane?.title)
        XCTAssertEqual(store.activeWorklane?.paneStripState.panes.map(\.title), ["shell"])

        store.selectWorklane(id: worklane2ID)
        XCTAssertEqual(store.activeWorklane?.paneStripState.panes.map(\.title), ["shell", "pane 1"])
    }

    func test_create_worklane_adds_new_worklane_with_single_shell_pane_and_focuses_it() {
        let store = WorklaneStore()

        store.createWorklane()

        XCTAssertEqual(store.worklanes.count, 2)
        XCTAssertEqual(store.worklanes.map(\.title), [nil, nil])
        XCTAssertNil(store.activeWorklane?.title)
        XCTAssertEqual(store.activeWorklane?.paneStripState.panes.map(\.title), ["shell"])
        XCTAssertEqual(
            store.activeWorklane?.paneStripState.focusedPane?.sessionRequest.surfaceContext,
            .tab
        )
    }

    func test_create_worklane_inserts_after_active_worklane() {
        let nextIDs = TestIDSequence(["new", "pane"])
        let store = WorklaneStore(
            worklanes: [
                makeSinglePaneWorklane(id: "A"),
                makeSinglePaneWorklane(id: "B"),
                makeSinglePaneWorklane(id: "C"),
            ],
            activeWorklaneID: WorklaneID("B"),
            runtimeIdentity: WorklaneRuntimeIdentity { nextIDs.next() }
        )

        let newWorklaneID = store.createWorklane()

        XCTAssertEqual(newWorklaneID, WorklaneID("wl_new"))
        XCTAssertEqual(store.worklanes.map(\.id), [
            WorklaneID("A"),
            WorklaneID("B"),
            WorklaneID("wl_new"),
            WorklaneID("C"),
        ])
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("wl_new"))
    }

    func test_create_worklane_inserts_at_top_when_preference_is_top() {
        let nextIDs = TestIDSequence(["new", "pane"])
        let store = WorklaneStore(
            worklanes: [
                makeSinglePaneWorklane(id: "A"),
                makeSinglePaneWorklane(id: "B"),
                makeSinglePaneWorklane(id: "C"),
            ],
            activeWorklaneID: WorklaneID("B"),
            runtimeIdentity: WorklaneRuntimeIdentity { nextIDs.next() },
            newWorklanePlacementProvider: { .top }
        )

        _ = store.createWorklane()

        XCTAssertEqual(store.worklanes.map(\.id), [
            WorklaneID("wl_new"),
            WorklaneID("A"),
            WorklaneID("B"),
            WorklaneID("C"),
        ])
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("wl_new"))
    }

    func test_create_worklane_inserts_at_end_when_preference_is_end() {
        let nextIDs = TestIDSequence(["new", "pane"])
        let store = WorklaneStore(
            worklanes: [
                makeSinglePaneWorklane(id: "A"),
                makeSinglePaneWorklane(id: "B"),
                makeSinglePaneWorklane(id: "C"),
            ],
            activeWorklaneID: WorklaneID("B"),
            runtimeIdentity: WorklaneRuntimeIdentity { nextIDs.next() },
            newWorklanePlacementProvider: { .end }
        )

        _ = store.createWorklane()

        XCTAssertEqual(store.worklanes.map(\.id), [
            WorklaneID("A"),
            WorklaneID("B"),
            WorklaneID("C"),
            WorklaneID("wl_new"),
        ])
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("wl_new"))
    }

    func test_split_out_pane_to_new_window_extracts_pane_state_without_closing_source_worklane() throws {
        let sourceWindowID = WindowID("wd_source")
        let destinationWindowID = WindowID("wd_destination")
        let sourceWorklaneID = WorklaneID("wl_source")
        let shellPane = PaneState(id: PaneID("pn_shell"), title: "shell", width: 420)
        let movedPaneID = PaneID("pn_agent")
        let movedPane = PaneState(
            id: movedPaneID,
            title: "agent",
            sessionRequest: TerminalSessionRequest(
                workingDirectory: "/tmp/project",
                inheritFromPaneID: shellPane.id,
                configInheritanceSourcePaneID: shellPane.id,
                surfaceContext: .split,
                environmentVariables: [
                    "ZENTTY_WINDOW_ID": sourceWindowID.rawValue,
                    "ZENTTY_WORKLANE_ID": sourceWorklaneID.rawValue,
                    "ZENTTY_PANE_ID": movedPaneID.rawValue,
                    "ZENTTY_INITIAL_WORKING_DIRECTORY": "/tmp/project"
                ]
            ),
            width: 520
        )
        let movedAuxiliary = PaneAuxiliaryState(
            metadata: TerminalMetadata(title: "agent", currentWorkingDirectory: "/tmp/project"),
            shellContext: PaneShellContext(
                scope: .local,
                path: "/tmp/project",
                home: "/Users/peter",
                user: "peter",
                host: nil
            )
        )
        let sourceWorklane = WorklaneState(
            id: sourceWorklaneID,
            title: "Build",
            paneStripState: PaneStripState(
                panes: [shellPane, movedPane],
                focusedPaneID: movedPane.id
            ),
            nextPaneNumber: 7,
            auxiliaryStateByPaneID: [movedPane.id: movedAuxiliary],
            color: .teal
        )
        let store = WorklaneStore(
            windowID: sourceWindowID,
            worklanes: [sourceWorklane],
            activeWorklaneID: sourceWorklaneID
        )

        let result = try XCTUnwrap(store.splitOutPaneToNewWindow(
            paneID: movedPane.id,
            destinationWindowID: destinationWindowID
        ))

        XCTAssertFalse(result.sourceWindowShouldClose)
        XCTAssertEqual(store.worklanes.map(\.id), [sourceWorklaneID])
        XCTAssertEqual(store.activeWorklaneID, sourceWorklaneID)
        XCTAssertEqual(store.activeWorklane?.paneStripState.panes.map(\.id), [shellPane.id])
        XCTAssertNil(store.activeWorklane?.auxiliaryStateByPaneID[movedPane.id])

        let destinationWorklane = try XCTUnwrap(result.destinationWorkspaceState.worklanes.first)
        XCTAssertEqual(result.destinationWorkspaceState.worklanes.count, 1)
        XCTAssertEqual(result.destinationWorkspaceState.activeWorklaneID, destinationWorklane.id)
        XCTAssertNotEqual(destinationWorklane.id, sourceWorklaneID)
        XCTAssertEqual(destinationWorklane.title, "Build")
        XCTAssertEqual(destinationWorklane.color, .teal)
        XCTAssertEqual(destinationWorklane.nextPaneNumber, 7)
        XCTAssertEqual(destinationWorklane.paneStripState.panes.map(\.id), [movedPane.id])
        XCTAssertEqual(destinationWorklane.paneStripState.focusedPaneID, movedPane.id)
        XCTAssertEqual(destinationWorklane.auxiliaryStateByPaneID[movedPane.id]?.metadata, movedAuxiliary.metadata)
        XCTAssertEqual(destinationWorklane.auxiliaryStateByPaneID[movedPane.id]?.shellContext, movedAuxiliary.shellContext)

        let destinationPane = try XCTUnwrap(destinationWorklane.paneStripState.panes.first)
        XCTAssertEqual(destinationPane.sessionRequest.surfaceContext, .window)
        XCTAssertNil(destinationPane.sessionRequest.inheritFromPaneID)
        XCTAssertNil(destinationPane.sessionRequest.configInheritanceSourcePaneID)
        XCTAssertEqual(
            destinationPane.sessionRequest.environmentVariables["ZENTTY_WINDOW_ID"],
            destinationWindowID.rawValue
        )
        XCTAssertEqual(
            destinationPane.sessionRequest.environmentVariables["ZENTTY_WORKLANE_ID"],
            destinationWorklane.id.rawValue
        )
        XCTAssertEqual(
            destinationPane.sessionRequest.environmentVariables["ZENTTY_PANE_ID"],
            movedPane.id.rawValue
        )
        XCTAssertEqual(
            destinationPane.sessionRequest.environmentVariables["ZENTTY_INITIAL_WORKING_DIRECTORY"],
            "/tmp/project"
        )
    }

    func test_split_out_only_pane_in_multi_worklane_window_moves_entire_worklane() throws {
        let sourceWindowID = WindowID("wd_source")
        let destinationWindowID = WindowID("wd_destination")
        let movedWorklaneID = WorklaneID("wl_build")
        let movedPane = PaneState(
            id: PaneID("pn_build"),
            title: "build",
            sessionRequest: TerminalSessionRequest(
                workingDirectory: "/tmp/build",
                surfaceContext: .split,
                environmentVariables: [
                    "ZENTTY_WINDOW_ID": sourceWindowID.rawValue,
                    "ZENTTY_WORKLANE_ID": movedWorklaneID.rawValue,
                    "ZENTTY_PANE_ID": "pn_build",
                    "ZENTTY_INITIAL_WORKING_DIRECTORY": "/tmp/build"
                ]
            )
        )
        let remainingPane = PaneState(id: PaneID("pn_review"), title: "review")
        let movedWorklane = WorklaneState(
            id: movedWorklaneID,
            title: "Build",
            paneStripState: PaneStripState(panes: [movedPane], focusedPaneID: movedPane.id),
            nextPaneNumber: 3,
            color: .purple
        )
        let remainingWorklane = WorklaneState(
            id: WorklaneID("wl_review"),
            title: "Review",
            paneStripState: PaneStripState(panes: [remainingPane], focusedPaneID: remainingPane.id)
        )
        let store = WorklaneStore(
            windowID: sourceWindowID,
            worklanes: [movedWorklane, remainingWorklane],
            activeWorklaneID: movedWorklane.id
        )

        let result = try XCTUnwrap(store.splitOutPaneToNewWindow(
            paneID: movedPane.id,
            destinationWindowID: destinationWindowID
        ))

        XCTAssertFalse(result.sourceWindowShouldClose)
        XCTAssertEqual(store.worklanes.map(\.id), [remainingWorklane.id])
        XCTAssertEqual(store.activeWorklaneID, remainingWorklane.id)
        let destinationWorklane = try XCTUnwrap(result.destinationWorkspaceState.worklanes.first)
        XCTAssertEqual(destinationWorklane.id, movedWorklane.id)
        XCTAssertEqual(destinationWorklane.title, movedWorklane.title)
        XCTAssertEqual(destinationWorklane.color, movedWorklane.color)
        XCTAssertEqual(destinationWorklane.nextPaneNumber, movedWorklane.nextPaneNumber)
        XCTAssertEqual(destinationWorklane.paneStripState.panes.map(\.id), [movedPane.id])
        XCTAssertEqual(result.destinationWorkspaceState.activeWorklaneID, movedWorklane.id)

        let destinationPane = try XCTUnwrap(destinationWorklane.paneStripState.panes.first)
        XCTAssertEqual(destinationPane.sessionRequest.surfaceContext, .window)
        XCTAssertEqual(
            destinationPane.sessionRequest.environmentVariables["ZENTTY_WINDOW_ID"],
            destinationWindowID.rawValue
        )
        XCTAssertEqual(
            destinationPane.sessionRequest.environmentVariables["ZENTTY_WORKLANE_ID"],
            movedWorklane.id.rawValue
        )
        XCTAssertEqual(
            destinationPane.sessionRequest.environmentVariables["ZENTTY_PANE_ID"],
            movedPane.id.rawValue
        )
        XCTAssertEqual(
            destinationPane.sessionRequest.environmentVariables["ZENTTY_INITIAL_WORKING_DIRECTORY"],
            "/tmp/build"
        )
    }

    func test_split_out_last_pane_in_last_worklane_is_unavailable() throws {
        let pane = PaneState(id: PaneID("pn_only"), title: "shell")
        let worklane = WorklaneState(
            id: WorklaneID("wl_only"),
            title: "Main",
            paneStripState: PaneStripState(panes: [pane], focusedPaneID: pane.id)
        )
        let store = WorklaneStore(
            worklanes: [worklane],
            activeWorklaneID: worklane.id
        )

        XCTAssertNil(store.splitOutPaneToNewWindow(
            paneID: pane.id,
            destinationWindowID: WindowID("wd_destination")
        ))
        XCTAssertEqual(store.worklanes.map(\.id), [worklane.id])
        XCTAssertEqual(store.worklanes.first?.paneStripState.panes.map(\.id), [pane.id])
        XCTAssertEqual(store.activeWorklaneID, worklane.id)
    }

    func test_default_worklane_uses_window_surface_context() throws {
        let store = WorklaneStore()

        let request = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPane?.sessionRequest)

        XCTAssertEqual(request.surfaceContext, .window)
    }

    func test_duplicate_pane_as_column_replays_non_shell_process_name() throws {
        let store = WorklaneStore()
        let sourcePaneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        let sourceWorklaneID = try XCTUnwrap(store.activeWorklane?.id)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: sourceWorklaneID,
                paneID: sourcePaneID,
                signalKind: .paneContext,
                state: nil,
                paneContext: PaneShellContext(
                    scope: .local,
                    path: "/tmp/project",
                    home: "/Users/peter",
                    user: "peter",
                    host: nil
                ),
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.updateMetadata(
            paneID: sourcePaneID,
            metadata: TerminalMetadata(
                title: "drift --showcase",
                currentWorkingDirectory: "/tmp/project",
                processName: "drift"
            )
        )

        store.duplicatePaneAsColumn(
            paneID: sourcePaneID,
            toColumnIndex: 1,
            singleColumnWidth: store.layoutContext.singlePaneWidth
        )

        let duplicatedPane = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPane)
        XCTAssertNotEqual(duplicatedPane.id, sourcePaneID)
        XCTAssertEqual(duplicatedPane.sessionRequest.workingDirectory, "/tmp/project")
        XCTAssertEqual(duplicatedPane.sessionRequest.command, "drift --showcase")
    }

    func test_duplicate_pane_as_column_replays_gemini_agent_command() throws {
        let store = WorklaneStore()
        let sourcePaneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        let sourceWorklaneID = try XCTUnwrap(store.activeWorklane?.id)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: sourceWorklaneID,
                paneID: sourcePaneID,
                signalKind: .paneContext,
                state: nil,
                paneContext: PaneShellContext(
                    scope: .local,
                    path: "/tmp/project",
                    home: "/Users/peter",
                    user: "peter",
                    host: nil
                ),
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: sourceWorklaneID,
                paneID: sourcePaneID,
                signalKind: .lifecycle,
                state: .running,
                origin: .explicitHook,
                toolName: "Gemini",
                text: "Thinking",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.updateMetadata(
            paneID: sourcePaneID,
            metadata: TerminalMetadata(
                title: "Gemini",
                currentWorkingDirectory: "/tmp/project",
                processName: "gemini"
            )
        )

        store.duplicatePaneAsColumn(
            paneID: sourcePaneID,
            toColumnIndex: 1,
            singleColumnWidth: store.layoutContext.singlePaneWidth
        )

        let duplicatedPane = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPane)
        XCTAssertNotEqual(duplicatedPane.id, sourcePaneID)
        XCTAssertEqual(duplicatedPane.sessionRequest.workingDirectory, "/tmp/project")
        XCTAssertEqual(duplicatedPane.sessionRequest.command, "gemini")
    }

    func test_split_after_inserts_adjacent_pane_and_inherits_focused_working_directory() throws {
        let store = WorklaneStore()
        let focusedPaneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.updateMetadata(
            paneID: focusedPaneID,
            metadata: TerminalMetadata(currentWorkingDirectory: "/tmp/project")
        )

        store.send(.splitAfterFocusedPane)

        XCTAssertEqual(store.activeWorklane?.paneStripState.panes.map(\.title), ["shell", "pane 1"])
        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedPane?.title, "pane 1")
        XCTAssertEqual(
            store.activeWorklane?.paneStripState.focusedPane?.sessionRequest.workingDirectory,
            "/tmp/project"
        )
        XCTAssertNil(store.activeWorklane?.paneStripState.focusedPane?.sessionRequest.inheritFromPaneID)
        XCTAssertEqual(
            store.activeWorklane?.paneStripState.focusedPane?.sessionRequest.configInheritanceSourcePaneID,
            focusedPaneID
        )
        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedPane?.sessionRequest.surfaceContext, .split)
    }

    func test_split_after_falls_back_to_home_when_focused_working_directory_is_missing() throws {
        let store = WorklaneStore()
        _ = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.send(.splitAfterFocusedPane)

        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedPane?.title, "pane 1")
        XCTAssertEqual(
            store.activeWorklane?.paneStripState.focusedPane?.sessionRequest.workingDirectory,
            NSHomeDirectory()
        )
        XCTAssertNil(store.activeWorklane?.paneStripState.focusedPane?.sessionRequest.inheritFromPaneID)
    }

    func test_split_after_uses_focused_local_pane_context_when_metadata_is_missing() throws {
        let store = WorklaneStore()
        let shellPaneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: shellPaneID,
                signalKind: .paneContext,
                state: nil,
                paneContext: PaneShellContext(
                    scope: .local,
                    path: "/tmp/local-project",
                    home: "/Users/peter",
                    user: "peter",
                    host: "mbp"
                ),
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.send(.splitAfterFocusedPane)

        XCTAssertEqual(
            store.activeWorklane?.paneStripState.focusedPane?.sessionRequest.workingDirectory,
            "/tmp/local-project"
        )
        XCTAssertNil(store.activeWorklane?.paneStripState.focusedPane?.sessionRequest.inheritFromPaneID)
        XCTAssertEqual(
            store.activeWorklane?.paneStripState.focusedPane?.sessionRequest.configInheritanceSourcePaneID,
            shellPaneID
        )
    }

    func test_split_after_prefers_focused_local_pane_context_over_seed_metadata() throws {
        let store = WorklaneStore()
        let shellPaneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        let seededWorkingDirectory = try XCTUnwrap(
            store.activeWorklane?.paneStripState.focusedPane?.sessionRequest.workingDirectory
        )

        store.updateMetadata(
            paneID: shellPaneID,
            metadata: TerminalMetadata(currentWorkingDirectory: seededWorkingDirectory)
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: shellPaneID,
                signalKind: .paneContext,
                state: nil,
                paneContext: PaneShellContext(
                    scope: .local,
                    path: "/tmp/local-project",
                    home: "/Users/peter",
                    user: "peter",
                    host: "mbp"
                ),
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.send(.splitAfterFocusedPane)

        let request = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPane?.sessionRequest)
        XCTAssertEqual(request.workingDirectory, "/tmp/local-project")
        XCTAssertEqual(request.environmentVariables["ZENTTY_INITIAL_WORKING_DIRECTORY"], "/tmp/local-project")
        XCTAssertNil(request.inheritFromPaneID)
        XCTAssertEqual(request.configInheritanceSourcePaneID, shellPaneID)
    }

    func test_split_after_uses_focused_remote_pane_context_when_metadata_is_missing() throws {
        let store = WorklaneStore()
        let shellPaneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: shellPaneID,
                signalKind: .paneContext,
                state: nil,
                paneContext: PaneShellContext(
                    scope: .remote,
                    path: "/srv/remote-project",
                    home: "/home/peter",
                    user: "peter",
                    host: "prod-box"
                ),
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.send(.splitAfterFocusedPane)

        XCTAssertEqual(
            store.activeWorklane?.paneStripState.focusedPane?.sessionRequest.workingDirectory,
            "/srv/remote-project"
        )
        XCTAssertEqual(
            store.activeWorklane?.paneStripState.focusedPane?.sessionRequest.inheritFromPaneID,
            shellPaneID
        )
        XCTAssertEqual(
            store.activeWorklane?.paneStripState.focusedPane?.sessionRequest.configInheritanceSourcePaneID,
            shellPaneID
        )
    }

    func test_create_worklane_uses_last_focused_local_pane_context() throws {
        let store = WorklaneStore()
        let shellPaneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: shellPaneID,
                signalKind: .paneContext,
                state: nil,
                paneContext: PaneShellContext(
                    scope: .local,
                    path: "/tmp/local-project",
                    home: "/Users/peter",
                    user: "peter",
                    host: "mbp"
                ),
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.createWorklane()

        XCTAssertNil(store.activeWorklane?.title)
        XCTAssertEqual(
            store.activeWorklane?.paneStripState.focusedPane?.sessionRequest.workingDirectory,
            "/tmp/local-project"
        )
        XCTAssertEqual(
            store.activeWorklane?.paneStripState.focusedPane?.sessionRequest.configInheritanceSourcePaneID,
            shellPaneID
        )
    }

    func test_create_worklane_prefers_last_focused_local_pane_context_over_seed_metadata() throws {
        let store = WorklaneStore()
        let shellPaneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        let seededWorkingDirectory = try XCTUnwrap(
            store.activeWorklane?.paneStripState.focusedPane?.sessionRequest.workingDirectory
        )

        store.updateMetadata(
            paneID: shellPaneID,
            metadata: TerminalMetadata(currentWorkingDirectory: seededWorkingDirectory)
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: shellPaneID,
                signalKind: .paneContext,
                state: nil,
                paneContext: PaneShellContext(
                    scope: .local,
                    path: "/tmp/local-project",
                    home: "/Users/peter",
                    user: "peter",
                    host: "mbp"
                ),
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.createWorklane()

        let request = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPane?.sessionRequest)
        XCTAssertEqual(request.workingDirectory, "/tmp/local-project")
        XCTAssertEqual(request.environmentVariables["ZENTTY_INITIAL_WORKING_DIRECTORY"], "/tmp/local-project")
        XCTAssertEqual(request.configInheritanceSourcePaneID, shellPaneID)
    }

    func test_review_state_does_not_override_canonical_git_branch_in_presentation() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.updateGitContext(
            paneID: paneID,
            gitContext: PaneGitContext(
                workingDirectory: "/tmp/project",
                repositoryRoot: "/tmp/project",
                reference: .branch("main")
            )
        )
        store.updateReviewState(
            paneID: paneID,
            reviewState: WorklaneReviewState(
                branch: "feature/stale-pr-branch",
                pullRequest: WorklanePullRequestSummary(
                    number: 42,
                    url: URL(string: "https://example.com/pr/42"),
                    state: .open
                ),
                reviewChips: []
            )
        )

        let presentation = try XCTUnwrap(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation)
        XCTAssertEqual(presentation.branch, "main")
        XCTAssertEqual(presentation.pullRequest?.number, 42)
    }

    func test_create_worklane_keeps_last_focused_local_directory_when_current_focus_is_remote() throws {
        let store = WorklaneStore()
        let shellPaneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: shellPaneID,
                signalKind: .paneContext,
                state: nil,
                paneContext: PaneShellContext(
                    scope: .local,
                    path: "/tmp/local-project",
                    home: "/Users/peter",
                    user: "peter",
                    host: "mbp"
                ),
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.send(.splitAfterFocusedPane)
        let remotePaneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: remotePaneID,
                signalKind: .paneContext,
                state: nil,
                paneContext: PaneShellContext(
                    scope: .remote,
                    path: "/srv/remote-project",
                    home: "/home/peter",
                    user: "peter",
                    host: "prod-box"
                ),
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.createWorklane()

        XCTAssertEqual(
            store.activeWorklane?.paneStripState.focusedPane?.sessionRequest.workingDirectory,
            "/tmp/local-project"
        )
        XCTAssertEqual(
            store.activeWorklane?.paneStripState.focusedPane?.sessionRequest.configInheritanceSourcePaneID,
            remotePaneID
        )
    }

    func test_split_horizontally_reuses_source_column_width_for_laptop_context() throws {
        let layoutContext = PaneLayoutPreferences.default.makeLayoutContext(
            displayClass: .laptop,
            viewportWidth: 1200,
            leadingVisibleInset: 290
        )
        let store = WorklaneStore(layoutContext: layoutContext)

        store.send(.splitHorizontally)

        XCTAssertEqual(store.activeWorklane?.paneStripState.columns.map(\.width), [910, 910])
    }

    func test_split_horizontally_keeps_first_column_width_for_laptop_context() throws {
        let layoutContext = PaneLayoutPreferences(
            laptopPreset: .compact,
            largeDisplayPreset: .balanced,
            ultrawidePreset: .roomy
        ).makeLayoutContext(
            displayClass: .laptop,
            viewportWidth: 1200,
            leadingVisibleInset: 290
        )
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        panes: [
                            PaneState(id: PaneID("shell"), title: "shell", width: 1200)
                        ],
                        focusedPaneID: PaneID("shell")
                    )
                )
            ],
            layoutContext: layoutContext,
            activeWorklaneID: WorklaneID("main")
        )

        store.send(.splitHorizontally)

        XCTAssertEqual(store.activeWorklane?.paneStripState.columns.map(\.width), [1200, 1200])
    }

    func test_split_horizontally_keeps_first_column_width_for_large_display_context() throws {
        let layoutContext = PaneLayoutPreferences(
            laptopPreset: .compact,
            largeDisplayPreset: .balanced,
            ultrawidePreset: .roomy,
            rightSplitBehaviorMode: .alwaysAdd,
            visibleSplitWindowWidth: .px1440
        ).makeLayoutContext(
            displayClass: .largeDisplay,
            viewportWidth: 1720,
            leadingVisibleInset: 290
        )
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        panes: [
                            PaneState(id: PaneID("shell"), title: "shell", width: 1600)
                        ],
                        focusedPaneID: PaneID("shell")
                    )
                )
            ],
            layoutContext: layoutContext,
            activeWorklaneID: WorklaneID("main")
        )

        store.send(.splitHorizontally)

        XCTAssertEqual(store.activeWorklane?.paneStripState.columns.map(\.width), [1600, 1600])
    }

    func test_split_horizontally_equalizes_first_column_when_adaptive_threshold_is_met() throws {
        let layoutContext = PaneLayoutPreferences(
            laptopPreset: .compact,
            largeDisplayPreset: .balanced,
            ultrawidePreset: .roomy,
            rightSplitBehaviorMode: .adaptive,
            visibleSplitWindowWidth: .px1440
        ).makeLayoutContext(
            displayClass: .largeDisplay,
            viewportWidth: 1720,
            leadingVisibleInset: 290
        )
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        panes: [
                            PaneState(id: PaneID("shell"), title: "shell", width: 1600)
                        ],
                        focusedPaneID: PaneID("shell")
                    )
                )
            ],
            layoutContext: layoutContext,
            activeWorklaneID: WorklaneID("main")
        )

        store.send(.splitHorizontally)

        XCTAssertEqual(store.activeWorklane?.paneStripState.columns.map(\.width), [712, 712])
    }

    func test_force_add_pane_right_does_not_shrink_even_when_threshold_is_met() throws {
        let layoutContext = PaneLayoutPreferences(
            laptopPreset: .compact,
            largeDisplayPreset: .balanced,
            ultrawidePreset: .roomy,
            rightSplitBehaviorMode: .adaptive,
            visibleSplitWindowWidth: .px1440
        ).makeLayoutContext(
            displayClass: .largeDisplay,
            viewportWidth: 1720,
            leadingVisibleInset: 290
        )
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        panes: [
                            PaneState(id: PaneID("shell"), title: "shell", width: 1600)
                        ],
                        focusedPaneID: PaneID("shell")
                    )
                )
            ],
            layoutContext: layoutContext,
            activeWorklaneID: WorklaneID("main")
        )

        store.send(.addPaneRightWithoutResizing)

        XCTAssertEqual(store.activeWorklane?.paneStripState.columns.map(\.width), [1600, 1600])
    }

    func test_force_split_right_shrinks_even_when_threshold_is_not_met() throws {
        let layoutContext = PaneLayoutPreferences(
            laptopPreset: .compact,
            largeDisplayPreset: .balanced,
            ultrawidePreset: .roomy,
            rightSplitBehaviorMode: .alwaysAdd,
            visibleSplitWindowWidth: .px2560
        ).makeLayoutContext(
            displayClass: .laptop,
            viewportWidth: 1200,
            leadingVisibleInset: 290
        )
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        panes: [
                            PaneState(id: PaneID("shell"), title: "shell", width: 1200)
                        ],
                        focusedPaneID: PaneID("shell")
                    )
                )
            ],
            layoutContext: layoutContext,
            activeWorklaneID: WorklaneID("main")
        )

        store.send(.splitRightVisibly)

        XCTAssertEqual(store.activeWorklane?.paneStripState.columns.map(\.width), [452, 452])
    }

    func test_split_horizontally_equalizes_first_column_on_ultrawide_context() throws {
        let layoutContext = PaneLayoutPreferences(
            laptopPreset: .compact,
            largeDisplayPreset: .balanced,
            ultrawidePreset: .roomy
        ).makeLayoutContext(
            displayClass: .ultrawide,
            viewportWidth: 3440,
            leadingVisibleInset: 290
        )
        let store = WorklaneStore(layoutContext: layoutContext)

        store.send(.splitHorizontally)

        XCTAssertEqual(store.activeWorklane?.paneStripState.columns.map(\.width), [1572, 1572])
    }

    func test_updating_layout_context_resizes_existing_single_pane_to_full_readable_width() {
        let initialContext = PaneLayoutPreferences.default.makeLayoutContext(
            displayClass: .laptop,
            viewportWidth: 1200,
            leadingVisibleInset: 290
        )
        let updatedContext = PaneLayoutPreferences.default.makeLayoutContext(
            displayClass: .largeDisplay,
            viewportWidth: 1500,
            leadingVisibleInset: 290
        )
        let store = WorklaneStore(layoutContext: initialContext)

        store.updateLayoutContext(updatedContext)

        XCTAssertEqual(store.activeWorklane?.paneStripState.panes.count, 1)
        XCTAssertEqual(store.activeWorklane?.paneStripState.columns.first?.width ?? 0, 1210, accuracy: 0.001)
    }

    func test_updating_layout_context_scales_multi_pane_widths_proportionally_to_readable_width() {
        let initialContext = PaneLayoutPreferences.default.makeLayoutContext(
            displayClass: .laptop,
            viewportWidth: 1200,
            leadingVisibleInset: 290
        )
        let updatedContext = PaneLayoutPreferences.default.makeLayoutContext(
            displayClass: .largeDisplay,
            viewportWidth: 1500,
            leadingVisibleInset: 290
        )
        let store = WorklaneStore(layoutContext: initialContext)
        store.send(.splitAfterFocusedPane)
        let initialWidths = store.activeWorklane?.paneStripState.columns.map(\.width) ?? []
        let expectedScaleFactor = updatedContext.singlePaneWidth / initialContext.singlePaneWidth

        store.updateLayoutContext(updatedContext)

        XCTAssertEqual(
            store.activeWorklane?.paneStripState.columns.map(\.width),
            initialWidths.map { $0 * expectedScaleFactor }
        )
    }

    func test_updating_layout_context_reprojects_multi_pane_widths_when_only_sidebar_inset_changes() {
        let initialContext = PaneLayoutPreferences.default.makeLayoutContext(
            displayClass: .largeDisplay,
            viewportWidth: 1500,
            leadingVisibleInset: 0
        )
        let updatedContext = PaneLayoutPreferences.default.makeLayoutContext(
            displayClass: .largeDisplay,
            viewportWidth: 1500,
            leadingVisibleInset: 290
        )
        let store = WorklaneStore(layoutContext: initialContext)
        store.send(.splitAfterFocusedPane)
        let initialWidths = store.activeWorklane?.paneStripState.columns.map(\.width) ?? []
        let expectedScaleFactor = updatedContext.singlePaneWidth / initialContext.singlePaneWidth

        store.updateLayoutContext(updatedContext)

        XCTAssertEqual(
            store.activeWorklane?.paneStripState.columns.map(\.width),
            initialWidths.map { $0 * expectedScaleFactor }
        )
    }

    func test_updating_layout_context_updates_single_column_stack_width_to_latest_single_pane_width() {
        let initialContext = PaneLayoutPreferences.default.makeLayoutContext(
            displayClass: .laptop,
            viewportWidth: 1200,
            leadingVisibleInset: 290
        )
        let updatedContext = PaneLayoutPreferences.default.makeLayoutContext(
            displayClass: .largeDisplay,
            viewportWidth: 1500,
            leadingVisibleInset: 290
        )
        let store = WorklaneStore(layoutContext: initialContext)
        store.updatePaneViewportHeight(640)
        store.send(.splitVertically)

        store.updateLayoutContext(updatedContext)

        XCTAssertEqual(store.activeWorklane?.paneStripState.columns.count, 1)
        XCTAssertEqual(store.activeWorklane?.paneStripState.columns.first?.panes.count, 2)
        XCTAssertEqual(store.activeWorklane?.paneStripState.columns.first?.width ?? 0, 1210, accuracy: 0.001)
    }

    func test_updating_layout_context_reprojects_multi_pane_layout_sizing_even_when_widths_do_not_change() {
        let collapsedSizing = PaneLayoutSizing(
            horizontalInset: 0,
            topInset: PaneLayoutSizing.balanced.topInset,
            bottomInset: PaneLayoutSizing.balanced.bottomInset + 1,
            interPaneSpacing: PaneLayoutSizing.balanced.interPaneSpacing
        )
        let initialContext = PaneLayoutPreferences.default.makeLayoutContext(
            displayClass: .largeDisplay,
            viewportWidth: 1500,
            leadingVisibleInset: 0
        )
        let updatedContext = PaneLayoutPreferences.default.makeLayoutContext(
            displayClass: .largeDisplay,
            viewportWidth: 1500,
            leadingVisibleInset: 0,
            sizing: collapsedSizing
        )
        let store = WorklaneStore(layoutContext: initialContext)
        store.send(.splitAfterFocusedPane)

        var changeNotifications = 0
        store.onChange = { _ in
            changeNotifications += 1
        }

        store.updateLayoutContext(updatedContext)

        XCTAssertEqual(store.activeWorklane?.paneStripState.layoutSizing, collapsedSizing)
        XCTAssertEqual(changeNotifications, 1)
    }

    func test_updating_layout_context_emits_immediate_layout_resize_change() {
        let initialContext = PaneLayoutPreferences.default.makeLayoutContext(
            displayClass: .laptop,
            viewportWidth: 1200,
            leadingVisibleInset: 290
        )
        let updatedContext = PaneLayoutPreferences.default.makeLayoutContext(
            displayClass: .largeDisplay,
            viewportWidth: 1500,
            leadingVisibleInset: 290
        )
        let store = WorklaneStore(layoutContext: initialContext)
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }
        let activeWorklaneID = store.activeWorklaneID

        store.updateLayoutContext(updatedContext)

        XCTAssertEqual(
            changes,
            [.layoutResized(activeWorklaneID, animation: .immediate)]
        )
    }

    func test_updating_from_fallback_layout_context_reprojects_initial_shell_to_current_full_width() {
        let store = WorklaneStore(layoutContext: .fallback)
        let actualContext = PaneLayoutPreferences.default.makeLayoutContext(
            displayClass: .laptop,
            viewportWidth: 1268,
            leadingVisibleInset: 290
        )

        store.updateLayoutContext(actualContext)

        XCTAssertEqual(store.activeWorklane?.paneStripState.panes.count, 1)
        XCTAssertEqual(store.activeWorklane?.paneStripState.columns.first?.width ?? 0, 978, accuracy: 0.001)
    }

    func test_restore_pane_layout_emits_split_curve_layout_resize_change() throws {
        let store = WorklaneStore()
        // A divider-drag snapshot: the store's own panes, other geometry.
        var restoredState = try XCTUnwrap(store.activeWorklane?.paneStripState)
        restoredState.columns[0].width = 520
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }
        let activeWorklaneID = store.activeWorklaneID

        store.restorePaneLayout(restoredState)

        XCTAssertEqual(
            changes,
            [.layoutResized(activeWorklaneID, animation: .splitCurve)]
        )
    }

    func test_closing_back_to_single_pane_restores_full_readable_width() {
        let layoutContext = PaneLayoutPreferences.default.makeLayoutContext(
            displayClass: .laptop,
            viewportWidth: 1200,
            leadingVisibleInset: 290
        )
        let store = WorklaneStore(layoutContext: layoutContext)

        store.send(.splitAfterFocusedPane)
        store.send(.closeFocusedPane)

        XCTAssertEqual(store.activeWorklane?.paneStripState.panes.count, 1)
        XCTAssertEqual(store.activeWorklane?.paneStripState.columns.first?.width ?? 0, 910, accuracy: 0.001)
    }

    func test_split_vertically_adds_pane_inside_current_column() {
        let store = WorklaneStore()
        store.updatePaneViewportHeight(640)

        store.send(.splitVertically)

        XCTAssertEqual(store.activeWorklane?.paneStripState.columns.count, 1)
        XCTAssertEqual(store.activeWorklane?.paneStripState.columns.first?.panes.map(\.title), ["shell", "pane 1"])
        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedPane?.title, "pane 1")
    }

    func test_split_vertically_refuses_when_viewport_height_is_below_minimum_equalized_height() {
        let store = WorklaneStore()
        store.updatePaneViewportHeight(300)

        store.send(.splitVertically)

        XCTAssertEqual(store.activeWorklane?.paneStripState.columns.count, 1)
        XCTAssertEqual(store.activeWorklane?.paneStripState.columns.first?.panes.map(\.title), ["shell"])
        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedPane?.title, "shell")
    }

    func test_closing_focused_pane_inside_vertical_stack_prefers_lower_neighbor() {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("stack"),
                                panes: [
                                    PaneState(id: PaneID("top"), title: "top"),
                                    PaneState(id: PaneID("middle"), title: "middle"),
                                    PaneState(id: PaneID("bottom"), title: "bottom"),
                                ],
                                width: 900,
                                focusedPaneID: PaneID("middle"),
                                lastFocusedPaneID: PaneID("middle")
                            )
                        ],
                        focusedColumnID: PaneColumnID("stack")
                    )
                )
            ],
            activeWorklaneID: WorklaneID("main")
        )

        store.send(.closeFocusedPane)

        XCTAssertEqual(store.activeWorklane?.paneStripState.columns.count, 1)
        XCTAssertEqual(store.activeWorklane?.paneStripState.columns.first?.panes.map(\.title), ["top", "bottom"])
        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedPane?.title, "bottom")
    }

    func test_resize_focused_pane_uses_last_interacted_vertical_divider() {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("stack"),
                                panes: [
                                    PaneState(id: PaneID("top"), title: "top"),
                                    PaneState(id: PaneID("middle"), title: "middle"),
                                    PaneState(id: PaneID("bottom"), title: "bottom"),
                                ],
                                width: 900,
                                paneHeights: [200, 300, 400],
                                focusedPaneID: PaneID("middle"),
                                lastFocusedPaneID: PaneID("middle")
                            )
                        ],
                        focusedColumnID: PaneColumnID("stack")
                    )
                )
            ],
            activeWorklaneID: WorklaneID("main")
        )

        store.markDividerInteraction(.pane(columnID: PaneColumnID("stack"), afterPaneID: PaneID("middle")))
        let resizeLayoutSizing = store.activeWorklane?.paneStripState.layoutSizing ?? .edgeAligned
        store.resizeFocusedPane(
            in: .vertical,
            delta: -50,
            availableSize: CGSize(
                width: 1200,
                height: 920 + resizeLayoutSizing.topInset + resizeLayoutSizing.bottomInset
            ),
            minimumSizeByPaneID: [
                PaneID("top"): PaneMinimumSize(width: 320, height: 160),
                PaneID("middle"): PaneMinimumSize(width: 320, height: 160),
                PaneID("bottom"): PaneMinimumSize(width: 320, height: 160),
            ]
        )

        let heights = store.activeWorklane?.paneStripState.columns[0].resolvedPaneHeights(
            totalHeight: 920,
            spacing: store.activeWorklane?.paneStripState.layoutSizing.interPaneSpacing ?? 6
        )
        XCTAssertEqual(heights?[1] ?? 0, 252.66666666666669, accuracy: 0.001)
        XCTAssertEqual(heights?[2] ?? 0, 453.5555555555555, accuracy: 0.001)
    }

    func test_movePane_updates_active_worklane_structure_and_focus() {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("left"),
                                panes: [PaneState(id: PaneID("dragged"), title: "dragged")],
                                width: 320,
                                paneHeights: [280],
                                focusedPaneID: PaneID("dragged"),
                                lastFocusedPaneID: PaneID("dragged")
                            ),
                            PaneColumnState(
                                id: PaneColumnID("stack"),
                                panes: [
                                    PaneState(id: PaneID("top"), title: "top"),
                                    PaneState(id: PaneID("bottom"), title: "bottom"),
                                ],
                                width: 540,
                                paneHeights: [500, 100],
                                focusedPaneID: PaneID("top"),
                                lastFocusedPaneID: PaneID("top")
                            ),
                        ],
                        focusedColumnID: PaneColumnID("left")
                    )
                )
            ],
            activeWorklaneID: WorklaneID("main")
        )

        store.movePane(
            paneID: PaneID("dragged"),
            toColumnID: PaneColumnID("stack"),
            toPaneIndex: 1
        )

        XCTAssertEqual(store.activeWorklane?.paneStripState.columns.map(\.id), [PaneColumnID("stack")])
        XCTAssertEqual(
            store.activeWorklane?.paneStripState.columns[0].panes.map(\.id),
            [PaneID("top"), PaneID("dragged"), PaneID("bottom")]
        )
        XCTAssertEqual(store.activeWorklane?.paneStripState.columns[0].paneHeights, [1, 1, 1])
        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedPane?.id, PaneID("dragged"))
    }

    func test_movePane_from_full_height_column_equalizes_destination_stack() throws {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("source"),
                                panes: [PaneState(id: PaneID("dragged"), title: "dragged")],
                                width: 320,
                                paneHeights: [280],
                                focusedPaneID: PaneID("dragged"),
                                lastFocusedPaneID: PaneID("dragged")
                            ),
                            PaneColumnState(
                                id: PaneColumnID("stack"),
                                panes: [
                                    PaneState(id: PaneID("top"), title: "top"),
                                    PaneState(id: PaneID("bottom"), title: "bottom"),
                                ],
                                width: 540,
                                paneHeights: [2, 3],
                                focusedPaneID: PaneID("top"),
                                lastFocusedPaneID: PaneID("top")
                            ),
                        ],
                        focusedColumnID: PaneColumnID("source")
                    )
                )
            ],
            activeWorklaneID: WorklaneID("main")
        )

        store.movePane(
            paneID: PaneID("dragged"),
            toColumnID: PaneColumnID("stack"),
            toPaneIndex: 1
        )

        let columns = try XCTUnwrap(store.activeWorklane?.paneStripState.columns)
        XCTAssertEqual(columns.count, 1)
        XCTAssertEqual(columns[0].panes.map(\.id), [PaneID("top"), PaneID("dragged"), PaneID("bottom")])
        XCTAssertEqual(columns[0].paneHeights, [1, 1, 1])
        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedPane?.id, PaneID("dragged"))
    }

    func test_splitDropPane_vertical_split_equalizes_destination_stack() throws {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("source"),
                                panes: [PaneState(id: PaneID("dragged"), title: "dragged")],
                                width: 320,
                                paneHeights: [280],
                                focusedPaneID: PaneID("dragged"),
                                lastFocusedPaneID: PaneID("dragged")
                            ),
                            PaneColumnState(
                                id: PaneColumnID("stack"),
                                panes: [
                                    PaneState(id: PaneID("top"), title: "top"),
                                    PaneState(id: PaneID("bottom"), title: "bottom"),
                                ],
                                width: 540,
                                paneHeights: [2, 3],
                                focusedPaneID: PaneID("top"),
                                lastFocusedPaneID: PaneID("top")
                            ),
                        ],
                        focusedColumnID: PaneColumnID("source")
                    )
                )
            ],
            activeWorklaneID: WorklaneID("main")
        )

        store.splitDropPane(
            paneID: PaneID("dragged"),
            ontoTargetPaneID: PaneID("top"),
            axis: .vertical,
            leading: false,
            availableHeight: 920,
            singleColumnWidth: 900
        )

        let columns = try XCTUnwrap(store.activeWorklane?.paneStripState.columns)
        XCTAssertEqual(columns.count, 1)
        XCTAssertEqual(columns[0].panes.map(\.id), [PaneID("top"), PaneID("dragged"), PaneID("bottom")])
        XCTAssertEqual(columns[0].paneHeights, [1, 1, 1])
        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedPane?.id, PaneID("dragged"))
    }

    func test_duplicatePaneSplitDrop_vertical_split_equalizes_destination_stack() throws {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("source"),
                                panes: [PaneState(id: PaneID("sourcePane"), title: "source")],
                                width: 320,
                                focusedPaneID: PaneID("sourcePane"),
                                lastFocusedPaneID: PaneID("sourcePane")
                            ),
                            PaneColumnState(
                                id: PaneColumnID("stack"),
                                panes: [
                                    PaneState(id: PaneID("top"), title: "top"),
                                    PaneState(id: PaneID("bottom"), title: "bottom"),
                                ],
                                width: 540,
                                paneHeights: [2, 3],
                                focusedPaneID: PaneID("top"),
                                lastFocusedPaneID: PaneID("top")
                            ),
                        ],
                        focusedColumnID: PaneColumnID("source")
                    )
                )
            ],
            activeWorklaneID: WorklaneID("main")
        )

        store.duplicatePaneSplitDrop(
            paneID: PaneID("sourcePane"),
            ontoTargetPaneID: PaneID("top"),
            axis: .vertical,
            leading: false,
            availableHeight: 920,
            singleColumnWidth: 900
        )

        let columns = try XCTUnwrap(store.activeWorklane?.paneStripState.columns)
        XCTAssertEqual(columns.count, 2)
        XCTAssertEqual(columns[1].panes.map(\.id).count, 3)
        XCTAssertEqual(columns[1].paneHeights, [1, 1, 1])
        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedColumnID, PaneColumnID("stack"))
    }

    func test_splitDropPane_vertical_split_failure_keeps_original_layout() throws {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("source"),
                                panes: [PaneState(id: PaneID("dragged"), title: "dragged")],
                                width: 320,
                                paneHeights: [280],
                                focusedPaneID: PaneID("dragged"),
                                lastFocusedPaneID: PaneID("dragged")
                            ),
                            PaneColumnState(
                                id: PaneColumnID("stack"),
                                panes: [
                                    PaneState(id: PaneID("top"), title: "top"),
                                    PaneState(id: PaneID("bottom"), title: "bottom"),
                                ],
                                width: 540,
                                paneHeights: [2, 3],
                                focusedPaneID: PaneID("top"),
                                lastFocusedPaneID: PaneID("top")
                            ),
                        ],
                        focusedColumnID: PaneColumnID("source")
                    )
                )
            ],
            activeWorklaneID: WorklaneID("main")
        )
        let originalWorklane = try XCTUnwrap(store.activeWorklane)

        store.splitDropPane(
            paneID: PaneID("dragged"),
            ontoTargetPaneID: PaneID("top"),
            axis: .vertical,
            leading: false,
            availableHeight: 420,
            singleColumnWidth: 900
        )

        XCTAssertEqual(store.activeWorklane, originalWorklane)
    }

    func test_duplicatePaneInColumn_vertical_split_failure_keeps_original_worklane() throws {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("source"),
                                panes: [PaneState(id: PaneID("sourcePane"), title: "source")],
                                width: 320,
                                focusedPaneID: PaneID("sourcePane"),
                                lastFocusedPaneID: PaneID("sourcePane")
                            ),
                            PaneColumnState(
                                id: PaneColumnID("stack"),
                                panes: [
                                    PaneState(id: PaneID("top"), title: "top"),
                                    PaneState(id: PaneID("bottom"), title: "bottom"),
                                ],
                                width: 540,
                                paneHeights: [2, 3],
                                focusedPaneID: PaneID("top"),
                                lastFocusedPaneID: PaneID("top")
                            ),
                        ],
                        focusedColumnID: PaneColumnID("source")
                    ),
                    nextPaneNumber: 7,
                    auxiliaryStateByPaneID: [
                        PaneID("sourcePane"): PaneAuxiliaryState()
                    ]
                )
            ],
            activeWorklaneID: WorklaneID("main")
        )
        let originalWorklane = try XCTUnwrap(store.activeWorklane)

        store.duplicatePaneInColumn(
            paneID: PaneID("sourcePane"),
            toColumnID: PaneColumnID("stack"),
            atPaneIndex: 1,
            availableHeight: 420,
            singleColumnWidth: 900
        )

        XCTAssertEqual(store.activeWorklane, originalWorklane)
    }

    func test_duplicatePaneSplitDrop_vertical_split_failure_keeps_original_worklane() throws {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("source"),
                                panes: [PaneState(id: PaneID("sourcePane"), title: "source")],
                                width: 320,
                                focusedPaneID: PaneID("sourcePane"),
                                lastFocusedPaneID: PaneID("sourcePane")
                            ),
                            PaneColumnState(
                                id: PaneColumnID("stack"),
                                panes: [
                                    PaneState(id: PaneID("top"), title: "top"),
                                    PaneState(id: PaneID("bottom"), title: "bottom"),
                                ],
                                width: 540,
                                paneHeights: [2, 3],
                                focusedPaneID: PaneID("top"),
                                lastFocusedPaneID: PaneID("top")
                            ),
                        ],
                        focusedColumnID: PaneColumnID("source")
                    ),
                    nextPaneNumber: 7,
                    auxiliaryStateByPaneID: [
                        PaneID("sourcePane"): PaneAuxiliaryState()
                    ]
                )
            ],
            activeWorklaneID: WorklaneID("main")
        )
        let originalWorklane = try XCTUnwrap(store.activeWorklane)

        store.duplicatePaneSplitDrop(
            paneID: PaneID("sourcePane"),
            ontoTargetPaneID: PaneID("top"),
            axis: .vertical,
            leading: false,
            availableHeight: 420,
            singleColumnWidth: 900
        )

        XCTAssertEqual(store.activeWorklane, originalWorklane)
    }

    func test_duplicatePaneSplitDrop_horizontal_missing_target_keeps_original_worklane() throws {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("source"),
                                panes: [PaneState(id: PaneID("sourcePane"), title: "source")],
                                width: 320,
                                focusedPaneID: PaneID("sourcePane"),
                                lastFocusedPaneID: PaneID("sourcePane")
                            )
                        ],
                        focusedColumnID: PaneColumnID("source")
                    ),
                    nextPaneNumber: 7,
                    auxiliaryStateByPaneID: [
                        PaneID("sourcePane"): PaneAuxiliaryState()
                    ]
                )
            ],
            activeWorklaneID: WorklaneID("main")
        )
        let originalWorklane = try XCTUnwrap(store.activeWorklane)

        store.duplicatePaneSplitDrop(
            paneID: PaneID("sourcePane"),
            ontoTargetPaneID: PaneID("missing"),
            axis: .horizontal,
            leading: false,
            availableHeight: 920,
            singleColumnWidth: 900
        )

        XCTAssertEqual(store.activeWorklane, originalWorklane)
    }

    func test_splitDropPane_rejects_horizontal_split_onto_multi_pane_stack() {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("source"),
                                panes: [PaneState(id: PaneID("dragged"), title: "dragged")],
                                width: 320,
                                focusedPaneID: PaneID("dragged"),
                                lastFocusedPaneID: PaneID("dragged")
                            ),
                            PaneColumnState(
                                id: PaneColumnID("stack"),
                                panes: [
                                    PaneState(id: PaneID("top"), title: "top"),
                                    PaneState(id: PaneID("bottom"), title: "bottom"),
                                ],
                                width: 540,
                                paneHeights: [2, 3],
                                focusedPaneID: PaneID("top"),
                                lastFocusedPaneID: PaneID("top")
                            ),
                        ],
                        focusedColumnID: PaneColumnID("source")
                    )
                )
            ],
            activeWorklaneID: WorklaneID("main")
        )

        store.splitDropPane(
            paneID: PaneID("dragged"),
            ontoTargetPaneID: PaneID("top"),
            axis: .horizontal,
            leading: true,
            availableHeight: 920,
            singleColumnWidth: 900
        )

        let columns = store.activeWorklane?.paneStripState.columns
        XCTAssertEqual(columns?.count, 2)
        XCTAssertEqual(columns?[0].panes.map(\.id), [PaneID("dragged")])
        XCTAssertEqual(columns?[1].panes.map(\.id), [PaneID("top"), PaneID("bottom")])
        XCTAssertEqual(columns?[0].width ?? 0, 320, accuracy: 0.001)
        XCTAssertEqual(columns?[1].width ?? 0, 540, accuracy: 0.001)
    }

    func test_insertPaneAsColumn_generates_unique_column_id_when_default_id_collides() {
        var state = PaneStripState(
            columns: [
                PaneColumnState(
                    id: PaneColumnID("column-shell"),
                    panes: [PaneState(id: PaneID("shell"), title: "shell")],
                    width: 420,
                    focusedPaneID: PaneID("shell"),
                    lastFocusedPaneID: PaneID("shell")
                )
            ],
            focusedColumnID: PaneColumnID("column-shell")
        )

        state.insertPaneAsColumn(
            PaneState(id: PaneID("shell"), title: "duplicate shell"),
            atColumnIndex: 1,
            width: 420
        )

        XCTAssertEqual(Set(state.columns.map(\.id)).count, state.columns.count)
    }

    func test_duplicatePaneAsColumn_carries_meaningful_terminal_title_as_command() throws {
        let sourcePaneID = PaneID("source")
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        panes: [
                            PaneState(
                                id: sourcePaneID,
                                title: "shell",
                                sessionRequest: TerminalSessionRequest(workingDirectory: "/tmp/project"),
                                width: 420
                            ),
                        ],
                        focusedPaneID: sourcePaneID
                    ),
                    nextPaneNumber: 1,
                    metadataByPaneID: [
                        sourcePaneID: TerminalMetadata(
                            title: "drift --showcase",
                            currentWorkingDirectory: "/tmp/project"
                        ),
                    ],
                    paneContextByPaneID: [
                        sourcePaneID: PaneShellContext(
                            scope: .local,
                            path: "/tmp/project",
                            home: "/Users/peter",
                            user: "peter",
                            host: "mbp"
                        ),
                    ]
                ),
            ],
            activeWorklaneID: WorklaneID("main")
        )

        store.duplicatePaneAsColumn(
            paneID: sourcePaneID,
            toColumnIndex: 1,
            singleColumnWidth: 900
        )

        let duplicatedPane = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPane)
        XCTAssertNotEqual(duplicatedPane.id, sourcePaneID)
        XCTAssertEqual(duplicatedPane.sessionRequest.command, "drift --showcase")
        XCTAssertEqual(duplicatedPane.sessionRequest.workingDirectory, "/tmp/project")
    }

    func test_send_duplicateFocusedPane_duplicates_focused_pane_into_next_column() throws {
        let sourcePaneID = PaneID("source")
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        panes: [
                            PaneState(
                                id: sourcePaneID,
                                title: "shell",
                                sessionRequest: TerminalSessionRequest(workingDirectory: "/tmp/project"),
                                width: 420
                            ),
                        ],
                        focusedPaneID: sourcePaneID
                    ),
                    nextPaneNumber: 1,
                    metadataByPaneID: [
                        sourcePaneID: TerminalMetadata(
                            title: "drift --showcase",
                            currentWorkingDirectory: "/tmp/project"
                        ),
                    ],
                    paneContextByPaneID: [
                        sourcePaneID: PaneShellContext(
                            scope: .local,
                            path: "/tmp/project",
                            home: "/Users/peter",
                            user: "peter",
                            host: "mbp"
                        ),
                    ]
                ),
            ],
            activeWorklaneID: WorklaneID("main")
        )

        store.send(.duplicateFocusedPane)

        let columns = try XCTUnwrap(store.activeWorklane?.paneStripState.columns)
        XCTAssertEqual(columns.count, 2)
        XCTAssertEqual(columns[0].panes.map(\.id), [sourcePaneID])

        let duplicatedPane = try XCTUnwrap(columns[1].panes.first)
        XCTAssertNotEqual(duplicatedPane.id, sourcePaneID)
        XCTAssertEqual(duplicatedPane.sessionRequest.command, "drift --showcase")
        XCTAssertEqual(duplicatedPane.sessionRequest.workingDirectory, "/tmp/project")
        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedColumnID, columns[1].id)
        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedPaneID, duplicatedPane.id)
    }

    func test_splitDropPane_horizontal_split_from_stack_keeps_column_ids_unique() throws {
        let draggedPaneID = PaneID("dragged")
        let siblingPaneID = PaneID("sibling")
        let stackedColumnID = PaneColumnID("column-\(draggedPaneID.rawValue)")
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: stackedColumnID,
                                panes: [
                                    PaneState(id: draggedPaneID, title: "dragged"),
                                    PaneState(id: siblingPaneID, title: "sibling"),
                                ],
                                width: 900,
                                paneHeights: [1, 1],
                                focusedPaneID: draggedPaneID,
                                lastFocusedPaneID: draggedPaneID
                            ),
                        ],
                        focusedColumnID: stackedColumnID
                    )
                )
            ],
            activeWorklaneID: WorklaneID("main")
        )

        store.splitDropPane(
            paneID: draggedPaneID,
            ontoTargetPaneID: siblingPaneID,
            axis: .horizontal,
            leading: true,
            availableHeight: 920,
            singleColumnWidth: 900
        )

        let columns = try XCTUnwrap(store.activeWorklane?.paneStripState.columns)
        XCTAssertEqual(columns.count, 2)
        XCTAssertEqual(columns[0].panes.map(\.id), [draggedPaneID])
        XCTAssertEqual(columns[1].panes.map(\.id), [siblingPaneID])
        XCTAssertEqual(Set(columns.map(\.id)).count, columns.count)
        XCTAssertEqual(columns[1].id, stackedColumnID)
        XCTAssertNotEqual(columns[0].id, stackedColumnID)
    }

    func test_resize_focused_pane_left_shrinks_only_the_focused_middle_column() {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("left"),
                                panes: [PaneState(id: PaneID("left"), title: "left")],
                                width: 400,
                                focusedPaneID: PaneID("left"),
                                lastFocusedPaneID: PaneID("left")
                            ),
                            PaneColumnState(
                                id: PaneColumnID("middle"),
                                panes: [PaneState(id: PaneID("middle"), title: "middle")],
                                width: 400,
                                focusedPaneID: PaneID("middle"),
                                lastFocusedPaneID: PaneID("middle")
                            ),
                            PaneColumnState(
                                id: PaneColumnID("right"),
                                panes: [PaneState(id: PaneID("right"), title: "right")],
                                width: 500,
                                focusedPaneID: PaneID("right"),
                                lastFocusedPaneID: PaneID("right")
                            ),
                        ],
                        focusedColumnID: PaneColumnID("middle")
                    )
                )
            ],
            activeWorklaneID: WorklaneID("main")
        )

        store.resizeFocusedPane(
            in: .horizontal,
            delta: -40,
            availableSize: CGSize(width: 1000, height: 920),
            minimumSizeByPaneID: [
                PaneID("left"): PaneMinimumSize(width: 320, height: 160),
                PaneID("middle"): PaneMinimumSize(width: 320, height: 160),
                PaneID("right"): PaneMinimumSize(width: 320, height: 160),
            ]
        )

        let columns = store.activeWorklane?.paneStripState.columns
        XCTAssertEqual(columns?[0].width ?? 0, 400, accuracy: 0.001)
        XCTAssertEqual(columns?[1].width ?? 0, 360, accuracy: 0.001)
        XCTAssertEqual(columns?[2].width ?? 0, 500, accuracy: 0.001)
        XCTAssertEqual(
            store.activeWorklane?.paneStripState.lastInteractedDivider,
            .column(afterColumnID: PaneColumnID("left"))
        )
    }

    func test_resize_focused_pane_right_grows_only_the_focused_interior_column() {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("left"),
                                panes: [PaneState(id: PaneID("left"), title: "left")],
                                width: 400,
                                focusedPaneID: PaneID("left"),
                                lastFocusedPaneID: PaneID("left")
                            ),
                            PaneColumnState(
                                id: PaneColumnID("middle"),
                                panes: [PaneState(id: PaneID("middle"), title: "middle")],
                                width: 400,
                                focusedPaneID: PaneID("middle"),
                                lastFocusedPaneID: PaneID("middle")
                            ),
                            PaneColumnState(
                                id: PaneColumnID("right"),
                                panes: [PaneState(id: PaneID("right"), title: "right")],
                                width: 500,
                                focusedPaneID: PaneID("right"),
                                lastFocusedPaneID: PaneID("right")
                            ),
                        ],
                        focusedColumnID: PaneColumnID("middle")
                    )
                )
            ],
            activeWorklaneID: WorklaneID("main")
        )

        store.resizeFocusedPane(
            in: .horizontal,
            delta: 40,
            availableSize: CGSize(width: 1200, height: 920),
            minimumSizeByPaneID: [
                PaneID("left"): PaneMinimumSize(width: 320, height: 160),
                PaneID("middle"): PaneMinimumSize(width: 320, height: 160),
                PaneID("right"): PaneMinimumSize(width: 320, height: 160),
            ]
        )

        let columns = store.activeWorklane?.paneStripState.columns
        XCTAssertEqual(columns?[0].width ?? 0, 400, accuracy: 0.001)
        XCTAssertEqual(columns?[1].width ?? 0, 440, accuracy: 0.001)
        XCTAssertEqual(columns?[2].width ?? 0, 500, accuracy: 0.001)
        XCTAssertEqual(
            store.activeWorklane?.paneStripState.lastInteractedDivider,
            .column(afterColumnID: PaneColumnID("middle"))
        )
    }

    func test_horizontal_arrange_emits_split_curve_layout_resize_change() {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        panes: [
                            PaneState(id: PaneID("left"), title: "left", width: 520),
                            PaneState(id: PaneID("right"), title: "right", width: 520),
                        ],
                        focusedPaneID: PaneID("left")
                    )
                )
            ],
            activeWorklaneID: WorklaneID("main")
        )
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }

        store.arrangeActiveWorklaneHorizontally(
            .halfWidth,
            availableWidth: 1280
        )

        XCTAssertEqual(
            changes,
            [.layoutResized(WorklaneID("main"), animation: .splitCurve)]
        )
    }

    func test_vertical_arrange_to_single_column_reexpands_to_full_readable_width() throws {
        let layoutContext = PaneLayoutContext(
            displayClass: .largeDisplay,
            preset: .balanced,
            viewportWidth: 1500,
            leadingVisibleInset: 0,
            sizing: .balanced
        )
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("left"),
                                panes: [PaneState(id: PaneID("left"), title: "left")],
                                width: 747,
                                focusedPaneID: PaneID("left"),
                                lastFocusedPaneID: PaneID("left")
                            ),
                            PaneColumnState(
                                id: PaneColumnID("right"),
                                panes: [PaneState(id: PaneID("right"), title: "right")],
                                width: 747,
                                focusedPaneID: PaneID("right"),
                                lastFocusedPaneID: PaneID("right")
                            ),
                        ],
                        focusedColumnID: PaneColumnID("left")
                    )
                )
            ],
            layoutContext: layoutContext,
            activeWorklaneID: WorklaneID("main")
        )
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }

        store.arrangeActiveWorklaneVertically(.twoPerColumn)

        let columns = try XCTUnwrap(store.activeWorklane?.paneStripState.columns)
        XCTAssertEqual(columns.count, 1)
        XCTAssertEqual(columns[0].panes.map(\.id), [PaneID("left"), PaneID("right")])
        XCTAssertEqual(columns[0].width, layoutContext.singlePaneWidth, accuracy: 0.001)
        XCTAssertEqual(
            changes,
            [.layoutResized(WorklaneID("main"), animation: .splitCurve)]
        )
    }

    func test_golden_width_arrange_uses_available_width_and_sidebar_inset() {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        panes: [
                            PaneState(id: PaneID("left"), title: "left", width: 910),
                            PaneState(id: PaneID("right"), title: "right", width: 910),
                        ],
                        focusedPaneID: PaneID("left")
                    )
                )
            ],
            activeWorklaneID: WorklaneID("main")
        )

        store.arrangeActiveWorklaneGoldenWidth(
            focusWide: true,
            availableWidth: 1200,
            leadingVisibleInset: 290
        )

        let phi: CGFloat = (1 + sqrt(5)) / 2
        let pairUsableWidth: CGFloat = 1200 - 290 - 6
        let expectedWide = pairUsableWidth * phi / (1 + phi)
        let columns = store.activeWorklane?.paneStripState.columns
        XCTAssertEqual(columns?[0].width ?? 0, expectedWide, accuracy: 0.01)
        XCTAssertEqual(columns?[1].width ?? 0, pairUsableWidth - expectedWide, accuracy: 0.01)
    }

    func test_splitWithLayoutCanPreserveFocusedMasterWhileMakingNewColumnGoldenWide() throws {
        let layoutContext = PaneLayoutContext(
            displayClass: .largeDisplay,
            preset: .balanced,
            viewportWidth: 1200,
            leadingVisibleInset: 0,
            sizing: .balanced
        )
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        panes: [PaneState(id: PaneID("master"), title: "master", width: 1194)],
                        focusedPaneID: PaneID("master")
                    )
                )
            ],
            layoutContext: layoutContext,
            activeWorklaneID: WorklaneID("main")
        )

        let newPaneID = store.splitWithLayout(
            placement: .afterFocused,
            isHorizontal: true,
            layout: .golden,
            availableWidth: layoutContext.viewportWidth,
            leadingVisibleInset: layoutContext.leadingVisibleInset,
            availableSize: CGSize(width: layoutContext.viewportWidth, height: 800),
            minimumSizeByPaneID: [:],
            preserveFocusPaneID: PaneID("master"),
            sessionRequest: TerminalSessionRequest(isLaunchDeferred: true)
        )

        let columns = try XCTUnwrap(store.activeWorklane?.paneStripState.columns)
        let createdPaneID = try XCTUnwrap(newPaneID)
        let phi: CGFloat = (1 + sqrt(5)) / 2
        let pairUsableWidth = layoutContext.availableWidth - layoutContext.sizing.interPaneSpacing
        let expectedTeamWidth = pairUsableWidth * phi / (1 + phi)

        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedPaneID, PaneID("master"))
        XCTAssertEqual(columns.count, 2)
        XCTAssertEqual(columns[0].panes.map(\.id), [PaneID("master")])
        XCTAssertEqual(columns[1].panes.map(\.id), [createdPaneID])
        XCTAssertEqual(columns[0].width, pairUsableWidth - expectedTeamWidth, accuracy: 0.01)
        XCTAssertEqual(columns[1].width, expectedTeamWidth, accuracy: 0.01)
        XCTAssertEqual(columns[1].panes[0].sessionRequest.isLaunchDeferred, true)
    }

    func test_splitWithLayoutInInactiveWorklaneOnlyMutatesAndNotifiesRoutedWorklane() throws {
        let teamWorklaneID = WorklaneID("team")
        let otherWorklaneID = WorklaneID("other")
        let layoutContext = PaneLayoutContext(
            displayClass: .largeDisplay,
            preset: .balanced,
            viewportWidth: 1200,
            leadingVisibleInset: 0,
            sizing: .balanced
        )
        let otherWorklane = WorklaneState(
            id: otherWorklaneID,
            title: nil,
            paneStripState: PaneStripState(
                panes: [PaneState(id: PaneID("other-pane"), title: "other")],
                focusedPaneID: PaneID("other-pane")
            )
        )
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: teamWorklaneID,
                    title: nil,
                    paneStripState: PaneStripState(
                        panes: [PaneState(id: PaneID("leader"), title: "leader", width: 1194)],
                        focusedPaneID: PaneID("leader")
                    )
                ),
                otherWorklane,
            ],
            layoutContext: layoutContext,
            activeWorklaneID: otherWorklaneID
        )
        let originalOtherWorklane = store.worklanes.first(where: { $0.id == otherWorklaneID })
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }

        let newPaneID = store.splitWithLayout(
            in: teamWorklaneID,
            placement: .afterFocused,
            isHorizontal: true,
            layout: .golden,
            availableWidth: layoutContext.viewportWidth,
            leadingVisibleInset: layoutContext.leadingVisibleInset,
            availableSize: CGSize(width: layoutContext.viewportWidth, height: 800),
            minimumSizeByPaneID: [:],
            targetPaneID: PaneID("leader"),
            preserveFocusPaneID: PaneID("leader"),
            sessionRequest: TerminalSessionRequest(isLaunchDeferred: true)
        )

        let teamWorklane = try XCTUnwrap(store.worklanes.first(where: { $0.id == teamWorklaneID }))
        let createdPaneID = try XCTUnwrap(newPaneID)
        XCTAssertEqual(store.activeWorklaneID, otherWorklaneID)
        XCTAssertEqual(store.worklanes.first(where: { $0.id == otherWorklaneID }), originalOtherWorklane)
        XCTAssertEqual(teamWorklane.paneStripState.focusedPaneID, PaneID("leader"))
        XCTAssertEqual(teamWorklane.paneStripState.columns.count, 2)
        XCTAssertEqual(teamWorklane.paneStripState.columns[1].panes.map(\.id), [createdPaneID])
        XCTAssertTrue(teamWorklane.paneStripState.columns[1].panes[0].sessionRequest.isLaunchDeferred)
        XCTAssertEqual(changes, [.paneStructure(teamWorklaneID)])
    }

    func test_horizontal_split_adds_command_and_inherits_working_directory() throws {
        let layoutContext = PaneLayoutPreferences.default.makeLayoutContext(
            displayClass: .laptop,
            viewportWidth: 1200,
            leadingVisibleInset: 290
        )
        let store = WorklaneStore(layoutContext: layoutContext)
        let sourcePaneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.updateMetadata(
            paneID: sourcePaneID,
            metadata: TerminalMetadata(currentWorkingDirectory: "/tmp/project")
        )

        let sourceRequest = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPane?.sessionRequest)
        let newPaneID = try XCTUnwrap(store.splitWithLayout(
            placement: .afterFocused,
            isHorizontal: true,
            layout: .golden,
            availableWidth: layoutContext.viewportWidth,
            leadingVisibleInset: layoutContext.leadingVisibleInset,
            availableSize: CGSize(width: layoutContext.viewportWidth, height: 800),
            minimumSizeByPaneID: [:],
            sessionRequest: TerminalSessionRequest(command: "npm run dev")
        ))

        let panes = try XCTUnwrap(store.activeWorklane?.paneStripState.panes)
        let newPane = try XCTUnwrap(panes.first { $0.id == newPaneID })
        let sourcePane = try XCTUnwrap(panes.first { $0.id == sourcePaneID })
        XCTAssertEqual(newPane.sessionRequest.command, "npm run dev")
        XCTAssertEqual(sourcePane.sessionRequest, sourceRequest)
        XCTAssertEqual(newPane.sessionRequest.workingDirectory, "/tmp/project")
    }

    func test_vertical_split_attaches_command_only_to_new_pane() throws {
        let layoutContext = PaneLayoutPreferences.default.makeLayoutContext(
            displayClass: .laptop,
            viewportWidth: 1200,
            leadingVisibleInset: 290
        )
        let store = WorklaneStore(layoutContext: layoutContext)
        store.updatePaneViewportHeight(640)
        let sourcePaneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        let sourceRequest = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPane?.sessionRequest)

        let newPaneID = try XCTUnwrap(store.splitWithLayout(
            placement: .afterFocused,
            isHorizontal: false,
            layout: .equal,
            availableWidth: layoutContext.viewportWidth,
            leadingVisibleInset: layoutContext.leadingVisibleInset,
            availableSize: CGSize(width: layoutContext.viewportWidth, height: 640),
            minimumSizeByPaneID: [:],
            sessionRequest: TerminalSessionRequest(command: "python3 -m http.server 8000")
        ))

        let panes = try XCTUnwrap(store.activeWorklane?.paneStripState.panes)
        let newPane = try XCTUnwrap(panes.first { $0.id == newPaneID })
        let sourcePane = try XCTUnwrap(panes.first { $0.id == sourcePaneID })
        XCTAssertEqual(newPane.sessionRequest.command, "python3 -m http.server 8000")
        XCTAssertEqual(sourcePane.sessionRequest, sourceRequest)
    }

    func test_splitWithLayoutInWorklaneRefusesMissingTargetPane() {
        let teamWorklaneID = WorklaneID("team")
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: teamWorklaneID,
                    title: nil,
                    paneStripState: PaneStripState(
                        panes: [PaneState(id: PaneID("leader"), title: "leader")],
                        focusedPaneID: PaneID("leader")
                    )
                )
            ],
            activeWorklaneID: teamWorklaneID
        )
        let originalWorklanes = store.worklanes
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }

        let newPaneID = store.splitWithLayout(
            in: teamWorklaneID,
            placement: .afterFocused,
            isHorizontal: true,
            layout: .equal,
            availableWidth: 1200,
            leadingVisibleInset: 0,
            availableSize: CGSize(width: 1200, height: 800),
            minimumSizeByPaneID: [:],
            targetPaneID: PaneID("missing")
        )

        XCTAssertNil(newPaneID)
        XCTAssertEqual(store.worklanes, originalWorklanes)
        XCTAssertTrue(changes.isEmpty)
    }

    func test_launchDeferredPaneStoresNativeCommandWithoutChangingFocus() throws {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("master-column"),
                                panes: [PaneState(id: PaneID("master"), title: "master")],
                                width: 400,
                                focusedPaneID: PaneID("master"),
                                lastFocusedPaneID: PaneID("master")
                            ),
                            PaneColumnState(
                                id: PaneColumnID("team-column"),
                                panes: [
                                    PaneState(
                                        id: PaneID("agent"),
                                        title: "agent",
                                        sessionRequest: TerminalSessionRequest(isLaunchDeferred: true)
                                    )
                                ],
                                width: 700,
                                focusedPaneID: PaneID("agent"),
                                lastFocusedPaneID: PaneID("agent")
                            ),
                        ],
                        focusedColumnID: PaneColumnID("master-column")
                    )
                )
            ],
            activeWorklaneID: WorklaneID("main")
        )

        let didLaunch = store.launchDeferredPane(
            id: PaneID("agent"),
            nativeCommand: "cd /tmp/project && env CLAUDECODE=1 claude"
        )

        let agentPane = try XCTUnwrap(
            store.activeWorklane?.paneStripState.panes.first(where: { $0.id == PaneID("agent") })
        )
        XCTAssertTrue(didLaunch)
        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedPaneID, PaneID("master"))
        XCTAssertFalse(agentPane.sessionRequest.isLaunchDeferred)
        XCTAssertEqual(agentPane.sessionRequest.nativeCommand, "cd /tmp/project && env CLAUDECODE=1 claude")
        XCTAssertTrue(agentPane.sessionRequest.waitAfterNativeCommand)
        XCTAssertNil(agentPane.sessionRequest.command)
    }

    func test_launchDeferredPaneInSpecifiedWorklaneDoesNotChangeActiveWorklaneOrFocus() throws {
        let teamWorklaneID = WorklaneID("team")
        let otherWorklaneID = WorklaneID("other")
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: teamWorklaneID,
                    title: nil,
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("leader-column"),
                                panes: [PaneState(id: PaneID("leader"), title: "leader")],
                                width: 400,
                                focusedPaneID: PaneID("leader"),
                                lastFocusedPaneID: PaneID("leader")
                            ),
                            PaneColumnState(
                                id: PaneColumnID("agent-column"),
                                panes: [
                                    PaneState(
                                        id: PaneID("agent"),
                                        title: "agent",
                                        sessionRequest: TerminalSessionRequest(isLaunchDeferred: true)
                                    )
                                ],
                                width: 700,
                                focusedPaneID: PaneID("agent"),
                                lastFocusedPaneID: PaneID("agent")
                            ),
                        ],
                        focusedColumnID: PaneColumnID("leader-column")
                    )
                ),
                WorklaneState(
                    id: otherWorklaneID,
                    title: nil,
                    paneStripState: PaneStripState(
                        panes: [PaneState(id: PaneID("other-pane"), title: "other")],
                        focusedPaneID: PaneID("other-pane")
                    )
                ),
            ],
            activeWorklaneID: otherWorklaneID
        )

        let didLaunch = store.launchDeferredPane(
            id: PaneID("agent"),
            in: teamWorklaneID,
            nativeCommand: "'/bin/zsh' -lic 'claude --agent-id teammate'"
        )

        let teamWorklane = try XCTUnwrap(store.worklanes.first(where: { $0.id == teamWorklaneID }))
        let agentPane = try XCTUnwrap(
            teamWorklane.paneStripState.panes.first(where: { $0.id == PaneID("agent") })
        )
        XCTAssertTrue(didLaunch)
        XCTAssertEqual(store.activeWorklaneID, otherWorklaneID)
        XCTAssertEqual(teamWorklane.paneStripState.focusedPaneID, PaneID("leader"))
        XCTAssertFalse(agentPane.sessionRequest.isLaunchDeferred)
        XCTAssertEqual(agentPane.sessionRequest.nativeCommand, "'/bin/zsh' -lic 'claude --agent-id teammate'")
        XCTAssertTrue(agentPane.sessionRequest.waitAfterNativeCommand)
        XCTAssertNil(agentPane.sessionRequest.command)
    }

    func test_resizeColumnContainingPaneMakesLeaderWideWithoutChangingFocus() throws {
        let layoutContext = PaneLayoutContext(
            displayClass: .largeDisplay,
            preset: .balanced,
            viewportWidth: 1200,
            leadingVisibleInset: 0,
            sizing: .balanced
        )
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("master-column"),
                                panes: [PaneState(id: PaneID("master"), title: "master")],
                                width: 800,
                                focusedPaneID: PaneID("master"),
                                lastFocusedPaneID: PaneID("master")
                            ),
                            PaneColumnState(
                                id: PaneColumnID("team-column"),
                                panes: [PaneState(id: PaneID("agent"), title: "agent")],
                                width: 388,
                                focusedPaneID: PaneID("agent"),
                                lastFocusedPaneID: PaneID("agent")
                            ),
                        ],
                        focusedColumnID: PaneColumnID("team-column")
                    )
                )
            ],
            layoutContext: layoutContext,
            activeWorklaneID: WorklaneID("main")
        )

        let phi: CGFloat = (1 + sqrt(5)) / 2
        let leaderFraction = phi / (1 + phi)
        store.resizeColumnContainingPane(
            id: PaneID("master"),
            toFraction: leaderFraction,
            availableWidth: layoutContext.viewportWidth,
            leadingVisibleInset: layoutContext.leadingVisibleInset,
            minimumSizeByPaneID: [:]
        )

        let columns = try XCTUnwrap(store.activeWorklane?.paneStripState.columns)
        let pairUsableWidth = layoutContext.availableWidth - layoutContext.sizing.interPaneSpacing
        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedPaneID, PaneID("agent"))
        XCTAssertEqual(columns[0].width, pairUsableWidth * leaderFraction, accuracy: 0.01)
        XCTAssertEqual(columns[1].width, pairUsableWidth * (1 - leaderFraction), accuracy: 0.01)
    }

    func test_resizeColumnContainingPaneInInactiveWorklaneOnlyMutatesAndNotifiesRoutedWorklane() throws {
        let teamWorklaneID = WorklaneID("team")
        let otherWorklaneID = WorklaneID("other")
        let layoutContext = PaneLayoutContext(
            displayClass: .largeDisplay,
            preset: .balanced,
            viewportWidth: 1200,
            leadingVisibleInset: 0,
            sizing: .balanced
        )
        let otherWorklane = WorklaneState(
            id: otherWorklaneID,
            title: nil,
            paneStripState: PaneStripState(
                panes: [PaneState(id: PaneID("other-pane"), title: "other")],
                focusedPaneID: PaneID("other-pane")
            )
        )
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: teamWorklaneID,
                    title: nil,
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("leader-column"),
                                panes: [PaneState(id: PaneID("leader"), title: "leader")],
                                width: 400,
                                focusedPaneID: PaneID("leader")
                            ),
                            PaneColumnState(
                                id: PaneColumnID("agent-column"),
                                panes: [PaneState(id: PaneID("agent"), title: "agent")],
                                width: 788,
                                focusedPaneID: PaneID("agent")
                            ),
                        ],
                        focusedColumnID: PaneColumnID("agent-column")
                    )
                ),
                otherWorklane,
            ],
            layoutContext: layoutContext,
            activeWorklaneID: otherWorklaneID
        )
        let originalOtherWorklane = store.worklanes.first(where: { $0.id == otherWorklaneID })
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }
        let phi: CGFloat = (1 + sqrt(5)) / 2
        let leaderFraction = phi / (1 + phi)

        store.resizeColumnContainingPane(
            id: PaneID("leader"),
            in: teamWorklaneID,
            toFraction: leaderFraction,
            availableWidth: layoutContext.viewportWidth,
            leadingVisibleInset: layoutContext.leadingVisibleInset,
            minimumSizeByPaneID: [:]
        )

        let teamWorklane = try XCTUnwrap(store.worklanes.first(where: { $0.id == teamWorklaneID }))
        let pairUsableWidth = layoutContext.availableWidth - layoutContext.sizing.interPaneSpacing
        XCTAssertEqual(store.activeWorklaneID, otherWorklaneID)
        XCTAssertEqual(store.worklanes.first(where: { $0.id == otherWorklaneID }), originalOtherWorklane)
        XCTAssertEqual(teamWorklane.paneStripState.focusedPaneID, PaneID("agent"))
        XCTAssertEqual(teamWorklane.paneStripState.columns[0].width, pairUsableWidth * leaderFraction, accuracy: 0.01)
        XCTAssertEqual(changes, [.layoutResized(teamWorklaneID, animation: .splitCurve)])
    }

    func test_golden_width_arrange_emits_split_curve_layout_resize_change() {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        panes: [
                            PaneState(id: PaneID("left"), title: "left", width: 910),
                            PaneState(id: PaneID("right"), title: "right", width: 910),
                        ],
                        focusedPaneID: PaneID("left")
                    )
                )
            ],
            activeWorklaneID: WorklaneID("main")
        )
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }

        store.arrangeActiveWorklaneGoldenWidth(
            focusWide: true,
            availableWidth: 1200,
            leadingVisibleInset: 290
        )

        XCTAssertEqual(
            changes,
            [.layoutResized(WorklaneID("main"), animation: .splitCurve)]
        )
    }

    func test_resize_target_emits_immediate_layout_resize_change() {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        panes: [
                            PaneState(id: PaneID("left"), title: "left", width: 520),
                            PaneState(id: PaneID("right"), title: "right", width: 520),
                        ],
                        focusedPaneID: PaneID("left")
                    )
                )
            ],
            activeWorklaneID: WorklaneID("main")
        )
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }

        store.resize(
            .divider(.column(afterColumnID: PaneColumnID("column-left"))),
            delta: 24,
            availableSize: CGSize(width: 1280, height: 840),
            minimumSizeByPaneID: [
                PaneID("left"): PaneMinimumSize(width: 320, height: 160),
                PaneID("right"): PaneMinimumSize(width: 320, height: 160),
            ]
        )

        XCTAssertEqual(
            changes,
            [.layoutResized(WorklaneID("main"), animation: .immediate)]
        )
    }

    func test_resize_focused_pane_vertical_with_immediate_animation_emits_immediate_change() {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("only"),
                                panes: [
                                    PaneState(id: PaneID("top"), title: "top"),
                                    PaneState(id: PaneID("bottom"), title: "bottom"),
                                ],
                                width: 800,
                                paneHeights: [300, 300],
                                focusedPaneID: PaneID("top")
                            )
                        ]
                    )
                )
            ],
            activeWorklaneID: WorklaneID("main")
        )
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }

        _ = store.resizeFocusedPane(
            in: PaneResizeAxis.vertical,
            delta: 40,
            availableSize: CGSize(width: 800, height: 800),
            minimumSizeByPaneID: [
                PaneID("top"): PaneMinimumSize(width: 320, height: 160),
                PaneID("bottom"): PaneMinimumSize(width: 320, height: 160),
            ],
            animation: WorklaneLayoutResizeAnimation.immediate
        )

        XCTAssertEqual(
            changes,
            [.layoutResized(WorklaneID("main"), animation: .immediate)]
        )
    }

    func test_resize_focused_pane_default_still_emits_split_curve_change() {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("only"),
                                panes: [
                                    PaneState(id: PaneID("top"), title: "top"),
                                    PaneState(id: PaneID("bottom"), title: "bottom"),
                                ],
                                width: 800,
                                paneHeights: [300, 300],
                                focusedPaneID: PaneID("top")
                            )
                        ]
                    )
                )
            ],
            activeWorklaneID: WorklaneID("main")
        )
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }

        _ = store.resizeFocusedPane(
            in: PaneResizeAxis.vertical,
            delta: 40,
            availableSize: CGSize(width: 800, height: 800),
            minimumSizeByPaneID: [
                PaneID("top"): PaneMinimumSize(width: 320, height: 160),
                PaneID("bottom"): PaneMinimumSize(width: 320, height: 160),
            ]
        )

        XCTAssertEqual(
            changes,
            [.layoutResized(WorklaneID("main"), animation: .splitCurve)]
        )
    }

    func test_resize_focused_last_pane_right_shrinks_it_without_resizing_neighbors() {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        panes: [
                            PaneState(id: PaneID("left"), title: "left", width: 600),
                            PaneState(id: PaneID("right"), title: "right", width: 600),
                        ],
                        focusedPaneID: PaneID("right")
                    )
                )
            ],
            activeWorklaneID: WorklaneID("main")
        )

        store.resizeFocusedPane(
            in: .horizontal,
            delta: 40,
            availableSize: CGSize(width: 1200, height: 920),
            minimumSizeByPaneID: [
                PaneID("left"): PaneMinimumSize(width: 320, height: 160),
                PaneID("right"): PaneMinimumSize(width: 320, height: 160),
            ]
        )

        let columns = store.activeWorklane?.paneStripState.columns
        XCTAssertEqual(columns?[0].width ?? 0, 600, accuracy: 0.001)
        XCTAssertEqual(columns?[1].width ?? 0, 594, accuracy: 0.001)
        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedPaneID, PaneID("right"))
        XCTAssertEqual(
            store.activeWorklane?.paneStripState.lastInteractedDivider,
            .column(afterColumnID: PaneColumnID("column-left"))
        )
    }

    func test_reset_active_worklane_layout_restores_default_widths_and_equal_heights() {
        let layoutContext = PaneLayoutPreferences.default.makeLayoutContext(
            displayClass: .largeDisplay,
            viewportWidth: 1400,
            leadingVisibleInset: 0
        )
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("left"),
                                panes: [
                                    PaneState(id: PaneID("top"), title: "top"),
                                    PaneState(id: PaneID("bottom"), title: "bottom"),
                                ],
                                width: 720,
                                paneHeights: [240, 480],
                                focusedPaneID: PaneID("top"),
                                lastFocusedPaneID: PaneID("top")
                            ),
                            PaneColumnState(
                                id: PaneColumnID("right"),
                                panes: [PaneState(id: PaneID("editor"), title: "editor")],
                                width: 520,
                                focusedPaneID: PaneID("editor"),
                                lastFocusedPaneID: PaneID("editor")
                            ),
                        ],
                        focusedColumnID: PaneColumnID("left")
                    )
                )
            ],
            layoutContext: layoutContext,
            activeWorklaneID: WorklaneID("main")
        )

        store.resetActiveWorklaneLayout()

        XCTAssertEqual(store.activeWorklane?.paneStripState.columns[0].width ?? 0, layoutContext.newPaneWidth, accuracy: 0.001)
        XCTAssertEqual(store.activeWorklane?.paneStripState.columns[1].width ?? 0, layoutContext.newPaneWidth, accuracy: 0.001)
        let heights = store.activeWorklane?.paneStripState.columns[0].resolvedPaneHeights(
            totalHeight: 920,
            spacing: store.activeWorklane?.paneStripState.layoutSizing.interPaneSpacing ?? 6
        )
        XCTAssertEqual(heights?[0] ?? 0, heights?[1] ?? 0, accuracy: 0.001)
    }

    func test_focus_up_and_down_move_within_vertical_stack() {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("stack"),
                                panes: [
                                    PaneState(id: PaneID("top"), title: "top"),
                                    PaneState(id: PaneID("middle"), title: "middle"),
                                    PaneState(id: PaneID("bottom"), title: "bottom"),
                                ],
                                width: 900,
                                focusedPaneID: PaneID("middle"),
                                lastFocusedPaneID: PaneID("middle")
                            )
                        ],
                        focusedColumnID: PaneColumnID("stack")
                    )
                )
            ],
            activeWorklaneID: WorklaneID("main")
        )

        store.send(.focusDown)
        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedPane?.title, "bottom")

        store.send(.focusUp)
        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedPane?.title, "middle")
    }

    func test_focus_first_and_last_column_move_between_columns() {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("left"),
                                panes: [PaneState(id: PaneID("left"), title: "left")],
                                width: 900,
                                focusedPaneID: PaneID("left"),
                                lastFocusedPaneID: PaneID("left")
                            ),
                            PaneColumnState(
                                id: PaneColumnID("right"),
                                panes: [PaneState(id: PaneID("right"), title: "right")],
                                width: 900,
                                focusedPaneID: PaneID("right"),
                                lastFocusedPaneID: PaneID("right")
                            )
                        ],
                        focusedColumnID: PaneColumnID("right")
                    )
                )
            ],
            activeWorklaneID: WorklaneID("main")
        )

        store.send(.focusFirstColumn)
        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedColumn?.id, PaneColumnID("left"))

        store.send(.focusLastColumn)
        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedColumn?.id, PaneColumnID("right"))
    }

    func test_focus_next_pane_by_sidebar_order_moves_within_worklane_then_across_worklanes() {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("ws1"),
                    title: "WS1",
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("left"),
                                panes: [PaneState(id: PaneID("ws1-left"), title: "ws1-left")],
                                width: 900,
                                focusedPaneID: PaneID("ws1-left"),
                                lastFocusedPaneID: PaneID("ws1-left")
                            ),
                            PaneColumnState(
                                id: PaneColumnID("right"),
                                panes: [PaneState(id: PaneID("ws1-right"), title: "ws1-right")],
                                width: 900,
                                focusedPaneID: PaneID("ws1-right"),
                                lastFocusedPaneID: PaneID("ws1-right")
                            ),
                        ],
                        focusedColumnID: PaneColumnID("left")
                    )
                ),
                WorklaneState(
                    id: WorklaneID("ws2"),
                    title: "WS2",
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("main"),
                                panes: [PaneState(id: PaneID("ws2-pane"), title: "ws2-pane")],
                                width: 900,
                                focusedPaneID: PaneID("ws2-pane"),
                                lastFocusedPaneID: PaneID("ws2-pane")
                            )
                        ],
                        focusedColumnID: PaneColumnID("main")
                    )
                ),
            ],
            activeWorklaneID: WorklaneID("ws1")
        )

        store.send(.focusNextPaneBySidebarOrder)
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("ws1"))
        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedPaneID, PaneID("ws1-right"))

        store.send(.focusNextPaneBySidebarOrder)
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("ws2"))
        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedPaneID, PaneID("ws2-pane"))
    }

    func test_focus_previous_pane_by_sidebar_order_wraps_to_last_pane_of_last_worklane() {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("ws1"),
                    title: "WS1",
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("main"),
                                panes: [PaneState(id: PaneID("ws1-pane"), title: "ws1-pane")],
                                width: 900,
                                focusedPaneID: PaneID("ws1-pane"),
                                lastFocusedPaneID: PaneID("ws1-pane")
                            )
                        ],
                        focusedColumnID: PaneColumnID("main")
                    )
                ),
                WorklaneState(
                    id: WorklaneID("ws2"),
                    title: "WS2",
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("left"),
                                panes: [PaneState(id: PaneID("ws2-left"), title: "ws2-left")],
                                width: 900,
                                focusedPaneID: PaneID("ws2-left"),
                                lastFocusedPaneID: PaneID("ws2-left")
                            ),
                            PaneColumnState(
                                id: PaneColumnID("right"),
                                panes: [PaneState(id: PaneID("ws2-right"), title: "ws2-right")],
                                width: 900,
                                focusedPaneID: PaneID("ws2-right"),
                                lastFocusedPaneID: PaneID("ws2-right")
                            ),
                        ],
                        focusedColumnID: PaneColumnID("left")
                    )
                ),
            ],
            activeWorklaneID: WorklaneID("ws1")
        )

        store.send(.focusPreviousPaneBySidebarOrder)

        XCTAssertEqual(store.activeWorklaneID, WorklaneID("ws2"))
        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedPaneID, PaneID("ws2-right"))
    }

    func test_split_before_inserts_adjacent_pane_before_focus() {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("api"),
                    title: "API",
                    paneStripState: PaneStripState(
                        panes: [
                            PaneState(id: PaneID("api-shell"), title: "shell"),
                            PaneState(id: PaneID("api-editor"), title: "editor"),
                        ],
                        focusedPaneID: PaneID("api-editor")
                    ),
                    nextPaneNumber: 1
                )
            ],
            activeWorklaneID: WorklaneID("api")
        )

        store.send(.splitBeforeFocusedPane)

        XCTAssertEqual(store.activeWorklane?.paneStripState.panes.map(\.title), ["shell", "pane 1", "editor"])
        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedPane?.title, "pane 1")
    }

    func test_split_above_inserts_adjacent_pane_above_focus() {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("api"),
                    title: "API",
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("column"),
                                panes: [
                                    PaneState(id: PaneID("api-top"), title: "top"),
                                    PaneState(id: PaneID("api-bottom"), title: "bottom"),
                                ],
                                width: 640,
                                paneHeights: [1, 1],
                                focusedPaneID: PaneID("api-bottom"),
                                lastFocusedPaneID: PaneID("api-bottom")
                            )
                        ],
                        focusedColumnID: PaneColumnID("column")
                    ),
                    nextPaneNumber: 1
                )
            ],
            activeWorklaneID: WorklaneID("api")
        )

        store.send(.splitVerticallyBefore)

        XCTAssertEqual(store.activeWorklane?.paneStripState.columns[0].panes.map(\.title), ["top", "pane 1", "bottom"])
        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedPane?.title, "pane 1")
    }

    func test_close_removes_focused_pane_inside_active_worklane_only() throws {
        let store = WorklaneStore()
        store.createWorklane()
        let worklane2ID = try XCTUnwrap(store.worklanes.last?.id)

        store.selectWorklane(id: worklane2ID)
        store.send(.splitAfterFocusedPane)
        store.send(.closeFocusedPane)

        XCTAssertEqual(store.activeWorklane?.paneStripState.panes.map(\.title), ["shell"])

        store.selectWorklane(id: WorklaneID("worklane-main"))
        XCTAssertEqual(store.activeWorklane?.paneStripState.panes.map(\.title), ["shell"])
    }

    func test_close_focused_pane_on_single_pane_worklane_closes_worklane_when_another_worklane_exists() throws {
        let store = WorklaneStore()
        store.createWorklane()

        let mainID = try XCTUnwrap(store.worklanes.first?.id)
        let worklane2ID = try XCTUnwrap(store.worklanes.last?.id)

        store.selectWorklane(id: worklane2ID)
        store.send(.closeFocusedPane)

        XCTAssertEqual(store.worklanes.map(\.title), [nil])
        XCTAssertEqual(store.activeWorklaneID, mainID)
    }

    func test_close_focused_pane_on_last_remaining_worklane_requests_window_close() {
        let store = WorklaneStore()

        let result = store.closeFocusedPane()

        XCTAssertEqual(result, .closeWindow)
        XCTAssertEqual(store.worklanes.map(\.title), [nil])
        XCTAssertEqual(store.activeWorklane?.paneStripState.panes.map(\.title), ["shell"])
    }

    func test_close_pane_requests_window_close_when_closing_last_pane_in_last_worklane() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        let result = store.closePane(id: paneID)

        XCTAssertEqual(result, .closeWindow)
        XCTAssertEqual(store.worklanes.map(\.title), [nil])
        XCTAssertEqual(store.activeWorklane?.paneStripState.panes.map(\.title), ["shell"])
    }

    func test_close_pane_removes_requested_pane_from_active_worklane() throws {
        let store = WorklaneStore()

        store.send(.splitAfterFocusedPane)
        let insertedPaneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        XCTAssertEqual(store.activeWorklane?.paneStripState.panes.count, 2)

        store.closePane(id: insertedPaneID)

        XCTAssertEqual(store.activeWorklane?.paneStripState.panes.count, 1)
        XCTAssertFalse(store.activeWorklane?.paneStripState.panes.contains(where: { $0.id == insertedPaneID }) ?? true)
    }

    func test_worklane_close_confirmation_reason_reports_session_history_in_target_worklane() {
        let targetPaneID = PaneID("target-shell")
        var targetAuxiliary = PaneAuxiliaryState()
        targetAuxiliary.hasCommandHistory = true
        let otherPaneID = PaneID("other-shell")
        var otherAuxiliary = PaneAuxiliaryState()
        otherAuxiliary.shellActivityState = .commandRunning
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("target"),
                    title: "Target",
                    paneStripState: PaneStripState(
                        panes: [PaneState(id: targetPaneID, title: "target")],
                        focusedPaneID: targetPaneID
                    ),
                    auxiliaryStateByPaneID: [targetPaneID: targetAuxiliary]
                ),
                WorklaneState(
                    id: WorklaneID("other"),
                    title: "Other",
                    paneStripState: PaneStripState(
                        panes: [PaneState(id: otherPaneID, title: "other")],
                        focusedPaneID: otherPaneID
                    ),
                    auxiliaryStateByPaneID: [otherPaneID: otherAuxiliary]
                ),
            ],
            activeWorklaneID: WorklaneID("target")
        )

        XCTAssertEqual(store.worklaneCloseConfirmationContext(WorklaneID("target"))?.reason, .sessionHistory)
    }

    func test_worklane_close_confirmation_reason_prioritizes_running_processes() {
        let historyPaneID = PaneID("history-shell")
        var historyAuxiliary = PaneAuxiliaryState()
        historyAuxiliary.hasCommandHistory = true
        let runningPaneID = PaneID("running-shell")
        var runningAuxiliary = PaneAuxiliaryState()
        runningAuxiliary.terminalProgress = TerminalProgressReport(state: .indeterminate, progress: nil)
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("target"),
                    title: "Target",
                    paneStripState: PaneStripState(
                        panes: [
                            PaneState(id: historyPaneID, title: "history"),
                            PaneState(id: runningPaneID, title: "running"),
                        ],
                        focusedPaneID: historyPaneID
                    ),
                    auxiliaryStateByPaneID: [
                        historyPaneID: historyAuxiliary,
                        runningPaneID: runningAuxiliary,
                    ]
                )
            ],
            activeWorklaneID: WorklaneID("target")
        )

        XCTAssertEqual(store.worklaneCloseConfirmationContext(WorklaneID("target"))?.reason, .runningProcess)
    }

    func test_worklane_close_confirmation_reason_ignores_closed_pane_auxiliary_state() {
        let livePaneID = PaneID("live-shell")
        let closedPaneID = PaneID("closed-shell")
        var closedAuxiliary = PaneAuxiliaryState()
        closedAuxiliary.shellActivityState = .commandRunning
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("target"),
                    title: "Target",
                    paneStripState: PaneStripState(
                        panes: [PaneState(id: livePaneID, title: "live")],
                        focusedPaneID: livePaneID
                    ),
                    auxiliaryStateByPaneID: [closedPaneID: closedAuxiliary]
                )
            ],
            activeWorklaneID: WorklaneID("target")
        )

        XCTAssertNil(store.worklaneCloseConfirmationContext(WorklaneID("target"))?.reason)
    }

    func test_close_focused_pane_reexpands_remaining_columns_to_fill_readable_width() {
        let layoutContext = PaneLayoutContext(
            displayClass: .largeDisplay,
            preset: .balanced,
            viewportWidth: 1500,
            leadingVisibleInset: 0,
            sizing: .balanced
        )
        let worklaneID = WorklaneID("main")
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: worklaneID,
                    title: nil,
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("left"),
                                panes: [PaneState(id: PaneID("left"), title: "left")],
                                width: 300,
                                focusedPaneID: PaneID("left"),
                                lastFocusedPaneID: PaneID("left")
                            ),
                            PaneColumnState(
                                id: PaneColumnID("middle"),
                                panes: [PaneState(id: PaneID("middle"), title: "middle")],
                                width: 500,
                                focusedPaneID: PaneID("middle"),
                                lastFocusedPaneID: PaneID("middle")
                            ),
                            PaneColumnState(
                                id: PaneColumnID("right"),
                                panes: [PaneState(id: PaneID("right"), title: "right")],
                                width: 700,
                                focusedPaneID: PaneID("right"),
                                lastFocusedPaneID: PaneID("right")
                            ),
                        ],
                        focusedColumnID: PaneColumnID("middle")
                    )
                )
            ],
            layoutContext: layoutContext,
            activeWorklaneID: worklaneID
        )

        _ = store.closeFocusedPane()

        let widths = store.activeWorklane?.paneStripState.columns.map(\.width) ?? []
        XCTAssertEqual(widths.count, 2)
        XCTAssertEqual(widths[0] / widths[1], 3 / 7, accuracy: 0.001)
        XCTAssertEqual(widths.reduce(0, +) + layoutContext.sizing.interPaneSpacing, layoutContext.availableWidth, accuracy: 0.001)
    }

    func test_transfer_pane_to_other_worklane_reexpands_remaining_source_columns_to_fill_readable_width() throws {
        let layoutContext = PaneLayoutContext(
            displayClass: .largeDisplay,
            preset: .balanced,
            viewportWidth: 1500,
            leadingVisibleInset: 0,
            sizing: .balanced
        )
        let sourceWorklaneID = WorklaneID("source")
        let targetWorklaneID = WorklaneID("target")
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: sourceWorklaneID,
                    title: "SOURCE",
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("left"),
                                panes: [PaneState(id: PaneID("left"), title: "left")],
                                width: 300,
                                focusedPaneID: PaneID("left"),
                                lastFocusedPaneID: PaneID("left")
                            ),
                            PaneColumnState(
                                id: PaneColumnID("middle"),
                                panes: [PaneState(id: PaneID("middle"), title: "middle")],
                                width: 500,
                                focusedPaneID: PaneID("middle"),
                                lastFocusedPaneID: PaneID("middle")
                            ),
                            PaneColumnState(
                                id: PaneColumnID("right"),
                                panes: [PaneState(id: PaneID("right"), title: "right")],
                                width: 700,
                                focusedPaneID: PaneID("right"),
                                lastFocusedPaneID: PaneID("right")
                            ),
                        ],
                        focusedColumnID: PaneColumnID("middle")
                    )
                ),
                WorklaneState(
                    id: targetWorklaneID,
                    title: "TARGET",
                    paneStripState: PaneStripState(
                        panes: [PaneState(id: PaneID("target-pane"), title: "target")],
                        focusedPaneID: PaneID("target-pane")
                    )
                )
            ],
            layoutContext: layoutContext,
            activeWorklaneID: sourceWorklaneID
        )

        store.transferPaneToWorklane(
            paneID: PaneID("middle"),
            targetWorklaneID: targetWorklaneID,
            singleColumnWidth: layoutContext.singlePaneWidth
        )

        let sourceWorklane = try XCTUnwrap(store.worklanes.first(where: { $0.id == sourceWorklaneID }))
        let widths = sourceWorklane.paneStripState.columns.map(\.width)
        XCTAssertEqual(widths.count, 2)
        XCTAssertEqual(widths[0] / widths[1], 3 / 7, accuracy: 0.001)
        XCTAssertEqual(widths.reduce(0, +) + layoutContext.sizing.interPaneSpacing, layoutContext.availableWidth, accuracy: 0.001)
    }

    func test_transferPaneToNewWorklane_reexpandsPaneFromHalfWidthSplitToSingleColumnWidth() throws {
        let layoutContext = PaneLayoutContext(
            displayClass: .largeDisplay,
            preset: .balanced,
            viewportWidth: 1500,
            leadingVisibleInset: 0,
            sizing: .balanced
        )
        let sourceWorklaneID = WorklaneID("source")
        let halfWidth = layoutContext.visibleSplitColumnWidth
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: sourceWorklaneID,
                    title: "SOURCE",
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("left-column"),
                                panes: [PaneState(id: PaneID("left"), title: "left")],
                                width: halfWidth,
                                focusedPaneID: PaneID("left"),
                                lastFocusedPaneID: PaneID("left")
                            ),
                            PaneColumnState(
                                id: PaneColumnID("right-column"),
                                panes: [PaneState(id: PaneID("right"), title: "right")],
                                width: halfWidth,
                                focusedPaneID: PaneID("right"),
                                lastFocusedPaneID: PaneID("right")
                            ),
                        ],
                        focusedColumnID: PaneColumnID("left-column")
                    )
                )
            ],
            layoutContext: layoutContext,
            activeWorklaneID: sourceWorklaneID
        )

        store.transferPaneToNewWorklane(
            paneID: PaneID("left"),
            singleColumnWidth: layoutContext.singlePaneWidth
        )

        let newWorklane = try XCTUnwrap(store.worklanes.first(where: { $0.id != sourceWorklaneID }))
        XCTAssertEqual(newWorklane.paneStripState.columns.count, 1)
        let movedColumn = try XCTUnwrap(newWorklane.paneStripState.columns.first)
        XCTAssertEqual(movedColumn.panes.map(\.id), [PaneID("left")])
        XCTAssertEqual(movedColumn.width, layoutContext.singlePaneWidth, accuracy: 0.001)
        XCTAssertNotEqual(movedColumn.width, halfWidth, accuracy: 0.001)
    }

    func test_transferPaneToNewWorklane_uses_preferred_placement_when_no_explicit_index() {
        let nextIDs = TestIDSequence(["new"])
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("A"),
                    title: "A",
                    paneStripState: PaneStripState(
                        panes: [
                            PaneState(id: PaneID("A1"), title: "A1"),
                            PaneState(id: PaneID("A2"), title: "A2"),
                        ],
                        focusedPaneID: PaneID("A1")
                    )
                ),
                makeSinglePaneWorklane(id: "B"),
                makeSinglePaneWorklane(id: "C"),
            ],
            activeWorklaneID: WorklaneID("A"),
            runtimeIdentity: WorklaneRuntimeIdentity { nextIDs.next() },
            newWorklanePlacementProvider: { .end }
        )

        store.transferPaneToNewWorklane(
            paneID: PaneID("A1"),
            singleColumnWidth: store.layoutContext.singlePaneWidth
        )

        XCTAssertEqual(store.worklanes.map(\.id), [
            WorklaneID("A"),
            WorklaneID("B"),
            WorklaneID("C"),
            WorklaneID("wl_new"),
        ])
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("wl_new"))
    }

    func test_transferPaneToNewWorklane_explicit_index_overrides_preferred_placement() {
        let nextIDs = TestIDSequence(["new"])
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("A"),
                    title: "A",
                    paneStripState: PaneStripState(
                        panes: [
                            PaneState(id: PaneID("A1"), title: "A1"),
                            PaneState(id: PaneID("A2"), title: "A2"),
                        ],
                        focusedPaneID: PaneID("A1")
                    )
                ),
                makeSinglePaneWorklane(id: "B"),
                makeSinglePaneWorklane(id: "C"),
            ],
            activeWorklaneID: WorklaneID("A"),
            runtimeIdentity: WorklaneRuntimeIdentity { nextIDs.next() },
            newWorklanePlacementProvider: { .end }
        )

        store.transferPaneToNewWorklane(
            paneID: PaneID("A1"),
            atIndex: 1,
            singleColumnWidth: store.layoutContext.singlePaneWidth
        )

        XCTAssertEqual(store.worklanes.map(\.id), [
            WorklaneID("A"),
            WorklaneID("wl_new"),
            WorklaneID("B"),
            WorklaneID("C"),
        ])
    }

    func test_transferPaneToNewWorklane_moves_single_pane_worklane_to_index() {
        let nextIDs = TestIDSequence(["unused"])
        let store = WorklaneStore(
            worklanes: [
                makeSinglePaneWorklane(id: "A"),
                makeSinglePaneWorklane(id: "B"),
                makeSinglePaneWorklane(id: "C"),
            ],
            activeWorklaneID: WorklaneID("A"),
            runtimeIdentity: WorklaneRuntimeIdentity { nextIDs.next() },
            newWorklanePlacementProvider: { .end }
        )

        store.transferPaneToNewWorklane(
            paneID: PaneID("pane-A"),
            atIndex: 2,
            singleColumnWidth: store.layoutContext.singlePaneWidth
        )

        // Moving A's only pane to the B/C gap moves the worklane itself:
        // no new lane, identity and pane preserved, active unchanged.
        XCTAssertEqual(store.worklanes.map(\.id), [
            WorklaneID("B"),
            WorklaneID("A"),
            WorklaneID("C"),
        ])
        XCTAssertEqual(
            store.worklanes.first(where: { $0.id == WorklaneID("A") })?
                .paneStripState.panes.map(\.id),
            [PaneID("pane-A")]
        )
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("A"))
    }

    func test_transferPaneToNewWorklane_moves_single_pane_worklane_to_end() {
        let nextIDs = TestIDSequence(["unused"])
        let store = WorklaneStore(
            worklanes: [
                makeSinglePaneWorklane(id: "A"),
                makeSinglePaneWorklane(id: "B"),
                makeSinglePaneWorklane(id: "C"),
            ],
            activeWorklaneID: WorklaneID("A"),
            runtimeIdentity: WorklaneRuntimeIdentity { nextIDs.next() },
            newWorklanePlacementProvider: { .end }
        )

        store.transferPaneToNewWorklane(
            paneID: PaneID("pane-A"),
            atIndex: 3,
            singleColumnWidth: store.layoutContext.singlePaneWidth
        )

        XCTAssertEqual(store.worklanes.map(\.id), [
            WorklaneID("B"),
            WorklaneID("C"),
            WorklaneID("A"),
        ])
    }

    func test_transferPaneToNewWorklane_single_pane_adjacent_gap_is_noop() {
        let nextIDs = TestIDSequence(["unused"])
        let store = WorklaneStore(
            worklanes: [
                makeSinglePaneWorklane(id: "A"),
                makeSinglePaneWorklane(id: "B"),
                makeSinglePaneWorklane(id: "C"),
            ],
            activeWorklaneID: WorklaneID("A"),
            runtimeIdentity: WorklaneRuntimeIdentity { nextIDs.next() },
            newWorklanePlacementProvider: { .end }
        )

        // The gaps directly above (0) and below (1) the lane map back to its
        // current position.
        for index in [0, 1] {
            store.transferPaneToNewWorklane(
                paneID: PaneID("pane-A"),
                atIndex: index,
                singleColumnWidth: store.layoutContext.singlePaneWidth
            )
            XCTAssertEqual(store.worklanes.map(\.id), [
                WorklaneID("A"),
                WorklaneID("B"),
                WorklaneID("C"),
            ])
        }
    }

    func test_duplicatePaneToNewWorklane_uses_preferred_placement_when_no_explicit_index() {
        let nextIDs = TestIDSequence(["new"])
        let store = WorklaneStore(
            worklanes: [
                makeSinglePaneWorklane(id: "A"),
                makeSinglePaneWorklane(id: "B"),
                makeSinglePaneWorklane(id: "C"),
            ],
            activeWorklaneID: WorklaneID("B"),
            runtimeIdentity: WorklaneRuntimeIdentity { nextIDs.next() },
            newWorklanePlacementProvider: { .top }
        )

        store.duplicatePaneToNewWorklane(
            paneID: PaneID("pane-B"),
            singleColumnWidth: store.layoutContext.singlePaneWidth
        )

        XCTAssertEqual(store.worklanes.map(\.id), [
            WorklaneID("wl_new"),
            WorklaneID("A"),
            WorklaneID("B"),
            WorklaneID("C"),
        ])
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("wl_new"))
    }

    func test_transfer_last_pane_to_worklane_with_identical_pane_keeps_both_panes() throws {
        let layoutContext = PaneLayoutContext(
            displayClass: .largeDisplay,
            preset: .balanced,
            viewportWidth: 1500,
            leadingVisibleInset: 0,
            sizing: .balanced
        )
        let sourceWorklaneID = WorklaneID("source")
        let targetWorklaneID = WorklaneID("target")
        let sourcePaneID = PaneID("source-pane")
        let targetPaneID = PaneID("target-pane")
        let sharedCWD = "/tmp/shared-project"
        let sharedRequest = TerminalSessionRequest(
            workingDirectory: sharedCWD,
            command: "codex",
            surfaceContext: .window
        )
        let sharedShellContext = PaneShellContext(
            scope: .local,
            path: sharedCWD,
            home: "/tmp",
            user: "peter",
            host: "mac"
        )
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: sourceWorklaneID,
                    title: "SOURCE",
                    paneStripState: PaneStripState(
                        panes: [
                            PaneState(
                                id: sourcePaneID,
                                title: "codex",
                                sessionRequest: sharedRequest
                            )
                        ],
                        focusedPaneID: sourcePaneID
                    ),
                    auxiliaryStateByPaneID: [
                        sourcePaneID: PaneAuxiliaryState(
                            raw: PaneRawState(
                                shellContext: sharedShellContext,
                                hasCommandHistory: true
                            )
                        )
                    ]
                ),
                WorklaneState(
                    id: targetWorklaneID,
                    title: "TARGET",
                    paneStripState: PaneStripState(
                        panes: [
                            PaneState(
                                id: targetPaneID,
                                title: "codex",
                                sessionRequest: sharedRequest
                            )
                        ],
                        focusedPaneID: targetPaneID
                    ),
                    auxiliaryStateByPaneID: [
                        targetPaneID: PaneAuxiliaryState(
                            raw: PaneRawState(
                                shellContext: sharedShellContext,
                                hasCommandHistory: true
                            )
                        )
                    ]
                ),
            ],
            layoutContext: layoutContext,
            activeWorklaneID: sourceWorklaneID
        )
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }

        store.transferPaneToWorklane(
            paneID: sourcePaneID,
            targetWorklaneID: targetWorklaneID,
            singleColumnWidth: layoutContext.singlePaneWidth
        )

        XCTAssertEqual(store.worklanes.map(\.id), [targetWorklaneID])
        XCTAssertEqual(store.activeWorklaneID, targetWorklaneID)

        let targetWorklane = try XCTUnwrap(store.worklanes.first)
        XCTAssertEqual(targetWorklane.paneStripState.panes.map(\.id), [targetPaneID, sourcePaneID])
        XCTAssertEqual(Set(targetWorklane.paneStripState.panes.map(\.id)).count, 2)
        XCTAssertEqual(targetWorklane.paneStripState.focusedPaneID, sourcePaneID)
        XCTAssertNotNil(targetWorklane.auxiliaryStateByPaneID[targetPaneID])
        XCTAssertNotNil(targetWorklane.auxiliaryStateByPaneID[sourcePaneID])
        XCTAssertTrue(changes.contains(.worklaneListChanged))
        XCTAssertFalse(changes.contains(.paneStructure(sourceWorklaneID)))
    }

    func test_reorderPane_into_existing_column_moves_pane_into_stack_and_normalizes_widths() throws {
        let layoutContext = PaneLayoutContext(
            displayClass: .largeDisplay,
            preset: .balanced,
            viewportWidth: 1500,
            leadingVisibleInset: 0,
            sizing: .balanced
        )
        let worklaneID = WorklaneID("main")
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: worklaneID,
                    title: nil,
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("left"),
                                panes: [PaneState(id: PaneID("left"), title: "left")],
                                width: 300,
                                focusedPaneID: PaneID("left"),
                                lastFocusedPaneID: PaneID("left")
                            ),
                            PaneColumnState(
                                id: PaneColumnID("right"),
                                panes: [
                                    PaneState(id: PaneID("top"), title: "top"),
                                    PaneState(id: PaneID("bottom"), title: "bottom"),
                                ],
                                width: 700,
                                paneHeights: [4, 6],
                                focusedPaneID: PaneID("top"),
                                lastFocusedPaneID: PaneID("top")
                            ),
                        ],
                        focusedColumnID: PaneColumnID("left")
                    )
                )
            ],
            layoutContext: layoutContext,
            activeWorklaneID: worklaneID
        )

        store.reorderPane(
            paneID: PaneID("left"),
            toColumnID: PaneColumnID("right"),
            atPaneIndex: 1,
            singleColumnWidth: layoutContext.singlePaneWidth
        )

        let columns = try XCTUnwrap(store.activeWorklane?.paneStripState.columns)
        XCTAssertEqual(columns.count, 1)
        XCTAssertEqual(columns[0].id, PaneColumnID("right"))
        XCTAssertEqual(columns[0].panes.map(\.id), [PaneID("top"), PaneID("left"), PaneID("bottom")])
        XCTAssertEqual(columns[0].paneHeights, [1, 1, 1])
        XCTAssertEqual(columns[0].width, layoutContext.singlePaneWidth, accuracy: 0.001)
        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedPane?.id, PaneID("left"))
    }

    func test_transferPaneToWorklane_sameWorklane_flatBoundaryMovesPaneIntoStack() throws {
        let layoutContext = PaneLayoutContext(
            displayClass: .largeDisplay,
            preset: .balanced,
            viewportWidth: 1500,
            leadingVisibleInset: 0,
            sizing: .balanced
        )
        let worklaneID = WorklaneID("main")
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: worklaneID,
                    title: nil,
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("left"),
                                panes: [PaneState(id: PaneID("left"), title: "left")],
                                width: 300,
                                focusedPaneID: PaneID("left"),
                                lastFocusedPaneID: PaneID("left")
                            ),
                            PaneColumnState(
                                id: PaneColumnID("right"),
                                panes: [
                                    PaneState(id: PaneID("top"), title: "top"),
                                    PaneState(id: PaneID("bottom"), title: "bottom"),
                                ],
                                width: 700,
                                paneHeights: [4, 6],
                                focusedPaneID: PaneID("top"),
                                lastFocusedPaneID: PaneID("top")
                            ),
                        ],
                        focusedColumnID: PaneColumnID("left")
                    )
                )
            ],
            layoutContext: layoutContext,
            activeWorklaneID: worklaneID
        )

        store.transferPaneToWorklane(
            paneID: PaneID("left"),
            targetWorklaneID: worklaneID,
            atPaneIndex: 2,
            singleColumnWidth: layoutContext.singlePaneWidth
        )

        let columns = try XCTUnwrap(store.activeWorklane?.paneStripState.columns)
        XCTAssertEqual(columns.count, 1)
        XCTAssertEqual(columns[0].panes.map(\.id), [PaneID("top"), PaneID("left"), PaneID("bottom")])
        XCTAssertEqual(columns[0].paneHeights, [1, 1, 1])
        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedPane?.id, PaneID("left"))
    }

    func test_transferPaneToWorklane_sameWorklane_flatBoundaryMovesPaneToBeginningColumn() throws {
        let layoutContext = PaneLayoutContext(
            displayClass: .largeDisplay,
            preset: .balanced,
            viewportWidth: 1500,
            leadingVisibleInset: 0,
            sizing: .balanced
        )
        let worklaneID = WorklaneID("main")
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: worklaneID,
                    title: nil,
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("left"),
                                panes: [PaneState(id: PaneID("left"), title: "left")],
                                width: 300,
                                focusedPaneID: PaneID("left"),
                                lastFocusedPaneID: PaneID("left")
                            ),
                            PaneColumnState(
                                id: PaneColumnID("middle"),
                                panes: [PaneState(id: PaneID("middle"), title: "middle")],
                                width: 400,
                                focusedPaneID: PaneID("middle"),
                                lastFocusedPaneID: PaneID("middle")
                            ),
                            PaneColumnState(
                                id: PaneColumnID("right"),
                                panes: [PaneState(id: PaneID("right"), title: "right")],
                                width: 500,
                                focusedPaneID: PaneID("right"),
                                lastFocusedPaneID: PaneID("right")
                            ),
                        ],
                        focusedColumnID: PaneColumnID("middle")
                    )
                )
            ],
            layoutContext: layoutContext,
            activeWorklaneID: worklaneID
        )

        store.transferPaneToWorklane(
            paneID: PaneID("middle"),
            targetWorklaneID: worklaneID,
            atPaneIndex: 0,
            singleColumnWidth: layoutContext.singlePaneWidth
        )

        let columns = try XCTUnwrap(store.activeWorklane?.paneStripState.columns)
        XCTAssertEqual(columns.flatMap { $0.panes.map(\.id) }, [
            PaneID("middle"),
            PaneID("left"),
            PaneID("right"),
        ])
        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedPane?.id, PaneID("middle"))
    }

    func test_transferPaneToWorklane_otherWorklane_flatBoundaryPreservesSourceColumnWidth() throws {
        let layoutContext = PaneLayoutContext(
            displayClass: .largeDisplay,
            preset: .balanced,
            viewportWidth: 1500,
            leadingVisibleInset: 0,
            sizing: .balanced
        )
        let sourceWorklaneID = WorklaneID("source")
        let targetWorklaneID = WorklaneID("target")
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: sourceWorklaneID,
                    title: "SOURCE",
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("source"),
                                panes: [PaneState(id: PaneID("source-pane"), title: "source")],
                                width: 640,
                                focusedPaneID: PaneID("source-pane"),
                                lastFocusedPaneID: PaneID("source-pane")
                            )
                        ],
                        focusedColumnID: PaneColumnID("source")
                    )
                ),
                WorklaneState(
                    id: targetWorklaneID,
                    title: "TARGET",
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("target-left"),
                                panes: [PaneState(id: PaneID("target-left"), title: "target-left")],
                                width: 300,
                                focusedPaneID: PaneID("target-left"),
                                lastFocusedPaneID: PaneID("target-left")
                            ),
                            PaneColumnState(
                                id: PaneColumnID("target-right"),
                                panes: [PaneState(id: PaneID("target-right"), title: "target-right")],
                                width: 500,
                                focusedPaneID: PaneID("target-right"),
                                lastFocusedPaneID: PaneID("target-right")
                            ),
                        ],
                        focusedColumnID: PaneColumnID("target-left")
                    )
                )
            ],
            layoutContext: layoutContext,
            activeWorklaneID: sourceWorklaneID
        )

        store.transferPaneToWorklane(
            paneID: PaneID("source-pane"),
            targetWorklaneID: targetWorklaneID,
            atPaneIndex: 1,
            singleColumnWidth: layoutContext.singlePaneWidth
        )

        let target = try XCTUnwrap(store.worklanes.first(where: { $0.id == targetWorklaneID }))
        let insertedColumn = try XCTUnwrap(target.paneStripState.columns.first(where: {
            $0.panes.first?.id == PaneID("source-pane")
        }))
        XCTAssertEqual(insertedColumn.width, 640, accuracy: 0.001)
    }

    func test_transferPaneToWorklane_otherWorklane_flatBoundaryInsideColumnJoinsThatColumn() throws {
        let layoutContext = PaneLayoutContext(
            displayClass: .largeDisplay,
            preset: .balanced,
            viewportWidth: 1500,
            leadingVisibleInset: 0,
            sizing: .balanced
        )
        let store = makeTransferStore(
            layoutContext: layoutContext,
            targetColumnPaneIDs: ["stack-1", "stack-2", "stack-3"]
        )

        store.transferPaneToWorklane(
            paneID: PaneID("moving"),
            targetWorklaneID: WorklaneID("target"),
            atPaneIndex: 1,
            singleColumnWidth: layoutContext.singlePaneWidth
        )

        let target = try XCTUnwrap(store.worklanes.first(where: { $0.id == WorklaneID("target") }))
        XCTAssertEqual(
            target.paneStripState.columns.map { $0.panes.map(\.id.rawValue) },
            [["stack-1", "moving", "stack-2", "stack-3"]]
        )
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("target"))
        XCTAssertEqual(
            store.worklanes.first(where: { $0.id == WorklaneID("source") })?.paneStripState.panes.map(\.id.rawValue),
            ["staying"]
        )
    }

    /// The sidebar offers every boundary between two pane rows, including
    /// inside a column too full to take another pane. Such a drop used to take
    /// the pane out of its worklane and insert it nowhere.
    func test_transferPaneToWorklane_otherWorklane_flatBoundaryInsideFullColumnKeepsPaneInItsWorklane() throws {
        let layoutContext = PaneLayoutContext(
            displayClass: .largeDisplay,
            preset: .balanced,
            viewportWidth: 1500,
            leadingVisibleInset: 0,
            sizing: .balanced
        )
        let stackIDs = (1...7).map { "stack-\($0)" }
        let store = makeTransferStore(layoutContext: layoutContext, targetColumnPaneIDs: stackIDs)
        let worklanesBefore = store.worklanes
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }

        store.transferPaneToWorklane(
            paneID: PaneID("moving"),
            targetWorklaneID: WorklaneID("target"),
            atPaneIndex: 3,
            singleColumnWidth: layoutContext.singlePaneWidth
        )

        XCTAssertEqual(store.worklanes, worklanesBefore, "a refused drop changes nothing")
        XCTAssertEqual(changes, [], "and tells nobody")
        let allPaneIDs = store.worklanes.flatMap { $0.paneStripState.panes.map(\.id.rawValue) }
        XCTAssertEqual(allPaneIDs.filter { $0 == "moving" }.count, 1, "the dragged pane exists exactly once")
        XCTAssertEqual(allPaneIDs.sorted(), (["moving", "staying"] + stackIDs).sorted())
        XCTAssertEqual(
            store.worklanes.first(where: { $0.id == WorklaneID("source") })?.paneStripState.panes.map(\.id.rawValue),
            ["moving", "staying"],
            "the refused drop leaves the source worklane as it was"
        )
        XCTAssertEqual(
            store.worklanes.first(where: { $0.id == WorklaneID("target") })?.paneStripState.panes.map(\.id.rawValue),
            stackIDs
        )
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("source"))
    }

    /// The worst case of the same drop: the dragged pane is the only tile of
    /// its worklane, which went away with it.
    func test_transferPaneToWorklane_otherWorklane_flatBoundaryInsideFullColumnKeepsWorklaneOfItsLastTile() throws {
        let layoutContext = PaneLayoutContext(
            displayClass: .largeDisplay,
            preset: .balanced,
            viewportWidth: 1500,
            leadingVisibleInset: 0,
            sizing: .balanced
        )
        let stackIDs = (1...7).map { "stack-\($0)" }
        let store = makeTransferStore(
            layoutContext: layoutContext,
            sourceColumnPaneIDs: ["moving"],
            targetColumnPaneIDs: stackIDs
        )
        let worklanesBefore = store.worklanes
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }

        store.transferPaneToWorklane(
            paneID: PaneID("moving"),
            targetWorklaneID: WorklaneID("target"),
            atPaneIndex: 3,
            singleColumnWidth: layoutContext.singlePaneWidth
        )

        XCTAssertEqual(store.worklanes.map(\.id), [WorklaneID("source"), WorklaneID("target")], "the worklane stays")
        XCTAssertEqual(store.worklanes, worklanesBefore, "a refused drop changes nothing")
        XCTAssertEqual(changes, [], "and tells nobody")
        XCTAssertEqual(store.worklanes.flatMap { $0.paneStripState.panes.map(\.id.rawValue) }.filter { $0 == "moving" }.count, 1)
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("source"))
    }

    /// Worklane "source" (active) holds one column per `sourceColumnPaneIDs`
    /// entry; worklane "target" holds one column of `targetColumnPaneIDs`.
    private func makeTransferStore(
        layoutContext: PaneLayoutContext,
        sourceColumnPaneIDs: [String] = ["moving", "staying"],
        targetColumnPaneIDs: [String]
    ) -> WorklaneStore {
        func column(_ id: String, _ paneIDs: [String], width: CGFloat) -> PaneColumnState {
            PaneColumnState(
                id: PaneColumnID(id),
                panes: paneIDs.map { PaneState(id: PaneID($0), title: $0) },
                width: width,
                focusedPaneID: PaneID(paneIDs[0]),
                lastFocusedPaneID: PaneID(paneIDs[0])
            )
        }
        return WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("source"),
                    title: "SOURCE",
                    paneStripState: PaneStripState(
                        columns: sourceColumnPaneIDs.map { column($0, [$0], width: 640) },
                        focusedColumnID: PaneColumnID(sourceColumnPaneIDs[0])
                    )
                ),
                WorklaneState(
                    id: WorklaneID("target"),
                    title: "TARGET",
                    paneStripState: PaneStripState(
                        columns: [column("stack", targetColumnPaneIDs, width: 600)],
                        focusedColumnID: PaneColumnID("stack")
                    )
                ),
            ],
            layoutContext: layoutContext,
            activeWorklaneID: WorklaneID("source")
        )
    }

    func test_duplicatePaneToWorklane_sameWorklane_insertsCopyAtFlatBoundary() throws {
        let layoutContext = PaneLayoutContext(
            displayClass: .largeDisplay,
            preset: .balanced,
            viewportWidth: 1500,
            leadingVisibleInset: 0,
            sizing: .balanced
        )
        let worklaneID = WorklaneID("main")
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: worklaneID,
                    title: nil,
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("left"),
                                panes: [PaneState(id: PaneID("left"), title: "left")],
                                width: 300,
                                focusedPaneID: PaneID("left"),
                                lastFocusedPaneID: PaneID("left")
                            ),
                            PaneColumnState(
                                id: PaneColumnID("right"),
                                panes: [PaneState(id: PaneID("right"), title: "right")],
                                width: 500,
                                focusedPaneID: PaneID("right"),
                                lastFocusedPaneID: PaneID("right")
                            ),
                        ],
                        focusedColumnID: PaneColumnID("left")
                    ),
                    nextPaneNumber: 3
                )
            ],
            layoutContext: layoutContext,
            activeWorklaneID: worklaneID
        )

        store.duplicatePaneToWorklane(
            paneID: PaneID("left"),
            targetWorklaneID: worklaneID,
            atPaneIndex: 1,
            singleColumnWidth: layoutContext.singlePaneWidth
        )

        let columns = try XCTUnwrap(store.activeWorklane?.paneStripState.columns)
        XCTAssertEqual(columns.count, 3)
        XCTAssertEqual(columns[0].panes.map(\.id), [PaneID("left")])
        XCTAssertEqual(columns[2].panes.map(\.id), [PaneID("right")])
        let duplicatedPane = try XCTUnwrap(columns[1].panes.first)
        XCTAssertNotEqual(duplicatedPane.id, PaneID("left"))
        XCTAssertNotEqual(duplicatedPane.id, PaneID("right"))
        XCTAssertEqual(columns[1].width, 300, accuracy: 0.001)
    }

    func test_focus_commands_update_only_active_worklane() {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("api"),
                    title: "API",
                    paneStripState: PaneStripState(
                        panes: [
                            PaneState(id: PaneID("api-logs"), title: "logs"),
                            PaneState(id: PaneID("api-editor"), title: "editor"),
                            PaneState(id: PaneID("api-shell"), title: "shell"),
                        ],
                        focusedPaneID: PaneID("api-editor")
                    ),
                    nextPaneNumber: 1
                ),
                WorklaneState(
                    id: WorklaneID("web"),
                    title: "WEB",
                    paneStripState: PaneStripState(
                        panes: [
                            PaneState(id: PaneID("web-shell"), title: "shell"),
                        ],
                        focusedPaneID: PaneID("web-shell")
                    ),
                    nextPaneNumber: 1
                ),
            ],
            activeWorklaneID: WorklaneID("api")
        )

        store.send(.focusRight)
        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedPane?.title, "shell")

        store.selectWorklane(id: WorklaneID("web"))
        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedPane?.title, "shell")

        store.selectWorklane(id: WorklaneID("api"))
        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedPane?.title, "shell")
    }

    func test_update_metadata_notifies_change_immediately() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        var notificationCount = 0

        store.onChange = { _ in
            notificationCount += 1
        }

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(currentWorkingDirectory: "/tmp/project", gitBranch: "main")
        )

        XCTAssertEqual(notificationCount, 1)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.metadata?.currentWorkingDirectory, "/tmp/project")
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.metadata?.gitBranch, "main")
    }

    func test_apply_local_pane_context_uses_shell_branch_provisionally_and_clears_stale_review_state() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(currentWorkingDirectory: "/tmp/project", gitBranch: "main")
        )
        store.updateGitContext(
            paneID: paneID,
            gitContext: PaneGitContext(
                workingDirectory: "/tmp/project",
                repositoryRoot: "/tmp/project",
                reference: .branch("main")
            )
        )
        store.updateReviewState(
            paneID: paneID,
            reviewState: WorklaneReviewState(
                branch: "main",
                pullRequest: WorklanePullRequestSummary(
                    number: 42,
                    url: URL(string: "https://example.com/pr/42"),
                    state: .open
                ),
                reviewChips: [WorklaneReviewChip(text: "Ready", style: .success)]
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .running,
                paneContext: nil,
                origin: .shell,
                toolName: "claude",
                text: nil,
                artifactKind: .pullRequest,
                artifactLabel: "PR #42",
                artifactURL: URL(string: "https://example.com/pr/42")
            )
        )

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .paneContext,
                state: nil,
                paneContext: PaneShellContext(
                    scope: .local,
                    path: "/tmp/project",
                    home: "/Users/peter",
                    user: "peter",
                    host: "mbp",
                    gitBranch: "feature/review-band"
                ),
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        let auxiliaryState = try XCTUnwrap(store.activeWorklane?.auxiliaryStateByPaneID[paneID])
        XCTAssertEqual(auxiliaryState.metadata?.gitBranch, "main")
        XCTAssertEqual(auxiliaryState.shellContext?.gitBranch, "feature/review-band")
        XCTAssertNil(auxiliaryState.gitContext)
        XCTAssertNil(auxiliaryState.reviewState)
        XCTAssertNil(auxiliaryState.agentStatus?.artifactLink)
        XCTAssertNil(auxiliaryState.presentation.branch)
        XCTAssertEqual(auxiliaryState.presentation.branchDisplayText, "feature/review-band")
        XCTAssertNil(auxiliaryState.presentation.lookupBranch)
        XCTAssertNil(auxiliaryState.presentation.pullRequest)
        XCTAssertEqual(auxiliaryState.presentation.reviewChips, [])
        XCTAssertEqual(auxiliaryState.presentation.contextText, "feature/review-band · /tmp/project")
    }

    func test_updating_canonical_git_context_branch_clears_branch_derived_state() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(currentWorkingDirectory: "/tmp/project", gitBranch: "main")
        )
        store.updateGitContext(
            paneID: paneID,
            gitContext: PaneGitContext(
                workingDirectory: "/tmp/project",
                repositoryRoot: "/tmp/project",
                reference: .branch("main")
            )
        )
        store.updateReviewState(
            paneID: paneID,
            reviewState: WorklaneReviewState(
                branch: "main",
                pullRequest: WorklanePullRequestSummary(
                    number: 42,
                    url: URL(string: "https://example.com/pr/42"),
                    state: .open
                ),
                reviewChips: [WorklaneReviewChip(text: "Ready", style: .success)]
            )
        )
        store.updateGitContext(
            paneID: paneID,
            gitContext: PaneGitContext(
                workingDirectory: "/tmp/project",
                repositoryRoot: "/tmp/project",
                reference: .branch("feature/review-band")
            )
        )

        XCTAssertNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.reviewState)
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.branch,
            "feature/review-band"
        )
    }

    func test_default_worklane_shell_session_contains_agent_identity_environment() throws {
        let store = WorklaneStore()
        let worklane = try XCTUnwrap(store.activeWorklane)
        let pane = try XCTUnwrap(worklane.paneStripState.focusedPane)

        let request = pane.sessionRequest

        XCTAssertTrue(worklane.id.rawValue.hasPrefix("wl_"))
        XCTAssertTrue(pane.id.rawValue.hasPrefix("pn_"))
        XCTAssertTrue((request.environmentVariables["ZENTTY_WINDOW_ID"] ?? "").hasPrefix("wd_"))
        XCTAssertEqual(request.environmentVariables["ZENTTY_WORKLANE_ID"], worklane.id.rawValue)
        XCTAssertEqual(request.environmentVariables["ZENTTY_PANE_ID"], pane.id.rawValue)
        XCTAssertFalse((request.environmentVariables["ZENTTY_INSTANCE_SOCKET"] ?? "").isEmpty)
        XCTAssertFalse((request.environmentVariables["ZENTTY_PANE_TOKEN"] ?? "").isEmpty)
        XCTAssertFalse((request.environmentVariables["ZENTTY_CLI_BIN"] ?? "").isEmpty)
        if let cliBin = request.environmentVariables["ZENTTY_CLI_BIN"] {
            XCTAssertTrue(cliBin.contains("/Contents/Resources/bin/shared/zentty"))
        }
        XCTAssertNil(request.environmentVariables["ZENTTY_CLAUDE_HOOK_COMMAND"])
        XCTAssertNil(request.environmentVariables["ZENTTY_AGENT_BIN"])
        XCTAssertNil(request.environmentVariables["ZENTTY_AGENT_EVENT_COMMAND"])
        XCTAssertNil(request.environmentVariables["ZENTTY_AGENT_SIGNAL_COMMAND"])
        let allWrapperDirs = request.environmentVariables["ZENTTY_ALL_WRAPPER_BIN_DIRS"] ?? ""
        let path = request.environmentVariables["PATH"] ?? ""
        if !allWrapperDirs.isEmpty {
            for entry in allWrapperDirs.split(separator: ":") {
                XCTAssertTrue(String(entry).contains("/Contents/Resources/bin/"))
            }
        }
        XCTAssertTrue(path.contains("/Contents/Resources/bin/shared"))
        XCTAssertNil(request.environmentVariables["ZENTTY_WRAPPER_BIN_DIR"])
        XCTAssertNil(request.environmentVariables["ZENTTY_WRAPPER_BIN_DIRS"])
        if let shellIntegrationDirectory = request.environmentVariables["ZENTTY_SHELL_INTEGRATION_DIR"] {
            XCTAssertTrue(shellIntegrationDirectory.contains("/Contents/Resources/shell-integration"))
        }
    }

    func test_default_worklane_shell_session_exports_all_wrapper_directories_and_prepends_support_path() throws {
        let store = WorklaneStore(processEnvironment: ["PATH": "/usr/bin:/bin"])

        let request = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPane?.sessionRequest)

        XCTAssertNil(request.environmentVariables["ZENTTY_WRAPPER_BIN_DIR"])
        XCTAssertNil(request.environmentVariables["ZENTTY_WRAPPER_BIN_DIRS"])
        if let allWrapperDirs = request.environmentVariables["ZENTTY_ALL_WRAPPER_BIN_DIRS"] {
            XCTAssertTrue(allWrapperDirs.contains("/Contents/Resources/bin/claude"))
            XCTAssertTrue(allWrapperDirs.contains("/Contents/Resources/bin/codex"))
            XCTAssertTrue(allWrapperDirs.contains("/Contents/Resources/bin/cursor"))
            XCTAssertTrue(allWrapperDirs.contains("/Contents/Resources/bin/opencode"))
        }
        let path = try XCTUnwrap(request.environmentVariables["PATH"])
        XCTAssertTrue(path.contains("/Contents/Resources/bin/shared"))
        XCTAssertTrue(path.hasSuffix(":/usr/bin:/bin"))
    }

    func test_default_worklane_shell_session_overrides_zsh_zdotdir_for_shell_integration() throws {
        let store = WorklaneStore()

        let request = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPane?.sessionRequest)

        if let zdotdir = request.environmentVariables["ZDOTDIR"] {
            XCTAssertTrue(zdotdir.contains("/Contents/Resources/shell-integration"))
            XCTAssertNotNil(request.environmentVariables["ZENTTY_SHELL_INTEGRATION"])
        } else {
            XCTAssertNil(request.environmentVariables["ZENTTY_SHELL_INTEGRATION"])
        }
    }

    func test_default_worklane_shell_session_sets_initial_working_directory_environment() throws {
        let store = WorklaneStore()

        let request = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPane?.sessionRequest)

        XCTAssertEqual(request.environmentVariables["ZENTTY_INITIAL_WORKING_DIRECTORY"], NSHomeDirectory())
    }

    func test_split_after_local_pane_sets_initial_working_directory_environment() throws {
        let store = WorklaneStore()
        let shellPaneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: shellPaneID,
                signalKind: .paneContext,
                state: nil,
                paneContext: PaneShellContext(
                    scope: .local,
                    path: "/tmp/local-project",
                    home: "/Users/peter",
                    user: "peter",
                    host: "mbp"
                ),
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.send(.splitAfterFocusedPane)

        let request = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPane?.sessionRequest)
        XCTAssertEqual(request.environmentVariables["ZENTTY_INITIAL_WORKING_DIRECTORY"], "/tmp/local-project")
    }

    func test_shell_prompt_idle_preserves_restored_last_activity_until_command_starts() throws {
        let paneID = PaneID("pane-main")
        let worklaneID = WorklaneID("worklane-main")
        let worklane = WorklaneState(
            id: worklaneID,
            title: nil,
            paneStripState: PaneStripState(
                panes: [PaneState(id: paneID, title: "shell")],
                focusedPaneID: paneID
            ),
            auxiliaryStateByPaneID: [
                paneID: PaneAuxiliaryState(
                    presentation: PanePresentationState(
                        cwd: NSHomeDirectory(),
                        lastActivityTitle: "cmatrix -C cyan"
                    )
                )
            ]
        )
        let store = WorklaneStore(worklanes: [worklane])

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: worklaneID,
                paneID: paneID,
                signalKind: .shellState,
                state: nil,
                shellActivityState: .promptIdle,
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.lastActivityTitle,
            "cmatrix -C cyan"
        )

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: worklaneID,
                paneID: paneID,
                signalKind: .shellState,
                state: nil,
                shellActivityState: .commandRunning,
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.lastActivityTitle)
    }

    func test_shell_command_running_captures_last_run_command_and_consumes_restored_rerun() throws {
        let paneID = PaneID("pane-main")
        let worklaneID = WorklaneID("worklane-main")
        let worklane = WorklaneState(
            id: worklaneID,
            title: nil,
            paneStripState: PaneStripState(
                panes: [PaneState(id: paneID, title: "shell")],
                focusedPaneID: paneID
            ),
            auxiliaryStateByPaneID: [
                paneID: PaneAuxiliaryState(
                    raw: PaneRawState(
                        restoredRerunnableCommand: "pnpm start:staging"
                    ),
                    presentation: PanePresentationState(
                        cwd: NSHomeDirectory(),
                        lastActivityTitle: "pnpm start:staging"
                    )
                )
            ]
        )
        let store = WorklaneStore(worklanes: [worklane])
        let command = "pnpm start:staging\nnpm run smoke"

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: worklaneID,
                paneID: paneID,
                signalKind: .shellState,
                state: nil,
                shellActivityState: .commandRunning,
                shellCommand: command,
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        let auxiliary = try XCTUnwrap(store.activeWorklane?.auxiliaryStateByPaneID[paneID])
        XCTAssertEqual(auxiliary.raw.lastRunCommand, command)
        XCTAssertNil(auxiliary.raw.restoredRerunnableCommand)
        XCTAssertNil(auxiliary.presentation.lastActivityTitle)
        XCTAssertTrue(auxiliary.hasCommandHistory)
    }

    func test_shell_prompt_idle_preserves_restored_rerun_command() throws {
        let paneID = PaneID("pane-main")
        let worklaneID = WorklaneID("worklane-main")
        let worklane = WorklaneState(
            id: worklaneID,
            title: nil,
            paneStripState: PaneStripState(
                panes: [PaneState(id: paneID, title: "shell")],
                focusedPaneID: paneID
            ),
            auxiliaryStateByPaneID: [
                paneID: PaneAuxiliaryState(
                    raw: PaneRawState(restoredRerunnableCommand: "pnpm start:staging"),
                    presentation: PanePresentationState(cwd: NSHomeDirectory())
                )
            ]
        )
        let store = WorklaneStore(worklanes: [worklane])

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: worklaneID,
                paneID: paneID,
                signalKind: .shellState,
                state: nil,
                shellActivityState: .promptIdle,
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.restoredRerunnableCommand,
            "pnpm start:staging"
        )
    }

    func test_restoredRerunnableCommand_requires_prompt_idle_pane() throws {
        let paneID = PaneID("pane-main")
        let worklaneID = WorklaneID("worklane-main")
        let worklane = WorklaneState(
            id: worklaneID,
            title: nil,
            paneStripState: PaneStripState(
                panes: [PaneState(id: paneID, title: "shell")],
                focusedPaneID: paneID
            ),
            auxiliaryStateByPaneID: [
                paneID: PaneAuxiliaryState(
                    raw: PaneRawState(
                        shellActivityState: .commandRunning,
                        restoredRerunnableCommand: "pnpm start:staging"
                    )
                )
            ]
        )
        let store = WorklaneStore(worklanes: [worklane])

        XCTAssertNil(store.restoredRerunnableCommand(for: paneID))

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: worklaneID,
                paneID: paneID,
                signalKind: .shellState,
                state: nil,
                shellActivityState: .promptIdle,
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(store.restoredRerunnableCommand(for: paneID), "pnpm start:staging")
    }

    func test_consumeRestoredRerunnableCommand_clears_oneShotCommand() throws {
        let paneID = PaneID("pane-main")
        let worklane = WorklaneState(
            id: WorklaneID("worklane-main"),
            title: nil,
            paneStripState: PaneStripState(
                panes: [PaneState(id: paneID, title: "shell")],
                focusedPaneID: paneID
            ),
            auxiliaryStateByPaneID: [
                paneID: PaneAuxiliaryState(
                    raw: PaneRawState(
                        shellActivityState: .promptIdle,
                        restoredRerunnableCommand: "pnpm start:staging"
                    )
                )
            ]
        )
        let store = WorklaneStore(worklanes: [worklane])

        store.consumeRestoredRerunnableCommand(for: paneID)

        XCTAssertNil(store.restoredRerunnableCommand(for: paneID))
        XCTAssertNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.restoredRerunnableCommand)
    }

    func test_split_after_ignores_agent_working_directory_and_uses_terminal_cwd() throws {
        let store = WorklaneStore()
        let shellPaneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: shellPaneID,
                signalKind: .paneContext,
                state: nil,
                paneContext: PaneShellContext(
                    scope: .local,
                    path: NSHomeDirectory(),
                    home: NSHomeDirectory(),
                    user: "peter",
                    host: "mbp"
                ),
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.updateMetadata(
            paneID: shellPaneID,
            metadata: TerminalMetadata(
                title: "zsh",
                currentWorkingDirectory: NSHomeDirectory(),
                processName: "zsh",
                gitBranch: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: shellPaneID,
                signalKind: .shellState,
                state: nil,
                shellActivityState: .commandRunning,
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: shellPaneID,
                signalKind: .lifecycle,
                state: .idle,
                origin: .compatibility,
                toolName: "Codex",
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil,
                agentWorkingDirectory: "/tmp/project"
            )
        )

        store.send(.splitAfterFocusedPane)

        let request = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPane?.sessionRequest)
        XCTAssertEqual(request.workingDirectory, NSHomeDirectory())
        XCTAssertEqual(request.environmentVariables["ZENTTY_INITIAL_WORKING_DIRECTORY"], NSHomeDirectory())
    }

    func test_split_after_remote_pane_does_not_set_initial_working_directory_environment() throws {
        let store = WorklaneStore()
        let shellPaneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: shellPaneID,
                signalKind: .paneContext,
                state: nil,
                paneContext: PaneShellContext(
                    scope: .remote,
                    path: "/srv/remote-project",
                    home: "/home/peter",
                    user: "peter",
                    host: "prod-box"
                ),
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.send(.splitAfterFocusedPane)

        let request = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPane?.sessionRequest)
        XCTAssertNil(request.environmentVariables["ZENTTY_INITIAL_WORKING_DIRECTORY"])
        XCTAssertEqual(request.inheritFromPaneID, shellPaneID)
    }

    func test_split_after_remote_pane_seeds_remote_shell_context_for_child() throws {
        let store = WorklaneStore()
        let shellPaneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: shellPaneID,
                signalKind: .paneContext,
                state: nil,
                paneContext: PaneShellContext(
                    scope: .remote,
                    path: "/srv/remote-project",
                    home: "/home/peter",
                    user: "peter",
                    host: "prod-box",
                    gitBranch: "main"
                ),
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.send(.splitAfterFocusedPane)

        let childPaneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        let childAuxiliaryState = try XCTUnwrap(store.activeWorklane?.auxiliaryStateByPaneID[childPaneID])
        let childShellContext = try XCTUnwrap(childAuxiliaryState.shellContext)

        XCTAssertEqual(childShellContext.scope, .remote)
        XCTAssertEqual(childShellContext.path, "/srv/remote-project")
        XCTAssertEqual(childShellContext.home, "/home/peter")
        XCTAssertEqual(childShellContext.user, "peter")
        XCTAssertEqual(childShellContext.host, "prod-box")
        XCTAssertEqual(childShellContext.gitBranch, "main")
    }

    func test_second_split_from_remote_child_keeps_remote_inheritance_chain() throws {
        let store = WorklaneStore()
        let rootPaneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: rootPaneID,
                signalKind: .paneContext,
                state: nil,
                paneContext: PaneShellContext(
                    scope: .remote,
                    path: "/srv/remote-project",
                    home: "/home/peter",
                    user: "peter",
                    host: "prod-box"
                ),
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.send(.splitAfterFocusedPane)

        let firstChildPaneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        let firstChildRequest = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPane?.sessionRequest)
        XCTAssertEqual(firstChildRequest.inheritFromPaneID, rootPaneID)

        store.send(.splitAfterFocusedPane)

        let secondChildPaneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        let secondChildRequest = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPane?.sessionRequest)
        let secondChildShellContext = try XCTUnwrap(store.activeWorklane?.auxiliaryStateByPaneID[secondChildPaneID]?.shellContext)

        XCTAssertEqual(secondChildRequest.inheritFromPaneID, firstChildPaneID)
        XCTAssertNil(secondChildRequest.environmentVariables["ZENTTY_INITIAL_WORKING_DIRECTORY"])
        XCTAssertEqual(secondChildShellContext.scope, .remote)
        XCTAssertEqual(secondChildShellContext.path, "/srv/remote-project")
    }

    func test_command_finished_does_not_promote_title_only_agent_to_unresolved_stop() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Claude Code",
                currentWorkingDirectory: "/tmp/project",
                processName: "claude",
                gitBranch: "main"
            )
        )

        store.handleTerminalEvent(
            paneID: paneID,
            event: .commandFinished(exitCode: 1, durationNanoseconds: 500_000_000)
        )

        XCTAssertNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus)
    }

    func test_command_finished_promotes_explicit_running_agent_to_unresolved_stop() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Claude Code",
                currentWorkingDirectory: "/tmp/project",
                processName: "claude",
                gitBranch: "main"
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .running,
                toolName: "Claude Code",
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.handleTerminalEvent(
            paneID: paneID,
            event: .commandFinished(exitCode: 1, durationNanoseconds: 500_000_000)
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .unresolvedStop)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.tool, .claudeCode)
    }

    func test_command_finished_does_not_promote_running_agent_with_live_pid_to_unresolved_stop() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        let livePID = ProcessInfo.processInfo.processIdentifier

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .running,
                toolName: "Codex",
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Codex",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .pid,
                state: nil,
                pid: livePID,
                pidEvent: .attach,
                origin: .explicitAPI,
                toolName: "Codex",
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.handleTerminalEvent(
            paneID: paneID,
            event: .commandFinished(exitCode: 0, durationNanoseconds: 500_000_000)
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .running)
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.trackedPID,
            livePID
        )
    }

    func test_restarting_codex_twice_in_same_pane_keeps_sidebar_status_visible() throws {
        let store = WorklaneStore()
        let worklaneID = try XCTUnwrap(store.activeWorklane?.id)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        func startCodex(sessionID: String, pid: Int32) {
            store.applyAgentStatusPayload(
                AgentStatusPayload(
                    worklaneID: worklaneID,
                    paneID: paneID,
                    signalKind: .pid,
                    state: nil,
                    pid: pid,
                    pidEvent: .attach,
                    origin: .explicitHook,
                    toolName: "Codex",
                    text: nil,
                    sessionID: sessionID,
                    artifactKind: nil,
                    artifactLabel: nil,
                    artifactURL: nil
                )
            )
            store.applyAgentStatusPayload(
                AgentStatusPayload(
                    worklaneID: worklaneID,
                    paneID: paneID,
                    state: .running,
                    origin: .explicitHook,
                    toolName: "Codex",
                    text: nil,
                    confidence: .explicit,
                    sessionID: sessionID,
                    artifactKind: nil,
                    artifactLabel: nil,
                    artifactURL: nil
                )
            )
        }

        func finishCodex() {
            store.handleTerminalEvent(
                paneID: paneID,
                event: .commandFinished(exitCode: 0, durationNanoseconds: 500_000_000)
            )
        }

        startCodex(sessionID: "codex-1", pid: 2_000_001)
        finishCodex()
        startCodex(sessionID: "codex-2", pid: 2_000_002)
        finishCodex()
        startCodex(sessionID: "codex-3", pid: 2_000_003)

        let summary = WorklaneSidebarSummaryBuilder.summary(
            for: try XCTUnwrap(store.activeWorklane),
            isActive: true
        )
        let row = try XCTUnwrap(summary.paneRows.first)
        XCTAssertEqual(row.attentionState, WorklaneAttentionState.running)
        XCTAssertEqual(row.statusText, "Running")
        XCTAssertEqual(row.isWorking, true)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.sessionID, "codex-3")
    }

    func test_restarting_interactive_codex_twice_keeps_title_status_in_sidebar() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        func updateTitle(_ title: String, processName: String) {
            store.updateMetadata(
                paneID: paneID,
                metadata: TerminalMetadata(
                    title: title,
                    currentWorkingDirectory: "/tmp/project",
                    processName: processName,
                    gitBranch: "main"
                )
            )
        }

        updateTitle("Working ⠋ zentty", processName: "zsh")
        updateTitle("Ready | zentty", processName: "zsh")
        updateTitle("zsh", processName: "zsh")
        updateTitle("Working ⠋ zentty", processName: "zsh")
        updateTitle("Ready | zentty", processName: "zsh")
        updateTitle("zsh", processName: "zsh")
        updateTitle("Ready | zentty", processName: "zsh")

        let summary = WorklaneSidebarSummaryBuilder.summary(
            for: try XCTUnwrap(store.activeWorklane),
            isActive: true
        )
        let row = try XCTUnwrap(summary.paneRows.first)
        XCTAssertEqual(row.primaryText, "Ready | zentty")
        XCTAssertEqual(row.statusText, "Idle")
    }

    func test_progress_report_event_stores_and_removes_terminal_progress() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        let report = TerminalProgressReport(state: .indeterminate, progress: nil)

        store.handleTerminalEvent(
            paneID: paneID,
            event: .progressReport(report)
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.terminalProgress, report)

        store.handleTerminalEvent(
            paneID: paneID,
            event: .progressReport(TerminalProgressReport(state: .remove, progress: nil))
        )

        XCTAssertNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.terminalProgress)
    }

    func test_progress_report_activity_clears_blocked_agent_state_into_running() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Claude Code",
                currentWorkingDirectory: "/tmp/project",
                processName: "claude",
                gitBranch: "main"
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .needsInput,
                origin: .explicitHook,
                toolName: "Claude Code",
                text: "Ship this?\n[Yes] [No]",
                interactionKind: .decision,
                confidence: .explicit,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.handleTerminalEvent(
            paneID: paneID,
            event: .progressReport(TerminalProgressReport(state: .indeterminate, progress: nil))
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .running)
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.interactionKind,
            .some(.none)
        )
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Running")
    }

    func test_submit_input_event_clears_blocked_claude_state_into_running() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Claude Code",
                currentWorkingDirectory: "/tmp/project",
                processName: "claude",
                gitBranch: "main"
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .needsInput,
                origin: .explicitHook,
                toolName: "Claude Code",
                text: "Ship this?\n[Yes] [No]",
                interactionKind: .decision,
                confidence: .explicit,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.handleTerminalEvent(
            paneID: paneID,
            event: .userSubmittedInput
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .running)
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.interactionKind,
            .some(.none)
        )
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Running")
    }

    func test_desktop_notification_event_surfaces_generic_needs_input_for_codex() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Codex",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        store.handleTerminalEvent(
            paneID: paneID,
            event: .desktopNotification(
                TerminalDesktopNotification(title: "Codex", body: "Waiting for your input")
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .needsInput)
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.interactionKind,
            .some(.genericInput)
        )
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Needs input")
    }

    func test_desktop_notification_event_promotes_running_codex_session_to_needs_input() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .running,
                origin: .explicitHook,
                toolName: "Codex",
                text: nil,
                confidence: .explicit,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.handleTerminalEvent(
            paneID: paneID,
            event: .desktopNotification(
                TerminalDesktopNotification(title: "Codex", body: "Waiting for your input")
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .needsInput)
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.interactionKind,
            .some(.genericInput)
        )
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.sessionID, "session-1")
    }

    func test_user_edited_input_does_not_resume_blocked_needs_input_state() throws {
        // Regression: typing a letter inside a TUI-native agent like pi
        // must NOT flip a "Needs decision"/"Needs input" status to Running.
        // Only an actual submit (Enter) should resume the blocked state.
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Pi",
                currentWorkingDirectory: "/tmp/project",
                processName: "pi",
                gitBranch: "main"
            )
        )
        store.handleTerminalEvent(
            paneID: paneID,
            event: .desktopNotification(
                TerminalDesktopNotification(title: "Pi", body: "Waiting for your input")
            )
        )
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .needsInput)

        store.handleTerminalEvent(paneID: paneID, event: .userEditedInput)

        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state,
            .needsInput,
            "Typing alone must not clear the needsInput state."
        )
    }

    func test_codex_user_edited_input_does_not_resume_explicit_idle_session() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        let worklaneID = try XCTUnwrap(store.activeWorklane?.id)

        store.applyAgentStatusPayload(AgentStatusPayload(
            worklaneID: worklaneID,
            paneID: paneID,
            signalKind: .lifecycle,
            state: .running,
            origin: .explicitHook,
            toolName: "Codex",
            text: nil,
            confidence: .explicit,
            sessionID: "codex-session",
            artifactKind: nil,
            artifactLabel: nil,
            artifactURL: nil
        ))
        store.applyAgentStatusPayload(AgentStatusPayload(
            worklaneID: worklaneID,
            paneID: paneID,
            signalKind: .lifecycle,
            state: .idle,
            origin: .explicitHook,
            toolName: "Codex",
            text: nil,
            confidence: .explicit,
            sessionID: "codex-session",
            artifactKind: nil,
            artifactLabel: nil,
            artifactURL: nil
        ))

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .idle)

        store.handleTerminalEvent(paneID: paneID, event: .userEditedInput)

        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state,
            .idle,
            "Typing into Codex input must not revive a completed explicit session as Running."
        )
        XCTAssertNotEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Running")
    }

    func test_user_submitted_input_resumes_blocked_needs_input_state() throws {
        // Companion to the edited-input test: Enter/submit IS the correct
        // signal to flip needsInput → running, so the existing resume path
        // must keep working.
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Pi",
                currentWorkingDirectory: "/tmp/project",
                processName: "pi",
                gitBranch: "main"
            )
        )
        store.handleTerminalEvent(
            paneID: paneID,
            event: .desktopNotification(
                TerminalDesktopNotification(title: "Pi", body: "Waiting for your input")
            )
        )
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .needsInput)

        store.handleTerminalEvent(paneID: paneID, event: .userSubmittedInput)

        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state,
            .running,
            "Submitting input must resume the blocked agent state."
        )
    }

    func test_codex_user_submitted_input_immediately_after_action_required_stays_needs_input() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        let worklaneID = try XCTUnwrap(store.activeWorklane?.id)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: worklaneID,
                paneID: paneID,
                state: .running,
                origin: .explicitHook,
                toolName: "Codex",
                text: nil,
                confidence: .explicit,
                sessionID: "codex-question",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: worklaneID,
                paneID: paneID,
                state: .needsInput,
                origin: .explicitHook,
                toolName: "Codex",
                text: "Codex needs your input",
                interactionKind: .genericInput,
                confidence: .explicit,
                sessionID: "codex-question",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.handleTerminalEvent(paneID: paneID, event: .userSubmittedInput)

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .needsInput)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Needs input")
    }

    func test_ready_codex_title_clears_desktop_notification_generic_needs_input_in_sidebar() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Codex",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        store.handleTerminalEvent(
            paneID: paneID,
            event: .desktopNotification(
                TerminalDesktopNotification(title: "Codex", body: "Waiting for your input")
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Needs input")

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Ready | zentty",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .idle)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Agent ready")
        XCTAssertTrue(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)

        let worklane = try XCTUnwrap(store.activeWorklane)
        let summary = WorklaneSidebarSummaryBuilder.summary(for: worklane, isActive: true)
        XCTAssertEqual(summary.statusText, nil)
        XCTAssertEqual(summary.paneRows.first?.primaryText, "Ready | zentty")
        XCTAssertEqual(summary.paneRows.first?.statusText, "Agent ready")
        XCTAssertNotEqual(summary.paneRows.first?.statusText, "Needs input")
    }

    func test_desktop_notification_event_classifies_codex_approval_request_as_requires_approval() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Codex",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        store.handleTerminalEvent(
            paneID: paneID,
            event: .desktopNotification(
                TerminalDesktopNotification(title: "Codex", body: "Approval requested: npm publish")
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .needsInput)
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.interactionKind,
            .some(.approval)
        )
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText,
            "Requires approval"
        )
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.text,
            "Approval requested: npm publish"
        )
    }

    func test_desktop_notification_event_ignores_codex_auto_approval_review_lifecycle_copy() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Codex",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        store.handleTerminalEvent(
            paneID: paneID,
            event: .desktopNotification(
                TerminalDesktopNotification(
                    title: "Codex",
                    body: "Automatic approval review denied the requested action."
                )
            )
        )

        XCTAssertNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus)
    }

    func test_desktop_notification_event_can_recognize_codex_from_notification_title_without_metadata() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.handleTerminalEvent(
            paneID: paneID,
            event: .desktopNotification(
                TerminalDesktopNotification(title: "Codex", body: "Approval requested: npm publish")
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.tool, .codex)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .needsInput)
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.interactionKind,
            .some(.approval)
        )
    }

    func test_desktop_notification_event_can_recognize_codex_from_working_title_without_process_name() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Working ⠋ zentty",
                currentWorkingDirectory: "/tmp/project",
                processName: nil,
                gitBranch: "main"
            )
        )

        store.handleTerminalEvent(
            paneID: paneID,
            event: .desktopNotification(
                TerminalDesktopNotification(title: nil, body: "Question requested: Next Step")
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.tool, .codex)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .needsInput)
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.interactionKind,
            .some(.decision)
        )
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText,
            "Needs decision"
        )
    }

    func test_desktop_notification_event_classifies_codex_question_request_as_decision() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Codex",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        store.handleTerminalEvent(
            paneID: paneID,
            event: .desktopNotification(
                TerminalDesktopNotification(
                    title: "Codex",
                    body: "Question requested: Choose deployment target"
                )
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .needsInput)
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.interactionKind,
            .some(.decision)
        )
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText,
            "Needs decision"
        )
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.text,
            "Question requested: Choose deployment target"
        )
    }

    func test_desktop_notification_event_classifies_natural_language_codex_question_with_options_as_decision() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Codex",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        store.handleTerminalEvent(
            paneID: paneID,
            event: .desktopNotification(
                TerminalDesktopNotification(
                    title: "Codex",
                    body: "What should I ask you about?\n[Code] [Product] [Random]"
                )
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .needsInput)
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.interactionKind,
            .some(.decision)
        )
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText,
            "Needs decision"
        )
    }

    func test_desktop_notification_event_classifies_codex_plan_mode_prompt_as_approval() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Codex",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        store.handleTerminalEvent(
            paneID: paneID,
            event: .desktopNotification(
                TerminalDesktopNotification(
                    title: "Codex",
                    body: "Plan mode prompt: Implement this plan?"
                )
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .needsInput)
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.interactionKind,
            .some(.approval)
        )
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText,
            "Requires approval"
        )
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.text,
            "Plan mode prompt: Implement this plan?"
        )
    }

    func test_submit_input_event_clears_blocked_codex_state_into_running() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        let worklaneID = try XCTUnwrap(store.activeWorklane?.id)

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Codex",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: worklaneID,
                paneID: paneID,
                signalKind: .lifecycle,
                state: .needsInput,
                origin: .heuristic,
                toolName: "Codex",
                text: "Waiting for your input",
                interactionKind: .genericInput,
                confidence: .strong,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        let worklaneIndex = try XCTUnwrap(store.worklanes.firstIndex { $0.id == worklaneID })
        store.worklanes[worklaneIndex].auxiliaryStateByPaneID[paneID]?.agentStatus?.updatedAt =
            Date(timeIntervalSinceNow: -1)
        store.handleTerminalEvent(
            paneID: paneID,
            event: .userSubmittedInput
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .running)
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.interactionKind,
            .some(.none)
        )
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.sessionID, "session-1")
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Running")
    }

    func test_running_codex_title_clears_stale_generic_needs_input_into_running() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Waiting for your input",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .needsInput)
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.interactionKind,
            .some(.genericInput)
        )

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Working ⠋ zentty",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .running)
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.interactionKind,
            .some(.none)
        )
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Running")
    }

    func test_running_codex_title_does_not_override_active_codex_question_state() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Codex",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .needsInput,
                origin: .explicitHook,
                toolName: "Codex",
                text: "What should Codex do next?",
                interactionKind: .question,
                confidence: .explicit,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Working ⠋ Follow up on the question",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .needsInput)
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.interactionKind,
            .some(.question)
        )
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText,
            "Needs decision"
        )
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.rememberedTitle,
            "Follow up on the question"
        )
    }

    func test_ready_codex_title_after_inferred_running_surfaces_agent_ready() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Working ⠋ zentty",
                currentWorkingDirectory: "/tmp/project",
                processName: nil,
                gitBranch: "main"
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Running")

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Ready | zentty",
                currentWorkingDirectory: "/tmp/project",
                processName: nil,
                gitBranch: "main"
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Agent ready")
        XCTAssertTrue(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.isReady == true)
        XCTAssertTrue(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)
    }

    func test_ready_codex_title_after_meaningful_intermediate_title_surfaces_agent_ready() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Working ⠋ zentty",
                currentWorkingDirectory: "/tmp/project",
                processName: nil,
                gitBranch: "main"
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Running")

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Implemented the Pane Layout fix",
                currentWorkingDirectory: "/tmp/project",
                processName: nil,
                gitBranch: "main"
            )
        )

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Ready | zentty",
                currentWorkingDirectory: "/tmp/project",
                processName: nil,
                gitBranch: "main"
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Agent ready")
        XCTAssertTrue(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.isReady == true)
        XCTAssertTrue(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)
    }

    func test_submit_input_event_promotes_title_forced_idle_codex_session_back_into_running() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Working ⠋ Investigate lifecycle transitions",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .running,
                origin: .explicitAPI,
                toolName: "Codex",
                text: nil,
                interactionKind: .none,
                confidence: .explicit,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Ready | zentty",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )
        // Natural completion: codex-notify agent-turn-complete re-promotes
        // to ready after the title-based interrupt suppression cleared it.
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .idle,
                origin: .explicitAPI,
                toolName: "Codex",
                text: nil,
                lifecycleEvent: .update,
                interactionKind: .none,
                confidence: .explicit,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .idle)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Idle")
        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.isReady == true)
        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)

        store.handleTerminalEvent(
            paneID: paneID,
            event: .userSubmittedInput
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .running)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Running")
        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)
    }

    func test_starting_different_tool_clears_stale_ready_status() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Working ⠋ Investigate lifecycle transitions",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )
        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Ready | zentty",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )
        // Natural completion via codex-notify re-promotes to ready after the
        // title-based interrupt suppression.
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .idle,
                origin: .explicitAPI,
                toolName: "Codex",
                text: nil,
                lifecycleEvent: .update,
                interactionKind: .none,
                confidence: .explicit,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Agent ready")
        XCTAssertTrue(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .starting,
                origin: .explicitHook,
                toolName: "Claude Code",
                text: nil,
                confidence: .explicit,
                sessionID: "claude-session",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)
        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.isReady == true)
    }

    func test_submit_input_event_promotes_starting_codex_session_into_running() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Starting ⠋ zentty",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .starting,
                origin: .explicitAPI,
                toolName: "Codex",
                text: nil,
                interactionKind: .none,
                confidence: .explicit,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.handleTerminalEvent(
            paneID: paneID,
            event: .userSubmittedInput
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .running)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Running")
    }

    func test_ready_codex_title_after_running_keeps_explicit_session_idle_without_ready() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Working ⠋ Investigate lifecycle transitions",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .running,
                origin: .explicitAPI,
                toolName: "Codex",
                text: nil,
                interactionKind: .none,
                confidence: .explicit,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Ready | zentty",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )
        // Natural completion: codex-notify agent-turn-complete confirms the
        // title-based idle transition was not an interrupt and re-promotes
        // to ready status.
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .idle,
                origin: .explicitAPI,
                toolName: "Codex",
                text: nil,
                lifecycleEvent: .update,
                interactionKind: .none,
                confidence: .explicit,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Idle")
        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.isReady == true)
        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .idle)
    }

    func test_ready_codex_title_after_explicit_running_stays_idle_and_ignores_immediate_running_tick() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Working ⠋ Investigate lifecycle transitions",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .running,
                origin: .explicitAPI,
                toolName: "Codex",
                text: nil,
                interactionKind: .none,
                confidence: .explicit,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Ready | zentty",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .idle)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Idle")
        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.isReady == true)
        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Working ⠋ zentty",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .idle)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Idle")
    }

    func test_working_codex_title_promotes_explicit_session_to_running() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Codex",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .pid,
                state: nil,
                pid: 4242,
                pidEvent: .attach,
                origin: .explicitAPI,
                toolName: "Codex",
                text: nil,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .starting,
                origin: .explicitAPI,
                toolName: "Codex",
                text: nil,
                interactionKind: .none,
                confidence: .explicit,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Working ⠋ Demo",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .running)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Running")
    }

    func test_existing_working_codex_title_promotes_new_explicit_starting_session_to_running() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Working ⠋ Demo",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .pid,
                state: nil,
                pid: 4242,
                pidEvent: .attach,
                origin: .explicitAPI,
                toolName: "Codex",
                text: nil,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .running)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Running")
    }

    func test_cold_ready_codex_title_does_not_surface_agent_ready() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Ready | zentty",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.isReady == true)
        XCTAssertNotEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Agent ready")
        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)
    }

    func test_codex_startup_ready_sequence_does_not_surface_agent_ready() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        for title in [
            "codex",
            "Ready | zentty",
            "Starting ⠹ zentty",
            "Ready | zentty"
        ] {
            store.updateMetadata(
                paneID: paneID,
                metadata: TerminalMetadata(
                    title: title,
                    currentWorkingDirectory: "/tmp/project",
                    processName: "codex",
                    gitBranch: "main"
                )
            )
        }

        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.isReady == true)
        XCTAssertNotEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Agent ready")
        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)
    }

    func test_stale_codex_idle_status_plus_startup_ready_title_does_not_surface_agent_ready() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        var worklane = try XCTUnwrap(store.activeWorklane)
        worklane.auxiliaryStateByPaneID[paneID, default: PaneAuxiliaryState()].agentStatus =
            PaneAgentStatus(
                tool: .codex,
                state: .idle,
                text: nil,
                artifactLink: nil,
                updatedAt: Date(),
                source: .explicit,
                origin: .explicitHook,
                confidence: .explicit,
                hasObservedRunning: true,
                sessionID: "stale-session"
            )
        store.activeWorklane = worklane

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Ready | zentty",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.isReady == true)
        XCTAssertNotEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Agent ready")
        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)
    }

    func test_codex_completion_notification_before_current_run_does_not_surface_agent_ready() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Ready | zentty",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        store.handleTerminalEvent(
            paneID: paneID,
            event: .desktopNotification(
                TerminalDesktopNotification(title: "Codex", body: "Agent ready")
            )
        )

        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.isReady == true)
        XCTAssertNotEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Agent ready")
        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)
    }

    func test_codex_title_completion_survives_ready_status_debounce() throws {
        let scheduler = ManualReadyStatusScheduler()
        let store = WorklaneStore(
            readyStatusDebounceInterval: 1,
            readyStatusScheduler: scheduler.schedule
        )
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Working ⠋ zentty",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )
        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Ready | zentty",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)
        XCTAssertTrue(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.wantsReadyStatus == true)

        scheduler.runLatest()

        XCTAssertTrue(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Agent ready")
    }

    func test_presentation_running_survives_explicit_idle_as_ready() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        let worklaneID = try XCTUnwrap(store.activeWorklane?.id)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: worklaneID,
                paneID: paneID,
                state: .starting,
                origin: .explicitHook,
                toolName: "Hermes",
                text: nil,
                sessionID: "hermes-session",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        // Hermes presents running from its title alone; no running hook lands.
        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "⏳ grok-4.3 · 19.9K/1M · 2%",
                currentWorkingDirectory: "/tmp/project",
                processName: "hermes",
                gitBranch: "main"
            )
        )
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .starting)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.runtimePhase, .running)

        // The sweep trusts the reducer, so the observation has to live there.
        store.clearStaleAgentSessions()
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.hasObservedRunning, true)
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentReducerState
                .sessionsByID["hermes-session"]?.hasObservedRunning,
            true
        )

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: worklaneID,
                paneID: paneID,
                state: .idle,
                origin: .explicitHook,
                toolName: "Hermes",
                text: nil,
                sessionID: "hermes-session",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .idle)
        XCTAssertTrue(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.wantsReadyStatus == true)
        XCTAssertTrue(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)
    }

    func test_shell_origin_codex_idle_does_not_display_agent_ready() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        let worklaneID = try XCTUnwrap(store.activeWorklane?.id)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: worklaneID,
                paneID: paneID,
                state: .running,
                origin: .shell,
                toolName: "Codex",
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: worklaneID,
                paneID: paneID,
                state: .idle,
                origin: .shell,
                toolName: "Codex",
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .idle)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Idle")
    }

    func test_shell_ready_clears_stale_transient_agent_ready_status() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        let worklaneID = try XCTUnwrap(store.activeWorklane?.id)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: worklaneID,
                paneID: paneID,
                state: .running,
                origin: .explicitHook,
                toolName: "Codex",
                text: nil,
                confidence: .explicit,
                sessionID: "codex-session",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: worklaneID,
                paneID: paneID,
                state: .idle,
                origin: .explicitHook,
                toolName: "Codex",
                text: nil,
                confidence: .explicit,
                sessionID: "codex-session",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Agent ready")

        store.handleTerminalEvent(paneID: paneID, event: .shellReady)

        XCTAssertNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus)
        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)
        XCTAssertNotEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Agent ready")
    }

    func test_ready_codex_title_does_not_override_active_question_state() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Codex",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .needsInput,
                origin: .explicitAPI,
                toolName: "Codex",
                text: "What should Codex do next?",
                interactionKind: .question,
                confidence: .explicit,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Ready | zentty",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .needsInput)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Needs decision")
        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)
    }

    func test_ready_codex_title_clears_stale_generic_needs_input_and_surfaces_agent_ready() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Working ⠋ zentty",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )
        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Waiting for your input",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .needsInput)
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.interactionKind,
            .some(.genericInput)
        )

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Ready | zentty",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .idle)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Agent ready")
        XCTAssertTrue(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.isReady == true)
        XCTAssertNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.interactionLabel)
    }

    func test_waiting_codex_title_clears_stale_ready_without_surfacing_needs_input() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Working ⠋ zentty",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )
        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Ready | zentty",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Agent ready")
        XCTAssertTrue(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Waiting · zentty main",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        XCTAssertNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.runtimePhase, .idle)
        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.isReady == true)
        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)
    }

    func test_waiting_codex_title_does_not_override_running_session_with_needs_input() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .running,
                origin: .explicitHook,
                toolName: "Codex",
                text: nil,
                confidence: .explicit,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Waiting · zentty main",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .running)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.runtimePhase, .running)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Running")
    }

    func test_waiting_for_your_input_codex_title_still_surfaces_needs_input() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Waiting for your input",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .needsInput)
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.interactionKind,
            .some(.genericInput)
        )
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Needs input")
    }

    func test_codex_main_needs_input_title_promotes_running_session_to_needs_input() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .running,
                origin: .explicitHook,
                toolName: "Codex",
                text: nil,
                confidence: .explicit,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "main needs input",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .needsInput)
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.interactionKind,
            .some(.genericInput)
        )
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.runtimePhase, .needsInput)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Needs input")
    }

    func test_codex_main_needs_approval_title_does_not_promote_running_session_without_permission_hook() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .running,
                origin: .explicitHook,
                toolName: "Codex",
                text: nil,
                confidence: .explicit,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "main needs approval",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .running)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.interactionKind, .some(.none))
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.runtimePhase, .running)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Running")
    }

    func test_interrupted_codex_run_does_not_surface_ready_and_new_claude_start_stays_starting() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .running,
                origin: .explicitHook,
                toolName: "Codex",
                text: nil,
                confidence: .explicit,
                sessionID: "codex-session",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .idle,
                origin: .explicitHook,
                toolName: "Codex",
                text: nil,
                lifecycleEvent: .stopCandidate,
                confidence: .explicit,
                sessionID: "codex-session",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .running)
        XCTAssertNotEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Agent ready")
        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .starting,
                origin: .explicitHook,
                toolName: "Claude Code",
                text: nil,
                confidence: .explicit,
                sessionID: "claude-session",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .shellState,
                state: nil,
                shellActivityState: .commandRunning,
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.tool, .claudeCode)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .starting)
        XCTAssertNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText)
        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)
    }

    func test_claude_code_escape_interrupt_transitions_running_to_idle_via_glyph_title() throws {
        // Pressing Escape in Claude Code interrupts the agent but does NOT
        // fire a Stop hook. The only observable signal is the title flipping
        // from a spinner glyph ("⠂ subject") back to the idle indicator
        // ("✳ subject"). Zentty must drive the session from .running to .idle
        // purely from that title change, after a short grace window so a
        // following PermissionRequest can win.
        let scheduler = ManualReadyStatusScheduler()
        var now = Date(timeIntervalSince1970: 100)
        let store = WorklaneStore(
            readyStatusDebounceInterval: 0,
            currentDateProvider: { now },
            readyStatusScheduler: scheduler.schedule
        )
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .running,
                origin: .explicitHook,
                toolName: "Claude Code",
                text: nil,
                confidence: .explicit,
                sessionID: "claude-session",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "⠂ Deep ocean fish story",
                currentWorkingDirectory: "/tmp/project",
                processName: "claude",
                gitBranch: "main"
            )
        )

        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state,
            .running
        )

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "✳ Deep ocean fish story",
                currentWorkingDirectory: "/tmp/project",
                processName: "claude",
                gitBranch: "main"
            )
        )

        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state,
            .running
        )
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.runtimePhase,
            .running
        )

        now = now.addingTimeInterval(PaneAgentReducerState.stopGraceWindow + 0.1)
        scheduler.runLatest()

        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state,
            .idle
        )
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.runtimePhase,
            .idle
        )
        // A user interrupt is not a natural completion — the pane must NOT
        // be promoted to "Agent ready".
        XCTAssertFalse(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true
        )
        XCTAssertFalse(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.wantsReadyStatus == true
        )
        XCTAssertNotEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText,
            "Agent ready"
        )
    }

    func test_claude_code_natural_stop_hook_still_surfaces_agent_ready() throws {
        // Regression guard: the interrupt suppression must NOT strip the
        // "Agent ready" label when Claude Code completes naturally via the
        // Stop hook path.
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "⠂ Deep ocean fish story",
                currentWorkingDirectory: "/tmp/project",
                processName: "claude",
                gitBranch: "main"
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .running,
                origin: .explicitHook,
                toolName: "Claude Code",
                text: nil,
                confidence: .explicit,
                sessionID: "claude-session",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .idle,
                origin: .explicitHook,
                toolName: "Claude Code",
                text: nil,
                confidence: .explicit,
                sessionID: "claude-session",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state,
            .idle
        )
        XCTAssertTrue(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true
        )
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText,
            "Agent ready"
        )
    }

    func test_codex_escape_interrupt_transitions_running_to_idle_without_agent_ready() throws {
        // Pressing Esc twice in Codex interrupts the run but does NOT fire
        // an `agent-turn-complete` notify. The only observable signal is the
        // title flipping from "Working ⠋ project" back to "Ready | project".
        // Zentty must drive the pane to .idle without surfacing "Agent
        // ready" — that label is reserved for natural completions.
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .running,
                origin: .explicitHook,
                toolName: "Codex",
                text: nil,
                confidence: .explicit,
                sessionID: "codex-session",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Working ⠋ project",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state,
            .running
        )

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Ready | project",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state,
            .idle
        )
        XCTAssertFalse(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true
        )
        XCTAssertFalse(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.wantsReadyStatus == true
        )
        XCTAssertNotEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText,
            "Agent ready"
        )
    }

    func test_codex_running_title_with_task_progress_surfaces_progress_status() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Working ⠋ project | Tasks 2/5",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state,
            .running
        )
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.taskProgress,
            PaneAgentTaskProgress(doneCount: 2, totalCount: 5)
        )
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText,
            "Running (2/5)"
        )
    }

    func test_codex_ready_title_with_task_progress_surfaces_idle_progress_without_ready() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .running,
                origin: .explicitHook,
                toolName: "Codex",
                text: nil,
                confidence: .explicit,
                sessionID: "codex-session",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Ready | project | Tasks 2/5",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state,
            .idle
        )
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.taskProgress,
            PaneAgentTaskProgress(doneCount: 2, totalCount: 5)
        )
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText,
            "Idle (2/5)"
        )
        XCTAssertFalse(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.isReady == true
        )
    }

    func test_codex_ready_title_uses_recent_stored_notification_to_surface_needs_input() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.handleTerminalEvent(
            paneID: paneID,
            event: .desktopNotification(
                TerminalDesktopNotification(
                    title: "Attention",
                    body: "Question requested: Choose environment"
                )
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .running,
                origin: .explicitHook,
                toolName: "Codex",
                text: nil,
                confidence: .explicit,
                sessionID: "codex-session",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Ready | project",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state,
            .needsInput
        )
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.interactionKind,
            .decision
        )
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText,
            "Needs decision"
        )
    }

    func test_codex_natural_completion_notify_first_then_title_surfaces_agent_ready() throws {
        // Race where codex-notify `agent-turn-complete` arrives before the
        // terminal title flips to "Ready | …". The notify payload is
        // authoritative for natural completion and must surface "Agent
        // ready"; the later title flip must not clobber it.
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .running,
                origin: .explicitHook,
                toolName: "Codex",
                text: nil,
                confidence: .explicit,
                sessionID: "codex-session",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Working ⠋ project",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .idle,
                origin: .explicitAPI,
                toolName: "Codex",
                text: nil,
                lifecycleEvent: .update,
                interactionKind: .none,
                confidence: .explicit,
                sessionID: "codex-session",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Ready | project",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state,
            .idle
        )
        XCTAssertTrue(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true
        )
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText,
            "Agent ready"
        )
    }

    func test_codex_natural_completion_title_first_then_notify_stays_idle_after_interrupt_suppression() throws {
        // Race: the Codex terminal title flips to "Ready | …" before the
        // codex-notify `agent-turn-complete` event arrives. The title path
        // applies interrupt suppression (it can't tell interrupt from
        // completion at the title level), so the later notify payload does
        // NOT re-promote to ready — Codex title + notify together are not
        // reliable enough to distinguish the two, and a false "Agent ready"
        // after Esc is worse than a false "Idle" after completion.
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .running,
                origin: .explicitHook,
                toolName: "Codex",
                text: nil,
                confidence: .explicit,
                sessionID: "codex-session",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Working ⠋ project",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )
        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Ready | project",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        XCTAssertFalse(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true,
            "title-first path must suppress ready as a user-interrupt guard"
        )

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .idle,
                origin: .explicitAPI,
                toolName: "Codex",
                text: nil,
                lifecycleEvent: .update,
                interactionKind: .none,
                confidence: .explicit,
                sessionID: "codex-session",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertFalse(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true,
            "late explicitAPI idle must not re-promote after interrupt suppression"
        )
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText,
            "Idle"
        )
    }

    func test_kimi_control_c_interrupt_transitions_running_session_to_idle_without_ready() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .running,
                origin: .explicitHook,
                toolName: "Kimi",
                text: nil,
                confidence: .explicit,
                sessionID: "kimi-session",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .running)

        store.handleTerminalEvent(
            paneID: paneID,
            event: .userInterrupted
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .idle)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Idle")
        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.isReady == true)
        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)
    }

    func test_codex_control_c_interrupt_clears_running_session_without_ready() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        let worklaneID = try XCTUnwrap(store.activeWorklane?.id)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: worklaneID,
                paneID: paneID,
                signalKind: .lifecycle,
                state: .running,
                origin: .explicitHook,
                toolName: "Codex",
                text: nil,
                confidence: .explicit,
                sessionID: "codex-session",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .running)

        store.handleTerminalEvent(paneID: paneID, event: .userInterrupted)

        XCTAssertNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus)
        XCTAssertNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText)
        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.isReady == true)
        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)
    }

    func test_codex_control_c_interrupt_clears_visible_status() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        let worklaneID = try XCTUnwrap(store.activeWorklane?.id)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: worklaneID,
                paneID: paneID,
                signalKind: .lifecycle,
                state: .running,
                origin: .explicitHook,
                toolName: "Codex",
                text: nil,
                confidence: .explicit,
                sessionID: "codex-session",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.handleTerminalEvent(paneID: paneID, event: .userInterrupted)

        XCTAssertNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus)
        XCTAssertNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText)
        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)
    }

    func test_codex_control_c_suppresses_late_idle_and_running_title_signals() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        let worklaneID = try XCTUnwrap(store.activeWorklane?.id)

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Working | zentty",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: worklaneID,
                paneID: paneID,
                signalKind: .lifecycle,
                state: .running,
                origin: .explicitHook,
                toolName: "Codex",
                text: nil,
                confidence: .explicit,
                sessionID: "codex-session",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.handleTerminalEvent(paneID: paneID, event: .userInterrupted)
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: worklaneID,
                paneID: paneID,
                signalKind: .lifecycle,
                state: .idle,
                origin: .explicitHook,
                toolName: "Codex",
                text: nil,
                confidence: .explicit,
                sessionID: "codex-session",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Working | zentty",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        XCTAssertNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus)
        XCTAssertNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText)
        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)
    }

    func test_codex_control_c_clears_sticky_agent_ready_status() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        let worklaneID = try XCTUnwrap(store.activeWorklane?.id)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: worklaneID,
                paneID: paneID,
                signalKind: .lifecycle,
                state: .running,
                origin: .explicitHook,
                toolName: "Codex",
                text: nil,
                confidence: .explicit,
                sessionID: "codex-session",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: worklaneID,
                paneID: paneID,
                signalKind: .lifecycle,
                state: .idle,
                origin: .explicitHook,
                toolName: "Codex",
                text: nil,
                confidence: .explicit,
                sessionID: "codex-session",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Agent ready")
        XCTAssertTrue(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)

        store.handleTerminalEvent(paneID: paneID, event: .userInterrupted)

        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)
        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.isReady == true)
        XCTAssertNotEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Agent ready")
    }

    func test_waiting_codex_title_preserves_specific_blocked_prompt_copy() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .needsInput,
                origin: .explicitAPI,
                toolName: "Codex",
                text: "Plan mode prompt: Implement this plan?",
                interactionKind: .approval,
                confidence: .explicit,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Waiting · zentty main",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Requires approval")
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.interactionKind, .approval)
    }

    func test_completion_notification_phrase_agent_turn_complete_without_current_run_evidence_does_not_surface_agent_ready() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Codex",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        store.handleTerminalEvent(
            paneID: paneID,
            event: .desktopNotification(
                TerminalDesktopNotification(title: "Codex", body: "Agent turn complete")
            )
        )

        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText,
            "Codex: Agent turn complete"
        )
        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)
    }

    func test_completion_notification_phrase_session_complete_surfaces_agent_ready_for_gemini() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Gemini",
                currentWorkingDirectory: "/tmp/project",
                processName: "gemini",
                gitBranch: "main"
            )
        )

        store.handleTerminalEvent(
            paneID: paneID,
            event: .desktopNotification(
                TerminalDesktopNotification(title: "Gemini", body: "Session complete")
            )
        )

        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText,
            "Agent ready"
        )
        XCTAssertTrue(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)
    }

    func test_completion_notification_phrase_session_complete_does_not_surface_agent_ready_for_non_gemini_panes() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Shell",
                currentWorkingDirectory: "/tmp/project",
                processName: "bash",
                gitBranch: "main"
            )
        )

        store.handleTerminalEvent(
            paneID: paneID,
            event: .desktopNotification(
                TerminalDesktopNotification(title: "Backup", body: "Session complete")
            )
        )

        XCTAssertNotEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText,
            "Agent ready"
        )
        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)
    }

    func test_desktop_notification_event_ignores_non_actionable_copy_for_codex() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Codex",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        store.handleTerminalEvent(
            paneID: paneID,
            event: .desktopNotification(
                TerminalDesktopNotification(title: "Codex", body: "Turn complete")
            )
        )

        XCTAssertNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus)
    }

    func test_session_scoped_idle_signal_retires_running_codex_session() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .running,
                origin: .explicitHook,
                toolName: "Codex",
                text: nil,
                confidence: .explicit,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        let idleCommand = try AgentSignalCommand.parse(
            arguments: [
                "agent-signal",
                "lifecycle",
                "idle",
                "--origin", "explicit-api",
                "--tool", "Codex",
                "--session-id", "session-1",
            ],
            environment: [
                "ZENTTY_WORKLANE_ID": "worklane-main",
                "ZENTTY_PANE_ID": paneID.rawValue,
            ]
        )
        store.applyAgentStatusPayload(idleCommand.payload)

        let status = store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus
        XCTAssertEqual(status?.state, .idle)
        XCTAssertEqual(status?.sessionID, "session-1")
        XCTAssertTrue(status?.hasObservedRunning ?? false)
    }

    func test_command_finished_clears_active_terminal_progress() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.handleTerminalEvent(
            paneID: paneID,
            event: .progressReport(TerminalProgressReport(state: .set, progress: 40))
        )

        XCTAssertNotNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.terminalProgress)

        store.handleTerminalEvent(
            paneID: paneID,
            event: .commandFinished(exitCode: 0, durationNanoseconds: 250_000_000)
        )

        XCTAssertNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.terminalProgress)
    }

    func test_metadata_update_to_non_agent_title_clears_inferred_attention_state() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Claude Code",
                currentWorkingDirectory: "/tmp/project",
                processName: "claude",
                gitBranch: "main"
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .running,
                toolName: "Claude Code",
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.handleTerminalEvent(
            paneID: paneID,
            event: .commandFinished(exitCode: 1, durationNanoseconds: 500_000_000)
        )

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "peter@host:/tmp/project",
                currentWorkingDirectory: "/tmp/project",
                processName: "zsh",
                gitBranch: "main"
            )
        )

        XCTAssertNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus)
    }

    func test_explicit_running_replaces_prior_attention_state() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .needsInput,
                toolName: "Claude Code",
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .running,
                toolName: "Claude Code",
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .running)
    }

    func test_prompt_idle_alone_does_not_create_attention_state() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .shellState,
                state: nil,
                shellActivityState: .promptIdle,
                origin: .shell,
                toolName: "Claude Code",
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus)
    }

    func test_prompt_idle_retires_running_claude_session_into_idle() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .running,
                origin: .explicitHook,
                toolName: "Claude Code",
                text: nil,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .shellState,
                state: nil,
                shellActivityState: .promptIdle,
                origin: .shell,
                toolName: "Claude Code",
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .idle)
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText,
            "Agent ready"
        )
    }

    func test_idle_transition_surfaces_agent_ready_after_running_agent_completes() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .running,
                origin: .explicitHook,
                toolName: "Codex",
                text: nil,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .idle,
                origin: .explicitAPI,
                toolName: "Codex",
                text: nil,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .idle)
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText,
            "Agent ready"
        )
    }

    @MainActor
    func test_idle_transition_waits_before_surfacing_agent_ready() throws {
        let scheduler = ManualReadyStatusScheduler()
        let store = WorklaneStore(
            readyStatusScheduler: { interval, operation in
                scheduler.schedule(interval: interval, operation: operation)
            }
        )
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .running,
                origin: .explicitHook,
                toolName: "Codex",
                text: nil,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .idle,
                origin: .explicitAPI,
                toolName: "Codex",
                text: nil,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .idle)
        XCTAssertNotEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText,
            "Agent ready"
        )
        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)

        scheduler.runLatest()

        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText,
            "Agent ready"
        )
        XCTAssertTrue(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)
    }

    @MainActor
    func test_work_resuming_within_ready_window_suppresses_agent_ready() throws {
        let scheduler = ManualReadyStatusScheduler()
        let store = WorklaneStore(
            readyStatusScheduler: { interval, operation in
                scheduler.schedule(interval: interval, operation: operation)
            }
        )
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .running,
                origin: .explicitHook,
                toolName: "Codex",
                text: nil,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .idle,
                origin: .explicitAPI,
                toolName: "Codex",
                text: nil,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .running,
                origin: .explicitHook,
                toolName: "Codex",
                text: nil,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        scheduler.runLatest()

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .running)
        XCTAssertNotEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText,
            "Agent ready"
        )
        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)
    }

    func test_opencode_idle_transition_surfaces_agent_ready_after_running_session_completes() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .pid,
                state: nil,
                pid: 4242,
                pidEvent: .attach,
                origin: .explicitAPI,
                toolName: "OpenCode",
                text: nil,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .running,
                origin: .explicitHook,
                toolName: "OpenCode",
                text: nil,
                confidence: .explicit,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .idle,
                origin: .explicitHook,
                toolName: "OpenCode",
                text: nil,
                confidence: .explicit,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .idle)
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText,
            "Agent ready"
        )
        XCTAssertTrue(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)
    }

    func test_opencode_idle_after_prelaunch_keeps_idle_progress_visible() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .pid,
                state: nil,
                pid: 4242,
                pidEvent: .attach,
                origin: .explicitHook,
                toolName: "OpenCode",
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .starting,
                origin: .explicitHook,
                toolName: "OpenCode",
                text: nil,
                confidence: .explicit,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .running,
                origin: .explicitHook,
                toolName: "OpenCode",
                text: nil,
                confidence: .explicit,
                sessionID: "session-1",
                taskProgress: PaneAgentTaskProgress(doneCount: 1, totalCount: 3),
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .idle,
                origin: .explicitHook,
                toolName: "OpenCode",
                text: nil,
                confidence: .explicit,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        let presentation = try XCTUnwrap(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation)
        XCTAssertEqual(presentation.runtimePhase, .idle)
        XCTAssertEqual(presentation.statusText, "Idle (1/3)")
        XCTAssertEqual(presentation.taskProgress, PaneAgentTaskProgress(doneCount: 1, totalCount: 3))

        let worklane = try XCTUnwrap(store.activeWorklane)
        let summary = WorklaneSidebarSummaryBuilder.summary(for: worklane, isActive: false)
        let paneRow = try XCTUnwrap(summary.paneRows.first)
        XCTAssertEqual(paneRow.statusText, "Idle")
        XCTAssertEqual(paneRow.taskProgress, PaneAgentTaskProgress(doneCount: 1, totalCount: 3))
        XCTAssertFalse(paneRow.isWorking)
    }

    func test_opencode_command_finished_after_idle_clears_progress_context() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        let exitedPID = Int32.max

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .pid,
                state: nil,
                pid: exitedPID,
                pidEvent: .attach,
                origin: .explicitHook,
                toolName: "OpenCode",
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .starting,
                origin: .explicitHook,
                toolName: "OpenCode",
                text: nil,
                confidence: .explicit,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .running,
                origin: .explicitHook,
                toolName: "OpenCode",
                text: nil,
                confidence: .explicit,
                sessionID: "session-1",
                taskProgress: PaneAgentTaskProgress(doneCount: 1, totalCount: 3),
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .idle,
                origin: .explicitHook,
                toolName: "OpenCode",
                text: nil,
                confidence: .explicit,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.handleTerminalEvent(
            paneID: paneID,
            event: .commandFinished(exitCode: 0, durationNanoseconds: 500_000_000)
        )

        let auxiliaryState = store.activeWorklane?.auxiliaryStateByPaneID[paneID]
        XCTAssertNil(auxiliaryState?.agentStatus)
        XCTAssertNil(auxiliaryState?.presentation.taskProgress)

        let worklane = try XCTUnwrap(store.activeWorklane)
        let summary = WorklaneSidebarSummaryBuilder.summary(for: worklane, isActive: false)
        let paneRow = try XCTUnwrap(summary.paneRows.first)
        XCTAssertNil(paneRow.taskProgress)
        XCTAssertFalse(paneRow.isWorking)
    }

    func test_focusing_completed_agent_pane_clears_agent_ready_back_to_idle() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .running,
                origin: .explicitHook,
                toolName: "Codex",
                text: nil,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .idle,
                origin: .explicitAPI,
                toolName: "Codex",
                text: nil,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText,
            "Agent ready"
        )

        store.focusPane(id: paneID)

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Idle")
    }

    func test_refocusing_already_focused_pane_without_ready_state_is_noop() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }

        store.focusPane(id: paneID)

        XCTAssertTrue(changes.isEmpty)
    }

    func test_user_input_after_completion_promotes_explicit_ready_codex_session_back_to_running() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .running,
                origin: .explicitHook,
                toolName: "Codex",
                text: nil,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .idle,
                origin: .explicitAPI,
                toolName: "Codex",
                text: nil,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText,
            "Agent ready"
        )

        store.handleTerminalEvent(
            paneID: paneID,
            event: .userSubmittedInput
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .running)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Running")
        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)
    }

    func test_progress_report_after_completion_does_not_clear_agent_ready_without_new_running_state() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .running,
                origin: .explicitHook,
                toolName: "OpenCode",
                text: nil,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .idle,
                origin: .explicitHook,
                toolName: "OpenCode",
                text: nil,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText,
            "Agent ready"
        )

        store.handleTerminalEvent(
            paneID: paneID,
            event: .progressReport(TerminalProgressReport(state: .indeterminate, progress: nil))
        )

        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText,
            "Agent ready"
        )
        XCTAssertTrue(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)
    }

    func test_idle_codex_signal_does_not_downgrade_active_approval_state() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .needsInput,
                origin: .explicitAPI,
                toolName: "Codex",
                text: "Approval requested: edit Sources/App.swift",
                interactionKind: .approval,
                confidence: .explicit,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .idle,
                origin: .explicitAPI,
                toolName: "Codex",
                text: nil,
                confidence: .explicit,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .needsInput)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.interactionKind, .approval)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Requires approval")
        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)
    }

    func test_progress_report_does_not_clear_explicit_kimi_approval_state() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .needsInput,
                origin: .explicitHook,
                toolName: "Kimi",
                text: "StrReplaceFile is requesting approval to edit file:",
                interactionKind: .approval,
                confidence: .explicit,
                sessionID: "kimi-session",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.handleTerminalEvent(
            paneID: paneID,
            event: .progressReport(TerminalProgressReport(state: .indeterminate, progress: nil))
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .needsInput)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.interactionKind, .approval)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Requires approval")
    }

    func test_shell_command_running_does_not_clear_explicit_kimi_approval_state() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .needsInput,
                origin: .explicitHook,
                toolName: "Kimi",
                text: "StrReplaceFile is requesting approval to edit file:",
                interactionKind: .approval,
                confidence: .explicit,
                sessionID: "kimi-session",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .shellState,
                state: nil,
                shellActivityState: .commandRunning,
                origin: .shell,
                toolName: "Kimi",
                text: nil,
                sessionID: "kimi-session",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .needsInput)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.interactionKind, .approval)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Requires approval")
    }

    func test_user_submitted_input_resumes_explicit_kimi_approval_state() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .lifecycle,
                state: .needsInput,
                origin: .explicitHook,
                toolName: "Kimi",
                text: "StrReplaceFile is requesting approval to edit file:",
                interactionKind: .approval,
                confidence: .explicit,
                sessionID: "kimi-session",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.handleTerminalEvent(paneID: paneID, event: .userSubmittedInput)

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .running)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Running")
    }

    func test_shell_command_running_alone_does_not_create_running_agent_status() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .shellState,
                state: nil,
                shellActivityState: .commandRunning,
                origin: .shell,
                toolName: "Claude Code",
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus)
    }

    func test_pid_attach_alone_creates_non_visible_starting_agent_status() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .pid,
                state: nil,
                pid: 4242,
                pidEvent: .attach,
                origin: .explicitAPI,
                toolName: "Codex",
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        let status = try XCTUnwrap(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus)
        XCTAssertEqual(status.state, .starting)
        XCTAssertEqual(status.tool, .codex)
        XCTAssertEqual(status.trackedPID, 4242)
        XCTAssertFalse(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.isWorking ?? true)
    }

    func test_command_finished_does_not_promote_starting_agent_to_unresolved_stop() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .pid,
                state: nil,
                pid: 4242,
                pidEvent: .attach,
                origin: .explicitAPI,
                toolName: "Codex",
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.handleTerminalEvent(
            paneID: paneID,
            event: .commandFinished(exitCode: 1, durationNanoseconds: 250_000_000)
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .starting)
    }

    func test_update_review_state_stores_and_clears_review_state_for_a_pane() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        let reviewState = WorklaneReviewState(
            branch: "feature/review-band",
            pullRequest: WorklanePullRequestSummary(
                number: 128,
                url: URL(string: "https://example.com/pr/128"),
                state: .draft
            ),
            reviewChips: [WorklaneReviewChip(text: "Draft", style: .info)]
        )

        store.updateReviewState(paneID: paneID, reviewState: reviewState)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.reviewState, reviewState)

        store.updateReviewState(paneID: paneID, reviewState: nil)
        XCTAssertNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.reviewState)
    }

    func test_update_review_resolution_updates_review_state_with_single_notification() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        var notificationCount = 0

        store.updateGitContext(
            paneID: paneID,
            gitContext: PaneGitContext(
                workingDirectory: "/tmp/review-band",
                repositoryRoot: "/tmp/review-band",
                reference: .branch("feature/review-band")
            )
        )

        store.onChange = { _ in
            notificationCount += 1
        }

        let resolution = WorklaneReviewResolution(
            reviewState: WorklaneReviewState(
                branch: "feature/review-band",
                pullRequest: WorklanePullRequestSummary(
                    number: 128,
                    url: URL(string: "https://example.com/pr/128"),
                    state: .draft
                ),
                reviewChips: [WorklaneReviewChip(text: "Draft", style: .info)]
            )
        )

        store.updateReviewResolution(paneID: paneID, resolution: resolution)

        XCTAssertEqual(notificationCount, 1)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.reviewState, resolution.reviewState)

        store.updateReviewResolution(
            paneID: paneID,
            resolution: WorklaneReviewResolution(reviewState: nil)
        )

        XCTAssertEqual(notificationCount, 2)
        XCTAssertNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.reviewState)
    }

    func test_update_review_resolution_preserves_existing_state_on_transient_empty_refresh() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        let existingResolution = WorklaneReviewResolution(
            reviewState: WorklaneReviewState(
                branch: "feature/review-band",
                pullRequest: WorklanePullRequestSummary(
                    number: 128,
                    url: URL(string: "https://example.com/pr/128"),
                    state: .draft
                ),
                reviewChips: [WorklaneReviewChip(text: "Draft", style: .info)]
            )
        )
        store.updateReviewResolution(paneID: paneID, resolution: existingResolution)

        var notificationCount = 0
        store.onChange = { _ in
            notificationCount += 1
        }

        store.updateReviewResolution(
            paneID: paneID,
            resolution: WorklaneReviewResolution(
                reviewState: nil,
                updatePolicy: .preserveExistingOnEmpty
            )
        )

        XCTAssertEqual(notificationCount, 0)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.reviewState, existingResolution.reviewState)
    }

    func test_repeated_progress_report_with_same_state_does_not_notify_again() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        var auxiliaryStateUpdateCount = 0

        let subscription = store.subscribe { change in
            guard case .auxiliaryStateUpdated(_, let changedPaneID, _) = change, changedPaneID == paneID else {
                return
            }
            auxiliaryStateUpdateCount += 1
        }
        addTeardownBlock {
            store.unsubscribe(subscription)
        }

        let report = TerminalProgressReport(state: .set, progress: 40)
        store.handleTerminalEvent(paneID: paneID, event: .progressReport(report))
        auxiliaryStateUpdateCount = 0

        store.handleTerminalEvent(paneID: paneID, event: .progressReport(report))

        XCTAssertEqual(auxiliaryStateUpdateCount, 0)
    }

    func test_local_pane_context_for_focused_pane_notifies_canvas_and_open_with_impacts() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        var recordedImpacts: [WorklaneAuxiliaryInvalidation] = []

        let subscription = store.subscribe { change in
            guard case .auxiliaryStateUpdated(_, let changedPaneID, let impacts) = change, changedPaneID == paneID else {
                return
            }
            recordedImpacts.append(impacts)
        }
        addTeardownBlock {
            store.unsubscribe(subscription)
        }

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .paneContext,
                state: nil,
                paneContext: PaneShellContext(
                    scope: .local,
                    path: "/tmp/local-project",
                    home: "/Users/peter",
                    user: "peter",
                    host: "mbp"
                ),
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        let impacts = try XCTUnwrap(recordedImpacts.last)
        XCTAssertTrue(impacts.contains(.canvas))
        XCTAssertTrue(impacts.contains(.openWith))
    }

    func test_updating_git_context_notifies_sidebar_header_and_review_refresh_impacts() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "zsh",
                currentWorkingDirectory: "/tmp/project",
                processName: "zsh",
                gitBranch: nil
            )
        )

        var recordedImpacts: [WorklaneAuxiliaryInvalidation] = []
        let subscription = store.subscribe { change in
            guard case .auxiliaryStateUpdated(_, let changedPaneID, let impacts) = change, changedPaneID == paneID else {
                return
            }
            recordedImpacts.append(impacts)
        }
        addTeardownBlock {
            store.unsubscribe(subscription)
        }

        store.updateGitContext(
            paneID: paneID,
            gitContext: PaneGitContext(
                workingDirectory: "/tmp/project",
                repositoryRoot: "/tmp/project",
                reference: .branch("main")
            )
        )

        let impacts = try XCTUnwrap(recordedImpacts.last)
        XCTAssertTrue(impacts.contains(.sidebar))
        XCTAssertTrue(impacts.contains(.header))
        XCTAssertTrue(impacts.contains(.reviewRefresh))
        XCTAssertFalse(impacts.contains(.canvas))
        XCTAssertFalse(impacts.contains(.openWith))
    }

    func test_agent_lifecycle_transition_notifies_review_refresh_for_existing_branch_context() throws {
        let store = WorklaneStore()
        let worklaneID = try XCTUnwrap(store.activeWorklane?.id)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "claude",
                currentWorkingDirectory: "/tmp/project",
                processName: "claude",
                gitBranch: nil
            )
        )
        store.updateGitContext(
            paneID: paneID,
            gitContext: PaneGitContext(
                workingDirectory: "/tmp/project",
                repositoryRoot: "/tmp/project",
                reference: .branch("feature/review-band")
            )
        )

        var recordedImpacts: [WorklaneAuxiliaryInvalidation] = []
        let subscription = store.subscribe { change in
            guard case .auxiliaryStateUpdated(_, let changedPaneID, let impacts) = change,
                  changedPaneID == paneID else {
                return
            }
            recordedImpacts.append(impacts)
        }
        addTeardownBlock {
            store.unsubscribe(subscription)
        }

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: worklaneID,
                paneID: paneID,
                signalKind: .lifecycle,
                state: .starting,
                origin: .explicitHook,
                toolName: "claude",
                text: "Starting",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertTrue(recordedImpacts.contains { $0.contains(.reviewRefresh) })
        recordedImpacts.removeAll()

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: worklaneID,
                paneID: paneID,
                signalKind: .lifecycle,
                state: .running,
                origin: .explicitHook,
                toolName: "claude",
                text: "Working",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: worklaneID,
                paneID: paneID,
                signalKind: .lifecycle,
                state: .idle,
                origin: .explicitHook,
                toolName: "claude",
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertTrue(recordedImpacts.contains { $0.contains(.reviewRefresh) })
    }

    func test_updating_non_focused_pane_metadata_notifies_sidebar_without_header_or_attention() throws {
        let store = WorklaneStore()
        store.send(.splitHorizontally)

        let activeWorklane = try XCTUnwrap(store.activeWorklane)
        let focusedPaneID = try XCTUnwrap(activeWorklane.paneStripState.focusedPaneID)
        let backgroundPaneID = try XCTUnwrap(
            activeWorklane.paneStripState.panes.map(\.id).first(where: { $0 != focusedPaneID })
        )

        var recordedImpacts: [WorklaneAuxiliaryInvalidation] = []
        let subscription = store.subscribe { change in
            guard case .auxiliaryStateUpdated(_, let changedPaneID, let impacts) = change,
                  changedPaneID == backgroundPaneID else {
                return
            }
            recordedImpacts.append(impacts)
        }
        addTeardownBlock {
            store.unsubscribe(subscription)
        }

        store.updateMetadata(
            paneID: backgroundPaneID,
            metadata: TerminalMetadata(
                title: "build logs",
                currentWorkingDirectory: nil,
                processName: "zsh",
                gitBranch: nil
            )
        )

        let impacts = try XCTUnwrap(recordedImpacts.first)
        XCTAssertTrue(impacts.contains(.sidebar))
        XCTAssertFalse(impacts.contains(.header))
        XCTAssertFalse(impacts.contains(.attention))
        XCTAssertFalse(impacts.contains(.canvas))
    }

    func test_clearing_agent_status_keeps_review_state_for_that_pane() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.updateReviewState(
            paneID: paneID,
            reviewState: WorklaneReviewState(
                branch: "feature/review-band",
                pullRequest: WorklanePullRequestSummary(
                    number: 128,
                    url: URL(string: "https://example.com/pr/128"),
                    state: .draft
                ),
                reviewChips: [WorklaneReviewChip(text: "Draft", style: .info)]
            )
        )

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: nil,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertNotNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.reviewState)
    }

    func test_explicit_needs_input_beats_prompt_idle_shell_state() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .needsInput,
                origin: .explicitHook,
                toolName: "Claude Code",
                text: "Allow write?",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .shellState,
                state: nil,
                shellActivityState: .promptIdle,
                origin: .shell,
                toolName: "Claude Code",
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .needsInput)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.interactionState, .awaitingHuman)
    }

    func test_updating_canonical_git_context_clears_branch_derived_review_state_when_branch_changes() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Claude Code",
                currentWorkingDirectory: "/tmp/project",
                processName: "claude",
                gitBranch: "feature/review-band"
            )
        )
        store.updateGitContext(
            paneID: paneID,
            gitContext: PaneGitContext(
                workingDirectory: "/tmp/project",
                repositoryRoot: "/tmp/project",
                reference: .branch("feature/review-band")
            )
        )
        store.updateReviewState(
            paneID: paneID,
            reviewState: WorklaneReviewState(
                branch: "feature/review-band",
                pullRequest: WorklanePullRequestSummary(
                    number: 128,
                    url: URL(string: "https://example.com/pr/128"),
                    state: .draft
                ),
                reviewChips: [WorklaneReviewChip(text: "Draft", style: .info)]
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .running,
                toolName: "Claude Code",
                text: nil,
                artifactKind: .pullRequest,
                artifactLabel: "PR #128",
                artifactURL: URL(string: "https://example.com/pr/128")
            )
        )

        store.updateGitContext(
            paneID: paneID,
            gitContext: PaneGitContext(
                workingDirectory: "/tmp/project",
                repositoryRoot: "/tmp/project",
                reference: .branch("main")
            )
        )

        XCTAssertNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.reviewState)
        XCTAssertNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.artifactLink)
    }

    func test_equal_priority_needs_input_update_does_not_downgrade_specific_waiting_copy() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .needsInput,
                origin: .explicitHook,
                toolName: "Claude Code",
                text: "Claude needs your approval",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .needsInput,
                origin: .explicitHook,
                toolName: "Claude Code",
                text: "Claude needs your attention",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.text, "Claude needs your approval")
    }

    func test_equal_priority_needs_input_update_can_upgrade_generic_waiting_copy() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .needsInput,
                origin: .explicitHook,
                toolName: "Claude Code",
                text: "Claude needs your attention",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .needsInput,
                origin: .explicitHook,
                toolName: "Claude Code",
                text: "Claude needs your approval",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.text, "Claude needs your approval")
    }

    func test_claude_idle_title_before_permission_request_does_not_flash_idle() throws {
        let store = WorklaneStore()
        let worklaneID = try XCTUnwrap(store.activeWorklane?.id)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: worklaneID,
                paneID: paneID,
                state: .running,
                origin: .explicitHook,
                toolName: "Claude Code",
                text: nil,
                confidence: .explicit,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "✳ Create permission probe file",
                currentWorkingDirectory: "/tmp/project",
                processName: "claude",
                gitBranch: "main"
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .running)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.runtimePhase, .running)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Running")

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: worklaneID,
                paneID: paneID,
                state: .needsInput,
                origin: .explicitHook,
                toolName: "Claude Code",
                text: "Claude needs your approval",
                interactionKind: .approval,
                confidence: .explicit,
                sessionID: "session-1",
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .needsInput)
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.interactionKind,
            .some(.approval)
        )
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.runtimePhase, .needsInput)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Requires approval")
    }

    func test_claude_ask_user_question_sequence_stays_needs_decision() throws {
        let store = WorklaneStore()
        let worklaneID = try XCTUnwrap(store.activeWorklane?.id)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        let sessionStore = try ClaudeHookSessionStore()

        let environment = [
            "ZENTTY_WORKLANE_ID": worklaneID.rawValue,
            "ZENTTY_PANE_ID": paneID.rawValue,
        ]

        let sessionStart = try AgentEventBridge.claudeParseInput(
            Data("""
            {
              "hook_event_name":"SessionStart",
              "session_id":"session-1",
              "cwd":"/tmp/project"
            }
            """.utf8)
        )
        let preToolUse = try AgentEventBridge.claudeParseInput(
            Data("""
            {
              "hook_event_name":"PreToolUse",
              "session_id":"session-1",
              "tool_name":"AskUserQuestion",
              "tool_input":{
                "questions":[
                  {
                    "question":"Ship this?",
                    "options":[
                      {"label":"Yes"},
                      {"label":"No"}
                    ]
                  }
                ]
              }
            }
            """.utf8)
        )
        let permissionRequest = try AgentEventBridge.claudeParseInput(
            Data("""
            {
              "hook_event_name":"PermissionRequest",
              "session_id":"session-1",
              "tool_name":"AskUserQuestion"
            }
            """.utf8)
        )
        let notification = try AgentEventBridge.claudeParseInput(
            Data("""
            {
              "hook_event_name":"Notification",
              "session_id":"session-1",
              "notification_type":"permission_prompt",
              "message":"Claude Code needs your attention"
            }
            """.utf8)
        )

        for input in [sessionStart, preToolUse, permissionRequest, notification] {
            let payloads = try AgentEventBridge.claudeMakePayloads(
                from: input,
                environment: environment,
                sessionStore: sessionStore
            )
            for payload in payloads {
                store.applyAgentStatusPayload(payload)
            }
        }

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.interactionKind, .decision)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText, "Needs decision")
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.text,
            "Ship this?\n[Yes] [No]"
        )
    }

    func test_clear_stale_agent_sessions_removes_dead_running_process_status() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 0.1"]
        try process.run()

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .running,
                origin: .explicitAPI,
                toolName: "Codex",
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .pid,
                state: nil,
                pid: process.processIdentifier,
                pidEvent: .attach,
                origin: .explicitAPI,
                toolName: "Codex",
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        process.waitUntilExit()
        store.clearStaleAgentSessions()

        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.state, .unresolvedStop)
    }

    func test_clear_stale_agent_sessions_clears_idle_status_when_pid_is_dead_legacy_path() throws {
        // Exercises the legacy direct-status path in clearStaleAgentSessions
        // (hit when agentReducerState.sessionsByID is empty). Previously a
        // dead-PID + .idle session was preserved with trackedPID nulled,
        // which let "Idle" linger on the sidebar after Grok/Amp exited on
        // Ctrl+C without firing SessionEnd. We now clear the status.
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 0.1"]
        try process.run()
        let deadPID = process.processIdentifier
        process.waitUntilExit()

        var worklane = try XCTUnwrap(store.activeWorklane)
        worklane.auxiliaryStateByPaneID[paneID, default: PaneAuxiliaryState()].agentStatus =
            PaneAgentStatus(
                tool: .grok,
                state: .idle,
                text: nil,
                artifactLink: nil,
                updatedAt: Date(),
                source: .explicit,
                origin: .explicitHook,
                confidence: .explicit,
                trackedPID: deadPID,
                hasObservedRunning: true,
                sessionID: "session-grok"
            )
        store.activeWorklane = worklane

        store.clearStaleAgentSessions()

        XCTAssertNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus)
    }

    func test_clear_stale_agent_sessions_persists_reducer_cleanup_even_when_visible_status_is_unchanged() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        let now = Date()

        var reducerState = PaneAgentReducerState()
        reducerState.sessionsByID["session-running"] = PaneAgentSessionState(
            sessionID: "session-running",
            parentSessionID: nil,
            tool: .claudeCode,
            state: .running,
            text: nil,
            artifactLink: nil,
            updatedAt: now,
            source: .explicit,
            origin: .explicitHook,
            interactionKind: .none,
            confidence: .explicit,
            shellActivityState: .unknown,
            trackedPID: nil,
            hasObservedRunning: true,
            completionCandidateDeadline: nil,
            idleVisibleUntil: nil,
            unresolvedStopVisibleUntil: nil
        )
        reducerState.sessionsByID["session-completed"] = PaneAgentSessionState(
            sessionID: "session-completed",
            parentSessionID: nil,
            tool: .claudeCode,
            state: .idle,
            text: nil,
            artifactLink: nil,
            updatedAt: now.addingTimeInterval(-PaneAgentReducerState.idleVisibilityWindow - 5),
            source: .explicit,
            origin: .explicitHook,
            interactionKind: .none,
            confidence: .explicit,
            shellActivityState: .unknown,
            trackedPID: nil,
            hasObservedRunning: true,
            completionCandidateDeadline: nil,
            idleVisibleUntil: now.addingTimeInterval(-1),
            unresolvedStopVisibleUntil: nil
        )

        var worklane = try XCTUnwrap(store.activeWorklane)
        worklane.auxiliaryStateByPaneID[paneID]?.agentReducerState = reducerState
        worklane.auxiliaryStateByPaneID[paneID]?.agentStatus = reducerState.reducedStatus(now: now)
        store.activeWorklane = worklane

        store.clearStaleAgentSessions()

        let aux = try XCTUnwrap(store.activeWorklane?.auxiliaryStateByPaneID[paneID])
        XCTAssertEqual(aux.agentStatus?.state, .running)
        XCTAssertEqual(aux.agentReducerState.sessionsByID.keys.sorted(), ["session-running"])
    }

    func test_clear_stale_agent_sessions_emits_auxiliary_update_not_worklane_list_changed() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 0.1"]
        try process.run()

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .running,
                origin: .explicitAPI,
                toolName: "Codex",
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .pid,
                state: nil,
                pid: process.processIdentifier,
                pidEvent: .attach,
                origin: .explicitAPI,
                toolName: "Codex",
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        var received: [WorklaneChange] = []
        let subscription = store.subscribe { change in
            received.append(change)
        }
        defer { store.unsubscribe(subscription) }

        process.waitUntilExit()
        store.clearStaleAgentSessions()

        XCTAssertFalse(
            received.contains(where: {
                if case .worklaneListChanged = $0 { return true }
                return false
            })
        )
        XCTAssertTrue(
            received.contains(where: {
                if case .auxiliaryStateUpdated(_, let changedPaneID, _) = $0 {
                    return changedPaneID == paneID
                }
                return false
            })
        )
    }

    func test_clear_stale_agent_sessions_caches_process_liveness_per_pid() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        let pid: Int32 = 42_424
        let now = Date()
        var livenessCalls = 0
        let context = AgentSessionSweepContext(
            processAliveResolver: { checkedPID in
                XCTAssertEqual(checkedPID, pid)
                livenessCalls += 1
                return true
            },
            workingDirectoryResolver: { _ in nil }
        )
        var reducerState = PaneAgentReducerState()
        reducerState.sessionsByID["session-a"] = runningSession(id: "session-a", pid: pid, now: now)
        reducerState.sessionsByID["session-b"] = runningSession(id: "session-b", pid: pid, now: now)
        var worklane = try XCTUnwrap(store.activeWorklane)
        worklane.auxiliaryStateByPaneID[paneID]?.agentReducerState = reducerState
        worklane.auxiliaryStateByPaneID[paneID]?.agentStatus = reducerState.reducedStatus(now: now)
        store.activeWorklane = worklane

        store.clearStaleAgentSessions(sweepContext: context)

        XCTAssertEqual(livenessCalls, 1)
    }

    func test_clear_stale_agent_sessions_caches_working_directory_per_pid() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        let pid: Int32 = 42_425
        let now = Date()
        var cwdCalls = 0
        let context = AgentSessionSweepContext(
            processAliveResolver: { _ in true },
            workingDirectoryResolver: { checkedPID in
                XCTAssertEqual(checkedPID, pid)
                cwdCalls += 1
                return "/tmp/project"
            }
        )
        var reducerState = PaneAgentReducerState()
        reducerState.sessionsByID["session-a"] = runningSession(id: "session-a", pid: pid, now: now)
        var worklane = try XCTUnwrap(store.activeWorklane)
        worklane.auxiliaryStateByPaneID[paneID]?.agentReducerState = reducerState
        worklane.auxiliaryStateByPaneID[paneID]?.agentStatus = reducerState.reducedStatus(now: now)
        store.activeWorklane = worklane

        store.clearStaleAgentSessions(sweepContext: context)
        store.clearStaleAgentSessions(sweepContext: context)

        XCTAssertEqual(cwdCalls, 1)
        XCTAssertEqual(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.agentStatus?.workingDirectory, "/tmp/project")
    }

    private func runningSession(id: String, pid: Int32, now: Date) -> PaneAgentSessionState {
        PaneAgentSessionState(
            sessionID: id,
            parentSessionID: nil,
            tool: .claudeCode,
            state: .running,
            text: nil,
            artifactLink: nil,
            updatedAt: now,
            source: .explicit,
            origin: .explicitHook,
            interactionKind: .none,
            confidence: .explicit,
            shellActivityState: .unknown,
            trackedPID: pid,
            hasObservedRunning: true,
            completionCandidateDeadline: nil,
            idleVisibleUntil: nil,
            unresolvedStopVisibleUntil: nil
        )
    }

    func test_pane_context_signal_stores_local_context_and_formats_home_relative_display() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .paneContext,
                state: nil,
                paneContext: PaneShellContext(
                    scope: .local,
                    path: "/Users/peter/src/zentty",
                    home: "/Users/peter",
                    user: nil,
                    host: nil
                ),
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.shellContext,
            PaneShellContext(
                scope: .local,
                path: "/Users/peter/src/zentty",
                home: "/Users/peter",
                user: nil,
                host: nil
            )
        )
        XCTAssertEqual(store.activeWorklane?.paneBorderContextDisplayByPaneID[paneID]?.text, "~/src/zentty")
    }

    func test_pane_context_local_home_with_user_and_host_shows_identity() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .paneContext,
                state: nil,
                paneContext: PaneShellContext(
                    scope: .local,
                    path: "/Users/peter",
                    home: "/Users/peter",
                    user: "peter",
                    host: "m1-pro-peter"
                ),
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(store.activeWorklane?.paneBorderContextDisplayByPaneID[paneID]?.text, "peter@m1-pro-peter:~")
    }

    func test_pane_context_local_home_with_only_user_shows_user_identity() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .paneContext,
                state: nil,
                paneContext: PaneShellContext(
                    scope: .local,
                    path: "/Users/peter",
                    home: "/Users/peter",
                    user: "peter",
                    host: nil
                ),
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(store.activeWorklane?.paneBorderContextDisplayByPaneID[paneID]?.text, "peter:~")
    }

    func test_pane_context_local_home_without_identity_falls_back_to_tilde() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .paneContext,
                state: nil,
                paneContext: PaneShellContext(
                    scope: .local,
                    path: "/Users/peter",
                    home: "/Users/peter",
                    user: nil,
                    host: nil
                ),
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(store.activeWorklane?.paneBorderContextDisplayByPaneID[paneID]?.text, "~")
    }

    func test_pane_context_local_subdirectory_with_identity_shows_only_path() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .paneContext,
                state: nil,
                paneContext: PaneShellContext(
                    scope: .local,
                    path: "/Users/peter/src/zentty",
                    home: "/Users/peter",
                    user: "peter",
                    host: "m1-pro-peter"
                ),
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(store.activeWorklane?.paneBorderContextDisplayByPaneID[paneID]?.text, "~/src/zentty")
    }

    func test_pane_context_signal_formats_remote_identity_and_path() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .paneContext,
                state: nil,
                paneContext: PaneShellContext(
                    scope: .remote,
                    path: "/home/peter/project",
                    home: "/home/peter",
                    user: "peter",
                    host: "gilfoyle"
                ),
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(
            store.activeWorklane?.paneBorderContextDisplayByPaneID[paneID]?.text,
            "gilfoyle ~/project"
        )
    }

    func test_pane_context_signal_uses_remote_identity_without_path_fallback() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .paneContext,
                state: nil,
                paneContext: PaneShellContext(
                    scope: .remote,
                    path: nil,
                    home: "/home/peter",
                    user: "peter",
                    host: "gilfoyle"
                ),
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertEqual(store.activeWorklane?.paneBorderContextDisplayByPaneID[paneID]?.text, "gilfoyle")
    }

    func test_pane_context_signal_clear_removes_stored_context() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .paneContext,
                state: nil,
                paneContext: PaneShellContext(
                    scope: .local,
                    path: "/Users/peter/src/zentty",
                    home: "/Users/peter",
                    user: nil,
                    host: nil
                ),
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )
        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .paneContext,
                state: nil,
                paneContext: nil,
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        XCTAssertNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.shellContext)
        XCTAssertNil(store.activeWorklane?.paneBorderContextDisplayByPaneID[paneID])
    }

    func test_local_pane_border_shows_inferred_ssh_identity_while_ssh_is_active_and_reverts_on_exit() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .paneContext,
                state: nil,
                paneContext: PaneShellContext(
                    scope: .local,
                    path: "/Users/peter/Development/Personal/zentty",
                    home: "/Users/peter",
                    user: "peter",
                    host: "m1-pro-peter"
                ),
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "ssh peter@ssh.example.test",
                currentWorkingDirectory: "/Users/peter/Development/Personal/zentty",
                processName: "ssh",
                gitBranch: "main"
            )
        )

        XCTAssertEqual(
            store.activeWorklane?.paneBorderContextDisplayByPaneID[paneID]?.text,
            "peter@ssh.example.test"
        )

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "zsh",
                currentWorkingDirectory: "/Users/peter/Development/Personal/zentty",
                processName: "zsh",
                gitBranch: "main"
            )
        )

        XCTAssertEqual(
            store.activeWorklane?.paneBorderContextDisplayByPaneID[paneID]?.text,
            "~/Development/Personal/zentty"
        )
    }

    func test_pane_context_is_removed_when_pane_closes() throws {
        let store = WorklaneStore()
        store.send(.splitAfterFocusedPane)
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                signalKind: .paneContext,
                state: nil,
                paneContext: PaneShellContext(
                    scope: .local,
                    path: "/Users/peter/src/zentty",
                    home: "/Users/peter",
                    user: nil,
                    host: nil
                ),
                origin: .shell,
                toolName: nil,
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.closePane(id: paneID)

        XCTAssertNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.shellContext)
    }

    func test_updating_metadata_clears_branch_derived_review_state_when_terminal_reports_new_working_directory() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "peter@host:~/Development/project-a",
                currentWorkingDirectory: "/Users/peter/Development/project-a",
                processName: "zsh",
                gitBranch: nil
            )
        )
        store.updateReviewState(
            paneID: paneID,
            reviewState: WorklaneReviewState(
                branch: "feature/project-a",
                pullRequest: WorklanePullRequestSummary(
                    number: 128,
                    url: URL(string: "https://example.com/pr/128"),
                    state: .draft
                ),
                reviewChips: [WorklaneReviewChip(text: "Draft", style: .info)]
            )
        )
        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "peter@host:~/Development/project-b",
                currentWorkingDirectory: "/Users/peter/Development/project-b",
                processName: "zsh",
                gitBranch: nil
            )
        )

        XCTAssertNil(store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.reviewState)
    }

    func test_updating_codex_spinner_title_variant_doesNotInvalidateUI() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")
        // Spinner-only title ticks remain stored for state inference but do
        // not repaint sidebar or window chrome labels.
        var sidebarNotified = false
        var headerNotified = false
        let subscription = store.subscribe { change in
            switch change {
            case let .auxiliaryStateUpdated(_, changedPaneID, impacts)
                where changedPaneID == paneID:
                if impacts.contains(.sidebar) { sidebarNotified = true }
                if impacts.contains(.header) { headerNotified = true }
            case let .volatileAgentTitleUpdated(_, changedPaneID)
                where changedPaneID == paneID:
                sidebarNotified = true
            default:
                break
            }
        }
        defer { store.unsubscribe(subscription) }

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Working ⠋ zentty",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )
        sidebarNotified = false
        headerNotified = false

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Working ⠙ zentty",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        XCTAssertFalse(sidebarNotified, "spinner-only Codex ticks must not invalidate sidebar UI")
        XCTAssertFalse(
            headerNotified,
            "chrome header must not be structurally invalidated for a pure spinner tick"
        )
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.metadata?.title,
            "Working ⠙ zentty"
        )
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.statusText,
            "Running"
        )
    }

    func test_updating_codex_status_title_subject_notifies_sidebar_immediately() throws {
        let store = WorklaneStore()
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.knownNonRepositoryPaths.insert("/tmp/project")

        store.applyAgentStatusPayload(
            AgentStatusPayload(
                worklaneID: WorklaneID("worklane-main"),
                paneID: paneID,
                state: .running,
                toolName: "Codex",
                text: nil,
                artifactKind: nil,
                artifactLabel: nil,
                artifactURL: nil
            )
        )

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Working ⠋ Investigate sidebar titles",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        var recordedImpacts: [WorklaneAuxiliaryInvalidation] = []
        let subscription = store.subscribe { change in
            guard case .auxiliaryStateUpdated(_, let changedPaneID, let impacts) = change, changedPaneID == paneID else {
                return
            }
            recordedImpacts.append(impacts)
        }
        defer { store.unsubscribe(subscription) }

        store.updateMetadata(
            paneID: paneID,
            metadata: TerminalMetadata(
                title: "Working ⠙ Make pane titles reactive again",
                currentWorkingDirectory: "/tmp/project",
                processName: "codex",
                gitBranch: "main"
            )
        )

        let impacts = try XCTUnwrap(recordedImpacts.last)
        XCTAssertTrue(impacts.contains(.sidebar))
        XCTAssertTrue(impacts.contains(.header))
        XCTAssertEqual(
            store.activeWorklane?.auxiliaryStateByPaneID[paneID]?.presentation.rememberedTitle,
            "Make pane titles reactive again"
        )
    }

    func test_default_worklane_disables_ghostty_stderr_logging_when_unset() throws {
        let store = WorklaneStore(processEnvironment: ["PATH": "/usr/bin:/bin"])

        let request = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPane?.sessionRequest)

        XCTAssertEqual(request.environmentVariables["GHOSTTY_LOG"], "macos,no-stderr")
    }

    // MARK: - Ready reveal across pane moves

    private func applyRunningThenIdle(
        worklaneID: WorklaneID,
        paneID: PaneID,
        to store: WorklaneStore
    ) {
        for state in [PaneAgentState.running, .idle] {
            store.applyAgentStatusPayload(
                AgentStatusPayload(
                    worklaneID: worklaneID,
                    paneID: paneID,
                    state: state,
                    origin: .explicitHook,
                    toolName: "OpenCode",
                    text: nil,
                    sessionID: "session-1",
                    artifactKind: nil,
                    artifactLabel: nil,
                    artifactURL: nil
                )
            )
        }
    }

    func test_ready_reveal_survives_worklane_move_during_debounce() throws {
        let scheduler = ManualReadyStatusScheduler()
        let store = WorklaneStore(readyStatusDebounceInterval: 1, readyStatusScheduler: scheduler.schedule)
        let sourceWorklaneID = store.activeWorklaneID
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.send(.splitAfterFocusedPane)
        let targetWorklaneID = store.createWorklane()
        store.selectWorklaneAndFocusPane(worklaneID: sourceWorklaneID, paneID: paneID)

        applyRunningThenIdle(worklaneID: sourceWorklaneID, paneID: paneID, to: store)
        let requested = try XCTUnwrap(store.activeWorklane?.auxiliaryStateByPaneID[paneID])
        XCTAssertTrue(requested.raw.wantsReadyStatus)
        XCTAssertFalse(requested.raw.showsReadyStatus)

        store.transferPaneToWorklane(
            paneID: paneID,
            targetWorklaneID: targetWorklaneID,
            singleColumnWidth: store.layoutContext.singlePaneWidth
        )
        scheduler.runLatest()

        let target = try XCTUnwrap(store.worklanes.first { $0.id == targetWorklaneID })
        XCTAssertTrue(target.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)
    }

    func test_ready_reveal_cleared_during_debounce_does_not_show_after_worklane_move() throws {
        let scheduler = ManualReadyStatusScheduler()
        let store = WorklaneStore(readyStatusDebounceInterval: 1, readyStatusScheduler: scheduler.schedule)
        let sourceWorklaneID = store.activeWorklaneID
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.send(.splitAfterFocusedPane)
        let targetWorklaneID = store.createWorklane()
        store.selectWorklaneAndFocusPane(worklaneID: sourceWorklaneID, paneID: paneID)

        applyRunningThenIdle(worklaneID: sourceWorklaneID, paneID: paneID, to: store)
        store.transferPaneToWorklane(
            paneID: paneID,
            targetWorklaneID: targetWorklaneID,
            singleColumnWidth: store.layoutContext.singlePaneWidth
        )
        // Cancels under the destination worklane, not the one that scheduled it.
        store.handleTerminalEvent(paneID: paneID, event: .userSubmittedInput)
        scheduler.runLatest()

        let target = try XCTUnwrap(store.worklanes.first { $0.id == targetWorklaneID })
        XCTAssertFalse(target.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)
    }

    func test_extracted_pane_requeues_pending_ready_reveal() throws {
        let sourceScheduler = ManualReadyStatusScheduler()
        let sourceStore = WorklaneStore(readyStatusDebounceInterval: 1, readyStatusScheduler: sourceScheduler.schedule)
        let sourceWorklaneID = sourceStore.activeWorklaneID
        let paneID = try XCTUnwrap(sourceStore.activeWorklane?.paneStripState.focusedPaneID)
        sourceStore.send(.splitAfterFocusedPane)
        sourceStore.selectWorklaneAndFocusPane(worklaneID: sourceWorklaneID, paneID: paneID)
        applyRunningThenIdle(worklaneID: sourceWorklaneID, paneID: paneID, to: sourceStore)

        let payload = try XCTUnwrap(
            sourceStore.extractPaneForCrossWindowTransfer(
                paneID: paneID,
                singleColumnWidth: sourceStore.layoutContext.singlePaneWidth
            )
        )

        let destinationScheduler = ManualReadyStatusScheduler()
        let destinationStore = WorklaneStore(
            readyStatusDebounceInterval: 1,
            readyStatusScheduler: destinationScheduler.schedule
        )
        let destinationWorklaneID = destinationStore.activeWorklaneID
        XCTAssertTrue(
            destinationStore.insertExtractedPane(
                payload,
                intoWorklane: destinationWorklaneID,
                singleColumnWidth: destinationStore.layoutContext.singlePaneWidth
            )
        )
        XCTAssertFalse(destinationStore.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)

        destinationScheduler.runLatest()

        XCTAssertTrue(destinationStore.activeWorklane?.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true)
    }

    // MARK: - Cross-Worklane Vertical Navigation

    func test_focusUp_at_top_pane_switches_to_previous_worklane() {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("ws1"),
                    title: "WS1",
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("col"),
                                panes: [
                                    PaneState(id: PaneID("ws1-top"), title: "ws1-top"),
                                    PaneState(id: PaneID("ws1-bottom"), title: "ws1-bottom"),
                                ],
                                width: 900,
                                focusedPaneID: PaneID("ws1-top"),
                                lastFocusedPaneID: PaneID("ws1-top")
                            )
                        ],
                        focusedColumnID: PaneColumnID("col")
                    )
                ),
                WorklaneState(
                    id: WorklaneID("ws2"),
                    title: "WS2",
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("col"),
                                panes: [PaneState(id: PaneID("ws2-pane"), title: "ws2-pane")],
                                width: 900,
                                focusedPaneID: PaneID("ws2-pane"),
                                lastFocusedPaneID: PaneID("ws2-pane")
                            )
                        ],
                        focusedColumnID: PaneColumnID("col")
                    )
                ),
            ],
            activeWorklaneID: WorklaneID("ws2")
        )

        store.send(.focusUp)
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("ws1"))
    }

    func test_focusDown_at_bottom_pane_switches_to_next_worklane() {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("ws1"),
                    title: "WS1",
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("col"),
                                panes: [PaneState(id: PaneID("ws1-pane"), title: "ws1-pane")],
                                width: 900,
                                focusedPaneID: PaneID("ws1-pane"),
                                lastFocusedPaneID: PaneID("ws1-pane")
                            )
                        ],
                        focusedColumnID: PaneColumnID("col")
                    )
                ),
                WorklaneState(
                    id: WorklaneID("ws2"),
                    title: "WS2",
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("col"),
                                panes: [PaneState(id: PaneID("ws2-pane"), title: "ws2-pane")],
                                width: 900,
                                focusedPaneID: PaneID("ws2-pane"),
                                lastFocusedPaneID: PaneID("ws2-pane")
                            )
                        ],
                        focusedColumnID: PaneColumnID("col")
                    )
                ),
            ],
            activeWorklaneID: WorklaneID("ws1")
        )

        store.send(.focusDown)
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("ws2"))
    }

    func test_focusUp_at_top_wraps_to_last_worklane() {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("ws1"),
                    title: "WS1",
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("col"),
                                panes: [PaneState(id: PaneID("ws1-pane"), title: "ws1-pane")],
                                width: 900,
                                focusedPaneID: PaneID("ws1-pane"),
                                lastFocusedPaneID: PaneID("ws1-pane")
                            )
                        ],
                        focusedColumnID: PaneColumnID("col")
                    )
                ),
                WorklaneState(
                    id: WorklaneID("ws2"),
                    title: "WS2",
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("col"),
                                panes: [PaneState(id: PaneID("ws2-pane"), title: "ws2-pane")],
                                width: 900,
                                focusedPaneID: PaneID("ws2-pane"),
                                lastFocusedPaneID: PaneID("ws2-pane")
                            )
                        ],
                        focusedColumnID: PaneColumnID("col")
                    )
                ),
            ],
            activeWorklaneID: WorklaneID("ws1")
        )

        store.send(.focusUp)
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("ws2"))
    }

    func test_focusDown_at_bottom_wraps_to_first_worklane() {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("ws1"),
                    title: "WS1",
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("col"),
                                panes: [PaneState(id: PaneID("ws1-pane"), title: "ws1-pane")],
                                width: 900,
                                focusedPaneID: PaneID("ws1-pane"),
                                lastFocusedPaneID: PaneID("ws1-pane")
                            )
                        ],
                        focusedColumnID: PaneColumnID("col")
                    )
                ),
                WorklaneState(
                    id: WorklaneID("ws2"),
                    title: "WS2",
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("col"),
                                panes: [PaneState(id: PaneID("ws2-pane"), title: "ws2-pane")],
                                width: 900,
                                focusedPaneID: PaneID("ws2-pane"),
                                lastFocusedPaneID: PaneID("ws2-pane")
                            )
                        ],
                        focusedColumnID: PaneColumnID("col")
                    )
                ),
            ],
            activeWorklaneID: WorklaneID("ws2")
        )

        store.send(.focusDown)
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("ws1"))
    }

    func test_focusUp_single_worklane_is_noop() {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("only"),
                    title: "ONLY",
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("col"),
                                panes: [PaneState(id: PaneID("pane"), title: "pane")],
                                width: 900,
                                focusedPaneID: PaneID("pane"),
                                lastFocusedPaneID: PaneID("pane")
                            )
                        ],
                        focusedColumnID: PaneColumnID("col")
                    )
                ),
            ],
            activeWorklaneID: WorklaneID("only")
        )

        store.send(.focusUp)
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("only"))

        store.send(.focusDown)
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("only"))
    }

    func test_focusUp_mid_column_stays_within_column() {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("ws1"),
                    title: "WS1",
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("col"),
                                panes: [
                                    PaneState(id: PaneID("top"), title: "top"),
                                    PaneState(id: PaneID("middle"), title: "middle"),
                                    PaneState(id: PaneID("bottom"), title: "bottom"),
                                ],
                                width: 900,
                                focusedPaneID: PaneID("middle"),
                                lastFocusedPaneID: PaneID("middle")
                            )
                        ],
                        focusedColumnID: PaneColumnID("col")
                    )
                ),
                WorklaneState(
                    id: WorklaneID("ws2"),
                    title: "WS2",
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("col"),
                                panes: [PaneState(id: PaneID("ws2-pane"), title: "ws2-pane")],
                                width: 900,
                                focusedPaneID: PaneID("ws2-pane"),
                                lastFocusedPaneID: PaneID("ws2-pane")
                            )
                        ],
                        focusedColumnID: PaneColumnID("col")
                    )
                ),
            ],
            activeWorklaneID: WorklaneID("ws1")
        )

        store.send(.focusUp)
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("ws1"))
        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedPane?.title, "top")

        store.send(.focusDown)
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("ws1"))
        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedPane?.title, "middle")
    }

    func test_single_pane_worklane_both_directions_jump() {
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("ws1"),
                    title: "WS1",
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("col"),
                                panes: [PaneState(id: PaneID("ws1-pane"), title: "ws1-pane")],
                                width: 900,
                                focusedPaneID: PaneID("ws1-pane"),
                                lastFocusedPaneID: PaneID("ws1-pane")
                            )
                        ],
                        focusedColumnID: PaneColumnID("col")
                    )
                ),
                WorklaneState(
                    id: WorklaneID("ws2"),
                    title: "WS2",
                    paneStripState: PaneStripState(
                        columns: [
                            PaneColumnState(
                                id: PaneColumnID("col"),
                                panes: [PaneState(id: PaneID("ws2-pane"), title: "ws2-pane")],
                                width: 900,
                                focusedPaneID: PaneID("ws2-pane"),
                                lastFocusedPaneID: PaneID("ws2-pane")
                            )
                        ],
                        focusedColumnID: PaneColumnID("col")
                    )
                ),
            ],
            activeWorklaneID: WorklaneID("ws1")
        )

        store.send(.focusUp)
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("ws2"))

        store.send(.focusDown)
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("ws1"))
    }

    func test_default_worklane_preserves_explicit_ghostty_log_override() throws {
        let store = WorklaneStore(
            processEnvironment: [
                "PATH": "/usr/bin:/bin",
                "GHOSTTY_LOG": "stderr"
            ]
        )

        let request = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPane?.sessionRequest)

        XCTAssertEqual(request.environmentVariables["GHOSTTY_LOG"], "stderr")
    }

    func test_grid_command_builder_only_quotes_tokens_when_needed_and_rejects_newlines() throws {
        XCTAssertEqual(
            try GridLaunchCommandBuilder.command(from: ["claude", "--dangerously-skip-permissions"]),
            "claude --dangerously-skip-permissions"
        )
        XCTAssertEqual(
            try GridLaunchCommandBuilder.command(from: ["codex", "--model", "gpt 5", "it's ok"]),
            "codex --model 'gpt 5' 'it'\"'\"'s ok'"
        )
        XCTAssertEqual(
            try GridLaunchCommandBuilder.command(from: ["cmd", "$HOME", "a;b", ""]),
            "cmd '$HOME' 'a;b' ''"
        )
        XCTAssertThrowsError(try GridLaunchCommandBuilder.command(from: ["codex\nnow"]))
        XCTAssertThrowsError(try GridLaunchCommandBuilder.command(from: ["codex\rnow"]))
    }

    func test_grid_creates_equal_two_by_two_from_single_pane_worklane() throws {
        let nextIDs = TestIDSequence(["a", "b", "c", "d"])
        let layoutContext = PaneLayoutContext(
            displayClass: .largeDisplay,
            preset: .balanced,
            viewportWidth: 1206,
            leadingVisibleInset: 0,
            sizing: .balanced
        )
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        panes: [PaneState(id: PaneID("source"), title: "source", width: 1200)],
                        focusedPaneID: PaneID("source")
                    )
                )
            ],
            layoutContext: layoutContext,
            activeWorklaneID: WorklaneID("main"),
            runtimeIdentity: WorklaneRuntimeIdentity { nextIDs.next() }
        )

        let result = try store.applyGrid(
            sourcePaneID: PaneID("source"),
            rows: 2,
            columns: 2,
            command: "claude",
            includeSource: false,
            focus: .source
        )

        let worklane = try XCTUnwrap(store.activeWorklane)
        let columns = worklane.paneStripState.columns
        let expectedWidth = (layoutContext.availableWidth - layoutContext.sizing.interPaneSpacing) / 2

        XCTAssertEqual(result.createdPaneIDs.count, 3)
        XCTAssertEqual(columns.count, 2)
        XCTAssertEqual(columns.map { $0.panes.map(\.id) }, [
            [PaneID("source"), PaneID("pn_a")],
            [PaneID("pn_b"), PaneID("pn_c")],
        ])
        XCTAssertEqual(columns[0].width, expectedWidth, accuracy: 0.01)
        XCTAssertEqual(columns[1].width, expectedWidth, accuracy: 0.01)
        XCTAssertEqual(columns[0].paneHeights, [1, 1])
        XCTAssertEqual(columns[1].paneHeights, [1, 1])
        XCTAssertEqual(columns[0].panes[0].sessionRequest.command, nil)
        XCTAssertEqual(columns[0].panes[1].sessionRequest.command, "claude")
        XCTAssertEqual(columns[1].panes[0].sessionRequest.command, "claude")
        XCTAssertEqual(columns[1].panes[1].sessionRequest.command, "claude")
        XCTAssertNil(columns[0].panes[1].sessionRequest.nativeCommand)
        XCTAssertNil(columns[1].panes[0].sessionRequest.nativeCommand)
        XCTAssertNil(columns[1].panes[1].sessionRequest.nativeCommand)
        XCTAssertEqual(worklane.paneStripState.focusedPaneID, PaneID("source"))
    }

    func test_grid_applies_command_to_source_pane_when_included() throws {
        let nextIDs = TestIDSequence(["a", "b", "c"])
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        panes: [PaneState(id: PaneID("source"), title: "source", width: 900)],
                        focusedPaneID: PaneID("source")
                    )
                )
            ],
            activeWorklaneID: WorklaneID("main"),
            runtimeIdentity: WorklaneRuntimeIdentity { nextIDs.next() }
        )

        _ = try store.applyGrid(
            sourcePaneID: PaneID("source"),
            rows: 2,
            columns: 2,
            command: "claude --dangerously-skip-permissions",
            includeSource: true,
            focus: .source
        )

        let commands = try XCTUnwrap(store.activeWorklane).paneStripState.panes.map(\.sessionRequest.command)
        XCTAssertEqual(
            commands,
            Array(repeating: "claude --dangerously-skip-permissions", count: 4)
        )
    }

    func test_create_worklane_returns_new_worklane_and_inherits_focused_pane_directory() throws {
        let nextIDs = TestIDSequence(["worklane", "pane"])
        let shellPaneID = PaneID("source")
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        panes: [
                            PaneState(
                                id: shellPaneID,
                                title: "source",
                                sessionRequest: TerminalSessionRequest(workingDirectory: "/tmp/project")
                            ),
                        ],
                        focusedPaneID: shellPaneID
                    )
                )
            ],
            activeWorklaneID: WorklaneID("main"),
            runtimeIdentity: WorklaneRuntimeIdentity { nextIDs.next() }
        )

        let worklaneID = store.createWorklane()

        let worklane = try XCTUnwrap(store.activeWorklane)
        XCTAssertEqual(worklaneID, WorklaneID("wl_worklane"))
        XCTAssertEqual(worklane.id, WorklaneID("wl_worklane"))
        XCTAssertEqual(worklane.paneStripState.focusedPaneID, PaneID("pn_pane"))
        XCTAssertEqual(worklane.paneStripState.focusedPane?.sessionRequest.workingDirectory, "/tmp/project")
        XCTAssertEqual(
            worklane.paneStripState.focusedPane?.sessionRequest.configInheritanceSourcePaneID,
            shellPaneID
        )
    }

    func test_grid_window_workspace_state_inherits_source_pane_directory() throws {
        let nextIDs = TestIDSequence(["worklane", "pane"])
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        panes: [
                            PaneState(
                                id: PaneID("source"),
                                title: "source",
                                sessionRequest: TerminalSessionRequest(workingDirectory: "/tmp/project")
                            ),
                        ],
                        focusedPaneID: PaneID("source")
                    )
                )
            ],
            activeWorklaneID: WorklaneID("main"),
            runtimeIdentity: WorklaneRuntimeIdentity { nextIDs.next() }
        )

        let workspace = try XCTUnwrap(
            store.gridWindowWorkspaceState(
                inheritingFrom: PaneID("source"),
                destinationWindowID: WindowID("wd_new")
            )
        )

        XCTAssertEqual(workspace.activeWorklaneID, WorklaneID("wl_worklane"))
        let worklane = try XCTUnwrap(workspace.worklanes.first)
        XCTAssertEqual(workspace.worklanes.count, 1)
        XCTAssertEqual(worklane.paneStripState.focusedPaneID, PaneID("pn_pane"))
        XCTAssertEqual(
            worklane.paneStripState.focusedPane?.sessionRequest.workingDirectory,
            "/tmp/project"
        )
        XCTAssertEqual(
            worklane.paneStripState.focusedPane?.sessionRequest.environmentVariables["ZENTTY_WINDOW_ID"],
            "wd_new"
        )
        XCTAssertNil(worklane.paneStripState.focusedPane?.sessionRequest.configInheritanceSourcePaneID)
    }

    func test_grid_moves_source_to_new_worklane_when_other_panes_exist() throws {
        let nextIDs = TestIDSequence(["grid", "a", "b", "c"])
        let store = WorklaneStore(
            worklanes: [
                WorklaneState(
                    id: WorklaneID("main"),
                    title: nil,
                    paneStripState: PaneStripState(
                        panes: [
                            PaneState(id: PaneID("source"), title: "source", width: 900),
                            PaneState(id: PaneID("other"), title: "other", width: 900),
                        ],
                        focusedPaneID: PaneID("source")
                    )
                )
            ],
            activeWorklaneID: WorklaneID("main"),
            runtimeIdentity: WorklaneRuntimeIdentity { nextIDs.next() }
        )

        let result = try store.applyGrid(
            sourcePaneID: PaneID("source"),
            rows: 1,
            columns: 2,
            command: nil,
            includeSource: false,
            focus: .last
        )

        XCTAssertEqual(result.worklaneID, WorklaneID("wl_grid"))
        XCTAssertEqual(store.worklanes.map(\.id), [WorklaneID("main"), WorklaneID("wl_grid")])
        XCTAssertEqual(store.worklanes[0].paneStripState.panes.map(\.id), [PaneID("other")])
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("wl_grid"))
        XCTAssertEqual(store.activeWorklane?.paneStripState.panes.map(\.id), [PaneID("source"), PaneID("pn_a")])
        XCTAssertEqual(store.activeWorklane?.paneStripState.focusedPaneID, PaneID("pn_a"))
    }

}

private final class TestIDSequence: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String]

    init(_ values: [String]) {
        self.values = values
    }

    func next() -> String {
        lock.lock()
        defer { lock.unlock() }
        guard !values.isEmpty else {
            return UUID().uuidString
        }
        return values.removeFirst()
    }
}
