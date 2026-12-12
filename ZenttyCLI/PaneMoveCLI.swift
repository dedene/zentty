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

            The view stays where it is: no window is raised, and each window keeps its active \
            worklane and the focused pane of the destination. With --follow the destination worklane \
            is selected and the moved pane is focused. When a move within a window empties the worklane \
            on screen, that worklane goes away and the destination is selected.

            Refused, with nothing changed: floating, picture-in-picture, and minimized panes (dock \
            them first with 'zentty pane dock'); a move while a pane or divider drag or a worklane \
            preview is in progress; a worklane ID that no window has, or that two other windows share \
            (a worklane in the pane's own window wins).

            Moving a pane to the worklane it is already in, or the only pane of a worklane to 'new', \
            succeeds and changes nothing, so repeating a move is safe. With --follow it still \
            selects that worklane and focuses the pane.

            Moving a pane to another window closes the pane's overlays, and closes the source \
            window when that was its last pane. A source window that loses the worklane it was \
            showing shows its first worklane.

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
