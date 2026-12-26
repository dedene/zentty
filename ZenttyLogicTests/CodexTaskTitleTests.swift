import XCTest
@testable import Zentty

/// With agent task titles on, Codex is launched with the `thread-name` title
/// item. Captured from codex-cli 0.163.0 (`status,spinner,project,thread-name,
/// task-progress`):
///
///   "Ready | demo-proj" → "Working ⠇ demo-proj" → "Working ⠙ demo-proj | ⠙"
///   → "Working ⠹ demo-proj | Say hi" → "Ready | demo-proj | Say hi"
///
/// The name is generated once, after the first turn, and is not refreshed
/// when a later prompt changes topic.
@MainActor
final class CodexTaskTitleTests: XCTestCase {
    func test_display_subject_prefers_generated_thread_name() {
        XCTAssertEqual(displaySubject("Ready | demo-proj | Say hi"), "Say hi")
        XCTAssertEqual(displaySubject("Working ⠹ demo-proj | Fix login redirect"), "Fix login redirect")
        XCTAssertEqual(displaySubject("Working ⠹ demo-proj | Fix login | Tasks 1/3"), "Fix login")
    }

    func test_display_subject_falls_back_to_project_before_a_name_exists() {
        XCTAssertEqual(displaySubject("Ready | demo-proj"), "demo-proj")
        XCTAssertEqual(displaySubject("Working ⠇ demo-proj"), "demo-proj")
        XCTAssertEqual(displaySubject("Working ⠙ demo-proj | ⠙"), "demo-proj")
        XCTAssertEqual(displaySubject("Working ⠙ demo-proj ⠸"), "demo-proj")
    }

    func test_display_subject_still_hides_bare_zentty_project() {
        XCTAssertNil(displaySubject("Ready | zentty"))
        XCTAssertEqual(displaySubject("Ready | zentty | Fix pane titles"), "Fix pane titles")
    }

    func test_spinner_only_segment_is_not_a_subject_change() {
        XCTAssertEqual(
            signature("Working ⠙ demo-proj | ⠙"),
            signature("Working ⠹ demo-proj")
        )
        XCTAssertNotEqual(
            signature("Working ⠹ demo-proj | Say hi"),
            signature("Working ⠹ demo-proj")
        )
    }

    func test_generated_name_becomes_the_pane_identity() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        store.knownNonRepositoryPaths.insert("/tmp/demo-proj")
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)

        store.updateMetadata(paneID: paneID, metadata: codexMetadata(title: "Ready | demo-proj"))
        store.updateMetadata(paneID: paneID, metadata: codexMetadata(title: "Working ⠹ demo-proj | Say hi"))
        store.updateMetadata(paneID: paneID, metadata: codexMetadata(title: "Ready | demo-proj | Say hi"))

        let presentation = try XCTUnwrap(store.activeWorklane?.auxiliaryStateByPaneID[paneID]).presentation
        XCTAssertEqual(presentation.rememberedTitle, "Say hi")
    }

    func test_manual_pane_name_wins_over_generated_name() throws {
        let store = WorklaneStore(readyStatusDebounceInterval: 0)
        store.knownNonRepositoryPaths.insert("/tmp/demo-proj")
        let paneID = try XCTUnwrap(store.activeWorklane?.paneStripState.focusedPaneID)
        store.setPaneCustomTitle("Release prep", on: paneID)

        let metadata = codexMetadata(title: "Ready | demo-proj | Say hi")
        store.updateMetadata(paneID: paneID, metadata: metadata)

        let worklane = try XCTUnwrap(store.activeWorklane)
        let pane = try XCTUnwrap(worklane.paneStripState.panes.first { $0.id == paneID })
        let presentation = try XCTUnwrap(worklane.auxiliaryStateByPaneID[paneID]).presentation
        XCTAssertEqual(
            PaneDisplayIdentityResolver.primaryLabel(pane: pane, presentation: presentation, metadata: metadata),
            "Release prep"
        )
        XCTAssertEqual(pane.customTitle, "Release prep")
    }

    private func displaySubject(_ title: String) -> String? {
        TerminalMetadataChangeClassifier.volatileAgentStatusDisplaySubject(title, recognizedTool: .codex)
    }

    private func signature(_ title: String) -> TerminalMetadataChangeClassifier.VolatileAgentStatusTitleSignature? {
        TerminalMetadataChangeClassifier.volatileAgentStatusTitleSignature(title, recognizedTool: .codex)
    }

    private func codexMetadata(title: String) -> TerminalMetadata {
        TerminalMetadata(
            title: title,
            currentWorkingDirectory: "/tmp/demo-proj",
            processName: "codex",
            gitBranch: nil
        )
    }
}
