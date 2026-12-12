import XCTest
@testable import Zentty

/// Wire contract of `zentty pane move` (shared by the app and the CLI).
final class PaneMoveProtocolTests: XCTestCase {

    // MARK: - Subcommand

    func test_the_subcommand_is_known_to_the_handler() {
        XCTAssertEqual(PaneMoveIPC.subcommand, "pane-move")
        XCTAssertEqual(PaneIPCSubcommand(rawValue: PaneMoveIPC.subcommand), .paneMove)
    }

    /// The move leaves focus where it is unless `--follow` asks for it, so the
    /// dispatcher must not focus the caller first.
    func test_a_move_does_not_focus_the_caller() {
        XCTAssertFalse(PaneIPCSubcommand.paneMove.focusesTarget)
    }

    /// An unresolved caller must fail loudly rather than report a move that
    /// did not happen.
    func test_a_move_requires_a_resolved_target() {
        XCTAssertTrue(PaneIPCSubcommand.paneMove.requiresResolvedTarget)
    }

    // MARK: - Arguments round trip

    func test_options_round_trip() throws {
        let all = PaneMoveIPCOptions(target: "pn_abc", destination: "wl_dest", follow: true)
        XCTAssertEqual(all.arguments(), ["--target", "pn_abc", "--to-worklane", "wl_dest", "--follow"])
        XCTAssertEqual(try PaneMoveIPCOptions.parse(arguments: all.arguments()), all)

        let minimal = PaneMoveIPCOptions(destination: "wl_dest")
        XCTAssertEqual(minimal.arguments(), ["--to-worklane", "wl_dest"])
        XCTAssertEqual(try PaneMoveIPCOptions.parse(arguments: minimal.arguments()), minimal)
    }

    func test_options_parse_in_any_order() throws {
        let parsed = try PaneMoveIPCOptions.parse(arguments: ["--follow", "--to-worklane", "wl_dest", "--target", "2"])
        XCTAssertEqual(parsed, PaneMoveIPCOptions(target: "2", destination: "wl_dest", follow: true))
    }

    func test_a_flag_looking_value_stays_a_value() throws {
        let parsed = try PaneMoveIPCOptions.parse(arguments: ["--to-worklane", "--follow"])
        XCTAssertEqual(parsed, PaneMoveIPCOptions(destination: "--follow"))
    }

    func test_new_is_the_new_worklane_destination() throws {
        XCTAssertEqual(PaneMoveIPC.newWorklane, "new")
        let parsed = try PaneMoveIPCOptions.parse(arguments: ["--to-worklane", PaneMoveIPC.newWorklane])
        XCTAssertTrue(parsed.isNewWorklane)
        XCTAssertFalse(PaneMoveIPCOptions(destination: "wl_new").isNewWorklane)
        XCTAssertFalse(PaneMoveIPCOptions(destination: "New").isNewWorklane, "the keyword is case sensitive")
    }

    // MARK: - Strict parser

    func test_the_parser_rejects_bad_input() {
        let cases: [([String], PaneMoveIPCError)] = [
            ([], .missingDestination),
            (["--follow"], .missingDestination),
            (["--target", "2"], .missingDestination),
            (["--to-worklane"], .missingValue("--to-worklane")),
            (["--to-worklane", "wl", "--target"], .missingValue("--target")),
            (["--to-worklane", ""], .emptyValue("--to-worklane")),
            (["--to-worklane", "wl", "--target", ""], .emptyValue("--target")),
            (["--to-worklane", "wl", "--to-worklane", "other"], .repeatedOption("--to-worklane")),
            (["--to-worklane", "wl", "--target", "1", "--target", "2"], .repeatedOption("--target")),
            (["--to-worklane", "wl", "--follow", "--follow"], .repeatedOption("--follow")),
            (["--to-worklane", "wl", "--bogus"], .unexpectedArgument("--bogus")),
            (["--bogus", "--to-worklane", "wl"], .unexpectedArgument("--bogus")),
            (["wl"], .unexpectedArgument("wl")),
            (["--to-worklane", "wl", "--focus"], .unexpectedArgument("--focus")),
        ]
        for (arguments, expected) in cases {
            XCTAssertThrowsError(try PaneMoveIPCOptions.parse(arguments: arguments), "\(arguments)") {
                XCTAssertEqual($0 as? PaneMoveIPCError, expected, "\(arguments)")
            }
        }
    }

    // MARK: - Errors

    func test_errors_name_what_to_do() {
        let cases: [(PaneMoveIPCError, String)] = [
            (.missingDestination, "Missing --to-worklane. Pass a worklane ID, or 'new'."),
            (.missingValue("--to-worklane"), "Missing value for --to-worklane."),
            (.emptyValue("--target"), "Empty value for --target."),
            (.repeatedOption("--follow"), "Repeated option: --follow."),
            (.unexpectedArgument("--bogus"), "Unexpected argument: --bogus."),
            (
                .notAStripPane(paneID: "pn_1", state: "floating"),
                "Pane pn_1 is floating; dock it first with 'zentty pane dock --pane-id pn_1'."
            ),
            (
                .notAStripPane(paneID: "pn_2", state: "picture-in-picture"),
                "Pane pn_2 is picture-in-picture; dock it first with 'zentty pane dock --pane-id pn_2'."
            ),
            (
                .notAStripPane(paneID: "pn_3", state: "minimized"),
                "Pane pn_3 is minimized; dock it first with 'zentty pane dock --pane-id pn_3'."
            ),
            (
                .busy(windowID: "wd_1"),
                "Window wd_1 is busy: a pane drag, divider drag, float gesture or worklane preview is in progress. "
                    + "Nothing was moved; try again once it ends, retrying is safe."
            ),
            (.worklaneNotFound("wl_x"), "No worklane with id 'wl_x' in any window."),
            (
                .ambiguousDestination(worklaneID: "wl_x", windowIDs: ["wd_1", "wd_2"]),
                "Worklane 'wl_x' exists in more than one window (wd_1, wd_2), so the destination is ambiguous."
            ),
            (.notMoved(paneID: "pn_4"), "Pane pn_4 is not in the destination worklane after the move."),
        ]
        for (error, message) in cases {
            XCTAssertEqual(error.errorDescription, message)
            XCTAssertEqual(error.localizedDescription, message)
        }
    }

    func test_errors_have_distinct_response_codes() {
        let cases: [(PaneMoveIPCError, String)] = [
            (.missingDestination, "missing_value"),
            (.missingValue("--to-worklane"), "missing_value"),
            (.emptyValue("--to-worklane"), "missing_value"),
            (.repeatedOption("--to-worklane"), "unexpected_argument"),
            (.unexpectedArgument("--bogus"), "unexpected_argument"),
            (.notAStripPane(paneID: "pn_1", state: "floating"), "pane_not_movable"),
            (.busy(windowID: "wd_1"), "busy"),
            (.worklaneNotFound("wl_x"), "worklane_not_found"),
            (.ambiguousDestination(worklaneID: "wl_x", windowIDs: ["wd_1", "wd_2"]), "worklane_ambiguous"),
            (.notMoved(paneID: "pn_1"), "move_failed"),
        ]
        for (error, code) in cases {
            XCTAssertEqual(error.ipcCode, code, "\(error)")
            XCTAssertEqual(AgentIPCServer.errorCode(for: error), code, "\(error)")
        }
    }

    // MARK: - Routing selectors

    /// The CLI forwards `--pane-id` together with `--pane-index` and leaves
    /// the decision to the server. Every `kind: .pane` request goes through
    /// `ParsedPaneSelectors` first (`AgentIPCServer.resolvedPaneRequest`), so
    /// the pair is refused for a move before the handler sees the request.
    func test_the_server_rejects_pane_id_with_pane_index_for_a_move_request() {
        let arguments = PaneMoveIPCOptions(destination: "wl_dest").arguments()
            + ["--pane-id", "pn_abc", "--pane-index", "2"]

        XCTAssertThrowsError(try ParsedPaneSelectors.parse(arguments: arguments)) {
            guard case PaneRoutingError.conflictingPaneSelectors = $0 else {
                return XCTFail("unexpected error \($0)")
            }
        }
    }

    func test_routing_selectors_are_stripped_and_the_move_arguments_pass_through() throws {
        let options = PaneMoveIPCOptions(target: "2", destination: "wl_dest", follow: true)
        let arguments = options.arguments() + [
            "--window-id", "wd_1", "--worklane-id", "wl_src", "--pane-id", "pn_abc", "--pane-token", "token",
        ]

        let selectors = try ParsedPaneSelectors.parse(arguments: arguments)

        XCTAssertEqual(selectors.paneID, PaneID("pn_abc"))
        XCTAssertEqual(selectors.worklaneID, WorklaneID("wl_src"))
        XCTAssertEqual(try PaneMoveIPCOptions.parse(arguments: selectors.arguments), options)
    }
}
