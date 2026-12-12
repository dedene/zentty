import CoreGraphics
import XCTest
@testable import Zentty

/// `transferPaneToWorklane` and `transferPaneToNewWorklane` with an explicit
/// source worklane, as `zentty pane move` calls them: the pane's own worklane
/// is the source whichever worklane is on screen, and without `--follow`
/// (`activatesTarget: false`) the transfer must not change what the user sees.
@MainActor
final class WorklaneStoreNonActivatingTransferTests: XCTestCase {
    private let singleColumnWidth: CGFloat = 100

    // MARK: - Same window, existing destination

    func test_moving_a_pane_out_of_a_background_worklane_keeps_the_view_unchanged() {
        let store = makeStore()
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }
        let before = snapshot(of: store)

        store.transferPaneToWorklane(
            paneID: PaneID("a1"),
            targetWorklaneID: WorklaneID("B"),
            sourceWorklaneID: WorklaneID("A"),
            activatesTarget: false,
            singleColumnWidth: singleColumnWidth
        )

        XCTAssertEqual(paneIDs(in: "A", of: store), ["a2"])
        XCTAssertEqual(paneIDs(in: "B", of: store), ["b1", "a1"])
        XCTAssertEqual(focusedPaneID(in: "B", of: store), PaneID("b1"))
        XCTAssertEqual(snapshot(of: store), before)
        XCTAssertEqual(changes, [.paneStructure(WorklaneID("A")), .paneStructure(WorklaneID("B"))])
    }

    func test_moving_the_last_pane_out_of_a_background_worklane_removes_it_and_keeps_the_view_unchanged() {
        let store = makeStore(sourcePanes: ["a1"])
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }
        let before = snapshot(of: store)

        store.transferPaneToWorklane(
            paneID: PaneID("a1"),
            targetWorklaneID: WorklaneID("B"),
            sourceWorklaneID: WorklaneID("A"),
            activatesTarget: false,
            singleColumnWidth: singleColumnWidth
        )

        XCTAssertEqual(store.worklanes.map(\.id), [WorklaneID("B"), WorklaneID("C")])
        XCTAssertEqual(paneIDs(in: "B", of: store), ["b1", "a1"])
        XCTAssertEqual(snapshot(of: store), before)
        XCTAssertEqual(changes, [.worklaneListChanged])
    }

    /// The destination (C) is not the worklane next to the emptied one (B), so
    /// the view cannot land on it by the neighbour fallback.
    func test_moving_the_last_pane_out_of_the_active_worklane_selects_the_destination() {
        let store = makeStore(active: "A", sourcePanes: ["a1"])
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }

        store.transferPaneToWorklane(
            paneID: PaneID("a1"),
            targetWorklaneID: WorklaneID("C"),
            sourceWorklaneID: WorklaneID("A"),
            activatesTarget: false,
            singleColumnWidth: singleColumnWidth
        )

        XCTAssertEqual(store.worklanes.map(\.id), [WorklaneID("B"), WorklaneID("C")])
        XCTAssertEqual(paneIDs(in: "C", of: store), ["c1", "a1"])
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("C"))
        XCTAssertEqual(store.activeWorklane?.focusedPaneID, PaneID("c1"), "the destination keeps its own focus")
        XCTAssertEqual(changes, [.worklaneListChanged])
    }

    func test_moving_with_activation_from_a_background_worklane_selects_the_destination_and_focuses_the_pane() {
        let store = makeStore()
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }

        store.transferPaneToWorklane(
            paneID: PaneID("a1"),
            targetWorklaneID: WorklaneID("B"),
            sourceWorklaneID: WorklaneID("A"),
            activatesTarget: true,
            singleColumnWidth: singleColumnWidth
        )

        XCTAssertEqual(paneIDs(in: "A", of: store), ["a2"])
        XCTAssertEqual(paneIDs(in: "B", of: store), ["b1", "a1"])
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("B"))
        XCTAssertEqual(store.activeWorklane?.focusedPaneID, PaneID("a1"))
        XCTAssertEqual(changes, [.paneStructure(WorklaneID("A")), .activeWorklaneChanged])
    }

    /// What `--follow` shares with the menu and the drag: activation assigns
    /// the active worklane, it does not go through `selectWorklane`, so the
    /// moved pane keeps its ready badge and no focus history is recorded.
    func test_activating_the_destination_skips_the_bookkeeping_of_selecting_a_worklane() {
        let store = makeStore()
        let before = snapshot(of: store)
        XCTAssertTrue(before.readyPaneIDs.contains(PaneID("a1")))

        store.transferPaneToWorklane(
            paneID: PaneID("a1"),
            targetWorklaneID: WorklaneID("B"),
            sourceWorklaneID: WorklaneID("A"),
            activatesTarget: true,
            singleColumnWidth: singleColumnWidth
        )

        let after = snapshot(of: store)
        XCTAssertEqual(after.activeWorklaneID, WorklaneID("B"))
        XCTAssertEqual(after.readyPaneIDs, before.readyPaneIDs, "no ready badge is cleared")
        XCTAssertEqual(after.history, before.history, "no focus history is recorded")
        XCTAssertEqual(after.pendingFocusEntry, before.pendingFocusEntry)
    }

    func test_transfer_without_a_source_still_moves_from_the_active_worklane_and_activates_the_destination() {
        let store = makeStore(active: "A")
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }

        store.transferPaneToWorklane(
            paneID: PaneID("a1"),
            targetWorklaneID: WorklaneID("B"),
            singleColumnWidth: singleColumnWidth
        )

        XCTAssertEqual(paneIDs(in: "A", of: store), ["a2"])
        XCTAssertEqual(paneIDs(in: "B", of: store), ["b1", "a1"])
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("B"))
        XCTAssertEqual(store.activeWorklane?.focusedPaneID, PaneID("a1"))
        XCTAssertEqual(changes, [.paneStructure(WorklaneID("A")), .activeWorklaneChanged])
    }

    // MARK: - Keyboard focus in the destination

    func test_moving_a_pane_into_the_active_worklane_keeps_its_focused_pane() {
        let store = makeStore(active: "C")
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }
        let before = snapshot(of: store)

        store.transferPaneToWorklane(
            paneID: PaneID("a1"),
            targetWorklaneID: WorklaneID("C"),
            sourceWorklaneID: WorklaneID("A"),
            activatesTarget: false,
            singleColumnWidth: singleColumnWidth
        )

        XCTAssertEqual(paneIDs(in: "A", of: store), ["a2"])
        XCTAssertEqual(paneIDs(in: "C", of: store), ["c1", "a1"])
        XCTAssertEqual(focusedPaneID(in: "C", of: store), PaneID("c1"))
        XCTAssertEqual(snapshot(of: store), before)
        XCTAssertEqual(changes, [.paneStructure(WorklaneID("A")), .paneStructure(WorklaneID("C"))])
    }

    func test_moving_the_focused_pane_out_of_the_active_worklane_into_a_background_one_keeps_the_destination_focus() {
        let store = makeStore(active: "A")
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }
        let history = store.focusHistoryController.history

        store.transferPaneToWorklane(
            paneID: PaneID("a1"),
            targetWorklaneID: WorklaneID("B"),
            sourceWorklaneID: WorklaneID("A"),
            activatesTarget: false,
            singleColumnWidth: singleColumnWidth
        )

        XCTAssertEqual(paneIDs(in: "B", of: store), ["b1", "a1"])
        XCTAssertEqual(focusedPaneID(in: "B", of: store), PaneID("b1"))
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("A"))
        XCTAssertEqual(focusedPaneID(in: "A", of: store), PaneID("a2"), "the source picks its next focus")
        XCTAssertEqual(store.focusHistoryController.history, history)
        XCTAssertNil(store.focusHistoryController.pendingReference)
        XCTAssertEqual(changes, [.paneStructure(WorklaneID("A")), .paneStructure(WorklaneID("B"))])
    }

    func test_a_focused_float_in_the_destination_keeps_focus_when_a_tile_arrives_without_activation() throws {
        let store = makeStore(active: "B")
        let floatID = try XCTUnwrap(store.newFloat(
            request: TerminalSessionRequest(workingDirectory: "/tmp"),
            canvas: CGRect(x: 0, y: 0, width: 1200, height: 800),
            lifetime: .persistent
        ))
        XCTAssertEqual(focusedPaneID(in: "B", of: store), floatID)

        store.transferPaneToWorklane(
            paneID: PaneID("a1"),
            targetWorklaneID: WorklaneID("B"),
            sourceWorklaneID: WorklaneID("A"),
            activatesTarget: false,
            singleColumnWidth: singleColumnWidth
        )

        XCTAssertEqual(paneIDs(in: "A", of: store), ["a2"])
        XCTAssertTrue(paneIDs(in: "B", of: store).contains("a1"))
        XCTAssertEqual(focusedPaneID(in: "B", of: store), floatID)
    }

    // MARK: - Same window, new worklane

    func test_moving_a_pane_to_a_new_worklane_follows_the_placement_setting_from_the_source_and_keeps_the_view() {
        let cases: [(NewWorklanePlacement, [String])] = [
            (.afterCurrent, ["A", "wl_new", "B", "C"]),
            (.top, ["wl_new", "A", "B", "C"]),
            (.end, ["A", "B", "C", "wl_new"]),
        ]
        for (placement, expectedOrder) in cases {
            let store = makeStore(placement: placement)
            var changes: [WorklaneChange] = []
            store.subscribe { changes.append($0) }
            let before = snapshot(of: store)

            store.transferPaneToNewWorklane(
                paneID: PaneID("a1"),
                sourceWorklaneID: WorklaneID("A"),
                activatesTarget: false,
                singleColumnWidth: singleColumnWidth
            )

            XCTAssertEqual(store.worklanes.map(\.id.rawValue), expectedOrder, "\(placement)")
            XCTAssertEqual(paneIDs(in: "A", of: store), ["a2"], "\(placement)")
            XCTAssertEqual(paneIDs(in: "wl_new", of: store), ["a1"], "\(placement)")
            XCTAssertEqual(snapshot(of: store), before, "\(placement)")
            XCTAssertEqual(
                changes,
                [.paneStructure(WorklaneID("A")), .paneStructure(WorklaneID("wl_new")), .worklaneListChanged],
                "\(placement)"
            )
        }
    }

    func test_moving_a_pane_to_a_new_worklane_with_activation_selects_it() {
        let store = makeStore()
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }

        store.transferPaneToNewWorklane(
            paneID: PaneID("a1"),
            sourceWorklaneID: WorklaneID("A"),
            activatesTarget: true,
            singleColumnWidth: singleColumnWidth
        )

        XCTAssertEqual(store.worklanes.map(\.id.rawValue), ["A", "wl_new", "B", "C"])
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("wl_new"))
        XCTAssertEqual(store.activeWorklane?.focusedPaneID, PaneID("a1"))
        XCTAssertEqual(changes, [.paneStructure(WorklaneID("A")), .activeWorklaneChanged, .worklaneListChanged])
    }

    func test_moving_the_only_pane_of_a_background_worklane_to_a_new_worklane_moves_the_worklane_and_keeps_the_view() {
        let store = makeStore(sourcePanes: ["a1"], placement: .end)
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }
        let before = snapshot(of: store)

        store.transferPaneToNewWorklane(
            paneID: PaneID("a1"),
            sourceWorklaneID: WorklaneID("A"),
            activatesTarget: false,
            singleColumnWidth: singleColumnWidth
        )

        XCTAssertEqual(store.worklanes.map(\.id.rawValue), ["B", "C", "A"])
        XCTAssertEqual(paneIDs(in: "A", of: store), ["a1"])
        XCTAssertEqual(snapshot(of: store), before)
        XCTAssertEqual(changes, [.worklaneListChanged])
    }

    func test_new_worklane_transfer_without_a_source_still_moves_from_the_active_worklane_and_activates_it() {
        let store = makeStore(active: "A")
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }

        store.transferPaneToNewWorklane(
            paneID: PaneID("a1"),
            singleColumnWidth: singleColumnWidth
        )

        XCTAssertEqual(store.worklanes.map(\.id.rawValue), ["A", "wl_new", "B", "C"])
        XCTAssertEqual(paneIDs(in: "wl_new", of: store), ["a1"])
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("wl_new"))
        XCTAssertEqual(changes, [.paneStructure(WorklaneID("A")), .activeWorklaneChanged, .worklaneListChanged])
    }

    // MARK: - Other window, existing destination

    func test_inserting_an_extracted_pane_without_activation_keeps_the_destination_view() throws {
        let destination = makeDestinationStore(active: "X")
        let payload = try extractedPayload(paneID: "s1")
        var changes: [WorklaneChange] = []
        destination.subscribe { changes.append($0) }
        var expected = snapshot(of: destination)
        expected.readyPaneIDs.insert(PaneID("s1"))

        let inserted = destination.insertExtractedPane(
            payload,
            intoWorklane: WorklaneID("Y"),
            activatesTarget: false,
            singleColumnWidth: singleColumnWidth
        )

        XCTAssertTrue(inserted)
        XCTAssertEqual(paneIDs(in: "Y", of: destination), ["y1", "s1"])
        XCTAssertEqual(focusedPaneID(in: "Y", of: destination), PaneID("y1"))
        XCTAssertEqual(snapshot(of: destination), expected)
        XCTAssertEqual(changes, [.paneStructure(WorklaneID("Y"))])
    }

    func test_inserting_an_extracted_pane_into_the_active_worklane_without_activation_keeps_its_focused_pane() throws {
        let destination = makeDestinationStore(active: "X")
        let payload = try extractedPayload(paneID: "s1")
        var expected = snapshot(of: destination)
        expected.readyPaneIDs.insert(PaneID("s1"))

        XCTAssertTrue(destination.insertExtractedPane(
            payload,
            intoWorklane: WorklaneID("X"),
            activatesTarget: false,
            singleColumnWidth: singleColumnWidth
        ))

        XCTAssertEqual(paneIDs(in: "X", of: destination), ["x1", "s1"])
        XCTAssertEqual(focusedPaneID(in: "X", of: destination), PaneID("x1"))
        XCTAssertEqual(snapshot(of: destination), expected)
    }

    func test_a_focused_float_in_the_destination_keeps_focus_when_an_extracted_pane_arrives_without_activation() throws {
        let destination = makeDestinationStore(active: "Y")
        let floatID = try XCTUnwrap(destination.newFloat(
            request: TerminalSessionRequest(workingDirectory: "/tmp"),
            canvas: CGRect(x: 0, y: 0, width: 1200, height: 800),
            lifetime: .persistent
        ))
        XCTAssertEqual(focusedPaneID(in: "Y", of: destination), floatID)
        let payload = try extractedPayload(paneID: "s1")

        XCTAssertTrue(destination.insertExtractedPane(
            payload,
            intoWorklane: WorklaneID("Y"),
            activatesTarget: false,
            singleColumnWidth: singleColumnWidth
        ))

        XCTAssertTrue(paneIDs(in: "Y", of: destination).contains("s1"))
        XCTAssertEqual(focusedPaneID(in: "Y", of: destination), floatID)
    }

    func test_an_extracted_pane_lands_as_a_new_column_next_to_a_full_stack() throws {
        // `insertExtractedPane` never names a column to stack into, so a column
        // too full to take another pane (`insertPaneIntoColumn` refuses it)
        // cannot lose the pane.
        let destination = WorklaneStore(
            worklanes: [makeStackedWorklane("X", stackedPanes: (1...8).map { "x\($0)" })],
            activeWorklaneID: WorklaneID("X")
        )
        let payload = try extractedPayload(paneID: "s1")

        XCTAssertTrue(destination.insertExtractedPane(
            payload,
            intoWorklane: WorklaneID("X"),
            activatesTarget: false,
            singleColumnWidth: singleColumnWidth
        ))

        let columns = try XCTUnwrap(destination.activeWorklane?.paneStripState.columns)
        XCTAssertEqual(columns.map { $0.panes.map(\.id.rawValue) }.last, ["s1"])
        XCTAssertEqual(columns.count, 2)
        XCTAssertEqual(destination.activeWorklane?.focusedPaneID, PaneID("x1"))
    }

    func test_inserting_an_extracted_pane_by_default_selects_the_destination_and_focuses_the_pane() throws {
        let destination = makeDestinationStore(active: "X")
        let payload = try extractedPayload(paneID: "s1")
        var changes: [WorklaneChange] = []
        destination.subscribe { changes.append($0) }

        XCTAssertTrue(destination.insertExtractedPane(
            payload,
            intoWorklane: WorklaneID("Y"),
            singleColumnWidth: singleColumnWidth
        ))

        XCTAssertEqual(paneIDs(in: "Y", of: destination), ["y1", "s1"])
        XCTAssertEqual(destination.activeWorklaneID, WorklaneID("Y"))
        XCTAssertEqual(destination.activeWorklane?.focusedPaneID, PaneID("s1"))
        XCTAssertEqual(changes, [.paneStructure(WorklaneID("Y")), .activeWorklaneChanged])
    }

    // MARK: - Explicit source is authoritative

    /// The pane's real worklane (A) is the active one and the named source (C)
    /// is not: a transfer that ignored the source and used the active worklane
    /// would move `a1`.
    func test_a_source_that_does_not_hold_the_pane_changes_nothing() {
        let store = makeStore(active: "A")
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }
        let worklanesBefore = store.worklanes
        let before = snapshot(of: store)

        store.transferPaneToWorklane(
            paneID: PaneID("a1"),
            targetWorklaneID: WorklaneID("B"),
            sourceWorklaneID: WorklaneID("C"),
            activatesTarget: false,
            singleColumnWidth: singleColumnWidth
        )
        store.transferPaneToNewWorklane(
            paneID: PaneID("a1"),
            sourceWorklaneID: WorklaneID("C"),
            activatesTarget: false,
            singleColumnWidth: singleColumnWidth
        )

        XCTAssertEqual(store.worklanes, worklanesBefore)
        XCTAssertEqual(snapshot(of: store), before)
        XCTAssertEqual(changes, [])
    }

    func test_an_unknown_source_or_destination_changes_nothing() {
        let store = makeStore(active: "A")
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }
        let worklanesBefore = store.worklanes
        let before = snapshot(of: store)

        for (source, target) in [("missing", "B"), ("A", "missing"), ("A", "A")] {
            store.transferPaneToWorklane(
                paneID: PaneID("a2"),
                targetWorklaneID: WorklaneID(target),
                sourceWorklaneID: WorklaneID(source),
                activatesTarget: false,
                singleColumnWidth: singleColumnWidth
            )
        }
        store.transferPaneToNewWorklane(
            paneID: PaneID("a2"),
            sourceWorklaneID: WorklaneID("missing"),
            activatesTarget: false,
            singleColumnWidth: singleColumnWidth
        )

        XCTAssertEqual(store.worklanes, worklanesBefore)
        XCTAssertEqual(snapshot(of: store), before)
        XCTAssertEqual(changes, [])
    }


    // MARK: - The other rows of the case table

    func test_moving_a_pane_that_is_not_focused_out_of_the_active_worklane_keeps_every_focus() {
        let store = makeStore(active: "A")
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }
        let before = snapshot(of: store)

        store.transferPaneToWorklane(
            paneID: PaneID("a2"),
            targetWorklaneID: WorklaneID("B"),
            sourceWorklaneID: WorklaneID("A"),
            activatesTarget: false,
            singleColumnWidth: singleColumnWidth
        )

        XCTAssertEqual(paneIDs(in: "A", of: store), ["a1"])
        XCTAssertEqual(paneIDs(in: "B", of: store), ["b1", "a2"])
        XCTAssertEqual(focusedPaneID(in: "A", of: store), PaneID("a1"))
        XCTAssertEqual(focusedPaneID(in: "B", of: store), PaneID("b1"))
        XCTAssertEqual(snapshot(of: store), before)
        XCTAssertEqual(changes, [.paneStructure(WorklaneID("A")), .paneStructure(WorklaneID("B"))])
    }

    func test_moving_the_last_pane_out_of_the_active_worklane_by_default_selects_the_destination() {
        let store = makeStore(active: "A", sourcePanes: ["a1"])
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }

        store.transferPaneToWorklane(
            paneID: PaneID("a1"),
            targetWorklaneID: WorklaneID("B"),
            sourceWorklaneID: WorklaneID("A"),
            activatesTarget: true,
            singleColumnWidth: singleColumnWidth
        )

        XCTAssertEqual(store.worklanes.map(\.id), [WorklaneID("B"), WorklaneID("C")])
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("B"))
        XCTAssertEqual(store.activeWorklane?.focusedPaneID, PaneID("a1"))
        XCTAssertEqual(changes, [.worklaneListChanged])
    }

    func test_with_activation_a_background_source_moving_into_the_active_worklane_focuses_the_pane() {
        let store = makeStore(active: "B")
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }

        store.transferPaneToWorklane(
            paneID: PaneID("a1"),
            targetWorklaneID: WorklaneID("B"),
            sourceWorklaneID: WorklaneID("A"),
            activatesTarget: true,
            singleColumnWidth: singleColumnWidth
        )

        XCTAssertEqual(store.activeWorklaneID, WorklaneID("B"))
        XCTAssertEqual(store.activeWorklane?.focusedPaneID, PaneID("a1"))
        XCTAssertEqual(changes, [.paneStructure(WorklaneID("A")), .activeWorklaneChanged])
    }

    func test_with_activation_the_last_pane_of_a_background_worklane_moving_into_the_active_one_focuses_the_pane() {
        let store = makeStore(active: "B", sourcePanes: ["a1"])
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }

        store.transferPaneToWorklane(
            paneID: PaneID("a1"),
            targetWorklaneID: WorklaneID("B"),
            sourceWorklaneID: WorklaneID("A"),
            activatesTarget: true,
            singleColumnWidth: singleColumnWidth
        )

        XCTAssertEqual(store.worklanes.map(\.id), [WorklaneID("B"), WorklaneID("C")])
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("B"))
        XCTAssertEqual(store.activeWorklane?.focusedPaneID, PaneID("a1"))
        XCTAssertEqual(changes, [.worklaneListChanged])
    }

    func test_the_last_pane_of_a_background_worklane_moving_into_the_active_one_keeps_its_focus() throws {
        let store = makeStore(active: "B", sourcePanes: ["a1"])
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }
        let before = snapshot(of: store)

        store.transferPaneToWorklane(
            paneID: PaneID("a1"),
            targetWorklaneID: WorklaneID("B"),
            sourceWorklaneID: WorklaneID("A"),
            activatesTarget: false,
            singleColumnWidth: singleColumnWidth
        )

        XCTAssertEqual(store.worklanes.map(\.id), [WorklaneID("B"), WorklaneID("C")])
        XCTAssertEqual(paneIDs(in: "B", of: store), ["b1", "a1"])
        XCTAssertEqual(snapshot(of: store), before)
        XCTAssertEqual(changes, [.worklaneListChanged])
    }

    func test_a_focused_float_keeps_focus_when_the_last_pane_of_a_background_worklane_arrives() throws {
        let store = makeStore(active: "B", sourcePanes: ["a1"])
        let floatID = try XCTUnwrap(store.newFloat(
            request: TerminalSessionRequest(workingDirectory: "/tmp"),
            canvas: CGRect(x: 0, y: 0, width: 1200, height: 800),
            lifetime: .persistent
        ))
        XCTAssertEqual(focusedPaneID(in: "B", of: store), floatID)

        store.transferPaneToWorklane(
            paneID: PaneID("a1"),
            targetWorklaneID: WorklaneID("B"),
            sourceWorklaneID: WorklaneID("A"),
            activatesTarget: false,
            singleColumnWidth: singleColumnWidth
        )

        XCTAssertEqual(store.worklanes.map(\.id), [WorklaneID("B"), WorklaneID("C")])
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("B"))
        XCTAssertEqual(focusedPaneID(in: "B", of: store), floatID)
    }

    func test_with_activation_the_last_pane_of_a_background_worklane_selects_a_background_destination() {
        let store = makeStore(active: "C", sourcePanes: ["a1"])
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }

        store.transferPaneToWorklane(
            paneID: PaneID("a1"),
            targetWorklaneID: WorklaneID("B"),
            sourceWorklaneID: WorklaneID("A"),
            activatesTarget: true,
            singleColumnWidth: singleColumnWidth
        )

        XCTAssertEqual(store.worklanes.map(\.id), [WorklaneID("B"), WorklaneID("C")])
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("B"))
        XCTAssertEqual(store.activeWorklane?.focusedPaneID, PaneID("a1"))
        XCTAssertEqual(changes, [.worklaneListChanged])
    }

    func test_moving_a_pane_that_is_not_focused_to_a_new_worklane_keeps_the_view() {
        let store = makeStore(active: "A")
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }
        let before = snapshot(of: store)

        store.transferPaneToNewWorklane(
            paneID: PaneID("a2"),
            sourceWorklaneID: WorklaneID("A"),
            activatesTarget: false,
            singleColumnWidth: singleColumnWidth
        )

        XCTAssertEqual(paneIDs(in: "A", of: store), ["a1"])
        XCTAssertEqual(paneIDs(in: "wl_new", of: store), ["a2"])
        XCTAssertEqual(focusedPaneID(in: "wl_new", of: store), PaneID("a2"))
        XCTAssertEqual(snapshot(of: store), before)
        XCTAssertEqual(
            changes,
            [.paneStructure(WorklaneID("A")), .paneStructure(WorklaneID("wl_new")), .worklaneListChanged]
        )
    }

    func test_moving_a_pane_that_is_stacked_with_others_lands_it_as_a_new_column() throws {
        // The CLI never names a position, so a full column in the destination
        // cannot refuse it (`insertPaneIntoColumn` is only reached with one).
        let store = WorklaneStore(
            worklanes: [
                makeWorklane("A", panes: ["a1", "a2"]),
                makeStackedWorklane("S", stackedPanes: (1...8).map { "s\($0)" }),
            ],
            activeWorklaneID: WorklaneID("A")
        )
        let before = snapshot(of: store)

        store.transferPaneToWorklane(
            paneID: PaneID("a2"),
            targetWorklaneID: WorklaneID("S"),
            sourceWorklaneID: WorklaneID("A"),
            activatesTarget: false,
            singleColumnWidth: singleColumnWidth
        )

        let stacked = try XCTUnwrap(store.worklanes.first { $0.id == WorklaneID("S") })
        XCTAssertEqual(paneIDs(in: "A", of: store), ["a1"])
        XCTAssertEqual(stacked.paneStripState.columns.map { $0.panes.map(\.id.rawValue) }.last, ["a2"])
        XCTAssertEqual(stacked.paneStripState.columns.count, 2)
        XCTAssertEqual(stacked.focusedPaneID, PaneID("s1"))
        XCTAssertEqual(snapshot(of: store), before)
    }

    // MARK: - A worklane that is only its lone pane

    func test_moving_the_lone_pane_of_the_active_worklane_to_a_new_slot_moves_the_worklane() {
        for activates in [true, false] {
            let store = makeStore(active: "A", sourcePanes: ["a1"], placement: .end)
            var changes: [WorklaneChange] = []
            store.subscribe { changes.append($0) }

            store.transferPaneToNewWorklane(
                paneID: PaneID("a1"),
                sourceWorklaneID: WorklaneID("A"),
                activatesTarget: activates,
                singleColumnWidth: singleColumnWidth
            )

            XCTAssertEqual(store.worklanes.map(\.id.rawValue), ["B", "C", "A"], "activates \(activates)")
            XCTAssertEqual(store.activeWorklaneID, WorklaneID("A"), "activates \(activates)")
            XCTAssertEqual(changes, [.worklaneListChanged], "activates \(activates)")
        }
    }

    /// The pane's worklane is the one `--follow` asks for, so it becomes the
    /// active one even though no pane moved between worklanes.
    func test_following_the_lone_pane_of_a_background_worklane_selects_its_worklane() {
        let store = makeStore(active: "C", sourcePanes: ["a1"], placement: .end)
        var changes: [WorklaneChange] = []
        store.subscribe { changes.append($0) }

        store.transferPaneToNewWorklane(
            paneID: PaneID("a1"),
            sourceWorklaneID: WorklaneID("A"),
            activatesTarget: true,
            singleColumnWidth: singleColumnWidth
        )

        XCTAssertEqual(store.worklanes.map(\.id.rawValue), ["B", "C", "A"])
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("A"))
        XCTAssertEqual(store.activeWorklane?.focusedPaneID, PaneID("a1"))
        XCTAssertEqual(changes, [.worklaneListChanged, .activeWorklaneChanged])
    }

    // MARK: - A source kept alive only by an overlay

    /// Overlays never keep a worklane alive, but they count as live panes
    /// until the next structural notification closes or moves them. The view
    /// still goes to the destination when that was the worklane on screen.
    func test_the_destination_is_selected_when_the_active_source_only_has_an_overlay_left() throws {
        let store = makeStore(active: "B")
        try openOverlay(on: "b1", placement: .pane, in: store)

        store.transferPaneToWorklane(
            paneID: PaneID("b1"),
            targetWorklaneID: WorklaneID("C"),
            sourceWorklaneID: WorklaneID("B"),
            activatesTarget: false,
            singleColumnWidth: singleColumnWidth
        )

        XCTAssertEqual(store.worklanes.map(\.id), [WorklaneID("A"), WorklaneID("C")])
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("C"))
        XCTAssertTrue(paneIDs(in: "C", of: store).contains("b1"))
        XCTAssertEqual(store.activeWorklane?.focusedPaneID, PaneID("c1"), "the destination keeps its own focus")
    }

    func test_the_destination_is_selected_when_the_active_source_only_has_a_worklane_overlay_left() throws {
        let store = makeStore(active: "B")
        let overlayID = try openOverlay(on: "b1", placement: .worklane, in: store)

        store.transferPaneToWorklane(
            paneID: PaneID("b1"),
            targetWorklaneID: WorklaneID("C"),
            sourceWorklaneID: WorklaneID("B"),
            activatesTarget: false,
            singleColumnWidth: singleColumnWidth
        )

        XCTAssertEqual(store.worklanes.map(\.id), [WorklaneID("A"), WorklaneID("C")])
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("C"))
        XCTAssertNil(store.worklaneIndex(containingPane: overlayID), "a worklane overlay closes with its last pane")
    }

    func test_the_new_worklane_is_selected_when_the_active_source_only_has_an_overlay_left() throws {
        let store = makeStore(active: "B")
        try openOverlay(on: "b1", placement: .pane, in: store)

        store.transferPaneToNewWorklane(
            paneID: PaneID("b1"),
            sourceWorklaneID: WorklaneID("B"),
            activatesTarget: false,
            singleColumnWidth: singleColumnWidth
        )

        XCTAssertNil(store.worklanes.first { $0.id == WorklaneID("B") })
        XCTAssertEqual(paneIDs(in: "wl_new", of: store).first, "b1")
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("wl_new"))
    }

    func test_with_activation_the_destination_is_selected_when_the_source_only_has_an_overlay_left() throws {
        let store = makeStore(active: "B")
        try openOverlay(on: "b1", placement: .pane, in: store)

        store.transferPaneToWorklane(
            paneID: PaneID("b1"),
            targetWorklaneID: WorklaneID("C"),
            sourceWorklaneID: WorklaneID("B"),
            activatesTarget: true,
            singleColumnWidth: singleColumnWidth
        )

        XCTAssertEqual(store.worklanes.map(\.id), [WorklaneID("A"), WorklaneID("C")])
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("C"))
        XCTAssertEqual(store.activeWorklane?.focusedPaneID, PaneID("b1"))
    }

    func test_a_background_source_with_only_an_overlay_left_leaves_the_view_alone() throws {
        let store = makeStore(active: "C")
        try openOverlay(on: "b1", placement: .pane, in: store)
        let before = snapshot(of: store)

        store.transferPaneToWorklane(
            paneID: PaneID("b1"),
            targetWorklaneID: WorklaneID("A"),
            sourceWorklaneID: WorklaneID("B"),
            activatesTarget: false,
            singleColumnWidth: singleColumnWidth
        )

        XCTAssertEqual(store.worklanes.map(\.id), [WorklaneID("A"), WorklaneID("C")])
        XCTAssertEqual(snapshot(of: store), before)
    }

    /// An active source that empties tells subscribers the view moved with
    /// `.worklaneListChanged` alone, and never `.activeWorklaneChanged`. With
    /// only an overlay left in the source the pass that closes the overlay and
    /// removes the worklane posts the same `.worklaneListChanged`; the
    /// transfer's own pane-structure changes come as well, which only re-render
    /// the worklane on screen. In both cases the destination is already the
    /// selected worklane whenever a subscriber hears anything.
    func test_subscribers_hear_the_view_move_when_only_an_overlay_kept_the_source() throws {
        for placement in [OverlayPlacement.pane, .worklane] {
            let store = makeStore(active: "B")
            try openOverlay(on: "b1", placement: placement, in: store)
            var heard: [(change: WorklaneChange, active: WorklaneID)] = []
            store.subscribe { [unowned store] in heard.append(($0, store.activeWorklaneID)) }

            store.transferPaneToWorklane(
                paneID: PaneID("b1"),
                targetWorklaneID: WorklaneID("C"),
                sourceWorklaneID: WorklaneID("B"),
                activatesTarget: false,
                singleColumnWidth: singleColumnWidth
            )

            XCTAssertTrue(heard.contains { $0.change == .worklaneListChanged }, "\(placement)")
            XCTAssertFalse(heard.contains { $0.change == .activeWorklaneChanged }, "as when the source holds nothing else: \(placement)")
            XCTAssertTrue(heard.allSatisfy { $0.active == WorklaneID("C") }, "\(placement)")
        }
    }

    // MARK: - Floats that do not keep a worklane alive

    /// `float new --temporary` opens a float with no owner. Like an overlay it
    /// does not keep a worklane or a window alive, so the tile next to it is
    /// alone; a persistent float does keep them.
    func test_a_tile_next_to_an_ownerless_temporary_float_is_alone_but_not_next_to_a_persistent_one() throws {
        for (temporary, alone) in [(true, true), (false, false)] {
            let store = makeStore(active: "B")
            _ = try openFloat(on: "b1", temporary: temporary, in: store)

            let worklane = try XCTUnwrap(store.worklanes.first { $0.id == WorklaneID("B") })
            XCTAssertEqual(worklane.isLastPersistentPane(PaneID("b1")), alone, "temporary: \(temporary)")
        }
    }

    /// Moving the only tile out of the worklane on screen: the view goes to
    /// the destination, and the worklane stays behind holding the float.
    func test_an_ownerless_temporary_float_keeps_the_source_worklane_but_not_the_view() throws {
        let store = makeStore(active: "B")
        let temporary = try openFloat(on: "b1", temporary: true, in: store)

        store.transferPaneToWorklane(
            paneID: PaneID("b1"),
            targetWorklaneID: WorklaneID("C"),
            sourceWorklaneID: WorklaneID("B"),
            activatesTarget: false,
            singleColumnWidth: singleColumnWidth
        )

        XCTAssertEqual(store.worklanes.map(\.id), [WorklaneID("A"), WorklaneID("B"), WorklaneID("C")])
        XCTAssertEqual(paneIDs(in: "B", of: store), [temporary.rawValue])
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("C"))
    }

    /// Between windows the window closes around such a float, and stays open
    /// for a persistent one. T is left holding only the float when its tile
    /// moves into S; the window then loses both tiles, T being what remains.
    func test_the_source_window_closes_around_an_ownerless_temporary_float_but_not_a_persistent_one() throws {
        for (temporary, closes) in [(true, true), (false, false)] {
            let store = WorklaneStore(
                worklanes: [makeWorklane("S", panes: ["s1"]), makeWorklane("T", panes: ["t1"])],
                activeWorklaneID: WorklaneID("S")
            )
            _ = try openFloat(on: "t1", temporary: temporary, in: store)
            store.transferPaneToWorklane(
                paneID: PaneID("t1"),
                targetWorklaneID: WorklaneID("S"),
                sourceWorklaneID: WorklaneID("T"),
                activatesTarget: false,
                singleColumnWidth: singleColumnWidth
            )
            XCTAssertEqual(store.worklanes.map(\.id), [WorklaneID("S"), WorklaneID("T")], "T keeps the float, temporary: \(temporary)")

            let first = try XCTUnwrap(store.extractPaneForCrossWindowTransfer(paneID: PaneID("t1"), singleColumnWidth: singleColumnWidth))
            let last = try XCTUnwrap(store.extractPaneForCrossWindowTransfer(paneID: PaneID("s1"), singleColumnWidth: singleColumnWidth))

            XCTAssertFalse(first.sourceWindowShouldClose, "s1 is still there, temporary: \(temporary)")
            XCTAssertEqual(last.sourceWindowShouldClose, closes, "temporary: \(temporary)")
        }
    }

    /// Moving the lone tile of a worklane to another window removes that worklane
    /// when only an ownerless temporary float is left next to it, and the float
    /// goes with it; a persistent float keeps the worklane. Within a window the
    /// worklane stays for either kind (the test above). The window shows its
    /// first worklane when the removed one was on screen, not the neighbour.
    func test_extracting_a_lone_tile_removes_its_worklane_with_an_ownerless_temporary_float_but_not_a_persistent_one() throws {
        for (temporary, removed) in [(true, true), (false, false)] {
            let store = WorklaneStore(
                worklanes: [makeWorklane("A", panes: ["a1"]), makeWorklane("B", panes: ["b1"]), makeWorklane("C", panes: ["c1"])],
                activeWorklaneID: WorklaneID("C")
            )
            let float = try openFloat(on: "c1", temporary: temporary, in: store)

            let payload = try XCTUnwrap(store.extractPaneForCrossWindowTransfer(
                paneID: PaneID("c1"),
                singleColumnWidth: singleColumnWidth
            ))

            XCTAssertEqual(payload.sourceWorklaneRemoved, removed, "temporary: \(temporary)")
            XCTAssertEqual(store.worklaneIndex(containingPane: float) == nil, removed, "the float goes with the worklane, temporary: \(temporary)")
            XCTAssertEqual(store.worklanes.map(\.id), removed ? [WorklaneID("A"), WorklaneID("B")] : [WorklaneID("A"), WorklaneID("B"), WorklaneID("C")], "temporary: \(temporary)")
            XCTAssertEqual(store.activeWorklaneID, removed ? WorklaneID("A") : WorklaneID("C"), "temporary: \(temporary)")
            XCTAssertFalse(payload.sourceWindowShouldClose, "A and B still hold tiles, temporary: \(temporary)")
        }
    }

    // MARK: - Helpers

    private func openFloat(on owner: String, temporary: Bool, in store: WorklaneStore) throws -> PaneID {
        try store.newFloat(
            from: PaneID(owner),
            workingDirectory: nil,
            command: nil,
            temporary: temporary,
            canvas: CGRect(x: 0, y: 0, width: 1200, height: 800)
        )
    }

    /// Worklanes A (source), B (destination) and C, each pane showing a ready
    /// badge, so a transfer that selects any of them clears one.
    private func makeStore(
        active: String = "C",
        sourcePanes: [String] = ["a1", "a2"],
        placement: NewWorklanePlacement = .afterCurrent
    ) -> WorklaneStore {
        WorklaneStore(
            worklanes: [
                makeWorklane("A", panes: sourcePanes),
                makeWorklane("B", panes: ["b1"]),
                makeWorklane("C", panes: ["c1"]),
            ],
            activeWorklaneID: WorklaneID(active),
            runtimeIdentity: WorklaneRuntimeIdentity { "new" },
            newWorklanePlacementProvider: { placement }
        )
    }

    /// A second window's store: worklanes X and Y, each pane showing a ready badge.
    private func makeDestinationStore(active: String) -> WorklaneStore {
        WorklaneStore(
            worklanes: [
                makeWorklane("X", panes: ["x1"]),
                makeWorklane("Y", panes: ["y1"]),
            ],
            activeWorklaneID: WorklaneID(active)
        )
    }

    /// The pane as the source window hands it over: removed from a store of
    /// its own, a ready badge still on it.
    private func extractedPayload(paneID: String) throws -> WorklaneStore.ExtractedPanePayload {
        let source = WorklaneStore(
            worklanes: [makeWorklane("S", panes: ["s1", "s2"])],
            activeWorklaneID: WorklaneID("S")
        )
        return try XCTUnwrap(source.extractPaneForCrossWindowTransfer(
            paneID: PaneID(paneID),
            singleColumnWidth: singleColumnWidth
        ))
    }

    private func makeWorklane(_ id: String, panes paneIDs: [String]) -> WorklaneState {
        var auxiliaryStates: [PaneID: PaneAuxiliaryState] = [:]
        for paneID in paneIDs {
            var auxiliaryState = PaneAuxiliaryState()
            auxiliaryState.raw.showsReadyStatus = true
            auxiliaryStates[PaneID(paneID)] = auxiliaryState
        }
        return WorklaneState(
            id: WorklaneID(id),
            title: id,
            paneStripState: PaneStripState(
                panes: paneIDs.map { PaneState(id: PaneID($0), title: $0) },
                focusedPaneID: PaneID(paneIDs[0])
            ),
            auxiliaryStateByPaneID: auxiliaryStates
        )
    }

    /// A worklane whose only column stacks `stackedPanes` vertically.
    private func makeStackedWorklane(_ id: String, stackedPanes: [String]) -> WorklaneState {
        let column = PaneColumnState(
            id: PaneColumnID("col_\(id)"),
            panes: stackedPanes.map { PaneState(id: PaneID($0), title: $0) },
            width: 400,
            focusedPaneID: PaneID(stackedPanes[0]),
            lastFocusedPaneID: PaneID(stackedPanes[0])
        )
        return WorklaneState(
            id: WorklaneID(id),
            title: id,
            paneStripState: PaneStripState(columns: [column], focusedColumnID: column.id),
            nextPaneNumber: stackedPanes.count + 1
        )
    }

    @discardableResult
    private func openOverlay(
        on owner: String,
        placement: OverlayPlacement,
        in store: WorklaneStore
    ) throws -> PaneID {
        try store.openOverlayFloat(
            on: PaneID(owner),
            request: OverlayFloatRequest(
                command: "/bin/echo hi",
                workingDirectory: "/tmp",
                waitAfterCommand: false,
                placement: placement,
                sizePercent: 100,
                follow: false,
                notify: false
            ),
            canvas: CGRect(x: 0, y: 0, width: 1200, height: 800)
        ).id
    }

    private func paneIDs(in worklaneID: String, of store: WorklaneStore) -> [String] {
        store.worklanes.first { $0.id == WorklaneID(worklaneID) }?.allPanes.map(\.id.rawValue) ?? []
    }

    private func focusedPaneID(in worklaneID: String, of store: WorklaneStore) -> PaneID? {
        store.worklanes.first { $0.id == WorklaneID(worklaneID) }?.focusedPaneID
    }

    /// What the user can see or navigate back to: the active worklane, its
    /// focused pane, every ready badge, and the focus history.
    private struct ViewSnapshot: Equatable {
        var activeWorklaneID: WorklaneID
        var focusedPaneID: PaneID?
        var readyPaneIDs: Set<PaneID>
        var history: PaneFocusHistory
        var pendingFocusEntry: WorklaneStore.PaneReference?
    }

    private func snapshot(of store: WorklaneStore) -> ViewSnapshot {
        let readyPaneIDs = Set(store.worklanes.flatMap { worklane in
            worklane.auxiliaryStateByPaneID.filter { $0.value.raw.showsReadyStatus }.map(\.key)
        })
        XCTAssertFalse(readyPaneIDs.isEmpty, "the fixture must show ready badges")
        return ViewSnapshot(
            activeWorklaneID: store.activeWorklaneID,
            focusedPaneID: store.activeWorklane?.focusedPaneID,
            readyPaneIDs: readyPaneIDs,
            history: store.focusHistoryController.history,
            pendingFocusEntry: store.focusHistoryController.pendingReference
        )
    }
}
