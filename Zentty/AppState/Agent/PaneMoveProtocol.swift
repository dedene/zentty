import Foundation

/// Wire contract for `zentty pane move`. Compiled into both the app and the
/// CLI so the argument shapes cannot drift apart.
///
/// It rides a `kind: .pane` request, so it shares the selector and pane-token
/// rules of the other pane commands: the routing selectors (`--pane-id`,
/// `--worklane-id`, ...) pick the pane to move and the worklane it is in, and
/// the handler-private flags below pass through `ParsedPaneSelectors`
/// untouched. The destination is `--to-worklane` because `--worklane-id` is
/// already the source selector.
enum PaneMoveIPC {
    static let subcommand = "pane-move"

    /// `--to-worklane new`: a new worklane in the pane's own window.
    static let newWorklane = "new"
}

enum PaneMoveIPCError: LocalizedError, Equatable {
    case missingDestination
    case missingValue(String)
    case emptyValue(String)
    case repeatedOption(String)
    case unexpectedArgument(String)
    /// `state` is `floating`, `picture-in-picture` or `minimized`.
    case notAStripPane(paneID: String, state: String)
    /// `windowID` is the window with a drag, divider drag, float gesture or
    /// worklane preview in progress: the pane's own, or the destination's.
    case busy(windowID: String)
    case worklaneNotFound(String)
    case ambiguousDestination(worklaneID: String, windowIDs: [String])
    case notMoved(paneID: String)

    var errorDescription: String? {
        switch self {
        case .missingDestination:
            "Missing --to-worklane. Pass a worklane ID, or 'new'."
        case .missingValue(let option):
            "Missing value for \(option)."
        case .emptyValue(let option):
            "Empty value for \(option)."
        case .repeatedOption(let option):
            "Repeated option: \(option)."
        case .unexpectedArgument(let argument):
            "Unexpected argument: \(argument)."
        case .notAStripPane(let paneID, let state):
            "Pane \(paneID) is \(state); dock it first with 'zentty pane dock --pane-id \(paneID)'."
        case .busy(let windowID):
            "Window \(windowID) is busy: a pane drag, divider drag, float gesture or worklane preview is in progress. "
                + "Nothing was moved; try again once it ends, retrying is safe."
        case .worklaneNotFound(let worklaneID):
            "No worklane with id '\(worklaneID)' in any window."
        case .ambiguousDestination(let worklaneID, let windowIDs):
            "Worklane '\(worklaneID)' exists in more than one window (\(windowIDs.joined(separator: ", "))), "
                + "so the destination is ambiguous."
        case .notMoved(let paneID):
            "Pane \(paneID) is not in the destination worklane after the move."
        }
    }

    /// The `error.code` of the IPC response.
    var ipcCode: String {
        switch self {
        case .missingDestination, .missingValue, .emptyValue:
            "missing_value"
        case .repeatedOption, .unexpectedArgument:
            "unexpected_argument"
        case .notAStripPane:
            "pane_not_movable"
        case .busy:
            "busy"
        case .worklaneNotFound:
            "worklane_not_found"
        case .ambiguousDestination:
            "worklane_ambiguous"
        case .notMoved:
            "move_failed"
        }
    }
}

/// Arguments for `pane move`.
struct PaneMoveIPCOptions: Equatable, Sendable {
    /// Pane index or ID in the calling worklane; nil is the calling pane.
    var target: String?
    /// The ID of the worklane to move the pane to, or `new` for a new worklane.
    var destination: String
    /// Select the destination worklane and focus the moved pane.
    var follow: Bool = false

    var isNewWorklane: Bool {
        destination == PaneMoveIPC.newWorklane
    }

    /// Strict: an unknown or repeated option, or a missing or empty value, is
    /// an error rather than something to skip.
    static func parse(arguments: [String]) throws -> PaneMoveIPCOptions {
        var target: String?
        var destination: String?
        var follow = false
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--target":
                guard target == nil else {
                    throw PaneMoveIPCError.repeatedOption(argument)
                }
                target = try value(after: argument, in: arguments, at: index)
                index += 2
            case "--to-worklane":
                guard destination == nil else {
                    throw PaneMoveIPCError.repeatedOption(argument)
                }
                destination = try value(after: argument, in: arguments, at: index)
                index += 2
            case "--follow":
                guard !follow else {
                    throw PaneMoveIPCError.repeatedOption(argument)
                }
                follow = true
                index += 1
            default:
                throw PaneMoveIPCError.unexpectedArgument(argument)
            }
        }
        guard let destination else {
            throw PaneMoveIPCError.missingDestination
        }
        return PaneMoveIPCOptions(target: target, destination: destination, follow: follow)
    }

    private static func value(after option: String, in arguments: [String], at index: Int) throws -> String {
        guard arguments.indices.contains(index + 1) else {
            throw PaneMoveIPCError.missingValue(option)
        }
        let value = arguments[index + 1]
        guard !value.isEmpty else {
            throw PaneMoveIPCError.emptyValue(option)
        }
        return value
    }

    func arguments() -> [String] {
        var arguments: [String] = []
        if let target {
            arguments += ["--target", target]
        }
        arguments += ["--to-worklane", destination]
        if follow {
            arguments.append("--follow")
        }
        return arguments
    }
}
