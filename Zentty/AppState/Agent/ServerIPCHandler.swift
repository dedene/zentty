import AppKit
import Foundation

enum ServerIPCHandler {
    static func handle(
        request: AgentIPCRequest,
        target: AgentIPCTarget
    ) throws -> AgentIPCResponseResult {
        guard let subcommand = request.subcommand else {
            throw AgentIPCError.invalidMessage
        }

        let command = try parseCommand(subcommand: subcommand, arguments: request.arguments)

        var result: Result<AgentIPCResponseResult, Error>!
        DispatchQueue.main.sync {
            result = Result {
                try MainActorShim.assumeIsolated {
                    try Self.dispatch(command: command, target: target)
                }
            }
        }
        return try result.get()
    }

    @MainActor
    private static func dispatch(
        command: ServerIPCCommand,
        target: AgentIPCTarget
    ) throws -> AgentIPCResponseResult {
        guard let appDelegate = NSApp.delegate as? AppDelegate else {
            return AgentIPCResponseResult()
        }

        // The target comes from the pane's environment, whose window and worklane are where the
        // pane started; act on the worklane the pane is in now. When another live pane has the
        // same ID, the ID can't say which one that is, so act where the environment says.
        if let owner = appDelegate.windowController(containingOnlyPane: target.paneID),
           let worklaneID = owner.worklaneID(containing: target.paneID) {
            let current = AgentIPCTarget(windowID: owner.windowID, worklaneID: worklaneID, paneID: target.paneID)
            return try owner.handleServerIPCCommand(command, target: current)
        }
        guard let windowController = target.windowID.flatMap(appDelegate.windowController(with:))
            ?? appDelegate.windowController(containingWorklane: target.worklaneID) else {
            return AgentIPCResponseResult()
        }

        return try windowController.handleServerIPCCommand(command, target: target)
    }

    static func parseCommand(
        subcommand: String,
        arguments: [String]
    ) throws -> ServerIPCCommand {
        switch subcommand {
        case "server-set":
            return try ServerIPCCommand.parse(arguments: ["set"] + arguments)
        case "server-clear":
            return try ServerIPCCommand.parse(arguments: ["clear"] + arguments)
        case "server-list":
            return try ServerIPCCommand.parse(arguments: ["list"] + arguments)
        case "server-open":
            return try ServerIPCCommand.parse(arguments: ["open"] + arguments)
        case "server-watch-set":
            return try ServerIPCCommand.parse(arguments: ["watch-set"] + arguments)
        case "server-watch-clear":
            return try ServerIPCCommand.parse(arguments: ["watch-clear"] + arguments)
        default:
            throw AgentIPCError.unsupportedSubcommand(subcommand)
        }
    }
}
