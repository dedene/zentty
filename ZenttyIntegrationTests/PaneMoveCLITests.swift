import Foundation
import XCTest
@testable import Zentty

/// `zentty pane move`, run as the real CLI binary against a capture server.
/// The wire names are spelled out as literals so the tests pin the contract
/// instead of echoing it.
final class PaneMoveCLITests: XCTestCase {

    // MARK: - Request shape

    func test_move_sends_the_destination_for_the_calling_pane_and_prints_nothing() throws {
        let server = try TmuxCaptureServer(response: AgentIPCResponse(id: "move", ok: true))
        defer { server.invalidate() }

        let result = try runCLI(["pane", "move", "--to-worklane", "wl_dest"], server: server)

        XCTAssertEqual(result.status, 0, result.stderr)
        let request = try XCTUnwrap(result.request)
        XCTAssertEqual(request.kind, .pane)
        XCTAssertEqual(request.subcommand, "pane-move")
        XCTAssertTrue(request.expectsResponse)
        XCTAssertEqual(request.arguments, ["--to-worklane", "wl_dest"])
        XCTAssertEqual(request.environment["ZENTTY_PANE_ID"], "pane-caller")
        XCTAssertEqual(result.stdout, "")
        XCTAssertEqual(result.stderr, "")
    }

    func test_positional_target_is_sent_as_the_target() throws {
        let server = try TmuxCaptureServer(response: AgentIPCResponse(id: "move", ok: true))
        defer { server.invalidate() }

        let result = try runCLI(["pane", "move", "2", "--to-worklane", "wl_dest"], server: server)

        XCTAssertEqual(result.status, 0, result.stderr)
        XCTAssertEqual(result.request?.subcommand, "pane-move")
        XCTAssertEqual(result.request?.arguments, ["--target", "2", "--to-worklane", "wl_dest"])
    }

    func test_follow_is_sent_only_when_given() throws {
        for destination in ["wl_dest", "new"] {
            let server = try TmuxCaptureServer(response: AgentIPCResponse(id: "move", ok: true))
            defer { server.invalidate() }

            let result = try runCLI(["pane", "move", "--to-worklane", destination, "--follow"], server: server)

            XCTAssertEqual(result.status, 0, result.stderr)
            XCTAssertEqual(result.request?.arguments, ["--to-worklane", destination, "--follow"], destination)
        }
    }

    func test_move_forwards_all_pane_selectors_apart_from_the_destination() throws {
        let selectors = [
            "--window-id", "window-source", "--worklane-id", "wl_source",
            "--pane-id", "pane-target", "--pane-index", "2", "--pane-token", "token-target",
        ]
        let server = try TmuxCaptureServer(response: AgentIPCResponse(id: "move", ok: true))
        defer { server.invalidate() }

        let result = try runCLI(
            ["pane", "move", "--to-worklane", "wl_dest", "--follow"] + selectors,
            server: server
        )

        XCTAssertEqual(result.status, 0, result.stderr)
        XCTAssertEqual(result.request?.arguments, ["--to-worklane", "wl_dest", "--follow"] + selectors)
    }

    // MARK: - Output

    func test_move_to_a_new_worklane_prints_the_worklane_id_from_the_response() throws {
        let server = try TmuxCaptureServer(response: AgentIPCResponse(
            id: "move", ok: true, result: AgentIPCResponseResult(stdout: "wl_created\n")
        ))
        defer { server.invalidate() }

        let result = try runCLI(["pane", "move", "--to-worklane", "new"], server: server)

        XCTAssertEqual(result.status, 0, result.stderr)
        XCTAssertEqual(result.request?.arguments, ["--to-worklane", "new"])
        XCTAssertEqual(result.stdout, "wl_created\n")
        XCTAssertEqual(result.stderr, "")
    }

    // MARK: - Errors

    func test_missing_destination_is_a_usage_error() throws {
        for arguments in [
            ["pane", "move"],
            ["pane", "move", "2"],
            ["pane", "move", "--to-worklane"],
        ] {
            let result = try runCLI(arguments)

            XCTAssertEqual(result.status, 64, "\(arguments)")
            XCTAssertTrue(result.stderr.contains("--to-worklane"), result.stderr)
        }
    }

    func test_positional_target_conflicts_with_pane_selectors() throws {
        for selector in [["--pane-id", "pn_abc"], ["--pane-index", "3"]] {
            let result = try runCLI(["pane", "move", "2", "--to-worklane", "wl_dest"] + selector)

            XCTAssertEqual(result.status, 64, "\(selector)")
            XCTAssertTrue(result.stderr.contains("Do not combine a positional pane target"), result.stderr)
        }
    }

    /// The code and message the app sends for a floating pane, as the wire
    /// contract spells them (`PaneMoveProtocolTests` pins the app side).
    func test_server_errors_exit_nonzero_with_the_message() throws {
        let message = "Pane pn_a is floating; dock it first with 'zentty pane dock --pane-id pn_a'."
        let server = try TmuxCaptureServer(response: AgentIPCResponse(
            id: "move", ok: false,
            error: AgentIPCResponseError(code: "pane_not_movable", message: message)
        ))
        defer { server.invalidate() }

        let result = try runCLI(["pane", "move", "--to-worklane", "wl_dest"], server: server)

        XCTAssertEqual(result.status, 1)
        XCTAssertEqual(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines), "Error: \(message)")
        XCTAssertEqual(result.stdout, "")
    }

    // MARK: - Help

    func test_help_lists_move_and_states_what_a_move_leaves_behind() throws {
        let pane = try runCLI(["pane", "--help"])
        XCTAssertEqual(pane.status, 0)
        let listed = pane.stdout.split(separator: "\n").contains {
            $0.trimmingCharacters(in: .whitespaces).hasPrefix("move ")
        }
        XCTAssertTrue(listed, pane.stdout)

        let move = try runCLI(["pane", "move", "--help"])
        XCTAssertEqual(move.status, 0)
        for word in ["--to-worklane", "--follow", "--pane-id", "overlays", "ZENTTY_WORKLANE_ID"] {
            XCTAssertTrue(move.stdout.contains(word), "\(word) missing from:\n\(move.stdout)")
        }
    }

    // MARK: - Helpers

    private struct Result {
        let request: AgentIPCRequest?
        let status: Int32
        let stdout: String
        let stderr: String
    }

    private func runCLI(
        _ arguments: [String],
        server: TmuxCaptureServer? = nil
    ) throws -> Result {
        let productsURL = ProcessInfo.processInfo.environment["BUILT_PRODUCTS_DIR"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        } ?? Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
        let cliURL = productsURL.appendingPathComponent("zentty")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: cliURL.path), "CLI missing at \(cliURL.path)")
        let process = Process()
        process.executableURL = cliURL
        process.arguments = arguments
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
        let completed = XCTestExpectation(description: "pane move CLI exited")
        process.terminationHandler = { _ in completed.fulfill() }
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        let request = try server?.receiveOneRequest()
        guard XCTWaiter().wait(for: [completed], timeout: 5) == .completed else {
            XCTFail("pane move CLI timed out: \(arguments)")
            throw POSIXError(.ETIMEDOUT)
        }
        return Result(
            request: request, status: process.terminationStatus,
            stdout: String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
            stderr: String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        )
    }
}
