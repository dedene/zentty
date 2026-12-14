import AppKit
import Darwin
import XCTest
@testable import Zentty

/// `zentty worklane new` through the IPC handler and the real window: the new worklane opens
/// next to the calling pane's own worklane, in its window, and the view moves only on `--follow`.
/// The last test sends real requests to an `AgentIPCServer`, to pin who may create one.
@MainActor
final class WorklaneCLIHostedTests: XCTestCase {
    private let activeWorklaneID = WorklaneID("wl-active")
    private let callerWorklaneID = WorklaneID("wl-caller")
    private let activePaneID = PaneID("pane-active")
    private let callerPaneID = PaneID("pane-caller")

    private var delegate: AppDelegate?
    private var scratchRoot: URL?
    private var originalMainMenu: NSMenu?
    private weak var originalWindowsMenu: NSMenu?
    private var originalWindows: [NSWindow] = []
    private var originalDelegate: NSApplicationDelegate?

    override func setUp() {
        super.setUp()
        originalMainMenu = NSApp.mainMenu
        originalWindowsMenu = NSApp.windowsMenu
        originalWindows = NSApp.windows
        originalDelegate = NSApp.delegate
    }

    override func tearDown() {
        for window in NSApp.windows where originalWindows.contains(where: { $0 === window }) == false {
            if let controller = window.delegate as? MainWindowController {
                controller.closeWindowBypassingConfirmation()
            } else {
                window.close()
            }
        }
        if let scratchRoot { try? FileManager.default.removeItem(at: scratchRoot) }
        scratchRoot = nil
        delegate = nil
        NSApp.mainMenu = originalMainMenu
        NSApp.windowsMenu = originalWindowsMenu
        NSApp.delegate = originalDelegate
        super.tearDown()
    }

    // MARK: - Through the handler

    func test_worklane_new_without_follow_keeps_the_view() async throws {
        let controller = try await makeSeededController()
        let before = controller.worklaneStore.worklanes.map(\.id)

        let result = try dispatch(
            ["--title", "Worker", "--command-json", "[\"echo\",\"hi there\"]"], in: controller
        )

        let store = controller.worklaneStore
        XCTAssertEqual(store.worklanes.count, before.count + 1)
        XCTAssertEqual(store.activeWorklaneID, activeWorklaneID, "the view stays")
        XCTAssertEqual(store.activeWorklane?.focusedPaneID, activePaneID)
        let created = try XCTUnwrap(store.worklanes.first { $0.id.rawValue == result.worklaneID })
        XCTAssertFalse(before.contains(created.id))
        XCTAssertEqual(result.windowID, controller.windowID.rawValue)
        XCTAssertEqual(created.title, "Worker")
        XCTAssertEqual(created.paneStripState.panes.map(\.id.rawValue), [result.paneID])
        let request = try XCTUnwrap(created.paneStripState.panes.first?.sessionRequest)
        XCTAssertEqual(request.command, "echo 'hi there'")
        XCTAssertEqual(
            try canonical(request.workingDirectory), try canonical(directory("caller").path),
            "starts where the calling pane is, not where the view is"
        )
    }

    func test_worklane_new_with_follow_selects_the_new_worklane() async throws {
        let controller = try await makeSeededController()
        let elsewhere = try directory("elsewhere").path

        let result = try dispatch(["--follow", "--cwd", elsewhere], in: controller)

        let store = controller.worklaneStore
        XCTAssertEqual(store.activeWorklaneID.rawValue, result.worklaneID)
        XCTAssertEqual(store.activeWorklane?.focusedPaneID?.rawValue, result.paneID)
        XCTAssertEqual(
            try canonical(store.activeWorklane?.paneStripState.panes.first?.sessionRequest.workingDirectory),
            try canonical(elsewhere)
        )
    }

    func test_worklane_new_with_a_missing_directory_or_a_bad_argument_creates_nothing() async throws {
        let controller = try await makeSeededController()
        let before = controller.worklaneStore.worklanes.map(\.id)
        let missing = try directory("missing").appendingPathComponent("nope").path

        XCTAssertThrowsError(try dispatch(["--cwd", missing], in: controller)) {
            XCTAssertEqual($0 as? WorklaneControlIPCError, .invalidWorkingDirectory(missing))
        }
        XCTAssertThrowsError(try dispatch(["--title", "x", "--bogus"], in: controller)) {
            XCTAssertEqual($0 as? WorklaneControlIPCError, .unexpectedArgument("--bogus"))
        }

        XCTAssertEqual(controller.worklaneStore.worklanes.map(\.id), before)
        XCTAssertEqual(controller.worklaneStore.activeWorklaneID, activeWorklaneID)
    }

    // MARK: - Through the server

    /// Only a request that carries the token of the pane it resolves to may create a worklane:
    /// the calling pane's own token for the calling pane, another pane's only with `--pane-id`
    /// and that pane's token. That pane must still exist. Everything else is refused before any
    /// worklane opens.
    func test_worklane_new_needs_the_token_of_the_pane_it_resolves_to() async throws {
        let controller = try await makeSeededController()
        let server = AgentIPCServer(
            authentication: AgentIPCAuthentication(secret: "worklane-new-test-secret"),
            instanceID: "worklanenew",
            baseRuntimeDirectory: try scratch()
        )
        addTeardownBlock { server.stop() }
        let socketPath = try XCTUnwrap(server.startIfNeeded(), "server failed to start")
        func token(_ worklaneID: WorklaneID, _ paneID: PaneID) -> String {
            server.paneToken(windowID: controller.windowID, worklaneID: worklaneID, paneID: paneID)
        }
        func request(token: String?, pane: PaneID? = nil, _ arguments: [String] = []) -> AgentIPCRequest {
            var environment = [
                "ZENTTY_WINDOW_ID": controller.windowID.rawValue,
                "ZENTTY_WORKLANE_ID": callerWorklaneID.rawValue,
                "ZENTTY_PANE_ID": (pane ?? callerPaneID).rawValue,
            ]
            environment["ZENTTY_PANE_TOKEN"] = token
            return AgentIPCRequest(
                kind: .pane, arguments: arguments, standardInput: nil, environment: environment,
                expectsResponse: true, subcommand: WorklaneControlIPC.newSubcommand
            )
        }
        func worklaneIDs() -> [WorklaneID] { controller.worklaneStore.worklanes.map(\.id) }
        let before = worklaneIDs()
        let own = token(callerWorklaneID, callerPaneID)

        // Refused: no token, a made-up token, another pane's token, and the caller's own token
        // aimed at another worklane or pane. A token is derived from ids, so the token of a pane
        // that has closed still verifies; the pane has to exist as well, as it does for `float new`.
        let closedPaneID = PaneID("pane-closed")
        let refused: [(attempt: AgentIPCRequest, code: String)] = [
            (request(token: nil), "invalid_pane_token"),
            (request(token: "not-a-token"), "invalid_pane_token"),
            (request(token: token(activeWorklaneID, activePaneID)), "invalid_pane_token"),
            (request(token: own, ["--worklane-id", activeWorklaneID.rawValue]), "invalid_pane_token"),
            (request(token: own, ["--pane-id", activePaneID.rawValue]), "invalid_pane_token"),
            (request(token: token(callerWorklaneID, closedPaneID), pane: closedPaneID), "pane_not_found"),
        ]
        for (attempt, code) in refused {
            let response = try await send(attempt, to: socketPath)
            let label = "\(attempt.environment["ZENTTY_PANE_ID"] ?? "") \(attempt.arguments)"
            XCTAssertFalse(response.ok, label)
            XCTAssertEqual(response.error?.code, code, label)
            XCTAssertNil(response.result?.stdout, label)
        }
        XCTAssertEqual(worklaneIDs(), before, "a refused request opens nothing")

        // Allowed: the calling pane's own token, then another pane's token with its selector.
        let created = try await send(request(token: own), to: socketPath)
        XCTAssertTrue(created.ok, created.error?.message ?? "")
        let result = try JSONDecoder().decode(
            WorklaneNewIPCResult.self, from: Data(try XCTUnwrap(created.result?.stdout).utf8)
        )
        XCTAssertEqual(result.windowID, controller.windowID.rawValue)
        XCTAssertEqual(worklaneIDs().count, before.count + 1)
        XCTAssertTrue(worklaneIDs().contains(WorklaneID(result.worklaneID)))
        XCTAssertEqual(controller.worklaneStore.activeWorklaneID, activeWorklaneID, "the view stays")

        let other = try await send(
            request(token: token(activeWorklaneID, activePaneID), ["--pane-id", activePaneID.rawValue]),
            to: socketPath
        )
        XCTAssertTrue(other.ok, other.error?.message ?? "")
        XCTAssertEqual(worklaneIDs().count, before.count + 2)
    }

    // MARK: - Helpers

    private func dispatch(_ arguments: [String], in controller: MainWindowController) throws -> WorklaneNewIPCResult {
        let response = try PaneIPCHandler.dispatch(
            subcommand: .worklaneNew,
            request: AgentIPCRequest(
                kind: .pane, arguments: arguments, standardInput: nil,
                environment: [:], expectsResponse: true, subcommand: WorklaneControlIPC.newSubcommand
            ),
            target: AgentIPCTarget(windowID: controller.windowID, worklaneID: callerWorklaneID, paneID: callerPaneID),
            windowController: controller,
            appDelegate: try XCTUnwrap(delegate)
        )
        return try JSONDecoder().decode(WorklaneNewIPCResult.self, from: Data(try XCTUnwrap(response.stdout).utf8))
    }

    /// One window with two worklanes of one pane each: the active one, and the caller's.
    private func makeSeededController() async throws -> MainWindowController {
        NSApp.mainMenu = nil
        let delegate = AppDelegate(
            runtimeRegistryFactory: { PaneRuntimeRegistry(adapterFactory: { _ in MockTerminalAdapter() }) }
        )
        self.delegate = delegate
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let controller = try XCTUnwrap(delegate.windowControllersForTesting.first)
        // Closing the last window in tearDown would quit the test host.
        controller.requestApplicationTermination = {}
        controller.rootViewControllerForTesting.replaceWorklanes(
            [
                makeWorklane(activeWorklaneID, pane: activePaneID, directory: try directory("active")),
                makeWorklane(callerWorklaneID, pane: callerPaneID, directory: try directory("caller")),
            ],
            activeWorklaneID: activeWorklaneID
        )
        // Not `wait(for:)`: a test that awaits runs inside a main-queue job, which a nested run
        // loop cannot drain, so the main queue's own timers would never fire.
        try await Task.sleep(nanoseconds: 150_000_000)
        return controller
    }

    private func makeWorklane(_ id: WorklaneID, pane paneID: PaneID, directory: URL) -> WorklaneState {
        WorklaneState(
            id: id,
            title: nil,
            paneStripState: PaneStripState(
                panes: [
                    PaneState(
                        id: paneID, title: paneID.rawValue,
                        sessionRequest: TerminalSessionRequest(workingDirectory: directory.path)
                    ),
                ],
                focusedPaneID: paneID
            ),
            auxiliaryStateByPaneID: [:]
        )
    }

    /// Short and under /tmp: socket paths are capped at 104 bytes. Also holds the panes' directories.
    private func scratch() throws -> URL {
        if let scratchRoot { return scratchRoot }
        let url = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("zt-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        scratchRoot = url
        return url
    }

    private func canonical(_ path: String?) throws -> String {
        URL(fileURLWithPath: try XCTUnwrap(path)).resolvingSymlinksInPath().path
    }

    /// A real directory, so a pane may start in it.
    private func directory(_ name: String) throws -> URL {
        let url = try scratch().appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Writes one request line and reads one response line off the main actor, so the main queue
    /// stays free for the handler the server hops onto.
    private func send(_ request: AgentIPCRequest, to socketPath: String) async throws -> AgentIPCResponse {
        var payload = try JSONEncoder().encode(request)
        payload.append(UInt8(ascii: "\n"))
        let line = try await Task.detached { [payload] in
            try Self.exchange(payload, socketPath: socketPath)
        }.value
        return try JSONDecoder().decode(AgentIPCResponse.self, from: line)
    }

    private nonisolated static func exchange(_ payload: Data, socketPath: String) throws -> Data {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw POSIXError(.EIO) }
        defer { close(descriptor) }

        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        _ = setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = socketPath.utf8CString
        guard path.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw POSIXError(.ENAMETOOLONG) }
        _ = withUnsafeMutablePointer(to: &address.sun_path.0) { pointer in
            path.withUnsafeBufferPointer { memcpy(pointer, $0.baseAddress, $0.count) }
        }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

        let written = payload.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
        guard written == payload.count else { throw POSIXError(.EIO) }

        var received = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while !received.contains(UInt8(ascii: "\n")) {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            guard count > 0 else { break }
            received.append(buffer, count: count)
        }
        return Data(received.prefix { $0 != UInt8(ascii: "\n") })
    }
}
