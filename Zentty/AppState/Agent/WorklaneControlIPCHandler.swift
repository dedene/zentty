import Foundation

/// `zentty worklane new` (wire contract in `WorklaneControlProtocol.swift`).
/// `target` is the calling (or selected) pane, already authenticated by its
/// token: its worklane anchors the new one, and its window receives it.
@MainActor
enum WorklaneControlIPCHandler {
    static func handle(
        request: AgentIPCRequest,
        target: AgentIPCTarget,
        windowController: MainWindowController
    ) throws -> AgentIPCResponseResult {
        let options = try WorklaneNewIPCOptions.parse(arguments: request.arguments)
        let command = options.command.isEmpty ? nil : try GridLaunchCommandBuilder.command(from: options.command)
        let launched = try windowController.openWorklaneFromCLI(
            anchoredOn: target.paneID,
            in: target.worklaneID,
            workingDirectory: options.workingDirectory,
            title: options.title,
            command: command,
            follow: options.follow
        )
        let result = WorklaneNewIPCResult(
            windowID: windowController.windowID.rawValue,
            worklaneID: launched.worklaneID.rawValue,
            paneID: launched.paneID.rawValue
        )
        return AgentIPCResponseResult(stdout: String(decoding: try JSONEncoder().encode(result), as: UTF8.self))
    }
}
