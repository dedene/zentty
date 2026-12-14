import Foundation

/// Wire contract for `zentty worklane new`. Compiled into both the app and the
/// CLI so the argument shapes cannot drift apart.
///
/// It rides a `kind: .pane` request, so it shares the selector and pane-token
/// rules of the other pane commands: the routing selectors (`--pane-id`,
/// `--worklane-id`, ...) pick the calling pane, whose worklane anchors the new
/// one, and a request whose token does not belong to that pane is refused
/// before anything opens. The handler-private flags below pass through
/// `ParsedPaneSelectors` untouched.
enum WorklaneControlIPC {
    static let newSubcommand = "worklane-new"
}

enum WorklaneControlIPCError: LocalizedError, Equatable {
    case missingValue(String)
    case emptyValue(String)
    case repeatedOption(String)
    case unexpectedArgument(String)
    case invalidCommandJSON
    case invalidWorkingDirectory(String)

    var errorDescription: String? {
        switch self {
        case .missingValue(let option):
            "Missing value for \(option)."
        case .emptyValue(let option):
            "Empty value for \(option)."
        case .repeatedOption(let option):
            "Repeated option: \(option)."
        case .unexpectedArgument(let argument):
            "Unexpected argument: \(argument)."
        case .invalidCommandJSON:
            "Invalid worklane command payload."
        case .invalidWorkingDirectory(let path):
            "Working directory does not exist: \(path)"
        }
    }

    /// The `error.code` of the IPC response.
    var ipcCode: String {
        switch self {
        case .missingValue, .emptyValue:
            "missing_value"
        case .repeatedOption, .unexpectedArgument, .invalidCommandJSON:
            "unexpected_argument"
        case .invalidWorkingDirectory:
            "invalid_working_directory"
        }
    }
}

/// Arguments for `worklane new`. The command travels as JSON tokens, like
/// `zentty split -- command`.
struct WorklaneNewIPCOptions: Equatable, Sendable {
    var workingDirectory: String?
    var title: String?
    /// Select the new worklane. Without it the view stays where it is.
    var follow = false
    var command: [String] = []

    func arguments() throws -> [String] {
        var arguments: [String] = []
        if let workingDirectory {
            arguments += ["--cwd", workingDirectory]
        }
        if let title {
            arguments += ["--title", title]
        }
        if follow {
            arguments.append("--follow")
        }
        if !command.isEmpty {
            let data = try JSONEncoder().encode(command)
            arguments += ["--command-json", String(decoding: data, as: UTF8.self)]
        }
        return arguments
    }

    /// Strict: an unknown or repeated option, or a missing or empty value, is
    /// an error rather than something to skip.
    static func parse(arguments: [String]) throws -> WorklaneNewIPCOptions {
        var options = WorklaneNewIPCOptions()
        var sawCommand = false
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--cwd":
                guard options.workingDirectory == nil else {
                    throw WorklaneControlIPCError.repeatedOption(argument)
                }
                options.workingDirectory = try value(after: argument, in: arguments, at: index)
                index += 2
            case "--title":
                guard options.title == nil else {
                    throw WorklaneControlIPCError.repeatedOption(argument)
                }
                options.title = try value(after: argument, in: arguments, at: index)
                index += 2
            case "--follow":
                guard !options.follow else {
                    throw WorklaneControlIPCError.repeatedOption(argument)
                }
                options.follow = true
                index += 1
            case "--command-json":
                guard !sawCommand else {
                    throw WorklaneControlIPCError.repeatedOption(argument)
                }
                let raw = try value(after: argument, in: arguments, at: index)
                guard let tokens = try? JSONDecoder().decode([String].self, from: Data(raw.utf8)) else {
                    throw WorklaneControlIPCError.invalidCommandJSON
                }
                sawCommand = true
                options.command = tokens
                index += 2
            default:
                throw WorklaneControlIPCError.unexpectedArgument(argument)
            }
        }
        return options
    }

    private static func value(after option: String, in arguments: [String], at index: Int) throws -> String {
        guard arguments.indices.contains(index + 1) else {
            throw WorklaneControlIPCError.missingValue(option)
        }
        let value = arguments[index + 1]
        guard !value.isEmpty else {
            throw WorklaneControlIPCError.emptyValue(option)
        }
        return value
    }
}

/// The reply to `worklane new`, as JSON in the response's `stdout`: where the
/// new worklane and its one pane are. It carries no pane token; a caller that
/// needs one lists panes with `--include-control-token`.
struct WorklaneNewIPCResult: Codable, Equatable, Sendable {
    let windowID: String
    let worklaneID: String
    let paneID: String
}
