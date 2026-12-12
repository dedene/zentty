import Foundation
import OSLog

/// `zentty pane move` (wire contract in `PaneMoveProtocol.swift`). `target` is
/// the calling (or selected) pane; a positional pane reference resolves in its
/// worklane, as it does for `pane close`.
///
/// Every check runs before anything changes: a refused move leaves the
/// workspace as it was. The view stays where it is unless `--follow` asks for
/// the destination; the source window and worklane keep their usual fallbacks
/// when the pane was the last thing in them.
@MainActor
enum PaneMoveIPCHandler {
    private static let logger = Logger(subsystem: "be.zenjoy.zentty", category: "PaneMove")

    private enum Destination {
        case newWorklane
        case worklane(WorklaneID, in: MainWindowController)
    }

    static func handle(
        request: AgentIPCRequest,
        target: AgentIPCTarget,
        windowController: MainWindowController,
        appDelegate: AppDelegate
    ) throws -> AgentIPCResponseResult {
        let options = try PaneMoveIPCOptions.parse(arguments: request.arguments)

        // 1. The pane resolves, through the call `pane close` uses.
        let paneID: PaneID
        if let reference = options.target {
            guard let resolved = windowController.resolvePaneID(reference, in: target.worklaneID) else {
                throw PaneRoutingError.paneNotFound
            }
            paneID = resolved
        } else {
            paneID = target.paneID
        }
        guard let sourceWorklane = windowController.worklaneStore.worklanes.first(where: { $0.containsPane(id: paneID) }) else {
            throw PaneRoutingError.paneNotFound
        }
        let sourceWorklaneID = sourceWorklane.id

        // 2. Only strip panes move; a float, PiP or pill is docked first.
        if let float = sourceWorklane.floatingPane(id: paneID) {
            throw PaneMoveIPCError.notAStripPane(paneID: paneID.rawValue, state: stateName(of: float.mode))
        }

        // 3. A drag, divider drag, float gesture or worklane preview owns the canvas.
        guard !windowController.isCanvasBusy else {
            throw PaneMoveIPCError.busy(windowID: windowController.windowID.rawValue)
        }

        // 4. The destination resolves.
        let destination = try resolveDestination(
            options,
            in: windowController,
            appDelegate: appDelegate
        )

        // 5. No-op guards: a retry of a move that already happened is safe.
        //    `--follow` still ends with the pane on screen, as the move would.
        switch destination {
        case .newWorklane:
            // An overlay or other temporary float does not keep a worklane
            // alive, so the only tile of one that owns an overlay is alone.
            guard !sourceWorklane.isLastPersistentPane(paneID) else {
                if options.follow {
                    reveal(paneID, in: sourceWorklaneID, of: windowController)
                }
                return AgentIPCResponseResult(stdout: "\(sourceWorklaneID.rawValue)\n")
            }
        case .worklane(let worklaneID, let destinationController):
            if destinationController === windowController, worklaneID == sourceWorklaneID {
                if options.follow {
                    reveal(paneID, in: sourceWorklaneID, of: windowController)
                }
                return AgentIPCResponseResult()
            }
        }

        switch destination {
        case .newWorklane:
            windowController.movePaneToNewWorklaneFromCLI(
                paneID: paneID,
                from: sourceWorklaneID,
                follow: options.follow
            )
            guard let worklaneID = windowController.worklaneID(containing: paneID),
                  worklaneID != sourceWorklaneID else {
                throw PaneMoveIPCError.notMoved(paneID: paneID.rawValue)
            }
            return AgentIPCResponseResult(stdout: "\(worklaneID.rawValue)\n")

        case .worklane(let worklaneID, let destinationController):
            if destinationController === windowController {
                windowController.movePaneToWorklaneFromCLI(
                    paneID: paneID,
                    from: sourceWorklaneID,
                    to: worklaneID,
                    follow: options.follow
                )
            } else {
                try moveAcrossWindows(
                    paneID: paneID,
                    from: windowController,
                    worklane: sourceWorklaneID,
                    to: worklaneID,
                    in: destinationController,
                    follow: options.follow
                )
            }
            guard destinationController.worklaneID(containing: paneID) == worklaneID else {
                throw PaneMoveIPCError.notMoved(paneID: paneID.rawValue)
            }
            return AgentIPCResponseResult()
        }
    }

    /// Selects the pane's worklane and focuses the pane, the way `pane focus`
    /// does. Already on screen and focused, it does nothing: a retry of a
    /// followed move that completed leaves the view as that move left it.
    private static func reveal(
        _ paneID: PaneID,
        in worklaneID: WorklaneID,
        of windowController: MainWindowController
    ) {
        let store = windowController.worklaneStore
        guard store.activeWorklaneID != worklaneID || store.activeWorklane?.focusedPaneID != paneID else {
            return
        }
        windowController.focusPane(id: paneID, in: worklaneID)
    }

    /// The pane's own window wins when it has the worklane; otherwise exactly
    /// one other window must have it. Worklane IDs are only unique within a
    /// window, so two other windows with the same ID is ambiguous.
    private static func resolveDestination(
        _ options: PaneMoveIPCOptions,
        in windowController: MainWindowController,
        appDelegate: AppDelegate
    ) throws -> Destination {
        if options.isNewWorklane {
            return .newWorklane
        }

        let destination = options.destination
        let worklaneID = WorklaneID(destination)
        if windowController.containsWorklane(worklaneID) {
            return .worklane(worklaneID, in: windowController)
        }

        let others = appDelegate.orderedWindowControllersForDiscovery().filter {
            $0 !== windowController && $0.containsWorklane(worklaneID)
        }
        guard let other = others.first else {
            throw PaneMoveIPCError.worklaneNotFound(destination)
        }
        guard others.count == 1 else {
            throw PaneMoveIPCError.ambiguousDestination(
                worklaneID: destination,
                windowIDs: others.map(\.windowID.rawValue)
            )
        }
        // The window the pane lands in is checked as the one it leaves is.
        guard !other.isCanvasBusy else {
            throw PaneMoveIPCError.busy(windowID: other.windowID.rawValue)
        }
        return .worklane(worklaneID, in: other)
    }

    /// The extract-then-accept path the "Move to worklane" menu takes, through
    /// the window controllers. The terminal keeps running: its runtime is
    /// detached from one window and adopted by the other, never closed.
    private static func moveAcrossWindows(
        paneID: PaneID,
        from source: MainWindowController,
        worklane sourceWorklaneID: WorklaneID,
        to worklaneID: WorklaneID,
        in destination: MainWindowController,
        follow: Bool
    ) throws {
        guard let extracted = source.extractPaneForCrossWindowTransfer(paneID: paneID) else {
            throw PaneMoveIPCError.notMoved(paneID: paneID.rawValue)
        }
        guard destination.acceptCrossWindowPane(
            payload: extracted.payload,
            runtime: extracted.runtime,
            targetWorklaneID: worklaneID,
            activatesTarget: follow
        ) else {
            // The destination refuses only a worklane it does not have
            // (`acceptCrossWindowPane`, then `insertExtractedPane`), and
            // `resolveDestination` found it in this same synchronous call on
            // the main actor, so only a store subscriber reacting to the
            // extract could have removed it. The pane then goes back to the
            // window it left rather than being lost; if that window has no
            // worklane left either, the pane and its terminal are lost:
            // `putBack` returns false and the fault is logged.
            logger.fault("pane move: worklane \(worklaneID.rawValue, privacy: .public) vanished after the pane left its window")
            if !putBack(extracted.payload, runtime: extracted.runtime, into: source, worklane: sourceWorklaneID) {
                logger.fault("pane move: pane \(paneID.rawValue, privacy: .public) could not be put back in its window")
            }
            throw PaneMoveIPCError.notMoved(paneID: paneID.rawValue)
        }
        if extracted.payload.sourceWindowShouldClose {
            source.closeWindowBypassingConfirmation()
        }
    }

    /// The destination did not take a pane that already left its window: puts
    /// it back, so its terminal is not dropped while its window has a worklane
    /// to take it. Returns whether it is back; false means none was left and
    /// the terminal is lost.
    private static func putBack(
        _ payload: WorklaneStore.ExtractedPanePayload,
        runtime: PaneRuntime?,
        into source: MainWindowController,
        worklane worklaneID: WorklaneID
    ) -> Bool {
        // Its own worklane, unless the extract removed it; then the one on screen.
        let store = source.worklaneStore
        guard let target = [worklaneID, store.activeWorklaneID].first(where: { id in
            store.worklanes.contains { $0.id == id }
        }) else {
            return false
        }
        return source.acceptCrossWindowPane(
            payload: payload,
            runtime: runtime,
            targetWorklaneID: target,
            activatesTarget: false
        )
    }

    private static func stateName(of mode: FloatingPaneMode) -> String {
        switch mode {
        case .floating: "floating"
        case .pip: "picture-in-picture"
        case .minimized: "minimized"
        }
    }
}
