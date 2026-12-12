import Foundation

/// `zentty pane move` (wire contract in `PaneMoveProtocol.swift`). `target` is
/// the calling (or selected) pane; a positional pane reference resolves in its
/// worklane, as it does for `pane close`.
@MainActor
enum PaneMoveIPCHandler {
    static func handle(
        request: AgentIPCRequest,
        target: AgentIPCTarget,
        windowController: MainWindowController,
        appDelegate: AppDelegate
    ) throws -> AgentIPCResponseResult {
        AgentIPCResponseResult()
    }
}
