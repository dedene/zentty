import AppKit
import Darwin
import XCTest
@testable import Zentty

/// A pane that moves to another worklane or window keeps the environment its shell started
/// with: the old `ZENTTY_WINDOW_ID` and `ZENTTY_WORKLANE_ID`, and a pane token minted for that
/// old place. These requests carry such an environment through a real `AgentIPCServer` socket,
/// the way the CLI sends them, and check that they act on the pane where it is now.
@MainActor
final class MovedPaneRoutingTests: XCTestCase {
    private let authentication = AgentIPCAuthentication(secret: "moved-pane-routing-test-secret")
    private var originalMainMenu: NSMenu?
    private weak var originalWindowsMenu: NSMenu?
    private var originalServicesMenu: NSMenu?
    private var originalWindows: [NSWindow] = []
    private var delegate: AppDelegate?
    private var socketPath = ""

    override func setUp() {
        super.setUp()
        originalMainMenu = NSApp.mainMenu
        originalWindowsMenu = NSApp.windowsMenu
        originalServicesMenu = NSApp.servicesMenu
        originalWindows = NSApp.windows
    }

    override func tearDown() {
        for window in NSApp.windows where originalWindows.contains(where: { $0 === window }) == false {
            if let controller = window.delegate as? MainWindowController {
                controller.closeWindowBypassingConfirmation()
            } else {
                window.close()
            }
        }
        delegate = nil
        NSApp.mainMenu = originalMainMenu
        NSApp.windowsMenu = originalWindowsMenu
        NSApp.servicesMenu = originalServicesMenu
        super.tearDown()
    }

    // MARK: - tmux shim

    func test_tmux_command_from_a_pane_moved_to_another_window_runs_in_that_window() throws {
        let (one, two) = try makeWindows()
        let old = environment(of: "a1", in: one, worklane: "wl_a")
        move("a1", from: one, to: two, worklane: "wl_x")

        let answer = try send(tmux: "display-message", ["-p", "#{pane_uuid}"], environment: old)

        XCTAssertTrue(answer.ok, "\(String(describing: answer.error))")
        XCTAssertEqual(answer.result?.stdout, "a1\n")
    }

    func test_tmux_command_from_a_moved_pane_whose_old_worklane_closed_still_finds_the_pane() throws {
        let (one, _) = try makeWindows()
        let old = environment(of: "c1", in: one, worklane: "wl_c")
        move("c1", from: one, to: one, worklane: "wl_b")
        XCTAssertFalse(one.containsWorklane(WorklaneID("wl_c")), "moving its only pane closes wl_c")

        let answer = try send(tmux: "display-message", ["-p", "#{pane_uuid}"], environment: old)

        XCTAssertTrue(answer.ok, "\(String(describing: answer.error))")
        XCTAssertEqual(answer.result?.stdout, "c1\n")
    }

    // MARK: - server commands

    func test_server_set_from_a_pane_moved_to_another_window_registers_in_the_worklane_it_is_in_now() throws {
        let (one, two) = try makeWindows()
        let old = environment(of: "a1", in: one, worklane: "wl_a")
        move("a1", from: one, to: two, worklane: "wl_x")

        let answer = try send(ServerIPCCommand.makeRequest(
            command: .set(rawURL: "http://localhost:5173", pid: nil, json: true),
            environment: old
        ))

        XCTAssertTrue(answer.ok, "\(String(describing: answer.error))")
        XCTAssertEqual(answer.result?.serverState?.servers.map(\.worklaneID), ["wl_x"])
        XCTAssertEqual(answer.result?.serverState?.servers.map(\.paneID), ["a1"])
        XCTAssertEqual(
            two.worklaneStore.serverRegistry.servers(in: WorklaneID("wl_x")).map(\.paneID),
            [PaneID("a1")]
        )
        XCTAssertEqual(one.worklaneStore.serverRegistry.servers(in: WorklaneID("wl_a")).count, 0)
    }

    func test_server_set_from_a_pane_that_did_not_move_registers_in_its_own_worklane() throws {
        let (one, _) = try makeWindows()
        let b1 = environment(of: "b1", in: one, worklane: "wl_b")

        let answer = try send(ServerIPCCommand.makeRequest(
            command: .set(rawURL: "http://localhost:5173", pid: nil, json: true),
            environment: b1
        ))

        XCTAssertTrue(answer.ok, "\(String(describing: answer.error))")
        XCTAssertEqual(
            one.worklaneStore.serverRegistry.servers(in: WorklaneID("wl_b")).map(\.paneID),
            [PaneID("b1")]
        )
        XCTAssertEqual(one.worklaneStore.serverRegistry.servers(in: WorklaneID("wl_a")).count, 0)
    }

    // MARK: - Pane selectors

    func test_pane_index_from_a_moved_pane_counts_in_the_worklane_it_is_in_now() throws {
        let (one, _) = try makeWindows()
        let old = environment(of: "a1", in: one, worklane: "wl_a")

        let beforeMove = try send(
            pane: .focus,
            ["--pane-index", "2", "--pane-token", token(for: "a2", in: one, worklane: "wl_a")],
            environment: old
        )
        XCTAssertTrue(beforeMove.ok, "\(String(describing: beforeMove.error))")
        XCTAssertEqual(focus(in: one), ["wl_a", "a2"])

        move("a1", from: one, to: one, worklane: "wl_b")
        let afterMove = try send(
            pane: .focus,
            ["--pane-index", "1", "--pane-token", token(for: "b1", in: one, worklane: "wl_b")],
            environment: old
        )

        XCTAssertTrue(afterMove.ok, "\(String(describing: afterMove.error))")
        XCTAssertEqual(focus(in: one), ["wl_b", "b1"])
    }

    func test_pane_id_from_a_pane_moved_to_another_window_resolves_in_that_window() throws {
        let (one, two) = try makeWindows()
        let old = environment(of: "a1", in: one, worklane: "wl_a")
        move("a1", from: one, to: two, worklane: "wl_x")
        two.worklaneStore.selectWorklane(id: WorklaneID("wl_y"))

        let answer = try send(
            pane: .focus,
            ["--pane-id", "x1", "--pane-token", token(for: "x1", in: two, worklane: "wl_x")],
            environment: old
        )

        XCTAssertTrue(answer.ok, "\(String(describing: answer.error))")
        XCTAssertEqual(focus(in: two), ["wl_x", "x1"])
    }

    // MARK: - Pane token

    func test_a_moved_pane_can_name_itself_with_the_token_its_shell_started_with() throws {
        let (one, two) = try makeWindows()
        let old = environment(of: "a1", in: one, worklane: "wl_a")

        move("a1", from: one, to: one, worklane: "wl_b")
        one.worklaneStore.selectWorklane(id: WorklaneID("wl_c"))
        let withinWindow = try send(pane: .focus, ["--pane-id", "a1"], environment: old)
        XCTAssertTrue(withinWindow.ok, "\(String(describing: withinWindow.error))")
        XCTAssertEqual(focus(in: one), ["wl_b", "a1"])

        move("a1", from: one, to: two, worklane: "wl_x")
        two.worklaneStore.selectWorklane(id: WorklaneID("wl_y"))
        let acrossWindows = try send(pane: .focus, ["--pane-id", "a1"], environment: old)
        XCTAssertTrue(acrossWindows.ok, "\(String(describing: acrossWindows.error))")
        XCTAssertEqual(focus(in: two), ["wl_x", "a1"])
    }

    func test_a_pane_token_is_still_refused_for_another_pane_after_either_moved() throws {
        let (one, two) = try makeWindows()
        let a1 = environment(of: "a1", in: one, worklane: "wl_a")
        let a2 = environment(of: "a2", in: one, worklane: "wl_a")
        move("a1", from: one, to: two, worklane: "wl_x")
        one.worklaneStore.selectWorklane(id: WorklaneID("wl_c"))
        two.worklaneStore.selectWorklane(id: WorklaneID("wl_y"))
        var forged = a1
        forged["ZENTTY_PANE_ID"] = "a2"

        let requests: [(String, [String], [String: String])] = [
            ("the moved pane's token for a pane that stayed",
             ["--window-id", one.windowIDForTesting.rawValue, "--pane-id", "a2"], a1),
            ("a pane that stayed, with its own token, for the pane that moved",
             ["--window-id", two.windowIDForTesting.rawValue, "--pane-id", "a1"], a2),
            ("an environment naming the other pane with the moved pane's token",
             ["--window-id", one.windowIDForTesting.rawValue, "--pane-id", "a2"], forged),
            ("the moved pane's token for the pane next to it in its new worklane",
             ["--pane-index", "1"], a1),
        ]
        for (description, arguments, environment) in requests {
            let answer = try send(pane: .focus, arguments, environment: environment)
            XCTAssertEqual(answer.error?.code, "invalid_pane_token", description)
        }
        XCTAssertEqual(focus(in: one), ["wl_c", "c1"], "the refused requests changed nothing")
        XCTAssertEqual(focus(in: two), ["wl_y", "y1"], "the refused requests changed nothing")
    }

    func test_a_token_from_another_launch_or_altered_is_still_refused_for_a_moved_pane() throws {
        let (one, two) = try makeWindows()
        let old = environment(of: "a1", in: one, worklane: "wl_a")
        move("a1", from: one, to: two, worklane: "wl_x")
        two.worklaneStore.selectWorklane(id: WorklaneID("wl_y"))

        let token = try XCTUnwrap(old["ZENTTY_PANE_TOKEN"])
        var otherLaunch = old
        otherLaunch["ZENTTY_PANE_TOKEN"] = AgentIPCAuthentication(secret: "another-launch").token(
            windowID: one.windowIDForTesting,
            worklaneID: WorklaneID("wl_a"),
            paneID: PaneID("a1")
        )
        var altered = old
        altered["ZENTTY_PANE_TOKEN"] = String(token.dropLast()) + (token.hasSuffix("0") ? "1" : "0")
        var missing = old
        missing.removeValue(forKey: "ZENTTY_PANE_TOKEN")

        for (description, environment) in [("another launch", otherLaunch), ("altered", altered), ("missing", missing)] {
            let answer = try send(pane: .focus, ["--pane-id", "a1"], environment: environment)
            XCTAssertEqual(answer.error?.code, "invalid_pane_token", description)
        }
        XCTAssertEqual(focus(in: two), ["wl_y", "y1"], "the refused requests changed nothing")
    }

    // MARK: - A pane ID two panes share

    func test_a_pane_token_is_refused_for_a_pane_in_another_window_with_the_same_id() throws {
        let (one, two) = try restoreWindowsSharingAPaneID()
        let own = environment(of: "dup", in: one, worklane: "wl_a")

        let answer = try send(pane: .focus, ["--window-id", "wd_two", "--pane-id", "dup"], environment: own)

        XCTAssertEqual(answer.error?.code, "invalid_pane_token")
        XCTAssertEqual(focus(in: two), ["wl_y", "y1"], "the refused request changed nothing")
    }

    func test_a_pane_token_is_refused_for_a_pane_in_another_worklane_with_the_same_id() throws {
        let (one, _) = try restoreWindowsSharingAPaneID()
        let own = environment(of: "dup", in: one, worklane: "wl_a")

        let answer = try send(pane: .focus, ["--worklane-id", "wl_copy", "--pane-id", "dup"], environment: own)

        XCTAssertEqual(answer.error?.code, "invalid_pane_token")
        XCTAssertEqual(focus(in: one), ["wl_b", "b1"], "the refused request changed nothing")
    }

    func test_pane_index_from_a_pane_whose_id_repeats_counts_in_the_worklane_its_environment_names() throws {
        let (one, two) = try restoreWindowsSharingAPaneID()
        let own = environment(of: "dup", in: one, worklane: "wl_a")

        let answer = try send(
            pane: .focus,
            ["--pane-index", "2", "--pane-token", token(for: "a2", in: one, worklane: "wl_a")],
            environment: own
        )

        XCTAssertTrue(answer.ok, "\(String(describing: answer.error))")
        XCTAssertEqual(focus(in: one), ["wl_a", "a2"])
        XCTAssertEqual(focus(in: two), ["wl_y", "y1"])
    }

    func test_server_set_from_a_pane_whose_id_repeats_registers_in_the_worklane_its_environment_names() throws {
        let (one, two) = try restoreWindowsSharingAPaneID()
        let copy = environment(of: "dup", in: one, worklane: "wl_copy")

        let answer = try send(ServerIPCCommand.makeRequest(
            command: .set(rawURL: "http://localhost:5173", pid: nil, json: true),
            environment: copy
        ))

        XCTAssertTrue(answer.ok, "\(String(describing: answer.error))")
        XCTAssertEqual(
            one.worklaneStore.serverRegistry.servers(in: WorklaneID("wl_copy")).map(\.paneID),
            [PaneID("dup")]
        )
        XCTAssertEqual(one.worklaneStore.serverRegistry.servers(in: WorklaneID("wl_a")).count, 0)
        XCTAssertEqual(two.worklaneStore.serverRegistry.servers(in: WorklaneID("wl_x")).count, 0)
    }

    func test_tmux_from_a_moved_pane_whose_id_repeats_stays_in_the_window_its_environment_names() throws {
        let windows = try restoreWindows([
            ("wd_one", "wl_a", [("wl_a", ["dup", "a2"])]),
            ("wd_two", "wl_y", [("wl_y", ["y1"])]),
            ("wd_three", "wl_z", [("wl_z", ["dup"])]),
        ])
        let old = environment(of: "dup", in: windows[0], worklane: "wl_a")
        move("dup", from: windows[0], to: windows[1], worklane: "wl_y")

        let answer = try send(tmux: "list-windows", ["-F", "#{window_name}"], environment: old)

        XCTAssertTrue(answer.ok, "\(String(describing: answer.error))")
        XCTAssertEqual(answer.result?.stdout, "wl_a\n", "two panes are named dup, so the shim can't follow the caller")
    }

    // MARK: - Fixture

    /// Window one: wl_a (a1, a2), wl_b (b1), wl_c (c1). Window two: wl_x (x1), wl_y (y1).
    /// The first worklane of each window is active, the first pane of each worklane focused.
    private func makeWindows() throws -> (one: MainWindowController, two: MainWindowController) {
        NSApp.mainMenu = nil
        let delegate = AppDelegate(
            runtimeRegistryFactory: { PaneRuntimeRegistry(adapterFactory: { _ in MockTerminalAdapter() }) }
        )
        self.delegate = delegate
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        delegate.newWindow(nil)
        settle("windows opened")

        let controllers = delegate.windowControllersForTesting
        XCTAssertEqual(controllers.count, 2)
        let layouts = [
            [("wl_a", ["a1", "a2"]), ("wl_b", ["b1"]), ("wl_c", ["c1"])],
            [("wl_x", ["x1"]), ("wl_y", ["y1"])],
        ]
        for (controller, worklanes) in zip(controllers, layouts) {
            // Closing the last window quits the app; the test host must survive tearDown.
            controller.requestApplicationTermination = {}
            controller.rootViewControllerForTesting.replaceWorklanes(
                worklanes.map { worklaneID, paneIDs in
                    WorklaneState(
                        id: WorklaneID(worklaneID),
                        title: worklaneID,
                        paneStripState: PaneStripState(
                            panes: paneIDs.map { PaneState(id: PaneID($0), title: $0) },
                            focusedPaneID: PaneID(paneIDs[0])
                        )
                    )
                },
                activeWorklaneID: WorklaneID(worklanes[0].0)
            )
        }
        settle("worklanes replaced")
        try startServer()
        return (controllers[0], controllers[1])
    }

    /// Window wd_one: wl_a (dup, a2), wl_b (b1, active), wl_copy (dup).
    /// Window wd_two: wl_x (dup, x1), wl_y (y1, active).
    private func restoreWindowsSharingAPaneID() throws -> (one: MainWindowController, two: MainWindowController) {
        let windows = try restoreWindows([
            ("wd_one", "wl_b", [("wl_a", ["dup", "a2"]), ("wl_b", ["b1"]), ("wl_copy", ["dup"])]),
            ("wd_two", "wl_y", [("wl_x", ["dup", "x1"]), ("wl_y", ["y1"])]),
        ])
        return (windows[0], windows[1])
    }

    /// Launches from a saved session. Two live panes only share a pane ID when a session file
    /// repeats one, which restore takes as it is. Each window is (window, active worklane,
    /// worklanes with their panes); every pane gets its own column.
    private func restoreWindows(
        _ layout: [(String, String, [(String, [String])])]
    ) throws -> [MainWindowController] {
        NSApp.mainMenu = nil
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ZenttyTests.MovedPaneRouting.\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let defaultsName = "ZenttyTests.MovedPaneRouting.\(UUID().uuidString)"
        let frameDefaults = try XCTUnwrap(UserDefaults(suiteName: defaultsName))
        addTeardownBlock {
            UserDefaults(suiteName: defaultsName)?.removePersistentDomain(forName: defaultsName)
            try? FileManager.default.removeItem(at: directory)
        }

        let store = SessionRestoreStore(
            snapshotURL: directory.appendingPathComponent("restore-snapshot.json"),
            lifecycleURL: directory.appendingPathComponent("restore-lifecycle.json")
        )
        try store.saveSnapshot(SessionRestoreEnvelope(workspace: WorkspaceRecipe(
            windows: layout.map { windowID, activeWorklaneID, worklanes in
                WorkspaceRecipe.Window(
                    id: windowID,
                    worklanes: worklanes.map { worklaneID, paneIDs in
                        WorkspaceRecipe.Worklane(
                            id: worklaneID,
                            title: worklaneID,
                            nextPaneNumber: paneIDs.count + 1,
                            focusedColumnID: "col_\(worklaneID)_\(paneIDs[0])",
                            columns: paneIDs.map { paneID in
                                WorkspaceRecipe.Column(
                                    id: "col_\(worklaneID)_\(paneID)",
                                    width: 800,
                                    focusedPaneID: paneID,
                                    lastFocusedPaneID: paneID,
                                    paneHeights: [1],
                                    panes: [WorkspaceRecipe.Pane(id: paneID, titleSeed: paneID, workingDirectory: nil)]
                                )
                            },
                            color: nil,
                            bookmarkOriginID: nil
                        )
                    },
                    activeWorklaneID: activeWorklaneID
                )
            },
            activeWindowID: layout.first?.0
        )))

        let delegate = AppDelegate(
            runtimeRegistryFactory: { PaneRuntimeRegistry(adapterFactory: { _ in MockTerminalAdapter() }) },
            configStore: AppConfigStore(fileURL: directory.appendingPathComponent("config.toml")),
            sessionRestoreStore: store,
            sessionRestoreEnabled: true,
            windowFrameDefaults: frameDefaults
        )
        self.delegate = delegate
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        settle("session restored")

        let controllers = try layout.map { windowID, _, _ in
            try XCTUnwrap(
                delegate.windowControllersForTesting.first { $0.windowIDForTesting.rawValue == windowID },
                "restored \(windowID)"
            )
        }
        for controller in controllers {
            // Closing the last window quits the app; the test host must survive tearDown.
            controller.requestApplicationTermination = {}
        }
        try startServer()
        return controllers
    }

    /// Moves a pane the way the pane menu's "Move to Worklane" item does.
    private func move(
        _ pane: String,
        from source: MainWindowController,
        to destination: MainWindowController,
        worklane: String
    ) {
        let item = NSMenuItem()
        item.representedObject = MovePaneToWorklaneRequest(
            sourcePaneID: PaneID(pane),
            destinationWindowID: destination.windowIDForTesting,
            destinationWorklaneID: WorklaneID(worklane)
        )
        source.movePaneToWorklane(item)
        settle("pane moved")
        XCTAssertEqual(destination.worklaneID(containing: PaneID(pane)), WorklaneID(worklane), "the pane moved")
    }

    /// The environment a pane's shell is started with, token included.
    private func environment(of pane: String, in window: MainWindowController, worklane: String) -> [String: String] {
        [
            "ZENTTY_INSTANCE_SOCKET": socketPath,
            "ZENTTY_WINDOW_ID": window.windowIDForTesting.rawValue,
            "ZENTTY_WORKLANE_ID": worklane,
            "ZENTTY_PANE_ID": pane,
            "ZENTTY_PANE_TOKEN": token(for: pane, in: window, worklane: worklane),
        ]
    }

    /// The token `zentty list panes --include-control-token` hands out for a pane at this location.
    private func token(for pane: String, in window: MainWindowController, worklane: String) -> String {
        authentication.token(windowID: window.windowIDForTesting, worklaneID: WorklaneID(worklane), paneID: PaneID(pane))
    }

    /// A window's active worklane and the pane focused in it.
    private func focus(in window: MainWindowController) -> [String] {
        let store = window.worklaneStore
        let focusedPaneID = store.worklanes.first { $0.id == store.activeWorklaneID }?.focusedPaneID
        return [store.activeWorklaneID.rawValue, focusedPaneID?.rawValue ?? "none"]
    }

    private func settle(_ description: String, delay: TimeInterval = 0.1) {
        let settled = expectation(description: description)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { settled.fulfill() }
        wait(for: [settled], timeout: 3.0)
    }

    // MARK: - Server

    private func startServer() throws {
        // Short and outside NSTemporaryDirectory(): `sockaddr_un` paths are capped at 104 bytes.
        let directory = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("zt-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let server = AgentIPCServer(
            authentication: authentication,
            instanceID: "movedpanetest",
            baseRuntimeDirectory: directory
        )
        addTeardownBlock {
            server.stop()
            try? FileManager.default.removeItem(at: directory)
        }
        socketPath = try XCTUnwrap(server.startIfNeeded(), "server failed to start")
    }

    private func send(
        pane subcommand: PaneIPCSubcommand,
        _ arguments: [String],
        environment: [String: String]
    ) throws -> AgentIPCResponse {
        try send(AgentIPCRequest(
            kind: .pane,
            arguments: arguments,
            standardInput: nil,
            environment: environment,
            expectsResponse: true,
            subcommand: subcommand.rawValue
        ))
    }

    private func send(tmux subcommand: String, _ arguments: [String], environment: [String: String]) throws -> AgentIPCResponse {
        try send(AgentIPCRequest(
            kind: .tmuxCompat,
            arguments: arguments,
            standardInput: nil,
            environment: environment,
            expectsResponse: true,
            subcommand: subcommand
        ))
    }

    /// The server answers on its own thread but resolves panes on the main thread, so the
    /// request goes out from a background queue while this test waits.
    private func send(_ request: AgentIPCRequest) throws -> AgentIPCResponse {
        let socketPath = socketPath
        let answered = expectation(description: "server answered")
        let outcome = ServerAnswer()
        DispatchQueue.global().async {
            outcome.result = Result { try Self.roundTrip(request, to: socketPath) }
            answered.fulfill()
        }
        wait(for: [answered], timeout: 10)
        return try XCTUnwrap(outcome.result, "no answer from the server").get()
    }

    private final class ServerAnswer: @unchecked Sendable {
        var result: Result<AgentIPCResponse, Error>?
    }

    /// Writes one request line and reads one response line.
    private nonisolated static func roundTrip(_ request: AgentIPCRequest, to socketPath: String) throws -> AgentIPCResponse {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw POSIXError(.EIO) }
        defer { close(descriptor) }

        var timeout = timeval(tv_sec: 8, tv_usec: 0)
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

        var payload = try JSONEncoder().encode(request)
        payload.append(UInt8(ascii: "\n"))
        let written = payload.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
        guard written == payload.count else { throw POSIXError(.EIO) }

        var received = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while !received.contains(UInt8(ascii: "\n")) {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            guard count > 0 else { break }
            received.append(buffer, count: count)
        }
        let line = received.prefix { $0 != UInt8(ascii: "\n") }
        return try JSONDecoder().decode(AgentIPCResponse.self, from: Data(line))
    }
}
