import ArgumentParser
import Foundation

// MARK: - zentty pane move

struct PaneMoveCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "move",
        abstract: "Move a pane to another worklane.",
        discussion: """
            Moves a tiled pane to an existing worklane in this window or another one, or to a new \
            worklane in the pane's window with '--to-worklane new', which prints the ID of the \
            worklane the pane is in afterwards. The pane keeps running: its terminal is moved, not \
            restarted. Find worklane IDs with 'zentty list worklanes'.

            The view stays where it is: no window is raised, and each window keeps the worklane it \
            shows. The exceptions: a move within a window that leaves that worklane without panes \
            shows the destination instead, and a window whose shown worklane is emptied by a pane \
            leaving for another window shows its first worklane. If the moved pane had the focus, \
            focus passes to a neighbouring pane. With --follow the destination worklane is \
            selected and the moved pane is focused, in another window too, which is not raised \
            either.

            Refused, with nothing changed: floating, picture-in-picture, and minimized panes (dock \
            them first with 'zentty pane dock --pane-id <id>'); a window with a drag, a float \
            resize or a worklane preview in progress (try again); a worklane ID that no window \
            has, or that two or more other windows share. Moving a pane to the worklane it is \
            already in, or the only pane of a worklane to 'new', changes nothing, except that \
            with --follow the view still goes to that pane. Overlays never count as panes, and a \
            floating pane counts unless it was opened with 'zentty float new --temporary'. \
            Repeating a move is safe only from inside the pane it moves, with no pane argument.

            Moving a pane to another window closes its pane overlays. Its worklane overlays stay \
            open in the window it leaves, held by another pane there, unless that was the last \
            pane of the worklane. The window it leaves closes when that was its last pane.

            The moved pane's shell keeps its old ZENTTY_WORKLANE_ID and ZENTTY_WINDOW_ID, and its \
            pane token stays bound to the old location (the pane ID does not change). Run inside \
            the pane without a pane selector, 'zentty pane' commands that act on it still reach \
            it, while listings and the tmux shim describe the old location. '--pane-id' with the \
            old token is refused.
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
