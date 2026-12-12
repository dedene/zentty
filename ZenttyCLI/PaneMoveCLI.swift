import ArgumentParser
import Foundation

// MARK: - zentty pane move

struct PaneMoveCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "move",
        abstract: "Move a pane to another worklane.",
        discussion: """
            Moves a tiled pane, with its shell and scrollback, to an existing worklane in this \
            window or another one, or to a new worklane in the pane's window with '--to-worklane new'. \
            Prints the ID of the worklane the pane is in afterwards when the destination is 'new'. \
            Floating, picture-in-picture, and minimized panes are refused. So is a move while a pane \
            drag or worklane preview is in progress.

            The view stays where it is. With --follow the destination worklane is selected and the \
            moved pane is focused; no window is raised or activated.

            Moving a pane to the worklane it is already in, or a pane that is alone in its worklane \
            to 'new', succeeds and changes nothing.

            Moving a pane to another window closes the pane's overlays, and closes the source \
            window when that was its last pane.

            The moved pane's shell keeps its old ZENTTY_WORKLANE_ID and ZENTTY_WINDOW_ID. \
            'zentty pane' commands that name the pane still reach it; 'zentty pane list', \
            'zentty select pane', 'zentty server', and the tmux shim, run from inside it, act on \
            the old location.
            """
    )

    @Argument(help: "Pane index or ID. Defaults to the current pane.")
    var target: String?

    @Option(name: .long, help: "The ID of the worklane to move the pane to, or 'new' for a new worklane.")
    var toWorklane: String

    @Flag(name: .long, help: "Select the destination worklane and focus the moved pane.")
    var follow = false

    @OptionGroup var selection: PaneTargetOptions

    mutating func run() throws {
        try selection.validatedForPositionalPaneSelector(target)
        let options = PaneMoveIPCOptions(target: target, destination: toWorklane, follow: follow)
        let response = try PaneIPC.send(
            subcommand: PaneMoveIPC.subcommand,
            arguments: options.arguments() + selection.selectorArguments()
        )
        if let stdout = response?.result?.stdout {
            print(stdout, terminator: "")
        }
    }
}
