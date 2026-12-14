import ArgumentParser
import Foundation

// MARK: - zentty worklane new

struct WorklaneNewCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "new",
        abstract: "Open a new worklane next to the calling pane's worklane.",
        discussion: """
            The new worklane holds one pane, in the calling pane's directory unless --cwd is \
            given, and is placed where the new-worklane setting puts it, relative to the \
            calling pane's worklane. The view stays where it is unless --follow selects the new \
            worklane. A command after '--' is typed into its shell, like 'zentty split -- command'. \
            Prints the new worklane and pane IDs; it never prints a pane token.
            """
    )

    @Option(name: .long, help: "Start in this directory (defaults to the calling pane's directory).")
    var cwd: String?

    @Option(name: .long, help: "Name the new worklane.")
    var title: String?

    @Flag(name: .long, help: "Select the new worklane instead of leaving the view where it is.")
    var follow = false

    @Flag(name: .long, help: "Output as JSON.")
    var json = false

    @OptionGroup var target: PaneTargetOptions

    @Argument(parsing: .postTerminator, help: "Optional command to run in the new pane. Place it after '--'.")
    var command: [String] = []

    mutating func run() throws {
        let options = WorklaneNewIPCOptions(
            workingDirectory: cwd.map { OverlayOpenCommand.absolutePath($0) },
            title: title,
            follow: follow,
            command: command
        )
        let response = try PaneIPC.send(
            subcommand: WorklaneControlIPC.newSubcommand,
            arguments: try options.arguments() + target.selectorArguments()
        )
        guard let stdout = response?.result?.stdout,
              let result = try? JSONDecoder().decode(WorklaneNewIPCResult.self, from: Data(stdout.utf8))
        else {
            throw ValidationError("This Zentty version does not support 'worklane new'.")
        }
        if json {
            try printJSON(result)
            return
        }
        print("worklane \(result.worklaneID)")
        print("pane \(result.paneID)")
    }
}
