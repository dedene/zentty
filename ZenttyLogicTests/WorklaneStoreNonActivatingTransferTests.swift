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
        XCTAssertTrue(changes.contains(.paneStructure(WorklaneID("A"))), "\(changes)")
        XCTAssertTrue(changes.contains(.paneStructure(WorklaneID("B"))), "\(changes)")
        XCTAssertFalse(changes.contains(.activeWorklaneChanged), "\(changes)")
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
        XCTAssertTrue(changes.contains(.worklaneListChanged), "\(changes)")
        XCTAssertFalse(changes.contains(.activeWorklaneChanged), "\(changes)")
    }

    func test_moving_the_last_pane_out_of_the_active_worklane_selects_the_destination() {
        let store = makeStore(active: "A", sourcePanes: ["a1"])

        store.transferPaneToWorklane(
            paneID: PaneID("a1"),
            targetWorklaneID: WorklaneID("B"),
            sourceWorklaneID: WorklaneID("A"),
            activatesTarget: false,
            singleColumnWidth: singleColumnWidth
        )

        XCTAssertEqual(store.worklanes.map(\.id), [WorklaneID("B"), WorklaneID("C")])
        XCTAssertEqual(paneIDs(in: "B", of: store), ["b1", "a1"])
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("B"))
        XCTAssertEqual(store.activeWorklane?.focusedPaneID, PaneID("b1"), "the destination keeps its own focus")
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
        XCTAssertTrue(changes.contains(.activeWorklaneChanged), "\(changes)")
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
        XCTAssertTrue(changes.contains(.paneStructure(WorklaneID("A"))), "\(changes)")
        XCTAssertTrue(changes.contains(.activeWorklaneChanged), "\(changes)")
    }

    // MARK: - Keyboard focus in the destination

    func test_moving_a_pane_into_the_active_worklane_keeps_its_focused_pane() {
        let store = makeStore(active: "C")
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
    }

    func test_moving_the_focused_pane_out_of_the_active_worklane_into_a_background_one_keeps_the_destination_focus() {
        let store = makeStore(active: "A")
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
            XCTAssertTrue(changes.contains(.worklaneListChanged), "\(placement) \(changes)")
            XCTAssertFalse(changes.contains(.activeWorklaneChanged), "\(placement) \(changes)")
        }
    }

    func test_moving_a_pane_to_a_new_worklane_with_activation_selects_it() {
        let store = makeStore()

        store.transferPaneToNewWorklane(
            paneID: PaneID("a1"),
            sourceWorklaneID: WorklaneID("A"),
            activatesTarget: true,
            singleColumnWidth: singleColumnWidth
        )

        XCTAssertEqual(store.worklanes.map(\.id.rawValue), ["A", "wl_new", "B", "C"])
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("wl_new"))
        XCTAssertEqual(store.activeWorklane?.focusedPaneID, PaneID("a1"))
    }

    func test_moving_the_only_pane_of_a_background_worklane_to_a_new_worklane_moves_the_worklane_and_keeps_the_view() {
        let store = makeStore(sourcePanes: ["a1"], placement: .end)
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
    }

    func test_new_worklane_transfer_without_a_source_still_moves_from_the_active_worklane_and_activates_it() {
        let store = makeStore(active: "A")

        store.transferPaneToNewWorklane(
            paneID: PaneID("a1"),
            singleColumnWidth: singleColumnWidth
        )

        XCTAssertEqual(store.worklanes.map(\.id.rawValue), ["A", "wl_new", "B", "C"])
        XCTAssertEqual(paneIDs(in: "wl_new", of: store), ["a1"])
        XCTAssertEqual(store.activeWorklaneID, WorklaneID("wl_new"))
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
        XCTAssertTrue(changes.contains(.paneStructure(WorklaneID("Y"))), "\(changes)")
        XCTAssertFalse(changes.contains(.activeWorklaneChanged), "\(changes)")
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
        XCTAssertTrue(changes.contains(.activeWorklaneChanged), "\(changes)")
    }

    // MARK: - Explicit source is authoritative

    func test_a_source_that_does_not_hold_the_pane_changes_nothing() {
        let store = makeStore()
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
    }

    // MARK: - Helpers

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
