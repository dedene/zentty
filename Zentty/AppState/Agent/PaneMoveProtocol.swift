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
}

/// Arguments for `pane move`.
struct PaneMoveIPCOptions: Equatable, Sendable {
    /// Pane index or ID in the calling worklane; nil is the calling pane.
    var target: String?
    /// The ID of the worklane to move the pane to, or `new` for a new worklane.
    var destination: String
    /// Select the destination worklane and focus the moved pane.
    var follow: Bool = false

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
