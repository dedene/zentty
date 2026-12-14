import XCTest
@testable import Zentty

/// Wire contract of `zentty worklane new` (shared by the app and the CLI).
final class WorklaneControlProtocolTests: XCTestCase {

    // MARK: - Subcommand

    /// The target is the authenticated caller: the handler must not move the view to it, and a
    /// request that resolves to no pane fails instead of quietly doing nothing.
    func test_new_is_a_pane_subcommand_that_requires_a_target_and_never_focuses_it() throws {
        let subcommand = try XCTUnwrap(PaneIPCSubcommand(rawValue: WorklaneControlIPC.newSubcommand))
        XCTAssertEqual(subcommand, .worklaneNew)
        XCTAssertFalse(subcommand.focusesTarget)
        XCTAssertTrue(subcommand.requiresResolvedTarget)
    }

    // MARK: - Options

    /// The title looks like an option on purpose: a value is always taken as a value.
    func test_options_round_trip_with_command_tokens() throws {
        let options = WorklaneNewIPCOptions(
            workingDirectory: "/tmp/two words",
            title: "--follow",
            follow: true,
            command: ["claude", "--model", "it's", "--", "--verbose"]
        )

        let arguments = try options.arguments()

        XCTAssertEqual(Array(arguments.prefix(6)), ["--cwd", "/tmp/two words", "--title", "--follow", "--follow", "--command-json"])
        XCTAssertEqual(try WorklaneNewIPCOptions.parse(arguments: arguments), options)
    }

    func test_options_without_arguments_are_the_defaults() throws {
        XCTAssertEqual(try WorklaneNewIPCOptions().arguments(), [])
        let defaults = try WorklaneNewIPCOptions.parse(arguments: [])
        XCTAssertEqual(defaults, WorklaneNewIPCOptions())
        XCTAssertFalse(defaults.follow, "the view stays unless asked")
    }

    func test_options_reject_bad_input() {
        let cases: [([String], WorklaneControlIPCError)] = [
            (["--cwd"], .missingValue("--cwd")),
            (["--title"], .missingValue("--title")),
            (["--command-json"], .missingValue("--command-json")),
            (["--cwd", ""], .emptyValue("--cwd")),
            (["--title", ""], .emptyValue("--title")),
            (["--cwd", "/a", "--cwd", "/b"], .repeatedOption("--cwd")),
            (["--title", "a", "--title", "b"], .repeatedOption("--title")),
            (["--follow", "--follow"], .repeatedOption("--follow")),
            (["--command-json", "[]", "--command-json", "[]"], .repeatedOption("--command-json")),
            (["--command-json", "not json"], .invalidCommandJSON),
            (["--command-json", "{\"a\":1}"], .invalidCommandJSON),
            (["--json"], .unexpectedArgument("--json")),
            (["extra"], .unexpectedArgument("extra")),
        ]
        for (arguments, expected) in cases {
            XCTAssertThrowsError(try WorklaneNewIPCOptions.parse(arguments: arguments), "\(arguments)") {
                XCTAssertEqual($0 as? WorklaneControlIPCError, expected, "\(arguments)")
            }
        }
    }

    // MARK: - Errors

    func test_errors_travel_as_stable_codes_with_readable_messages() {
        let cases: [(WorklaneControlIPCError, String, String)] = [
            (.missingValue("--cwd"), "missing_value", "Missing value for --cwd."),
            (.emptyValue("--title"), "missing_value", "Empty value for --title."),
            (.repeatedOption("--follow"), "unexpected_argument", "Repeated option: --follow."),
            (.unexpectedArgument("x"), "unexpected_argument", "Unexpected argument: x."),
            (.invalidCommandJSON, "unexpected_argument", "Invalid worklane command payload."),
            (
                .invalidWorkingDirectory("/nope"), "invalid_working_directory",
                "Working directory does not exist: /nope"
            ),
        ]
        for (error, code, message) in cases {
            XCTAssertEqual(error.ipcCode, code, "\(error)")
            XCTAssertEqual(error.errorDescription, message, "\(error)")
        }
    }

    // MARK: - Result

    func test_result_json_names_the_ids_and_nothing_else() throws {
        let result = WorklaneNewIPCResult(windowID: "win_1", worklaneID: "wl_1", paneID: "pn_1")

        let data = try JSONEncoder().encode(result)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String])

        XCTAssertEqual(object, ["windowID": "win_1", "worklaneID": "wl_1", "paneID": "pn_1"])
        XCTAssertEqual(try JSONDecoder().decode(WorklaneNewIPCResult.self, from: data), result)
    }
}
