import ArgumentParser
import Foundation

// MARK: - zentty pane move

struct PaneMoveCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "move",
        abstract: "Move a pane to another worklane.",
        discussion: """
            Moves a tiled pane to an existing worklane in this window or another one, or to a new \
            worklane in the pane's window with '--to-worklane new'. The pane keeps running: its \
            terminal is moved, not restarted. Find worklane IDs with 'zentty list worklanes'. With \
            'new', prints the ID of the worklane the pane is in afterwards.

            The view stays where it is: no window is raised, each window keeps its active \
            worklane, and the destination keeps its focused pane. If the moved pane had the focus \
            on screen, focus passes to a neighbouring pane. With --follow the destination worklane \
            is selected and the moved pane is focused; another window is still not raised. When a \
            move within a window empties the worklane on screen, that worklane goes away and the \
            destination is selected.

            Refused, with nothing changed: floating, picture-in-picture, and minimized panes (dock \
            them first with 'zentty pane dock --pane-id <id>'); a move while the pane's window or the \
            destination window has a pane drag, divider drag, float or picture-in-picture drag \
            or resize, or worklane preview in progress (try again); a worklane ID that no window has, or that two or more other \
            windows share (a worklane in the pane's own window wins).

            Moving a pane to the worklane it is already in, or the only pane of a worklane to \
            'new', succeeds and changes nothing; overlays do not count as panes. With --follow it \
            still selects that worklane and focuses the pane. Repeating a move is safe when it runs \
            inside the pane it moves, with no pane argument. From anywhere else, list panes again \
            first: a pane index names whichever pane holds that place now.

            Within a window, a pane overlay moves with its pane and a worklane overlay stays in its \
            worklane, closing with it when the pane was the last one. Moving a pane to another \
            window closes its pane overlays and leaves its worklane overlays in the source window, \
            on the same terms. It closes the source window when that was its last pane (floating \
            panes count as panes), and overlays still open there close with it. A source window \
            that loses the worklane it was showing shows its first worklane.

            The moved pane's shell keeps its old ZENTTY_WORKLANE_ID and ZENTTY_WINDOW_ID, and its \
            pane token stays bound to the old location. Run inside the pane without a pane \
            selector, 'zentty pane' commands still reach it. With --pane-id, a token from before \
            the move is refused (invalid token, or pane not found after a move to another window): \
            list panes again for the new location and token. 'zentty pane list', \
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
