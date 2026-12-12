import AppKit
import Darwin
import XCTest
@testable import Zentty

/// `zentty pane move` through the IPC handler, on real windows registered with
/// an `AppDelegate` (the multi-window pattern of `AppDelegateTests`). Every
/// test compares the whole workspace before and after, so a move that touches
/// anything beyond the pane (active worklane, focused pane, ready badges,
/// focus history, another window) fails.
@MainActor
final class PaneMoveHostedTests: XCTestCase {
    private var originalMainMenu: NSMenu?
    private weak var originalWindowsMenu: NSMenu?
    private var originalServicesMenu: NSMenu?
    private var originalWindows: [NSWindow] = []
    private var delegate: AppDelegate?
    private var adapters: [PaneID: HostedSpyTerminalAdapter] = [:]
    private var adapterCreations: [PaneID] = []
    private var seededPaneIDs: Set<PaneID> = []

    override func setUp() {
        super.setUp()
        originalMainMenu = NSApp.mainMenu
        originalWindowsMenu = NSApp.windowsMenu
        originalServicesMenu = NSApp.servicesMenu
        originalWindows = NSApp.windows
    }

    override func tearDown() {
        for window in NSApp.windows where originalWindows.contains(where: { $0 === window }) == false {
            if let controller = window.delegate as? MainWindowController {
                controller.closeWindowBypassingConfirmation()
            } else {
                window.close()
            }
        }
        delegate = nil
        adapters = [:]
        adapterCreations = []
        seededPaneIDs = []
        NSApp.mainMenu = originalMainMenu
        NSApp.windowsMenu = originalWindowsMenu
        NSApp.servicesMenu = originalServicesMenu
        super.tearDown()
    }

    // MARK: - Same window

    func test_a_move_to_another_worklane_leaves_the_view_alone() throws {
        let one = try makeWorkspace()[0]
        let before = workspaceView()
        var saves = 0
        one.onWorkspaceStateDidChange = { saves += 1 }

        let result = try send(["--to-worklane", "wl_b"], from: "a1", in: one, worklane: "wl_a")
        settle()

        XCTAssertEqual(result.stdout ?? "", "")
        var expected = before
        expected.edit(one.key) { window in
            window.edit("wl_a") { $0.paneIDs = ["a2"]; $0.focusedPaneID = "a2" }
            window.edit("wl_b") { $0.paneIDs.append("a1") }
        }
        assertView(expected)
        XCTAssertGreaterThan(saves, 0, "the workspace snapshot is scheduled")
        assertNoSeededPaneClosed()
    }

    func test_the_sidebar_of_a_background_destination_lists_the_moved_pane() throws {
        let one = try makeWorkspace()[0]
        XCTAssertEqual(sidebarPaneRowCounts(in: one)["wl_b"], 2)

        try send(["--to-worklane", "wl_b"], from: "a1", in: one, worklane: "wl_a")
        settle("sidebar rendered", delay: 0.3)

        XCTAssertEqual(sidebarPaneRowCounts(in: one)["wl_a"], 1)
        XCTAssertEqual(sidebarPaneRowCounts(in: one)["wl_b"], 3)
    }

    func test_the_sidebars_of_both_windows_list_a_pane_that_moved_to_a_background_worklane_of_the_other() throws {
        let windows = try makeWorkspace()
        let (one, two) = (windows[0], windows[1])
        XCTAssertEqual(sidebarPaneRowCounts(in: one)["wl_a"], 2)
        XCTAssertEqual(sidebarPaneRowCounts(in: two)["wl_y"], 1)

        try send(["--to-worklane", "wl_y"], from: "a1", in: one, worklane: "wl_a")
        settle("sidebars rendered", delay: 0.3)

        XCTAssertEqual(sidebarPaneRowCounts(in: one)["wl_a"], 1, "the source window no longer lists it")
        XCTAssertEqual(sidebarPaneRowCounts(in: two)["wl_y"], 2, "the destination window lists it in its background worklane")
        XCTAssertEqual(sidebarPaneRowCounts(in: two)["wl_x"], 2, "and nothing else in that window changed")
    }

    func test_follow_selects_the_destination_and_focuses_the_moved_pane() throws {
        let windows = try makeWorkspace()
        let (one, two) = (windows[0], windows[1])
        let before = workspaceView()

        try send(["--to-worklane", "wl_b", "--follow"], from: "a1", in: one, worklane: "wl_a")
        settle("window rendered", delay: 0.3)

        let after = workspaceView()
        XCTAssertEqual(after[one.key]?.activeWorklaneID, "wl_b")
        XCTAssertEqual(after[one.key]?.worklanes["wl_b"]?.paneIDs, ["b1", "b2", "a1"])
        XCTAssertEqual(after[one.key]?.worklanes["wl_b"]?.focusedPaneID, "a1")
        XCTAssertEqual(after[one.key]?.worklanes["wl_a"]?.paneIDs, ["a2"])
        XCTAssertEqual(after[one.key]?.worklanes["wl_c"], before[one.key]?.worklanes["wl_c"])
        XCTAssertEqual(after[two.key], before[two.key], "the other window is untouched")
        assertWindowShows(one, worklane: "wl_b", panes: ["b1", "b2", "a1"], keyboardTo: "a1")
        assertNoSeededPaneClosed()
    }

    func test_a_move_into_the_active_worklane_keeps_keyboard_focus() throws {
        let one = try makeWorkspace()[0]
        let before = workspaceView()
        assertKeyboard(in: one, goesTo: "a1")

        try send(["--to-worklane", "wl_a"], from: "b2", in: one, worklane: "wl_b")
        settle("window rendered", delay: 0.3)

        var expected = before
        expected.edit(one.key) { window in
            window.edit("wl_b") { $0.paneIDs = ["b1"] }
            window.edit("wl_a") { $0.paneIDs.append("b2") }
        }
        assertView(expected)
        XCTAssertEqual(one.rootViewControllerForTesting.focusedPaneIDForTesting, PaneID("a1"))
        assertKeyboard(in: one, goesTo: "a1")
        assertWindowShows(one, worklane: "wl_a", panes: ["a1", "a2", "b2"])
        assertNoSeededPaneClosed()
    }

    /// The keyboard stays with the pane that has it when another pane leaves
    /// the worklane on screen.
    func test_a_move_out_of_the_active_worklane_keeps_keyboard_focus_with_the_pane_that_has_it() throws {
        let one = try makeWorkspace()[0]
        let before = workspaceView()
        assertKeyboard(in: one, goesTo: "a1")

        try send(["--to-worklane", "wl_b"], from: "a2", in: one, worklane: "wl_a")
        settle("window rendered", delay: 0.3)

        var expected = before
        expected.edit(one.key) { window in
            window.edit("wl_a") { $0.paneIDs = ["a1"] }
            window.edit("wl_b") { $0.paneIDs.append("a2") }
        }
        assertView(expected)
        XCTAssertEqual(one.rootViewControllerForTesting.focusedPaneIDForTesting, PaneID("a1"))
        assertWindowShows(one, worklane: "wl_a", panes: ["a1"], keyboardTo: "a1")
        assertNoSeededPaneClosed()
    }

    func test_a_positional_target_picks_the_pane_by_its_number_in_the_worklane() throws {
        let one = try makeWorkspace()[0]
        let before = workspaceView()

        try send(["--target", "2", "--to-worklane", "wl_c"], from: "a1", in: one, worklane: "wl_a")
        settle()

        var expected = before
        expected.edit(one.key) { window in
            window.edit("wl_a") { $0.paneIDs = ["a1"] }
            window.edit("wl_c") { $0.paneIDs.append("a2") }
        }
        assertView(expected)
        assertNoSeededPaneClosed()
    }

    /// A positional `pn_` ID names a pane of the caller's worklane, as it does for `pane close`.
    func test_a_positional_pane_id_picks_a_pane_of_the_callers_worklane() throws {
        let one = try makeWorkspace(
            windowOne: [Spec("wl_a", ["pn_a1", "pn_a2"]), Spec("wl_b", ["pn_b1"])]
        )[0]
        let before = workspaceView()

        XCTAssertThrowsError(
            try send(["--target", "pn_b1", "--to-worklane", "wl_a"], from: "pn_a1", in: one, worklane: "wl_a"),
            "a pane of another worklane is not the caller's to pick"
        ) {
            guard case PaneRoutingError.paneNotFound = $0 else {
                return XCTFail("unexpected error \($0)")
            }
        }
        settle()
        assertView(before)

        try send(["--target", "pn_a2", "--to-worklane", "wl_b"], from: "pn_a1", in: one, worklane: "wl_a")
        settle()

        var expected = before
        expected.edit(one.key) { window in
            window.edit("wl_a") { $0.paneIDs = ["pn_a1"] }
            window.edit("wl_b") { $0.paneIDs.append("pn_a2") }
        }
        assertView(expected)
        assertNoSeededPaneClosed()
    }

    func test_an_unknown_target_is_refused_and_changes_nothing() throws {
        let one = try makeWorkspace()[0]
        let before = workspaceView()

        XCTAssertThrowsError(
            try send(["--target", "9", "--to-worklane", "wl_b"], from: "a1", in: one, worklane: "wl_a")
        ) {
            guard case PaneRoutingError.paneNotFound = $0 else {
                return XCTFail("unexpected error \($0)")
            }
        }
        settle()

        assertView(before)
    }

    func test_an_unknown_destination_is_refused_and_changes_nothing() throws {
        let one = try makeWorkspace()[0]
        let before = workspaceView()

        XCTAssertThrowsError(try send(["--to-worklane", "wl_missing"], from: "a1", in: one, worklane: "wl_a")) {
            XCTAssertEqual($0 as? PaneMoveIPCError, .worklaneNotFound("wl_missing"))
        }
        settle()

        assertView(before)
    }

    // MARK: - A worklane emptied by the move

    func test_when_the_active_worklane_empties_the_destination_takes_over_with_its_own_focus() throws {
        let one = try makeWorkspace(windowOne: [Spec("wl_a", ["a1"]), Spec("wl_b", ["b1", "b2"]), Spec("wl_c", ["c1"])])[0]
        let before = workspaceView()
        assertWindowShows(one, worklane: "wl_a", panes: ["a1"], keyboardTo: "a1")

        try send(["--to-worklane", "wl_c"], from: "a1", in: one, worklane: "wl_a")
        settle("window rendered", delay: 0.3)

        var expected = before
        expected.edit(one.key) { window in
            window.worklanes.removeValue(forKey: "wl_a")
            window.order = ["wl_b", "wl_c"]
            window.activeWorklaneID = "wl_c"
            window.edit("wl_c") { $0.paneIDs.append("a1") }
        }
        assertView(expected)
        assertWindowShows(one, worklane: "wl_c", panes: ["c1", "a1"], keyboardTo: "c1")
        assertNoSeededPaneClosed()
    }

    func test_the_destination_takes_over_when_the_active_worklane_only_has_an_overlay_left() throws {
        let one = try makeWorkspace(windowOne: [Spec("wl_a", ["a1"]), Spec("wl_b", ["b1", "b2"]), Spec("wl_c", ["c1"])])[0]
        let overlayID = try one.openOverlay(
            on: PaneID("a1"),
            options: PaneOverlayIPCOptions(
                command: "/bin/sleep 30", workingDirectory: "/tmp", wait: true,
                follow: false, notify: false, sizePercent: 100, placement: .pane
            )
        ).id
        settle("overlay mounted", delay: 0.3)
        let before = workspaceView()
        XCTAssertEqual(before[one.key]?.worklanes["wl_a"]?.paneIDs, ["a1", overlayID.rawValue])

        try send(["--to-worklane", "wl_c"], from: "a1", in: one, worklane: "wl_a")
        settle("window rendered", delay: 0.3)

        let after = try XCTUnwrap(workspaceView()[one.key])
        XCTAssertEqual(after.order, ["wl_b", "wl_c"], "the worklane left with an overlay is gone")
        XCTAssertEqual(after.activeWorklaneID, "wl_c", "the view goes to the destination, not to a neighbour")
        XCTAssertEqual(after.worklanes["wl_c"]?.focusedPaneID, "c1")
        XCTAssertEqual(after.worklanes["wl_b"], before[one.key]?.worklanes["wl_b"])
        assertWindowShows(one, worklane: "wl_c", panes: ["c1", "a1"], keyboardTo: "c1")
        assertNoSeededPaneClosed()
    }

    func test_a_background_worklane_that_empties_changes_nothing_else() throws {
        let one = try makeWorkspace(windowOne: [Spec("wl_a", ["a1", "a2"]), Spec("wl_b", ["b1"]), Spec("wl_c", ["c1"])])[0]
        let before = workspaceView()

        try send(["--to-worklane", "wl_c"], from: "b1", in: one, worklane: "wl_b")
        settle()

        var expected = before
        expected.edit(one.key) { window in
            window.worklanes.removeValue(forKey: "wl_b")
            window.order = ["wl_a", "wl_c"]
            window.edit("wl_c") { $0.paneIDs.append("b1") }
        }
        assertView(expected)
        assertNoSeededPaneClosed()
    }

    // MARK: - New worklane

    func test_new_moves_the_pane_to_a_new_worklane_and_prints_its_id() throws {
        let one = try makeWorkspace()[0]
        let before = workspaceView()

        let result = try send(["--to-worklane", "new"], from: "a2", in: one, worklane: "wl_a")
        settle()

        let printed = try XCTUnwrap(result.stdout)
        XCTAssertTrue(printed.hasSuffix("\n"))
        let newID = printed.trimmingCharacters(in: .whitespacesAndNewlines)
        let after = try XCTUnwrap(workspaceView()[one.key])
        XCTAssertEqual(after.worklanes[newID]?.paneIDs, ["a2"])
        XCTAssertEqual(after.order.filter { $0 != newID }, before[one.key]?.order)
        var expected = before
        expected.edit(one.key) { window in
            window.edit("wl_a") { $0.paneIDs = ["a1"] }
            window.order = after.order
            window.worklanes[newID] = .init(paneIDs: ["a2"], focusedPaneID: "a2")
        }
        assertView(expected)
        assertNoSeededPaneClosed()
    }

    func test_new_with_follow_selects_the_new_worklane() throws {
        let one = try makeWorkspace()[0]

        let result = try send(["--to-worklane", "new", "--follow"], from: "a2", in: one, worklane: "wl_a")
        settle()

        let newID = try XCTUnwrap(result.stdout).trimmingCharacters(in: .whitespacesAndNewlines)
        let after = try XCTUnwrap(workspaceView()[one.key])
        XCTAssertEqual(after.activeWorklaneID, newID)
        XCTAssertEqual(after.worklanes[newID]?.focusedPaneID, "a2")
        assertNoSeededPaneClosed()
    }

    // MARK: - No-ops

    func test_moving_to_the_worklane_the_pane_is_in_changes_nothing() throws {
        let one = try makeWorkspace()[0]
        let before = workspaceView()

        let active = try send(["--to-worklane", "wl_a"], from: "a1", in: one, worklane: "wl_a")
        let background = try send(["--to-worklane", "wl_b"], from: "b2", in: one, worklane: "wl_b")
        settle()

        XCTAssertEqual(active.stdout ?? "", "")
        XCTAssertEqual(background.stdout ?? "", "")
        assertView(before, "a background worklane is not selected and keeps its ready badges")
        assertNoSeededPaneClosed()
    }

    func test_new_for_a_pane_alone_in_its_worklane_changes_nothing_and_prints_the_current_worklane() throws {
        let one = try makeWorkspace()[0]
        let before = workspaceView()

        let result = try send(["--to-worklane", "new"], from: "c1", in: one, worklane: "wl_c")
        let repeated = try send(["--to-worklane", "new"], from: "c1", in: one, worklane: "wl_c")
        settle()

        XCTAssertEqual(result.stdout, "wl_c\n")
        XCTAssertEqual(repeated.stdout, "wl_c\n", "a retry after a timeout is safe")
        assertView(before)
        assertNoSeededPaneClosed()
    }

    /// An overlay is not a second tile to keep a worklane alive: the only tile
    /// of a worklane is alone even when it owns one, so `new` has nothing to do,
    /// and a retry cannot create a second worklane either. Both placements, on
    /// the worklane on screen and on one in the background.
    func test_new_for_a_lone_tile_that_owns_a_pane_overlay_changes_nothing_in_the_background() throws {
        try assertNewChangesNothingForALoneTileWithAnOverlay(placement: .pane, active: "wl_a")
    }

    func test_new_for_a_lone_tile_that_owns_a_pane_overlay_changes_nothing_on_screen() throws {
        try assertNewChangesNothingForALoneTileWithAnOverlay(placement: .pane, active: "wl_c")
    }

    func test_new_for_a_lone_tile_that_owns_a_worklane_overlay_changes_nothing_in_the_background() throws {
        try assertNewChangesNothingForALoneTileWithAnOverlay(placement: .worklane, active: "wl_a")
    }

    func test_new_for_a_lone_tile_that_owns_a_worklane_overlay_changes_nothing_on_screen() throws {
        try assertNewChangesNothingForALoneTileWithAnOverlay(placement: .worklane, active: "wl_c")
    }

    func test_follow_on_new_for_a_lone_tile_that_owns_an_overlay_shows_that_worklane() throws {
        let one = try makeWorkspace()[0]
        let overlayID = try openOverlay(in: one, on: "c1", placement: .pane)
        let overlay = try XCTUnwrap(adapters[overlayID])
        let before = workspaceView()

        let result = try send(["--to-worklane", "new", "--follow"], from: "c1", in: one, worklane: "wl_c")
        settle("window rendered", delay: 0.3)

        XCTAssertEqual(result.stdout, "wl_c\n")
        let after = try XCTUnwrap(workspaceView()[one.key])
        XCTAssertEqual(after.activeWorklaneID, "wl_c")
        XCTAssertEqual(after.order, before[one.key]?.order, "no worklane was created or removed")
        XCTAssertEqual(after.worklanes["wl_c"]?.paneIDs, ["c1", overlayID.rawValue])
        XCTAssertEqual(overlay.closeCount, 0)
        assertNoSeededPaneClosed()
    }

    func test_follow_on_a_move_to_the_worklane_the_pane_is_in_shows_that_pane() throws {
        let windows = try makeWorkspace()
        let (one, two) = (windows[0], windows[1])
        let before = workspaceView()

        let result = try send(["--to-worklane", "wl_b", "--follow"], from: "b2", in: one, worklane: "wl_b")
        settle("window rendered", delay: 0.3)

        XCTAssertEqual(result.stdout ?? "", "")
        let after = workspaceView()
        XCTAssertEqual(after[one.key]?.activeWorklaneID, "wl_b")
        XCTAssertEqual(after[one.key]?.order, before[one.key]?.order)
        XCTAssertEqual(after[one.key]?.worklanes["wl_b"]?.paneIDs, ["b1", "b2"])
        XCTAssertEqual(after[one.key]?.worklanes["wl_b"]?.focusedPaneID, "b2")
        XCTAssertEqual(after[one.key]?.worklanes["wl_a"], before[one.key]?.worklanes["wl_a"])
        XCTAssertEqual(after[one.key]?.worklanes["wl_c"], before[one.key]?.worklanes["wl_c"])
        XCTAssertEqual(after[one.key]?.readyPaneIDs.isSuperset(of: ["a1", "a2", "c1"]), true, "other worklanes keep their badges")
        XCTAssertEqual(after[two.key], before[two.key], "the other window is untouched")
        assertWindowShows(one, worklane: "wl_b", panes: ["b1", "b2"], keyboardTo: "b2")
        assertNoSeededPaneClosed()
    }

    func test_follow_on_new_for_a_pane_alone_in_its_worklane_shows_that_worklane() throws {
        let windows = try makeWorkspace()
        let (one, two) = (windows[0], windows[1])
        let before = workspaceView()

        let result = try send(["--to-worklane", "new", "--follow"], from: "c1", in: one, worklane: "wl_c")
        settle("window rendered", delay: 0.3)

        XCTAssertEqual(result.stdout, "wl_c\n")
        let after = workspaceView()
        XCTAssertEqual(after[one.key]?.activeWorklaneID, "wl_c")
        XCTAssertEqual(after[one.key]?.order, before[one.key]?.order, "no worklane was created")
        XCTAssertEqual(after[one.key]?.worklanes["wl_c"], before[one.key]?.worklanes["wl_c"])
        XCTAssertEqual(after[one.key]?.worklanes["wl_a"], before[one.key]?.worklanes["wl_a"])
        XCTAssertEqual(after[one.key]?.worklanes["wl_b"], before[one.key]?.worklanes["wl_b"])
        XCTAssertEqual(after[two.key], before[two.key], "the other window is untouched")
        assertWindowShows(one, worklane: "wl_c", panes: ["c1"], keyboardTo: "c1")
        assertNoSeededPaneClosed()
    }

    /// The CLI retries a request that timed out, with the environment the shell
    /// started with: the move already happened and the view is already where
    /// `--follow` put it.
    func test_a_retry_of_a_followed_move_that_already_happened_changes_nothing_more() throws {
        let one = try makeWorkspace()[0]
        try send(["--to-worklane", "wl_b", "--follow"], from: "a1", in: one, worklane: "wl_a")
        settle("window rendered", delay: 0.3)
        let afterMove = workspaceView()

        let retry = try send(["--to-worklane", "wl_b", "--follow"], from: "a1", in: one, worklane: "wl_a")
        settle("window rendered", delay: 0.3)

        XCTAssertEqual(retry.stdout ?? "", "")
        assertView(afterMove, "a retry")
        assertWindowShows(one, worklane: "wl_b", panes: ["b1", "b2", "a1"], keyboardTo: "a1")
        assertNoSeededPaneClosed()
    }

    func test_a_retry_of_a_followed_move_brings_the_view_back_to_the_pane() throws {
        let one = try makeWorkspace()[0]
        try send(["--to-worklane", "wl_b", "--follow"], from: "a1", in: one, worklane: "wl_a")
        settle()
        one.worklaneStore.selectWorklane(id: WorklaneID("wl_c"))
        settle("window rendered", delay: 0.3)
        XCTAssertEqual(workspaceView()[one.key]?.activeWorklaneID, "wl_c")

        try send(["--to-worklane", "wl_b", "--follow"], from: "a1", in: one, worklane: "wl_a")
        settle("window rendered", delay: 0.3)

        let after = try XCTUnwrap(workspaceView()[one.key])
        XCTAssertEqual(after.activeWorklaneID, "wl_b")
        XCTAssertEqual(after.worklanes["wl_b"]?.paneIDs, ["b1", "b2", "a1"])
        XCTAssertEqual(after.worklanes["wl_b"]?.focusedPaneID, "a1")
        assertWindowShows(one, worklane: "wl_b", panes: ["b1", "b2", "a1"], keyboardTo: "a1")
        assertNoSeededPaneClosed()
    }

    /// The only tile of a worklane with a float is not "alone": `new` moves the
    /// tile, and the float stays in the worklane it was in, which stays on screen.
    func test_new_for_the_only_tile_of_a_worklane_with_a_float_leaves_the_float_behind() throws {
        let one = try makeWorkspace(windowOne: [Spec("wl_a", ["a1"]), Spec("wl_b", ["b1", "b2"]), Spec("wl_c", ["c1"])])[0]
        let floatID = try XCTUnwrap(one.worklaneStore.newFloat(
            request: TerminalSessionRequest(workingDirectory: "/tmp"),
            canvas: one.rootViewControllerForTesting.appCanvasViewForTesting.floatLayerView.bounds,
            lifetime: .persistent
        ), "the float opens in the active worklane")
        settle("float mounted", delay: 0.3)
        let before = workspaceView()
        XCTAssertEqual(before[one.key]?.worklanes["wl_a"]?.paneIDs, ["a1", floatID.rawValue])
        let float = try XCTUnwrap(adapters[floatID])

        let result = try send(["--to-worklane", "new"], from: "a1", in: one, worklane: "wl_a")
        settle("window rendered", delay: 0.3)

        let newID = try XCTUnwrap(result.stdout).trimmingCharacters(in: .whitespacesAndNewlines)
        let after = try XCTUnwrap(workspaceView()[one.key])
        XCTAssertNotEqual(newID, "wl_a")
        XCTAssertEqual(after.worklanes[newID]?.paneIDs, ["a1"])
        XCTAssertEqual(after.worklanes["wl_a"]?.paneIDs, [floatID.rawValue])
        XCTAssertEqual(after.worklanes["wl_a"]?.focusedPaneID, before[one.key]?.worklanes["wl_a"]?.focusedPaneID)
        XCTAssertEqual(after.activeWorklaneID, "wl_a")
        XCTAssertEqual(float.closeCount, 0, "the float keeps running")
        XCTAssertTrue(adapters[floatID] === float)
        assertNoSeededPaneClosed()
    }

    // MARK: - Panes that are not in the strip

    func test_floating_pip_and_minimized_panes_are_refused_with_the_command_that_brings_them_back() throws {
        let one = try makeWorkspace()[0]
        let store = one.worklaneStore
        let floatID = try XCTUnwrap(store.newFloat(
            request: TerminalSessionRequest(workingDirectory: "/tmp"),
            canvas: CGRect(x: 0, y: 0, width: 1200, height: 800)
        ))
        seededPaneIDs.insert(floatID)
        settle("float mounted")

        let steps: [(state: String, enter: () -> Void)] = [
            ("floating", {}),
            ("picture-in-picture", { store.pipPane(floatID) }),
            ("minimized", { store.minimizePane(floatID) }),
        ]
        for step in steps {
            step.enter()
            // The float animations finish on their own clock, and focus history follows them.
            settle("\(step.state) settled", delay: 0.6)
            let before = workspaceView()

            XCTAssertThrowsError(
                try send(["--to-worklane", "wl_b"], from: floatID, in: one, worklane: WorklaneID("wl_a")),
                step.state
            ) {
                XCTAssertEqual(
                    $0 as? PaneMoveIPCError,
                    .notAStripPane(paneID: floatID.rawValue, state: step.state),
                    step.state
                )
            }
            assertView(before, "\(step.state), straight after the refusal")
            settle()

            assertView(before, step.state)
        }
        assertNoSeededPaneClosed()
    }

    func test_a_float_picked_by_its_number_is_refused() throws {
        let one = try makeWorkspace()[0]
        let floatID = try XCTUnwrap(one.worklaneStore.newFloat(
            request: TerminalSessionRequest(workingDirectory: "/tmp"),
            canvas: CGRect(x: 0, y: 0, width: 1200, height: 800)
        ))
        seededPaneIDs.insert(floatID)
        settle("float mounted")
        let before = workspaceView()

        // `pane list` numbers the strip panes (1, 2), then the floats.
        XCTAssertThrowsError(
            try send(["--target", "3", "--to-worklane", "wl_b"], from: "a1", in: one, worklane: "wl_a")
        ) {
            XCTAssertEqual($0 as? PaneMoveIPCError, .notAStripPane(paneID: floatID.rawValue, state: "floating"))
        }
        settle()

        assertView(before)
    }

    // MARK: - Busy canvas

    func test_a_move_waits_while_a_worklane_preview_is_open() throws {
        let one = try makeWorkspace()[0]
        let root = one.rootViewControllerForTesting

        root.peekControllerForTesting.handleTab(forward: true)
        settle("peek opened", delay: 0.5)
        XCTAssertTrue(root.isWorklanePeekActive)
        let busy = workspaceView()

        XCTAssertThrowsError(try send(["--to-worklane", "wl_c"], from: "a1", in: one, worklane: "wl_a")) {
            XCTAssertEqual($0 as? PaneMoveIPCError, .busy(windowID: one.key))
        }
        XCTAssertThrowsError(try send(["--to-worklane", "new"], from: "a1", in: one, worklane: "wl_a")) {
            XCTAssertEqual($0 as? PaneMoveIPCError, .busy(windowID: one.key))
        }
        settle()
        assertView(busy)

        root.peekControllerForTesting.handleEscape()
        settle("peek closed", delay: 0.6)
        XCTAssertFalse(root.isWorklanePeekActive)
        let idle = workspaceView()
        try send(["--to-worklane", "wl_c"], from: "a1", in: one, worklane: "wl_a")
        settle()

        var expected = idle
        expected.edit(one.key) { window in
            window.edit("wl_a") { $0.paneIDs = ["a2"]; $0.focusedPaneID = "a2" }
            window.edit("wl_c") { $0.paneIDs.append("a1") }
        }
        assertView(expected)
        assertNoSeededPaneClosed()
    }

    func test_a_move_waits_while_a_pane_is_being_dragged() throws {
        let one = try makeWorkspace()[0]
        let strip = one.rootViewControllerForTesting.appCanvasViewForTesting.paneStripView
        strip.beginPaneDragForTesting(paneID: PaneID("a2"), cursorInStrip: CGPoint(x: strip.bounds.midX, y: strip.bounds.midY))
        XCTAssertTrue(strip.isDragActive)
        let busy = workspaceView()

        XCTAssertThrowsError(try send(["--to-worklane", "wl_c"], from: "a1", in: one, worklane: "wl_a")) {
            XCTAssertEqual($0 as? PaneMoveIPCError, .busy(windowID: one.key))
        }
        assertView(busy, "straight after the refusal")

        strip.cancelPaneDragForTesting()
        wait(for: [expectation(for: NSPredicate { _, _ in !strip.isDragActive }, evaluatedWith: nil)], timeout: 5)
        assertNoSeededPaneClosed()
    }

    func test_a_move_waits_while_a_divider_is_being_dragged() throws {
        let one = try makeWorkspace()[0]
        let strip = one.rootViewControllerForTesting.appCanvasViewForTesting.paneStripView
        let firstColumn = try XCTUnwrap(one.worklaneStore.activeWorklane?.paneStripState.columns.first?.id)
        _ = try XCTUnwrap(strip.beginDividerDragForTesting(
            .column(afterColumnID: firstColumn),
            locationInDividerView: CGPoint(x: 4, y: 2)
        ))
        XCTAssertTrue(strip.isDividerDragActive)
        let busy = workspaceView()

        XCTAssertThrowsError(try send(["--to-worklane", "wl_c"], from: "a1", in: one, worklane: "wl_a")) {
            XCTAssertEqual($0 as? PaneMoveIPCError, .busy(windowID: one.key))
        }
        assertView(busy, "straight after the refusal")

        strip.cancelDividerDragForTesting()
        XCTAssertFalse(strip.isDividerDragActive)
        assertNoSeededPaneClosed()
    }

    func test_a_move_waits_while_a_float_is_being_dragged() throws {
        let one = try makeWorkspace()[0]
        let layer = one.rootViewControllerForTesting.appCanvasViewForTesting.floatLayerView
        let floatID = try XCTUnwrap(one.worklaneStore.newFloat(
            request: TerminalSessionRequest(workingDirectory: "/tmp"),
            canvas: CGRect(x: 0, y: 0, width: 1200, height: 800)
        ))
        seededPaneIDs.insert(floatID)
        settle("float mounted", delay: 0.6)
        let host = try XCTUnwrap(layer.floatHostForTesting(floatID))
        // The press the float container latches on a mouse-down, without the event plumbing.
        host.activeGesture = ActiveFloatGesture(
            kind: .move,
            session: FloatDragSession(startMouse: .zero, startFrame: host.paneFrame, timestamp: 0),
            didBegin: false,
            startedOverLegend: false
        )
        XCTAssertTrue(layer.isGestureActive)
        let busy = workspaceView()

        XCTAssertThrowsError(try send(["--to-worklane", "wl_c"], from: "a1", in: one, worklane: "wl_a")) {
            XCTAssertEqual($0 as? PaneMoveIPCError, .busy(windowID: one.key))
        }
        assertView(busy, "straight after the refusal")

        host.cancelGesture()
        XCTAssertFalse(layer.isGestureActive)
        try send(["--to-worklane", "wl_c"], from: "a1", in: one, worklane: "wl_a")
        settle()
        XCTAssertEqual(workspaceView()[one.key]?.worklanes["wl_c"]?.paneIDs, ["c1", "a1"], "the move goes through once it ends")
        assertNoSeededPaneClosed()
    }

    /// The handler checks the pane, then its kind, then the canvas, then the
    /// destination, and the first check that fails is the one that answers.
    func test_when_two_checks_fail_the_earlier_one_answers() throws {
        let one = try makeWorkspace()[0]
        let floatID = try XCTUnwrap(one.worklaneStore.newFloat(
            request: TerminalSessionRequest(workingDirectory: "/tmp"),
            canvas: CGRect(x: 0, y: 0, width: 1200, height: 800)
        ))
        seededPaneIDs.insert(floatID)
        settle("float mounted", delay: 0.6)
        let strip = one.rootViewControllerForTesting.appCanvasViewForTesting.paneStripView
        strip.beginPaneDragForTesting(paneID: PaneID("a2"), cursorInStrip: CGPoint(x: strip.bounds.midX, y: strip.bounds.midY))
        XCTAssertTrue(strip.isDragActive)
        let busy = workspaceView()

        XCTAssertThrowsError(
            try send(["--target", "9", "--to-worklane", "wl_missing"], from: "a1", in: one, worklane: "wl_a"),
            "an unknown pane before a busy canvas and an unknown destination"
        ) {
            guard case PaneRoutingError.paneNotFound = $0 else {
                return XCTFail("unexpected error \($0)")
            }
        }
        XCTAssertThrowsError(
            try send(["--target", "3", "--to-worklane", "wl_missing"], from: "a1", in: one, worklane: "wl_a"),
            "a float before a busy canvas and an unknown destination"
        ) {
            XCTAssertEqual($0 as? PaneMoveIPCError, .notAStripPane(paneID: floatID.rawValue, state: "floating"))
        }
        XCTAssertThrowsError(
            try send(["--to-worklane", "wl_missing"], from: "a1", in: one, worklane: "wl_a"),
            "a busy canvas before an unknown destination"
        ) {
            XCTAssertEqual($0 as? PaneMoveIPCError, .busy(windowID: one.key))
        }
        assertView(busy, "after the three refusals")

        strip.cancelPaneDragForTesting()
        wait(for: [expectation(for: NSPredicate { _, _ in !strip.isDragActive }, evaluatedWith: nil)], timeout: 5)
        assertNoSeededPaneClosed()
    }

    func test_a_move_into_a_window_with_a_worklane_preview_open_is_refused() throws {
        let windows = try makeWorkspace()
        let (one, two) = (windows[0], windows[1])
        let root = two.rootViewControllerForTesting
        root.peekControllerForTesting.handleTab(forward: true)
        settle("peek opened", delay: 0.5)
        XCTAssertTrue(root.isWorklanePeekActive)
        let busy = workspaceView()

        XCTAssertThrowsError(try send(["--to-worklane", "wl_y"], from: "a1", in: one, worklane: "wl_a")) {
            XCTAssertEqual($0 as? PaneMoveIPCError, .busy(windowID: two.key), "the busy window is the destination's")
            XCTAssertTrue($0.localizedDescription.contains(two.key), $0.localizedDescription)
            XCTAssertTrue($0.localizedDescription.contains("retrying is safe"), $0.localizedDescription)
        }
        settle()

        assertView(busy)
        assertNoSeededPaneClosed()
    }

    // MARK: - Other window

    func test_a_move_to_another_window_leaves_both_views_alone() throws {
        let windows = try makeWorkspace()
        let (one, two) = (windows[0], windows[1])
        let before = workspaceView()
        let order = NSApp.orderedWindows.map(\.windowNumber)
        let runtime = try XCTUnwrap(adapters[PaneID("a1")])
        var saves = 0
        two.onWorkspaceStateDidChange = { saves += 1 }

        let result = try send(["--to-worklane", "wl_y"], from: "a1", in: one, worklane: "wl_a")
        settle()

        XCTAssertEqual(result.stdout ?? "", "")
        var expected = before
        expected.edit(one.key) { window in
            window.edit("wl_a") { $0.paneIDs = ["a2"]; $0.focusedPaneID = "a2" }
            window.readyPaneIDs.remove("a1")
        }
        expected.edit(two.key) { window in
            window.edit("wl_y") { $0.paneIDs.append("a1") }
            window.readyPaneIDs.insert("a1")
        }
        assertView(expected)
        XCTAssertEqual(NSApp.orderedWindows.map(\.windowNumber), order, "no window was raised")
        XCTAssertNil(two.lastNavigateRequestPaneIDForTesting)
        XCTAssertGreaterThan(saves, 0, "the workspace snapshot is scheduled")
        assertNoSeededPaneClosed()
        assertSameRuntime(runtime, for: "a1")
    }

    func test_a_move_into_the_active_worklane_of_another_window_keeps_its_keyboard_focus() throws {
        let windows = try makeWorkspace()
        let (one, two) = (windows[0], windows[1])
        let before = workspaceView()
        assertKeyboard(in: one, goesTo: "a1")
        assertKeyboard(in: two, goesTo: "x1")
        let runtime = try XCTUnwrap(adapters[PaneID("b2")])

        try send(["--to-worklane", "wl_x"], from: "b2", in: one, worklane: "wl_b")
        settle("window rendered", delay: 0.3)

        var expected = before
        expected.edit(one.key) { window in
            window.edit("wl_b") { $0.paneIDs = ["b1"] }
            window.readyPaneIDs.remove("b2")
        }
        expected.edit(two.key) { window in
            window.edit("wl_x") { $0.paneIDs.append("b2") }
            window.readyPaneIDs.insert("b2")
        }
        assertView(expected)
        XCTAssertEqual(two.rootViewControllerForTesting.focusedPaneIDForTesting, PaneID("x1"))
        assertWindowShows(one, worklane: "wl_a", panes: ["a1", "a2"], keyboardTo: "a1")
        assertWindowShows(two, worklane: "wl_x", panes: ["x1", "x2", "b2"], keyboardTo: "x1")
        assertNoSeededPaneClosed()
        assertSameRuntime(runtime, for: "b2")
    }

    func test_follow_selects_the_destination_worklane_of_the_other_window_without_raising_it() throws {
        let windows = try makeWorkspace()
        let (one, two) = (windows[0], windows[1])
        let before = workspaceView()
        let order = NSApp.orderedWindows.map(\.windowNumber)
        let runtime = try XCTUnwrap(adapters[PaneID("a1")])

        try send(["--to-worklane", "wl_y", "--follow"], from: "a1", in: one, worklane: "wl_a")
        settle()

        let after = workspaceView()
        XCTAssertEqual(after[two.key]?.activeWorklaneID, "wl_y")
        XCTAssertEqual(after[two.key]?.worklanes["wl_y"]?.paneIDs, ["y1", "a1"])
        XCTAssertEqual(after[two.key]?.worklanes["wl_y"]?.focusedPaneID, "a1")
        XCTAssertEqual(after[one.key]?.activeWorklaneID, before[one.key]?.activeWorklaneID)
        XCTAssertEqual(after[one.key]?.worklanes["wl_a"]?.paneIDs, ["a2"])
        XCTAssertEqual(NSApp.orderedWindows.map(\.windowNumber), order, "the menu path does not raise the window either")
        XCTAssertNil(two.lastNavigateRequestPaneIDForTesting)
        assertNoSeededPaneClosed()
        assertSameRuntime(runtime, for: "a1")
    }

    /// Documented effect of the menu path, which the command shares: an overlay
    /// follows its owner inside a window and closes when the owner leaves it.
    func test_a_move_to_another_window_closes_the_overlays_of_the_pane_but_not_the_pane() throws {
        let windows = try makeWorkspace()
        let (one, two) = (windows[0], windows[1])
        let overlayID = try one.openOverlay(
            on: PaneID("a1"),
            options: PaneOverlayIPCOptions(
                command: "/bin/sleep 30", workingDirectory: "/tmp", wait: true,
                follow: false, notify: false, sizePercent: 100, placement: .pane
            )
        ).id
        settle("overlay mounted", delay: 0.3)
        let overlay = try XCTUnwrap(adapters[overlayID])
        XCTAssertEqual(overlay.closeCount, 0)
        XCTAssertNotNil(one.worklaneStore.worklaneIndex(containingPane: overlayID))
        let runtime = try XCTUnwrap(adapters[PaneID("a1")])

        try send(["--to-worklane", "wl_y"], from: "a1", in: one, worklane: "wl_a")
        settle("overlay closed", delay: 0.3)

        XCTAssertEqual(overlay.closeCount, 1, "the overlay's terminal was closed")
        XCTAssertNil(one.worklaneStore.worklaneIndex(containingPane: overlayID))
        XCTAssertNil(two.worklaneStore.worklaneIndex(containingPane: overlayID))
        XCTAssertEqual(workspaceView()[two.key]?.worklanes["wl_y"]?.paneIDs, ["y1", "a1"])
        assertNoSeededPaneClosed()
        assertSameRuntime(runtime, for: "a1")
    }

    // MARK: - Overlays of the moved pane
    //
    // The move does to overlays what the "Move to worklane" menu does: both
    // reach the same store transfer. Each test moves one pane with the command
    // and one with the menu's calls, in the same workspace, and expects the
    // same outcome for both.

    /// A pane overlay is attached to its pane and goes where the pane goes.
    func test_a_pane_overlay_follows_its_pane_within_a_window_as_it_does_for_the_menu() throws {
        let one = try makeWorkspace()[0]
        let overlays = [
            (id: try openOverlay(in: one, on: "a1", placement: .pane), owner: "a1"),
            (id: try openOverlay(in: one, on: "b1", placement: .pane), owner: "b1"),
        ]
        let terminals = try overlays.map { try XCTUnwrap(adapters[$0.id]) }

        try send(["--to-worklane", "wl_c"], from: "a1", in: one, worklane: "wl_a")
        one.transferPaneToWorklaneInThisWindow(paneID: PaneID("b1"), targetWorklaneID: WorklaneID("wl_c"))
        settle("window rendered", delay: 0.3)

        for overlay in overlays {
            let place = overlayPlace(overlay.id, in: one)
            XCTAssertEqual(place?.worklane, "wl_c", "the overlay of \(overlay.owner) went with it")
            XCTAssertEqual(place?.owner, overlay.owner)
        }
        XCTAssertEqual(terminals.map(\.closeCount), [0, 0], "the overlays keep running")
        assertNoSeededPaneClosed()
    }

    /// A worklane overlay belongs to the worklane: it stays, held by a pane
    /// that is still there.
    func test_a_worklane_overlay_stays_in_its_worklane_when_its_pane_moves_within_a_window() throws {
        let one = try makeWorkspace()[0]
        let overlays = [
            (id: try openOverlay(in: one, on: "a1", placement: .worklane), worklane: "wl_a", heldBy: "a2"),
            (id: try openOverlay(in: one, on: "b1", placement: .worklane), worklane: "wl_b", heldBy: "b2"),
        ]
        let terminals = try overlays.map { try XCTUnwrap(adapters[$0.id]) }

        try send(["--to-worklane", "wl_c"], from: "a1", in: one, worklane: "wl_a")
        one.transferPaneToWorklaneInThisWindow(paneID: PaneID("b1"), targetWorklaneID: WorklaneID("wl_c"))
        settle("window rendered", delay: 0.3)

        for overlay in overlays {
            let place = overlayPlace(overlay.id, in: one)
            XCTAssertEqual(place?.worklane, overlay.worklane, "the overlay stays in \(overlay.worklane)")
            XCTAssertEqual(place?.owner, overlay.heldBy, "and is held by a pane that is still there")
        }
        XCTAssertEqual(terminals.map(\.closeCount), [0, 0], "the overlays keep running")
        assertNoSeededPaneClosed()
    }

    /// With no pane left to hold it, the overlay goes with the worklane.
    func test_a_worklane_overlay_closes_with_a_worklane_that_a_move_within_a_window_empties() throws {
        let one = try makeWorkspace(
            windowOne: [Spec("wl_a", ["a1"]), Spec("wl_b", ["b1", "b2"]), Spec("wl_c", ["c1"])]
        )[0]
        let overlayID = try openOverlay(in: one, on: "a1", placement: .worklane)
        let overlay = try XCTUnwrap(adapters[overlayID])

        try send(["--to-worklane", "wl_c"], from: "a1", in: one, worklane: "wl_a")
        settle("overlay closed", delay: 0.3)

        let after = try XCTUnwrap(workspaceView()[one.key])
        XCTAssertEqual(after.order, ["wl_b", "wl_c"])
        XCTAssertEqual(after.worklanes["wl_c"]?.paneIDs, ["c1", "a1"], "the overlay did not follow")
        XCTAssertNil(overlayPlace(overlayID, in: one))
        XCTAssertEqual(overlay.closeCount, 1, "the overlay was closed")
        assertNoSeededPaneClosed()
    }

    /// A pane overlay cannot follow its pane into another window, and a
    /// worklane overlay stays with the worklane that still has panes.
    func test_a_move_to_another_window_leaves_worklane_overlays_in_place_as_it_does_for_the_menu() throws {
        let windows = try makeWorkspace()
        let (one, two) = (windows[0], windows[1])
        let overlays = [
            (id: try openOverlay(in: one, on: "a1", placement: .worklane), worklane: "wl_a", heldBy: "a2"),
            (id: try openOverlay(in: one, on: "b1", placement: .worklane), worklane: "wl_b", heldBy: "b2"),
        ]
        let terminals = try overlays.map { try XCTUnwrap(adapters[$0.id]) }

        try send(["--to-worklane", "wl_y"], from: "a1", in: one, worklane: "wl_a")
        moveAsTheMenuDoes(pane: "b1", from: one, to: two, worklane: "wl_y")
        settle("window rendered", delay: 0.3)

        for overlay in overlays {
            let place = overlayPlace(overlay.id, in: one)
            XCTAssertEqual(place?.worklane, overlay.worklane, "the overlay stays in the window the pane left")
            XCTAssertEqual(place?.owner, overlay.heldBy)
            XCTAssertNil(overlayPlace(overlay.id, in: two))
        }
        XCTAssertEqual(terminals.map(\.closeCount), [0, 0], "the overlays keep running")
        assertNoSeededPaneClosed()
    }

    /// With no pane left to hold it, a worklane overlay closes with its worklane.
    func test_a_worklane_overlay_closes_with_a_worklane_that_a_move_to_another_window_empties() throws {
        let windows = try makeWorkspace(
            windowOne: [Spec("wl_a", ["a1", "a2"]), Spec("wl_b", ["b1"]), Spec("wl_c", ["c1"])]
        )
        let (one, two) = (windows[0], windows[1])
        let overlays = [
            try openOverlay(in: one, on: "b1", placement: .worklane),
            try openOverlay(in: one, on: "c1", placement: .worklane),
        ]
        let terminals = try overlays.map { try XCTUnwrap(adapters[$0]) }

        try send(["--to-worklane", "wl_y"], from: "b1", in: one, worklane: "wl_b")
        moveAsTheMenuDoes(pane: "c1", from: one, to: two, worklane: "wl_y")
        settle("overlays closed", delay: 0.3)

        XCTAssertEqual(workspaceView()[one.key]?.order, ["wl_a"], "both worklanes went with their only pane")
        for overlay in overlays {
            XCTAssertNil(overlayPlace(overlay, in: one))
            XCTAssertNil(overlayPlace(overlay, in: two))
        }
        XCTAssertEqual(terminals.map(\.closeCount), [1, 1], "the overlays were closed")
        assertNoSeededPaneClosed()
    }

    // MARK: - An overlay left behind by a move
    //
    // A worklane overlay does not leave with its pane. These tests say what
    // state it is in afterwards, once for the command and once for the menu:
    // held by a pane that is still there, listed for it, closable, and kept
    // out of the saved workspace, which restores without it.

    func test_a_worklane_overlay_left_behind_by_a_move_within_a_window_is_safe() throws {
        try checkWorklaneOverlayLeftBehind(by: .command, to: .sameWindow(worklane: "wl_c"))
    }

    func test_a_worklane_overlay_left_behind_by_the_menu_within_a_window_is_the_same() throws {
        try checkWorklaneOverlayLeftBehind(by: .menu, to: .sameWindow(worklane: "wl_c"))
    }

    func test_a_worklane_overlay_left_behind_by_a_move_to_another_window_is_safe() throws {
        try checkWorklaneOverlayLeftBehind(by: .command, to: .otherWindow(worklane: "wl_y"))
    }

    func test_a_worklane_overlay_left_behind_by_the_menu_in_another_window_is_the_same() throws {
        try checkWorklaneOverlayLeftBehind(by: .menu, to: .otherWindow(worklane: "wl_y"))
    }

    private enum Mover {
        case command
        case menu
    }

    private enum Destination {
        case sameWindow(worklane: String)
        case otherWindow(worklane: String)

        var worklane: String {
            switch self {
            case .sameWindow(let worklane), .otherWindow(let worklane): worklane
            }
        }
    }

    /// `a1` owns a worklane overlay and leaves `wl_a`, which keeps `a2`.
    private func checkWorklaneOverlayLeftBehind(
        by mover: Mover,
        to destination: Destination,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let windows = try makeWorkspace()
        let (one, two) = (windows[0], windows[1])
        let target: MainWindowController
        switch destination {
        case .sameWindow: target = one
        case .otherWindow: target = two
        }
        let overlayID = try openOverlay(in: one, on: "a1", placement: .worklane)
        let overlay = try XCTUnwrap(adapters[overlayID], file: file, line: line)

        switch (mover, destination) {
        case (.command, _):
            try send(["--to-worklane", destination.worklane], from: "a1", in: one, worklane: "wl_a")
        case (.menu, .sameWindow):
            one.transferPaneToWorklaneInThisWindow(paneID: PaneID("a1"), targetWorklaneID: WorklaneID(destination.worklane))
        case (.menu, .otherWindow):
            moveAsTheMenuDoes(pane: "a1", from: one, to: two, worklane: destination.worklane, file: file, line: line)
        }
        settle("window rendered", delay: 0.3)

        // It is held by a pane that is still there, and nothing else has it.
        let place = overlayPlace(overlayID, in: one)
        XCTAssertEqual(place?.worklane, "wl_a", "the overlay stays in the worklane", file: file, line: line)
        XCTAssertEqual(place?.owner, "a2", "held by the pane that is still there", file: file, line: line)
        if case .otherWindow = destination {
            XCTAssertNil(overlayPlace(overlayID, in: two), "the destination window does not have it", file: file, line: line)
        }
        XCTAssertEqual(overlay.closeCount, 0, "its terminal keeps running", file: file, line: line)

        // `zentty overlay list` shows it for the pane that holds it, and not for the one that left.
        let listed = try listedOverlays(of: "a2", in: one)
        XCTAssertEqual(listed.map(\.id), [overlayID.rawValue], file: file, line: line)
        XCTAssertEqual(listed.first?.paneID, "a2", file: file, line: line)
        XCTAssertEqual(listed.first?.worklaneID, "wl_a", file: file, line: line)
        XCTAssertEqual(listed.first?.placement, "worklane", file: file, line: line)
        XCTAssertEqual(try listedOverlays(of: "a1", in: target).map(\.id), [], file: file, line: line)

        // The saved workspace leaves it out and restores: a1 where it went, a2 alone in wl_a.
        let restored = try restoredWorkspace(of: [one, two])
        XCTAssertEqual(restored[one.key]?["wl_a"], ["a2"], file: file, line: line)
        XCTAssertEqual(restored[target.key]?[destination.worklane]?.contains("a1"), true, file: file, line: line)
        for (window, worklanes) in restored {
            for (worklane, paneIDs) in worklanes {
                XCTAssertFalse(paneIDs.contains(overlayID.rawValue), "\(worklane) of \(window.prefix(7)) restores without it", file: file, line: line)
            }
        }

        // It closes, and only it.
        try one.closeOverlay(on: PaneID("a2"))
        settle("overlay closed", delay: 0.3)
        XCTAssertNil(overlayPlace(overlayID, in: one), file: file, line: line)
        XCTAssertEqual(overlay.closeCount, 1, "closing it closes its terminal", file: file, line: line)
        XCTAssertEqual(workspaceView()[one.key]?.worklanes["wl_a"]?.paneIDs, ["a2"], file: file, line: line)
        XCTAssertEqual(try listedOverlays(of: "a2", in: one).map(\.id), [], file: file, line: line)
        assertNoSeededPaneClosed(file: file, line: line)
    }

    private struct ListedOverlay: Decodable {
        let id: String
        let paneID: String
        let worklaneID: String
        let placement: String
    }

    /// What `zentty overlay list` answers for `pane`.
    private func listedOverlays(of pane: String, in window: MainWindowController) throws -> [ListedOverlay] {
        try JSONDecoder().decode([ListedOverlay].self, from: Data(window.overlayListJSON(on: PaneID(pane)).utf8))
    }

    /// The workspace as the app saves it, written out, read back and imported
    /// like a relaunch: pane IDs by worklane by window.
    private func restoredWorkspace(of windows: [MainWindowController]) throws -> [String: [String: [String]]] {
        let recipe = WorkspaceRecipe(windows: windows.map(\.workspaceRecipeWindow))
        let decoded = WorkspaceRecipeMigration.migrate(
            try JSONDecoder().decode(WorkspaceRecipe.self, from: try JSONEncoder().encode(recipe))
        )
        var restored: [String: [String: [String]]] = [:]
        for window in decoded.windows {
            let state = WorkspaceRecipeImporter.makeWorklanes(
                from: window,
                windowID: WindowID(window.id),
                layoutContext: .fallback,
                processEnvironment: ["HOME": "/tmp"]
            )
            restored[window.id] = Dictionary(
                uniqueKeysWithValues: state.worklanes.map { ($0.id.rawValue, $0.allPanes.map(\.id.rawValue)) }
            )
        }
        return restored
    }

    /// The calls "Move to worklane" makes for another window (`AppDelegate.movePaneToWorklane`).
    private func moveAsTheMenuDoes(
        pane: String,
        from source: MainWindowController,
        to destination: MainWindowController,
        worklane: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard let extracted = source.extractPaneForCrossWindowTransfer(paneID: PaneID(pane)) else {
            return XCTFail("\(pane) did not leave its window", file: file, line: line)
        }
        XCTAssertTrue(
            destination.acceptCrossWindowPane(
                payload: extracted.payload, runtime: extracted.runtime, targetWorklaneID: WorklaneID(worklane)
            ),
            file: file, line: line
        )
    }

    /// The worklane an overlay is in and the pane that holds it, or nil once it is gone.
    private func overlayPlace(_ id: PaneID, in window: MainWindowController) -> (worklane: String, owner: String?)? {
        for worklane in window.worklaneStore.worklanes where worklane.floatingPane(id: id) != nil {
            return (worklane.id.rawValue, worklane.overlayAnchor(of: id)?.owner?.rawValue)
        }
        return nil
    }

    /// The source window keeps its fallback from before this command: when the
    /// worklane on screen empties, it shows its first worklane.
    func test_when_the_active_worklane_of_the_source_window_empties_it_shows_its_first_worklane() throws {
        let windows = try makeWorkspace(
            windowOne: [Spec("wl_a", ["a1", "a2"]), Spec("wl_b", ["b1"]), Spec("wl_c", ["c1"])],
            windowOneActive: "wl_b"
        )
        let (one, two) = (windows[0], windows[1])
        let before = workspaceView()
        XCTAssertEqual(before[one.key]?.activeWorklaneID, "wl_b")

        try send(["--to-worklane", "wl_y"], from: "b1", in: one, worklane: "wl_b")
        settle()

        var expected = before
        expected.edit(one.key) { window in
            window.worklanes.removeValue(forKey: "wl_b")
            window.order = ["wl_a", "wl_c"]
            window.activeWorklaneID = "wl_a"
            window.readyPaneIDs.remove("b1")
        }
        expected.edit(two.key) { window in
            window.edit("wl_y") { $0.paneIDs.append("b1") }
            window.readyPaneIDs.insert("b1")
        }
        assertView(expected)
        assertNoSeededPaneClosed()
    }

    func test_moving_the_last_pane_of_a_window_closes_that_window_and_keeps_the_pane_alive() throws {
        let windows = try makeWorkspace(windowTwo: [Spec("wl_x", ["x1"])])
        let (one, two) = (windows[0], windows[1])
        let before = workspaceView()
        let runtime = try XCTUnwrap(adapters[PaneID("x1")])

        try send(["--to-worklane", "wl_b"], from: "x1", in: two, worklane: "wl_x")
        settle("source window closed")

        XCTAssertEqual(delegate?.windowControllerCount, 1)
        var expected = before
        expected.windows.removeValue(forKey: two.key)
        expected.edit(one.key) { window in
            window.edit("wl_b") { $0.paneIDs.append("x1") }
            window.readyPaneIDs.insert("x1")
        }
        assertView(expected)
        assertNoSeededPaneClosed()
        assertSameRuntime(runtime, for: "x1")
    }

    // MARK: - A destination that does not take the pane

    /// The accept after the extract cannot fail while the handler runs on the
    /// main actor, so the way back is exercised through its own entry point:
    /// extract, a refused accept, then what the handler does about it.
    func test_a_pane_the_destination_refused_goes_back_to_its_worklane() throws {
        let windows = try makeWorkspace()
        let (one, two) = (windows[0], windows[1])
        let before = workspaceView()
        let runtime = try XCTUnwrap(adapters[PaneID("a1")])

        let extracted = try XCTUnwrap(one.extractPaneForCrossWindowTransfer(paneID: PaneID("a1")))
        XCTAssertFalse(two.acceptCrossWindowPane(
            payload: extracted.payload, runtime: extracted.runtime, targetWorklaneID: WorklaneID("wl_gone")
        ), "the destination refuses a worklane it does not have")
        XCTAssertTrue(PaneMoveIPCHandler.putBack(
            extracted.payload, runtime: extracted.runtime, into: one, worklane: WorklaneID("wl_a")
        ))
        settle("window rendered", delay: 0.3)

        var expected = before
        expected.edit(one.key) { window in
            window.edit("wl_a") { $0.paneIDs = ["a2", "a1"]; $0.focusedPaneID = "a2" }
        }
        assertView(expected)
        assertNoSeededPaneClosed()
        assertSameRuntime(runtime, for: "a1")
    }

    func test_a_pane_the_destination_refused_goes_to_the_worklane_on_screen_when_its_own_is_gone() throws {
        let windows = try makeWorkspace(
            windowOne: [Spec("wl_a", ["a1", "a2"]), Spec("wl_b", ["b1"]), Spec("wl_c", ["c1"])]
        )
        let (one, two) = (windows[0], windows[1])
        let before = workspaceView()
        let runtime = try XCTUnwrap(adapters[PaneID("b1")])

        let extracted = try XCTUnwrap(one.extractPaneForCrossWindowTransfer(paneID: PaneID("b1")))
        XCTAssertTrue(extracted.payload.sourceWorklaneRemoved)
        XCTAssertFalse(two.acceptCrossWindowPane(
            payload: extracted.payload, runtime: extracted.runtime, targetWorklaneID: WorklaneID("wl_gone")
        ))
        XCTAssertTrue(PaneMoveIPCHandler.putBack(
            extracted.payload, runtime: extracted.runtime, into: one, worklane: WorklaneID("wl_b")
        ))
        settle("window rendered", delay: 0.3)

        var expected = before
        expected.edit(one.key) { window in
            window.worklanes.removeValue(forKey: "wl_b")
            window.order = ["wl_a", "wl_c"]
            window.edit("wl_a") { $0.paneIDs.append("b1") }
        }
        assertView(expected)
        assertNoSeededPaneClosed()
        assertSameRuntime(runtime, for: "b1")
    }

    /// The one case the existing window APIs cannot cover: a window left with
    /// no worklane. The handler cannot get there (the destination is checked
    /// on the same actor, just before the extract), and this pins that the
    /// answer is "no", not a pane silently added to nothing.
    func test_a_pane_cannot_go_back_to_a_window_that_has_no_worklane_left() throws {
        let windows = try makeWorkspace(windowTwo: [Spec("wl_x", ["x1"])])
        let (one, two) = (windows[0], windows[1])

        let extracted = try XCTUnwrap(two.extractPaneForCrossWindowTransfer(paneID: PaneID("x1")))
        XCTAssertTrue(two.worklaneStore.worklanes.isEmpty)
        XCTAssertFalse(PaneMoveIPCHandler.putBack(
            extracted.payload, runtime: extracted.runtime, into: two, worklane: WorklaneID("wl_x")
        ))
        XCTAssertNil(one.worklaneStore.worklaneIndex(containingPane: PaneID("x1")))
    }

    // MARK: - Duplicate worklane IDs

    func test_a_destination_in_the_panes_own_window_wins_over_the_same_id_elsewhere() throws {
        let windows = try makeWorkspace(
            windowOne: [Spec("wl_a", ["a1", "a2"]), Spec("wl_shared", ["s1"])],
            windowTwo: [Spec("wl_x", ["x1"]), Spec("wl_shared", ["t1"])]
        )
        let (one, two) = (windows[0], windows[1])
        let before = workspaceView()

        try send(["--to-worklane", "wl_shared"], from: "a1", in: one, worklane: "wl_a")
        settle()

        var expected = before
        expected.edit(one.key) { window in
            window.edit("wl_a") { $0.paneIDs = ["a2"]; $0.focusedPaneID = "a2" }
            window.edit("wl_shared") { $0.paneIDs.append("a1") }
        }
        assertView(expected)
        XCTAssertEqual(workspaceView()[two.key]?.worklanes["wl_shared"]?.paneIDs, ["t1"])
        assertNoSeededPaneClosed()
    }

    func test_the_same_id_in_two_other_windows_is_ambiguous_and_names_both() throws {
        let windows = try makeWorkspace(
            windowTwo: [Spec("wl_x", ["x1"]), Spec("wl_shared", ["t1"])],
            windowThree: [Spec("wl_z", ["z1"]), Spec("wl_shared", ["u1"])]
        )
        let before = workspaceView()
        let expectedWindowIDs = [windows[1].key, windows[2].key]

        XCTAssertThrowsError(try send(["--to-worklane", "wl_shared"], from: "a1", in: windows[0], worklane: "wl_a")) {
            guard case .ambiguousDestination(let worklaneID, let windowIDs)? = $0 as? PaneMoveIPCError else {
                return XCTFail("unexpected error \($0)")
            }
            XCTAssertEqual(worklaneID, "wl_shared")
            XCTAssertEqual(windowIDs.sorted(), expectedWindowIDs.sorted())
            for windowID in expectedWindowIDs {
                XCTAssertTrue($0.localizedDescription.contains(windowID), $0.localizedDescription)
            }
        }
        settle()

        assertView(before)
        assertNoSeededPaneClosed()
    }

    // MARK: - Calls after the move

    /// The moved shell keeps `ZENTTY_WORKLANE_ID` and `ZENTTY_WINDOW_ID` from
    /// before the move (the known limitation); a `.pane` request carrying them
    /// still finds the pane by its ID.
    func test_a_follow_up_request_with_the_old_target_reaches_the_moved_pane() throws {
        let windows = try makeWorkspace()
        let (one, two) = (windows[0], windows[1])
        let oldTarget = AgentIPCTarget(windowID: one.windowID, worklaneID: WorklaneID("wl_b"), paneID: PaneID("b2"))
        try send(["--to-worklane", "wl_y"], from: "b2", in: one, worklane: "wl_b")
        settle()

        let delegate = try XCTUnwrap(delegate)
        let resolved = try XCTUnwrap(PaneIPCHandler.resolveTarget(oldTarget, appDelegate: delegate))
        XCTAssertTrue(resolved.windowController === two)
        XCTAssertEqual(resolved.target.worklaneID, WorklaneID("wl_y"))
        XCTAssertEqual(resolved.target.paneID, PaneID("b2"))

        let focus = AgentIPCRequest(
            kind: .pane, arguments: [], standardInput: nil, environment: [:],
            expectsResponse: true, subcommand: PaneIPCSubcommand.focus.rawValue
        )
        _ = try PaneIPCHandler.dispatch(
            subcommand: .focus,
            request: focus,
            target: resolved.target,
            windowController: resolved.windowController,
            appDelegate: delegate
        )
        XCTAssertEqual(workspaceView()[two.key]?.worklanes["wl_y"]?.focusedPaneID, "b2")
        assertNoSeededPaneClosed()
    }

    // MARK: - Calls after the move, through the server

    /// A pane token is bound to the window and worklane its pane was in when
    /// its shell started, and the server checks it after it resolves the
    /// target. What a moved pane can still do is therefore decided there, so
    /// these requests go through the server's own socket and validation.
    func test_after_a_move_within_a_window_only_a_request_without_selectors_reaches_the_pane() throws {
        let one = try makeWorkspace()[0]
        let (server, socket) = try startServer()
        let old = environment(of: "b2", in: one, worklane: "wl_b", server: server)

        let moved = try sendThroughServer(.paneMove, ["--to-worklane", "wl_c"], environment: old, to: socket)
        XCTAssertTrue(moved.ok, "\(String(describing: moved.error))")
        settle()
        XCTAssertEqual(workspaceView()[one.key]?.worklanes["wl_c"]?.paneIDs, ["c1", "b2"])

        let named = try sendThroughServer(.focus, ["--pane-id", "b2"], environment: old, to: socket)
        XCTAssertFalse(named.ok)
        XCTAssertEqual(named.error?.code, "invalid_pane_token", "the pre-move token names wl_b")
        XCTAssertEqual(workspaceView()[one.key]?.activeWorklaneID, "wl_a", "the refused request changed nothing")

        let withoutSelectors = try sendThroughServer(.focus, [], environment: old, to: socket)
        XCTAssertTrue(withoutSelectors.ok, "\(String(describing: withoutSelectors.error))")
        XCTAssertEqual(workspaceView()[one.key]?.activeWorklaneID, "wl_c")
        XCTAssertEqual(workspaceView()[one.key]?.worklanes["wl_c"]?.focusedPaneID, "b2")

        // Listing again gives the new location and a token for it.
        one.worklaneStore.selectWorklane(id: WorklaneID("wl_a"))
        let renewed = try sendThroughServer(
            .focus,
            ["--pane-id", "b2", "--pane-token", server.paneToken(windowID: one.windowID, worklaneID: WorklaneID("wl_c"), paneID: PaneID("b2"))],
            environment: old,
            to: socket
        )
        XCTAssertTrue(renewed.ok, "\(String(describing: renewed.error))")
        XCTAssertEqual(workspaceView()[one.key]?.activeWorklaneID, "wl_c")
        assertNoSeededPaneClosed()
    }

    func test_after_a_move_to_another_window_only_a_request_without_selectors_reaches_the_pane() throws {
        let windows = try makeWorkspace()
        let (one, two) = (windows[0], windows[1])
        let (server, socket) = try startServer()
        let old = environment(of: "b2", in: one, worklane: "wl_b", server: server)

        let moved = try sendThroughServer(.paneMove, ["--to-worklane", "wl_y"], environment: old, to: socket)
        XCTAssertTrue(moved.ok, "\(String(describing: moved.error))")
        settle()
        XCTAssertEqual(workspaceView()[two.key]?.worklanes["wl_y"]?.paneIDs, ["y1", "b2"])

        let named = try sendThroughServer(.focus, ["--pane-id", "b2"], environment: old, to: socket)
        XCTAssertEqual(named.error?.code, "pane_not_found", "the environment names the window the pane left")
        let namedWithWindow = try sendThroughServer(
            .focus, ["--window-id", two.key, "--pane-id", "b2"], environment: old, to: socket
        )
        XCTAssertEqual(namedWithWindow.error?.code, "invalid_pane_token", "and its token names the old location")
        XCTAssertEqual(workspaceView()[two.key]?.activeWorklaneID, "wl_x", "the refused requests changed nothing")

        let withoutSelectors = try sendThroughServer(.focus, [], environment: old, to: socket)
        XCTAssertTrue(withoutSelectors.ok, "\(String(describing: withoutSelectors.error))")
        XCTAssertEqual(workspaceView()[two.key]?.activeWorklaneID, "wl_y")
        XCTAssertEqual(workspaceView()[two.key]?.worklanes["wl_y"]?.focusedPaneID, "b2")

        two.worklaneStore.selectWorklane(id: WorklaneID("wl_x"))
        let renewed = try sendThroughServer(
            .focus,
            [
                "--window-id", two.key, "--pane-id", "b2",
                "--pane-token", server.paneToken(windowID: two.windowID, worklaneID: WorklaneID("wl_y"), paneID: PaneID("b2")),
            ],
            environment: old,
            to: socket
        )
        XCTAssertTrue(renewed.ok, "\(String(describing: renewed.error))")
        XCTAssertEqual(workspaceView()[two.key]?.activeWorklaneID, "wl_y")
        assertNoSeededPaneClosed()
    }

    /// A shell whose pane is gone still carries a token the server accepts for
    /// the place it was, so the handler is what refuses: a move needs a pane to move.
    func test_a_request_from_a_pane_that_is_gone_fails_through_the_server_and_changes_nothing() throws {
        let one = try makeWorkspace()[0]
        let (server, socket) = try startServer()
        let gone = environment(of: "closed_pane", in: one, worklane: "wl_a", server: server)
        let before = workspaceView()

        let answer = try sendThroughServer(.paneMove, ["--to-worklane", "wl_b"], environment: gone, to: socket)

        XCTAssertFalse(answer.ok)
        XCTAssertEqual(answer.error?.code, "pane_not_found")
        settle()
        assertView(before)
        assertNoSeededPaneClosed()
    }

    /// The environment a pane's shell was started with.
    private func environment(
        of pane: String,
        in window: MainWindowController,
        worklane: String,
        server: AgentIPCServer
    ) -> [String: String] {
        [
            "ZENTTY_WINDOW_ID": window.key,
            "ZENTTY_WORKLANE_ID": worklane,
            "ZENTTY_PANE_ID": pane,
            "ZENTTY_PANE_TOKEN": server.paneToken(
                windowID: window.windowID, worklaneID: WorklaneID(worklane), paneID: PaneID(pane)
            ),
        ]
    }

    private func startServer() throws -> (AgentIPCServer, String) {
        // Short and outside NSTemporaryDirectory(): `sockaddr_un` paths are capped at 104 bytes.
        let directory = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("zt-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let server = AgentIPCServer(
            authentication: AgentIPCAuthentication(secret: "pane-move-hosted-test-secret"),
            instanceID: "panemovetest",
            baseRuntimeDirectory: directory
        )
        addTeardownBlock {
            server.stop()
            try? FileManager.default.removeItem(at: directory)
        }
        return (server, try XCTUnwrap(server.startIfNeeded(), "server failed to start"))
    }

    /// One `.pane` request over the socket, answered by the server's own token
    /// check and handlers. The round trip runs off the main thread, which the
    /// server needs free to resolve the target on the main actor.
    private func sendThroughServer(
        _ subcommand: PaneIPCSubcommand,
        _ arguments: [String],
        environment: [String: String],
        to socketPath: String
    ) throws -> AgentIPCResponse {
        let request = AgentIPCRequest(
            kind: .pane, arguments: arguments, standardInput: nil, environment: environment,
            expectsResponse: true, subcommand: subcommand.rawValue
        )
        let answered = expectation(description: "server answered")
        let outcome = ServerAnswer()
        DispatchQueue.global().async {
            outcome.result = Result { try Self.roundTrip(request, to: socketPath) }
            answered.fulfill()
        }
        wait(for: [answered], timeout: 10)
        return try XCTUnwrap(outcome.result, "no answer from the server").get()
    }

    private final class ServerAnswer: @unchecked Sendable {
        var result: Result<AgentIPCResponse, Error>?
    }

    /// Writes one request line and reads one response line.
    private nonisolated static func roundTrip(_ request: AgentIPCRequest, to socketPath: String) throws -> AgentIPCResponse {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw POSIXError(.EIO) }
        defer { close(descriptor) }

        var timeout = timeval(tv_sec: 8, tv_usec: 0)
        _ = setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = socketPath.utf8CString
        guard path.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw POSIXError(.ENAMETOOLONG) }
        _ = withUnsafeMutablePointer(to: &address.sun_path.0) { pointer in
            path.withUnsafeBufferPointer { memcpy(pointer, $0.baseAddress, $0.count) }
        }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

        var payload = try JSONEncoder().encode(request)
        payload.append(UInt8(ascii: "\n"))
        let written = payload.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
        guard written == payload.count else { throw POSIXError(.EIO) }

        var received = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while !received.contains(UInt8(ascii: "\n")) {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            guard count > 0 else { break }
            received.append(buffer, count: count)
        }
        let line = received.prefix { $0 != UInt8(ascii: "\n") }
        return try JSONDecoder().decode(AgentIPCResponse.self, from: Data(line))
    }

    // MARK: - Fixture

    private struct Spec {
        let id: String
        let panes: [String]

        init(_ id: String, _ panes: [String]) {
            self.id = id
            self.panes = panes
        }
    }

    /// Window one: wl_a (active), wl_b, wl_c. Window two: wl_x (active), wl_y.
    /// A ready badge on every pane, the first pane of each worklane focused.
    @discardableResult
    private func makeWorkspace(
        windowOne: [Spec] = [Spec("wl_a", ["a1", "a2"]), Spec("wl_b", ["b1", "b2"]), Spec("wl_c", ["c1"])],
        windowTwo: [Spec] = [Spec("wl_x", ["x1", "x2"]), Spec("wl_y", ["y1"])],
        windowThree: [Spec]? = nil,
        windowOneActive: String? = nil
    ) throws -> [MainWindowController] {
        NSApp.mainMenu = nil
        let delegate = AppDelegate(runtimeRegistryFactory: { [weak self] in
            PaneRuntimeRegistry(adapterFactory: { paneID in
                let adapter = HostedSpyTerminalAdapter()
                self?.adapters[paneID] = adapter
                self?.adapterCreations.append(paneID)
                return adapter
            })
        })
        self.delegate = delegate
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let specs = [windowOne, windowTwo] + (windowThree.map { [$0] } ?? [])
        for _ in 1..<specs.count {
            delegate.newWindow(nil)
        }
        settle("windows opened")

        let controllers = delegate.windowControllersForTesting
        XCTAssertEqual(controllers.count, specs.count)
        for controller in controllers {
            // Closing the last window quits the app; the test host must survive tearDown.
            controller.requestApplicationTermination = {}
        }
        for (index, (controller, windowSpecs)) in zip(controllers, specs).enumerated() {
            let active = index == 0 ? windowOneActive ?? windowSpecs.first?.id : windowSpecs.first?.id
            controller.rootViewControllerForTesting.replaceWorklanes(
                windowSpecs.map(worklaneState),
                activeWorklaneID: active.map { WorklaneID($0) }
            )
        }
        settle("worklanes seeded", delay: 0.2)
        waitForFocusHistoryToCommit()
        return controllers
    }

    private func worklaneState(_ spec: Spec) -> WorklaneState {
        var auxiliaryStates: [PaneID: PaneAuxiliaryState] = [:]
        for pane in spec.panes {
            var auxiliaryState = PaneAuxiliaryState()
            auxiliaryState.raw.showsReadyStatus = true
            auxiliaryStates[PaneID(pane)] = auxiliaryState
            seededPaneIDs.insert(PaneID(pane))
        }
        return WorklaneState(
            id: WorklaneID(spec.id),
            title: spec.id,
            paneStripState: PaneStripState(
                panes: spec.panes.map {
                    PaneState(
                        id: PaneID($0),
                        title: $0,
                        sessionRequest: TerminalSessionRequest(workingDirectory: "/tmp")
                    )
                },
                focusedPaneID: PaneID(spec.panes[0])
            ),
            auxiliaryStateByPaneID: auxiliaryStates
        )
    }

    /// Sends a `pane move` request the way the server hands it to the handler:
    /// the caller's target resolved through the registered windows first.
    @discardableResult
    private func send(
        _ arguments: [String],
        from pane: String,
        in window: MainWindowController,
        worklane: String
    ) throws -> AgentIPCResponseResult {
        try send(arguments, from: PaneID(pane), in: window, worklane: WorklaneID(worklane))
    }

    @discardableResult
    private func send(
        _ arguments: [String],
        from pane: PaneID,
        in window: MainWindowController,
        worklane: WorklaneID
    ) throws -> AgentIPCResponseResult {
        let delegate = try XCTUnwrap(delegate)
        let request = AgentIPCRequest(
            kind: .pane, arguments: arguments, standardInput: nil, environment: [:],
            expectsResponse: true, subcommand: PaneMoveIPC.subcommand
        )
        let target = AgentIPCTarget(windowID: window.windowID, worklaneID: worklane, paneID: pane)
        guard let resolved = PaneIPCHandler.resolveTarget(target, appDelegate: delegate) else {
            throw PaneRoutingError.paneNotFound
        }
        return try PaneIPCHandler.dispatch(
            subcommand: .paneMove,
            request: request,
            target: resolved.target,
            windowController: resolved.windowController,
            appDelegate: delegate
        )
    }

    private func settle(_ description: String = "settled", delay: TimeInterval = 0.1) {
        let settled = expectation(description: description)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { settled.fulfill() }
        wait(for: [settled], timeout: 3.0)
    }

    /// Waits until no window has a focus change waiting out its debounce, so a
    /// view taken now holds everything that happened so far and a later
    /// difference in `history` or `pendingFocusEntry` was made by what the test did.
    private func waitForFocusHistoryToCommit() {
        let windows = delegate?.windowControllersForTesting ?? []
        wait(
            for: [expectation(
                for: NSPredicate { _, _ in windows.allSatisfy { $0.worklaneStore.focusHistoryController.pendingReference == nil } },
                evaluatedWith: nil
            )],
            timeout: 5
        )
    }

    /// Opens an overlay that owns `pane`, as `zentty overlay` does, and lets it mount.
    private func openOverlay(
        in window: MainWindowController,
        on pane: String,
        placement: OverlayPlacement
    ) throws -> PaneID {
        let overlayID = try window.openOverlay(
            on: PaneID(pane),
            options: PaneOverlayIPCOptions(
                command: "/bin/sleep 30", workingDirectory: "/tmp", wait: true,
                follow: false, notify: false, sizePercent: 100, placement: placement
            )
        ).id
        settle("overlay mounted", delay: 0.3)
        waitForFocusHistoryToCommit()
        return overlayID
    }

    /// `new`, twice, for the lone tile `c1` that owns an overlay: the same
    /// worklane comes back both times and nothing in the workspace changes.
    private func assertNewChangesNothingForALoneTileWithAnOverlay(
        placement: OverlayPlacement,
        active: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let one = try makeWorkspace(windowOneActive: active)[0]
        let overlayID = try openOverlay(in: one, on: "c1", placement: placement)
        let overlay = try XCTUnwrap(adapters[overlayID], file: file, line: line)
        let before = workspaceView()
        XCTAssertEqual(before[one.key]?.worklanes["wl_c"]?.paneIDs, ["c1", overlayID.rawValue], file: file, line: line)

        let first = try send(["--to-worklane", "new"], from: "c1", in: one, worklane: "wl_c")
        let retry = try send(["--to-worklane", "new"], from: "c1", in: one, worklane: "wl_c")
        settle("window rendered", delay: 0.3)

        XCTAssertEqual(first.stdout, "wl_c\n", "the worklane the pane is in", file: file, line: line)
        XCTAssertEqual(retry.stdout, "wl_c\n", "a retry is safe", file: file, line: line)
        assertView(before, file: file, line: line)
        XCTAssertEqual(overlay.closeCount, 0, "the overlay keeps running", file: file, line: line)
        assertNoSeededPaneClosed(file: file, line: line)
    }

    /// No pane a test seeded had its terminal closed: a move keeps the process.
    private func assertNoSeededPaneClosed(file: StaticString = #filePath, line: UInt = #line) {
        for paneID in seededPaneIDs {
            XCTAssertEqual(adapters[paneID]?.closeCount ?? 0, 0, "closed \(paneID.rawValue)", file: file, line: line)
        }
    }

    /// The pane still runs on the terminal it started with.
    private func assertSameRuntime(
        _ runtime: HostedSpyTerminalAdapter,
        for pane: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertTrue(adapters[PaneID(pane)] === runtime, "\(pane) kept its terminal", file: file, line: line)
        XCTAssertEqual(
            adapterCreations.filter { $0 == PaneID(pane) }.count, 1,
            "\(pane) was not recreated", file: file, line: line
        )
    }

    /// The first responder is the terminal view of `pane`: keyboard input goes
    /// there, not only the store's idea of the focused pane.
    private func assertKeyboard(
        in controller: MainWindowController,
        goesTo pane: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard let terminal = adapters[PaneID(pane)]?.spyView else {
            return XCTFail("no terminal for \(pane)", file: file, line: line)
        }
        XCTAssertTrue(
            controller.window.firstResponder === terminal,
            "keyboard input goes to \(pane)'s terminal, not \(String(describing: controller.window.firstResponder))",
            file: file, line: line
        )
    }

    /// What the window draws, not what the store holds: the sidebar highlights
    /// one worklane, the strip has views for exactly the panes of the worklane
    /// on screen (`panes`), and, when given, the keyboard goes to `keyboardTo`.
    private func assertWindowShows(
        _ controller: MainWindowController,
        worklane: String,
        panes: [String],
        keyboardTo pane: String? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard let sidebar = controller.window.contentView?.descendant(ofType: SidebarView.self) else {
            return XCTFail("no sidebar", file: file, line: line)
        }
        let summaries = sidebar.debugAccessForTesting.worklaneSummaries
        XCTAssertEqual(
            summaries.filter(\.isActive).map(\.worklaneID.rawValue), [worklane],
            "the sidebar highlights the worklane on screen", file: file, line: line
        )
        XCTAssertEqual(
            summaries.map(\.worklaneID.rawValue), controller.worklaneStore.worklanes.map(\.id.rawValue),
            "the sidebar lists the worklanes in order", file: file, line: line
        )
        let strip = controller.rootViewControllerForTesting.appCanvasViewForTesting.paneStripView
        for paneID in seededPaneIDs.sorted(by: { $0.rawValue < $1.rawValue }) {
            XCTAssertEqual(
                strip.paneContainerViewForTesting(paneID) != nil, panes.contains(paneID.rawValue),
                "\(paneID.rawValue) \(panes.contains(paneID.rawValue) ? "is drawn" : "is not drawn")",
                file: file, line: line
            )
        }
        if let pane {
            assertKeyboard(in: controller, goesTo: pane, file: file, line: line)
        }
    }

    // MARK: - Workspace view

    /// Everything a move must not disturb beyond the moved pane, as strings
    /// (window, worklane and pane IDs) so a test can spell the expectation.
    private struct WorkspaceView: Equatable {
        struct Worklane: Equatable {
            var paneIDs: [String]
            var focusedPaneID: String?
        }

        struct Window: Equatable {
            var activeWorklaneID: String
            var order: [String]
            var worklanes: [String: Worklane]
            var readyPaneIDs: Set<String>
            var history: PaneFocusHistory
            /// The entry waiting out the debounce: a move that recorded a focus
            /// change shows up here for 0.5 s before it reaches `history`.
            var pendingFocusEntry: WorklaneStore.PaneReference?

            mutating func edit(_ id: String, _ body: (inout Worklane) -> Void) {
                guard var worklane = worklanes[id] else {
                    return XCTFail("no worklane \(id)")
                }
                body(&worklane)
                worklanes[id] = worklane
            }
        }

        var windows: [String: Window]

        subscript(windowID: String) -> Window? {
            windows[windowID]
        }

        mutating func edit(_ id: String, _ body: (inout Window) -> Void) {
            guard var window = windows[id] else {
                return XCTFail("no window \(id)")
            }
            body(&window)
            windows[id] = window
        }
    }

    /// Fails once per difference, so a log line names what moved instead of
    /// dumping two whole workspaces.
    private func assertView(
        _ expected: WorkspaceView,
        _ message: String = "",
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let actual = workspaceView()
        let label = message.isEmpty ? "" : "\(message): "
        func name(_ windowID: String) -> String {
            String(windowID.prefix(7))
        }
        for windowID in Set(actual.windows.keys).union(expected.windows.keys).sorted() {
            guard let a = actual[windowID], let e = expected[windowID] else {
                XCTFail("\(label)window \(name(windowID)) \(actual[windowID] == nil ? "is gone" : "appeared")", file: file, line: line)
                continue
            }
            if a.activeWorklaneID != e.activeWorklaneID {
                XCTFail("\(label)\(name(windowID)) active worklane \(a.activeWorklaneID), expected \(e.activeWorklaneID)", file: file, line: line)
            }
            if a.order != e.order {
                XCTFail("\(label)\(name(windowID)) worklane order \(a.order), expected \(e.order)", file: file, line: line)
            }
            if a.readyPaneIDs != e.readyPaneIDs {
                XCTFail("\(label)\(name(windowID)) ready badges \(a.readyPaneIDs.sorted()), expected \(e.readyPaneIDs.sorted())", file: file, line: line)
            }
            if a.history != e.history {
                XCTFail("\(label)\(name(windowID)) focus history changed", file: file, line: line)
            }
            if a.pendingFocusEntry != e.pendingFocusEntry {
                XCTFail(
                    "\(label)\(name(windowID)) focus history entry pending \(String(describing: a.pendingFocusEntry)), expected \(String(describing: e.pendingFocusEntry))",
                    file: file, line: line
                )
            }
            for worklaneID in Set(a.worklanes.keys).union(e.worklanes.keys).sorted() where a.worklanes[worklaneID] != e.worklanes[worklaneID] {
                XCTFail(
                    "\(label)\(name(windowID)) \(worklaneID) is \(String(describing: a.worklanes[worklaneID])), expected \(String(describing: e.worklanes[worklaneID]))",
                    file: file, line: line
                )
            }
        }
    }

    private func workspaceView() -> WorkspaceView {
        var windows: [String: WorkspaceView.Window] = [:]
        for controller in delegate?.windowControllersForTesting ?? [] {
            let store = controller.worklaneStore
            windows[controller.key] = WorkspaceView.Window(
                activeWorklaneID: store.activeWorklaneID.rawValue,
                order: store.worklanes.map(\.id.rawValue),
                worklanes: Dictionary(
                    store.worklanes.map {
                        ($0.id.rawValue, .init(paneIDs: $0.allPanes.map(\.id.rawValue), focusedPaneID: $0.focusedPaneID?.rawValue))
                    },
                    uniquingKeysWith: { first, _ in first }
                ),
                readyPaneIDs: Set(store.worklanes.flatMap { worklane in
                    worklane.auxiliaryStateByPaneID.filter { $0.value.raw.showsReadyStatus }.map(\.key.rawValue)
                }),
                history: store.focusHistoryController.history,
                pendingFocusEntry: store.focusHistoryController.pendingReference
            )
        }
        return WorkspaceView(windows: windows)
    }

    /// Pane rows per worklane as the sidebar renders them.
    private func sidebarPaneRowCounts(in window: MainWindowController) -> [String: Int] {
        guard let sidebar = window.window.contentView?.descendant(ofType: SidebarView.self) else {
            XCTFail("no sidebar")
            return [:]
        }
        return Dictionary(
            sidebar.debugAccessForTesting.worklaneSummaries.map { ($0.worklaneID.rawValue, $0.paneRows.count) },
            uniquingKeysWith: { first, _ in first }
        )
    }
}

private extension MainWindowController {
    var key: String {
        windowID.rawValue
    }
}

private extension NSView {
    func descendant<T: NSView>(ofType type: T.Type) -> T? {
        if let view = self as? T {
            return view
        }
        for subview in subviews {
            if let match = subview.descendant(ofType: type) {
                return match
            }
        }
        return nil
    }
}
