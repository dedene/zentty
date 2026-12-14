import Foundation
import XCTest
@testable import Zentty

/// `zentty worklane new`, run as the real CLI binary against a capture server.
final class WorklaneCLITests: XCTestCase {

    // MARK: - worklane new

    func test_worklane_new_sends_cwd_title_follow_and_command_and_prints_ids() throws {
        let command = ["claude", "--model", "two words", "--", "--verbose"]

        let result = try runCLI(
            ["worklane", "new", "--cwd", "/tmp/two words", "--title", "Worker 1", "--follow", "--pane-index", "2", "--"]
                + command
        )

        XCTAssertEqual(result.status, 0, result.stderr)
        XCTAssertEqual(result.stdout, "worklane wl_new\npane pn_new\n")
        let request = try XCTUnwrap(result.request)
        XCTAssertEqual(request.kind, .pane)
        XCTAssertEqual(request.subcommand, "worklane-new")
        let arguments = request.arguments
        XCTAssertEqual(arguments.count, 9, "\(arguments)")
        XCTAssertEqual(Array(arguments.prefix(5)), ["--cwd", "/tmp/two words", "--title", "Worker 1", "--follow"])
        XCTAssertEqual(arguments[5], "--command-json")
        XCTAssertEqual(try JSONDecoder().decode([String].self, from: Data(arguments[6].utf8)), command)
        XCTAssertEqual(Array(arguments.suffix(2)), ["--pane-index", "2"])
    }

    func test_worklane_new_forwards_the_selectors_and_the_pane_token_after_its_own_options() throws {
        let result = try runCLI([
            "worklane", "new", "--title", "Worker", "--window-id", "win_t", "--worklane-id", "wl_t",
            "--pane-id", "pn_t", "--pane-token", "tok_t",
        ])

        XCTAssertEqual(result.status, 0, result.stderr)
        XCTAssertEqual(
            result.request?.arguments,
            [
                "--title", "Worker", "--window-id", "win_t", "--worklane-id", "wl_t",
                "--pane-id", "pn_t", "--pane-token", "tok_t",
            ]
        )
    }

    func test_worklane_new_prints_json_and_sends_only_the_callers_own_environment() throws {
        let result = try runCLI(["worklane", "new", "--json"])

        XCTAssertEqual(result.status, 0, result.stderr)
        XCTAssertEqual(
            try JSONDecoder().decode(WorklaneNewIPCResult.self, from: Data(result.stdout.utf8)),
            WorklaneNewIPCResult(windowID: "win_1", worklaneID: "wl_new", paneID: "pn_new")
        )
        let request = try XCTUnwrap(result.request)
        XCTAssertEqual(request.arguments, [], "--json is the CLI's own")
        XCTAssertEqual(request.environment["ZENTTY_PANE_ID"], "pane-caller")
        XCTAssertEqual(request.environment["ZENTTY_PANE_TOKEN"], "token-caller", "the caller's own token authenticates")
    }

    func test_worklane_new_resolves_a_relative_cwd_against_the_caller_directory() throws {
        let result = try runCLI(["worklane", "new", "--cwd", "bin"], currentDirectory: URL(fileURLWithPath: "/usr"))

        XCTAssertEqual(result.status, 0, result.stderr)
        XCTAssertEqual(result.request?.arguments, ["--cwd", "/usr/bin"])
    }

    func test_refused_requests_exit_nonzero_with_the_message_and_print_nothing() throws {
        let refusals = [
            ("invalid_pane_token", "The provided pane token is invalid for the resolved pane target."),
            ("invalid_working_directory", "Working directory does not exist: /nope"),
            ("unexpected_argument", "Repeated option: --title."),
        ]
        for (code, message) in refusals {
            let result = try runCLI(
                ["worklane", "new"],
                replying: AgentIPCResponse(id: "new", ok: false, error: AgentIPCResponseError(code: code, message: message))
            )

            XCTAssertNotEqual(result.status, 0, code)
            XCTAssertEqual(result.stdout, "", code)
            XCTAssertTrue(result.stderr.contains(message), result.stderr)
        }
    }

    func test_a_reply_without_ids_fails_clearly() throws {
        let result = try runCLI(["worklane", "new"], replying: AgentIPCResponse(id: "new", ok: true))

        XCTAssertNotEqual(result.status, 0)
        XCTAssertEqual(result.stdout, "")
        XCTAssertTrue(result.stderr.contains("does not support 'worklane new'"), result.stderr)
    }

    func test_help_lists_worklane_new_and_its_options_without_an_instance() throws {
        let group = try runCLI(["worklane", "--help"], replying: nil)
        XCTAssertEqual(group.status, 0)
        XCTAssertTrue(group.stdout.contains("new"), group.stdout)

        let command = try runCLI(["worklane", "new", "--help"], replying: nil)
        XCTAssertEqual(command.status, 0)
        for option in ["--cwd", "--title", "--follow", "--json", "--pane-token"] {
            XCTAssertTrue(command.stdout.contains(option), option)
        }
    }

    // MARK: - Helpers

    private static let createdResponse = AgentIPCResponse(
        id: "new", ok: true,
        result: AgentIPCResponseResult(stdout: #"{"paneID":"pn_new","windowID":"win_1","worklaneID":"wl_new"}"#)
    )

    private struct Result {
        let request: AgentIPCRequest?
        let status: Int32
        let stdout: String
        let stderr: String
    }

    /// Runs the CLI against a capture server that answers with `replying` (no server when nil).
    private func runCLI(
        _ arguments: [String],
        replying response: AgentIPCResponse? = WorklaneCLITests.createdResponse,
        currentDirectory: URL? = nil
    ) throws -> Result {
        let server = try response.map { try TmuxCaptureServer(response: $0) }
        defer { server?.invalidate() }
        let productsURL = ProcessInfo.processInfo.environment["BUILT_PRODUCTS_DIR"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        } ?? Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
        let cliURL = productsURL.appendingPathComponent("zentty")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: cliURL.path), "CLI missing at \(cliURL.path)")
        let process = Process()
        process.executableURL = cliURL
        process.arguments = arguments
        if let currentDirectory { process.currentDirectoryURL = currentDirectory }
        var environment = ProcessInfo.processInfo.environment
        environment["ZENTTY_INSTANCE_SOCKET"] = server?.socketPath ?? ""
        environment["ZENTTY_WINDOW_ID"] = "window-caller"
        environment["ZENTTY_WORKLANE_ID"] = "worklane-caller"
        environment["ZENTTY_PANE_ID"] = "pane-caller"
        environment["ZENTTY_PANE_TOKEN"] = "token-caller"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        let completed = XCTestExpectation(description: "worklane CLI exited")
        process.terminationHandler = { _ in completed.fulfill() }
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        guard XCTWaiter().wait(for: [completed], timeout: 5) == .completed else {
            XCTFail("worklane CLI timed out: \(arguments)")
            throw POSIXError(.ETIMEDOUT)
        }
        // The argument parser's usage error (64) comes before the CLI connects.
        let request = process.terminationStatus == 64 ? nil : try server?.receiveOneRequest()
        return Result(
            request: request, status: process.terminationStatus,
            stdout: String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
            stderr: String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        )
    }
}
