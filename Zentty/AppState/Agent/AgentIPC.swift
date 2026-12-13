import AppKit
import CryptoKit
import Darwin
import Foundation
import os

private let agentIPCLogger = Logger(subsystem: "be.zenjoy.zentty", category: "AgentIPC")

struct AgentIPCMessage: Codable, Equatable {
    let subcommand: String
    let arguments: [String]
    let standardInput: String?
    let environment: [String: String]

    func canonicalized(for target: AgentIPCTarget) -> AgentIPCMessage {
        var environment = self.environment
        if let windowID = target.windowID {
            environment["ZENTTY_WINDOW_ID"] = windowID.rawValue
        } else {
            environment.removeValue(forKey: "ZENTTY_WINDOW_ID")
        }
        environment["ZENTTY_WORKLANE_ID"] = target.worklaneID.rawValue
        environment["ZENTTY_PANE_ID"] = target.paneID.rawValue
        let arguments = canonicalizedArguments(for: target)

        return AgentIPCMessage(
            subcommand: subcommand,
            arguments: arguments,
            standardInput: standardInput,
            environment: environment
        )
    }

    private func canonicalizedArguments(for target: AgentIPCTarget) -> [String] {
        guard subcommand == "agent-signal" || subcommand == "agent-status" else {
            return arguments
        }

        var sanitizedArguments: [String] = []
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            if Self.routingOptionNames.contains(argument) {
                index += min(2, arguments.count - index)
                continue
            }
            sanitizedArguments.append(argument)
            index += 1
        }

        if let windowID = target.windowID {
            sanitizedArguments.append(contentsOf: ["--window-id", windowID.rawValue])
        }
        sanitizedArguments.append(contentsOf: ["--worklane-id", target.worklaneID.rawValue])
        sanitizedArguments.append(contentsOf: ["--pane-id", target.paneID.rawValue])
        return sanitizedArguments
    }

    private static let routingOptionNames: Set<String> = [
        "--window-id",
        "--worklane-id",
        "--pane-id",
    ]
}

enum AgentIPCError: Error {
    case invalidMessage
    case unsupportedSubcommand(String)
    case commandFailed(Int32)
    case requestTooLarge
}

enum PaneRoutingError: LocalizedError {
    case missingValue(String)
    case invalidPaneIndex(String)
    case conflictingPaneSelectors
    case missingTargetContext
    case paneNotFound
    case paneTargetAmbiguous
    case invalidPaneToken

    var errorDescription: String? {
        switch self {
        case .missingValue(let option):
            "Missing value for \(option)."
        case .invalidPaneIndex(let rawValue):
            "Invalid pane index '\(rawValue)'."
        case .conflictingPaneSelectors:
            "Specify only one of --pane-id or --pane-index."
        case .missingTargetContext:
            "Missing pane target. Run inside a pane or pass explicit selectors."
        case .paneNotFound:
            "Could not resolve a pane for the requested target."
        case .paneTargetAmbiguous:
            "The requested target matches multiple panes. Narrow it with --window-id or --worklane-id."
        case .invalidPaneToken:
            "The provided pane token is invalid for the resolved pane target."
        }
    }
}

struct AgentIPCAuthentication {
    private let secret: String

    init(secret: String = UUID().uuidString) {
        self.secret = secret
    }

    func token(
        windowID: WindowID?,
        worklaneID: WorklaneID,
        paneID: PaneID
    ) -> String {
        let value = [
            secret,
            windowID?.rawValue ?? "",
            worklaneID.rawValue,
            paneID.rawValue,
        ].joined(separator: "|")
        let digest = SHA256.hash(data: Data(value.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    func isValid(
        token: String,
        windowID: WindowID?,
        worklaneID: WorklaneID,
        paneID: PaneID
    ) -> Bool {
        self.token(windowID: windowID, worklaneID: worklaneID, paneID: paneID) == token
    }
}

enum AgentIPCBridge {
    static func handle(
        data: Data,
        post: (AgentStatusPayload) -> Void,
        bootstrap: (AgentIPCRequest) throws -> AgentLaunchPlan = { _ in
            throw AgentIPCError.unsupportedSubcommand("bootstrap")
        },
        writeError: (Error) -> Void = { _ in }
    ) throws -> AgentIPCResponse? {
        if let request = try? JSONDecoder().decode(AgentIPCRequest.self, from: data) {
            return try handle(
                request: request,
                post: post,
                bootstrap: bootstrap,
                writeError: writeError
            )
        }

        let message = try JSONDecoder().decode(AgentIPCMessage.self, from: data)
        try handle(message: message, post: post, writeError: writeError)
        return nil
    }

    /// Entry point for the IPC server, whose connections run on independent
    /// threads. Agent events go through their pane's serial stripe so one
    /// adapter run and its posts form a single critical section.
    static func handleSerializingAgentEvents(
        request: AgentIPCRequest,
        serializer: AgentEventSerializer = .shared,
        post: (AgentStatusPayload) -> Void,
        writeError: (Error) -> Void
    ) throws -> AgentIPCResponse? {
        guard request.subcommand == "agent-event" else {
            return try handle(request: request, post: post, writeError: writeError)
        }
        return try serializer.run(paneID: request.environment["ZENTTY_PANE_ID"]) {
            try handle(request: request, post: post, writeError: writeError)
        }
    }

    static func handle(
        request: AgentIPCRequest,
        post: (AgentStatusPayload) -> Void,
        bootstrap: (AgentIPCRequest) throws -> AgentLaunchPlan = { _ in
            throw AgentIPCError.unsupportedSubcommand("bootstrap")
        },
        writeError: (Error) -> Void = { _ in }
    ) throws -> AgentIPCResponse? {
        switch request.kind {
        case .ipc:
            guard let subcommand = request.subcommand else {
                throw AgentIPCError.invalidMessage
            }
            try handle(
                message: AgentIPCMessage(
                    subcommand: subcommand,
                    arguments: request.arguments,
                    standardInput: request.standardInput,
                    environment: request.environment
                ),
                post: post,
                writeError: writeError
            )
            guard request.expectsResponse else {
                return nil
            }
            return AgentIPCResponse(id: request.id, ok: true, result: AgentIPCResponseResult())
        case .bootstrap:
            let launchPlan = try bootstrap(request)
            guard request.expectsResponse else {
                return nil
            }
            return AgentIPCResponse(
                id: request.id,
                ok: true,
                result: AgentIPCResponseResult(launchPlan: launchPlan)
            )
        case .discover:
            throw AgentIPCError.unsupportedSubcommand("discover (must be handled by server)")
        case .pane:
            throw AgentIPCError.unsupportedSubcommand("pane (must be handled by server)")
        case .server:
            throw AgentIPCError.unsupportedSubcommand("server (must be handled by server)")
        case .tmuxCompat:
            throw AgentIPCError.unsupportedSubcommand("tmux_compat (must be handled by server)")
        case .awaitConsent:
            // The integration-consent handshake is resolved by the IPC server's
            // per-connection handler, which shows the consent panel and answers
            // with the resolved plan. It never falls through to this generic
            // dispatch (same contract as discover/pane/server).
            throw AgentIPCError.unsupportedSubcommand("await_consent (must be handled by server)")
        case .history:
            throw AgentIPCError.unsupportedSubcommand("history (must be handled by server)")
        }
    }

    static func handle(
        message: AgentIPCMessage,
        post: (AgentStatusPayload) -> Void,
        writeError: (Error) -> Void = { _ in }
    ) throws {
        let bridgedArguments = bridgedArguments(for: message)
        let arguments = ["zentty", message.subcommand] + bridgedArguments
        switch message.subcommand {
        case "agent-event":
            let exitCode = AgentEventBridge.run(
                arguments: arguments,
                environment: message.environment,
                inputData: Data((message.standardInput ?? "").utf8),
                post: post,
                writeError: writeError
            )
            guard exitCode == EXIT_SUCCESS else {
                throw AgentIPCError.commandFailed(exitCode)
            }
        case "agent-signal":
            post(try AgentSignalCommand.parse(arguments: arguments, environment: message.environment).payload)
        case "agent-status":
            post(try AgentStatusCommand.parse(arguments: arguments, environment: message.environment).payload)
        default:
            throw AgentIPCError.unsupportedSubcommand(message.subcommand)
        }
    }

    private static func bridgedArguments(for message: AgentIPCMessage) -> [String] {
        guard message.subcommand == "agent-signal" else {
            return message.arguments
        }

        if message.arguments.contains("--origin") || message.arguments.contains(where: { $0.hasPrefix("--origin=") }) {
            return message.arguments
        }

        guard message.arguments.first == AgentSignalKind.lifecycle.rawValue else {
            return message.arguments
        }

        return message.arguments + ["--origin", AgentSignalOrigin.explicitAPI.rawValue]
    }
}

extension AgentIPCRequest {
    func canonicalized(for target: AgentIPCTarget) -> AgentIPCRequest {
        var environment = self.environment
        if let windowID = target.windowID {
            environment["ZENTTY_WINDOW_ID"] = windowID.rawValue
        } else {
            environment.removeValue(forKey: "ZENTTY_WINDOW_ID")
        }
        environment["ZENTTY_WORKLANE_ID"] = target.worklaneID.rawValue
        environment["ZENTTY_PANE_ID"] = target.paneID.rawValue

        guard kind == .ipc, let subcommand else {
            return AgentIPCRequest(
                version: version,
                id: id,
                kind: kind,
                arguments: arguments,
                standardInput: standardInput,
                environment: environment,
                expectsResponse: expectsResponse,
                subcommand: subcommand,
                tool: tool
            )
        }

        let message = AgentIPCMessage(
            subcommand: subcommand,
            arguments: arguments,
            standardInput: standardInput,
            environment: environment
        ).canonicalized(for: target)

        return AgentIPCRequest(
            version: version,
            id: id,
            kind: kind,
            arguments: message.arguments,
            standardInput: message.standardInput,
            environment: message.environment,
            expectsResponse: expectsResponse,
            subcommand: message.subcommand,
            tool: tool
        )
    }
}

struct AgentIPCConnectionInfo {
    let socketPath: String
    let paneToken: String
    let cliPath: String
    let instanceID: String
}

struct AgentIPCTarget: Equatable {
    let windowID: WindowID?
    let worklaneID: WorklaneID
    let paneID: PaneID
}

struct ParsedPaneSelectors {
    let windowID: WindowID?
    let worklaneID: WorklaneID?
    let paneID: PaneID?
    let paneIndex: Int?
    let paneToken: String?
    let arguments: [String]

    static func parse(arguments: [String]) throws -> ParsedPaneSelectors {
        var sanitizedArguments: [String] = []
        var windowID: WindowID?
        var worklaneID: WorklaneID?
        var paneID: PaneID?
        var paneIndex: Int?
        var paneToken: String?
        var index = 0

        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--window-id":
                let valueIndex = index + 1
                guard arguments.indices.contains(valueIndex) else {
                    throw PaneRoutingError.missingValue(argument)
                }
                windowID = WindowID(arguments[valueIndex])
                index += 2
            case "--worklane-id":
                let valueIndex = index + 1
                guard arguments.indices.contains(valueIndex) else {
                    throw PaneRoutingError.missingValue(argument)
                }
                worklaneID = WorklaneID(arguments[valueIndex])
                index += 2
            case "--pane-id":
                let valueIndex = index + 1
                guard arguments.indices.contains(valueIndex) else {
                    throw PaneRoutingError.missingValue(argument)
                }
                paneID = PaneID(arguments[valueIndex])
                index += 2
            case "--pane-index":
                let valueIndex = index + 1
                guard arguments.indices.contains(valueIndex) else {
                    throw PaneRoutingError.missingValue(argument)
                }
                let rawValue = arguments[valueIndex]
                guard let parsed = Int(rawValue), parsed >= 1 else {
                    throw PaneRoutingError.invalidPaneIndex(rawValue)
                }
                paneIndex = parsed
                index += 2
            case "--pane-token":
                let valueIndex = index + 1
                guard arguments.indices.contains(valueIndex) else {
                    throw PaneRoutingError.missingValue(argument)
                }
                paneToken = arguments[valueIndex]
                index += 2
            default:
                sanitizedArguments.append(argument)
                index += 1
            }
        }

        if paneID != nil, paneIndex != nil {
            throw PaneRoutingError.conflictingPaneSelectors
        }

        return ParsedPaneSelectors(
            windowID: windowID,
            worklaneID: worklaneID,
            paneID: paneID,
            paneIndex: paneIndex,
            paneToken: paneToken,
            arguments: sanitizedArguments
        )
    }
}

private struct ResolvedPaneRequest {
    let request: AgentIPCRequest
    let target: AgentIPCTarget
}

final class AgentIPCServer: @unchecked Sendable {
    static let shared = AgentIPCServer()

    private static let maxRequestBytes = 256 * 1024
    private static let connectionTimeoutSeconds: Int = 2
    /// Name of the per-directory advisory lock proving a live owner. Not
    /// private so tests build their fixtures from the same constant — a rename
    /// would otherwise silently decouple them and leave the tests passing while
    /// exercising the pid fallback instead of the lock.
    static let lockFileName = "lock"
    /// How often a running server re-checks that its socket still exists on
    /// disk. Only a `stat`, so the interval can stay short enough that a pane
    /// recovers within one prompt of the user noticing something is off.
    private static let revalidationIntervalSeconds = 60

    private let fileManager: FileManager
    private let authentication: AgentIPCAuthentication
    let instanceID: String
    private let queue = DispatchQueue(label: "be.zenjoy.zentty.agent-ipc")
    private let diagnosticsEnabled: Bool
    private let baseRuntimeDirectoryOverride: URL?
    private var socketFileDescriptor: Int32 = -1
    private var socketPath: String?
    private var runtimeDirectoryURL: URL?
    private var readSource: DispatchSourceRead?
    private var revalidationTimer: DispatchSourceTimer?
    /// Held open for as long as this instance owns its runtime directory. The
    /// kernel releases the lock when the process exits *or crashes*, which is
    /// what lets other instances reap the directory safely.
    private var runtimeLockFileDescriptor: Int32 = -1
    /// Pane IDs whose first agent bootstrap should skip the integration-consent
    /// prompt because the pane was spawned by a workspace restore/import (the
    /// user did not actively launch it). Populated on the main actor during
    /// restore and consumed exactly once per pane by the bootstrap gate, so a
    /// *later* manual launch in the same pane prompts as usual. Replaces the old
    /// `ZENTTY_RESTORE_LAUNCH` env var, which leaked into the pane's persistent
    /// shell environment and suppressed every subsequent launch. Confined to
    /// `queue`, like the socket/runtime-dir state above.
    private var restorePendingPaneIDs: Set<String> = []

    init(
        fileManager: FileManager = .default,
        authentication: AgentIPCAuthentication = AgentIPCAuthentication(),
        instanceID: String = UUID().uuidString.lowercased(),
        diagnosticsEnabled: Bool = ProcessInfo.processInfo.environment["ZENTTY_IPC_DIAGNOSTICS"] == "1",
        baseRuntimeDirectory: URL? = nil
    ) {
        self.fileManager = fileManager
        self.authentication = authentication
        self.instanceID = instanceID
        self.diagnosticsEnabled = diagnosticsEnabled
        self.baseRuntimeDirectoryOverride = baseRuntimeDirectory
    }

    /// Mark a pane so its first agent bootstrap skips the consent prompt (see
    /// `restorePendingPaneIDs`). Called from the restore path on the main actor.
    func registerRestorePendingPane(_ paneID: String) {
        queue.sync { restorePendingPaneIDs.insert(paneID) }
    }

    /// Returns `true` once if the pane was registered as restore-pending,
    /// removing it so only the first bootstrap is suppressed. Called by the
    /// bootstrap gate on a connection-handler thread.
    func consumeRestorePendingPane(_ paneID: String) -> Bool {
        queue.sync {
            guard restorePendingPaneIDs.contains(paneID) else { return false }
            restorePendingPaneIDs.remove(paneID)
            return true
        }
    }

    deinit {
        stop()
    }

    func connectionInfo(
        windowID: WindowID,
        worklaneID: WorklaneID,
        paneID: PaneID,
        bundle: Bundle = .main
    ) -> AgentIPCConnectionInfo? {
        guard let cliPath = AgentStatusHelper.cliPath(in: bundle) else {
            return nil
        }
        guard let socketPath = startIfNeeded() else {
            return nil
        }
        return AgentIPCConnectionInfo(
            socketPath: socketPath,
            paneToken: authentication.token(windowID: windowID, worklaneID: worklaneID, paneID: paneID),
            cliPath: cliPath,
            instanceID: instanceID
        )
    }

    func paneToken(
        windowID: WindowID?,
        worklaneID: WorklaneID,
        paneID: PaneID
    ) -> String {
        authentication.token(windowID: windowID, worklaneID: worklaneID, paneID: paneID)
    }

    @discardableResult
    func startIfNeeded() -> String? {
        queue.sync { startOrRevalidateLocked() }
    }

    /// Start the listener, or re-establish it if the socket has disappeared
    /// from disk. Confined to `queue`.
    ///
    /// The revalidation half exists because the runtime directory can be
    /// deleted out from under a running instance — cache cleaners, an OS purge,
    /// a stray `rm -rf`. When that happens the listening descriptor stays bound
    /// to an unlinked inode, so the app sees a perfectly healthy socket while
    /// every client `connect()` fails with `ENOENT`. Nothing surfaces: the shell
    /// integration discards its own errors by design. Panes then lose cwd and
    /// git-branch reporting until the app is restarted.
    private func startOrRevalidateLocked() -> String? {
        if let socketPath {
            if isBoundSocketPresent(atPath: socketPath) {
                return socketPath
            }

            agentIPCLogger.error(
                "IPC socket vanished from \(socketPath, privacy: .public); rebinding in place"
            )
            teardownListenerLocked(removeRuntimeDirectory: false)
        }

        // Armed on the first attempt rather than on the first success, so a
        // transient failure (full disk, a parent directory momentarily gone) is
        // retried instead of leaving the instance mute until it restarts.
        startRevalidationTimerLocked()

        do {
            cleanupStaleRuntimeDirectories(in: baseRuntimeDirectoryURL())
            if baseRuntimeDirectoryOverride == nil {
                // Skipped when a test injects its own root, so a test run never
                // reaches into the real home directory.
                cleanupStaleRuntimeDirectories(in: legacyBaseRuntimeDirectoryURL())
            }

            let runtimeDirectoryURL = try makeRuntimeDirectory()
            try acquireRuntimeLockLocked(in: runtimeDirectoryURL)
            let socketURL = runtimeDirectoryURL.appendingPathComponent("zentty.sock", isDirectory: false)
            let listener = try bindListener(at: socketURL.path)

            self.runtimeDirectoryURL = runtimeDirectoryURL
            self.socketPath = listener.socketPath
            self.socketFileDescriptor = listener.fileDescriptor
            self.readSource = listener.source
            return listener.socketPath
        } catch {
            // Unconditional: a failure here silently disables every agent hook
            // and all pane context reporting, so it must never depend on a
            // diagnostics env var being set ahead of time.
            agentIPCLogger.error("Failed to start IPC socket: \(error.localizedDescription, privacy: .public)")
            releaseRuntimeLockLocked()
            return nil
        }
    }

    private struct Listener {
        let fileDescriptor: Int32
        let source: DispatchSourceRead
        let socketPath: String
    }

    /// Bind and arm a listening socket at `socketPath`. Shared by first start
    /// and by rebinding, so both produce an identically configured listener.
    private func bindListener(at socketPath: String) throws -> Listener {
        // The handle owns the descriptor (and, once armed, the bound
        // socket-file unlink) for the whole error-prone setup below. Any
        // `throw` triggers this `defer`, which closes the fd and unlinks
        // the socket path exactly as the old per-branch cleanup did. On
        // success we `takeOwnership()` before returning, making the
        // `close()` a no-op and handing the fd to the source's cancel
        // handler as the sole remaining owner.
        let handle = try UnixSocketHandle(domain: AF_UNIX, type: SOCK_STREAM, protocol: 0)
        defer { handle.close() }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let utf8Path = socketPath.utf8CString
        guard utf8Path.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            throw AgentIPCError.invalidMessage
        }
        // Remove any stale socket file from a prior run so `bind`
        // doesn't fail with EADDRINUSE, then arm the handle to unlink
        // the socket we're about to bind if setup fails past here.
        unlink(socketPath)
        handle.unlinkPathOnClose(socketPath)
        _ = withUnsafeMutablePointer(to: &address.sun_path.0) { pointer in
            utf8Path.withUnsafeBufferPointer { buffer in
                memcpy(pointer, buffer.baseAddress, buffer.count)
            }
        }

        let bindResult = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(
                    handle.fileDescriptor,
                    $0,
                    socklen_t(MemoryLayout<sockaddr_un>.size)
                )
            }
        }
        guard bindResult == 0 else {
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }

        guard listen(handle.fileDescriptor, SOMAXCONN) == 0 else {
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }

        let flags = fcntl(handle.fileDescriptor, F_GETFL)
        _ = fcntl(handle.fileDescriptor, F_SETFL, flags | O_NONBLOCK)
        let descriptorFlags = fcntl(handle.fileDescriptor, F_GETFD)
        _ = fcntl(handle.fileDescriptor, F_SETFD, descriptorFlags | FD_CLOEXEC)

        let fileDescriptor = handle.fileDescriptor
        let source = DispatchSource.makeReadSource(fileDescriptor: fileDescriptor, queue: queue)
        source.setEventHandler { [weak self] in
            self?.acceptPendingConnections()
        }
        // Closing the descriptor is all this handler does. It runs
        // asynchronously on `queue`, so it must not unlink the socket path or
        // remove the runtime directory: during a rebind that would land *after*
        // the replacement has been created at the same path and delete it.
        // Both of those are done synchronously in `teardownListenerLocked`.
        source.setCancelHandler {
            close(fileDescriptor)
        }
        source.resume()

        // Hand the descriptor's lifetime to the cancel handler above;
        // the setup `defer` no longer touches it.
        handle.takeOwnership()

        return Listener(fileDescriptor: fileDescriptor, source: source, socketPath: socketPath)
    }

    func stop() {
        queue.sync {
            stopRevalidationTimerLocked()
            teardownListenerLocked(removeRuntimeDirectory: true)
        }
    }

    /// Tear down the active listener. Confined to `queue`.
    ///
    /// `removeRuntimeDirectory` is `false` when rebinding at the same path: the
    /// directory is about to be recreated, and the socket file is unlinked by
    /// `bindListener` anyway. Removal is synchronous rather than deferred to the
    /// source's cancel handler so that it is guaranteed to have happened by the
    /// time `stop()` returns — during app termination the handler may otherwise
    /// never get to run.
    private func teardownListenerLocked(removeRuntimeDirectory: Bool) {
        readSource?.cancel()
        readSource = nil
        socketFileDescriptor = -1

        if removeRuntimeDirectory {
            if let socketPath {
                unlink(socketPath)
            }
            if let runtimeDirectoryURL {
                do {
                    try fileManager.removeItem(at: runtimeDirectoryURL)
                } catch {
                    agentIPCLogger.error(
                        "Failed to remove IPC runtime directory: \(error.localizedDescription, privacy: .public)"
                    )
                }
            }
        }

        releaseRuntimeLockLocked()
        socketPath = nil
        runtimeDirectoryURL = nil
    }

    func currentRuntimeDirectoryURL() -> URL? {
        queue.sync {
            runtimeDirectoryURL
        }
    }

    /// Re-check the socket periodically so an instance recovers on its own,
    /// rather than only when the next pane happens to be created.
    private func startRevalidationTimerLocked() {
        guard revalidationTimer == nil else {
            return
        }

        let timer = DispatchSource.makeTimerSource(queue: queue)
        // Generous leeway: this is a background health check, so it should
        // coalesce with other wakeups rather than pin an exact 60s tick.
        timer.schedule(
            deadline: .now() + .seconds(Self.revalidationIntervalSeconds),
            repeating: .seconds(Self.revalidationIntervalSeconds),
            leeway: .seconds(10)
        )
        timer.setEventHandler { [weak self] in
            // Already on `queue`, so this calls the locked variant directly.
            // Deliberately unguarded: after a failed rebind `socketPath` is nil,
            // and that is exactly the state that needs retrying. `stop()`
            // cancels this timer before tearing down, so it can never resurrect
            // a server that was shut down on purpose.
            _ = self?.startOrRevalidateLocked()
        }
        timer.resume()
        revalidationTimer = timer
    }

    private func stopRevalidationTimerLocked() {
        revalidationTimer?.cancel()
        revalidationTimer = nil
    }

    /// Create (or recreate) this instance's runtime directory.
    ///
    /// The name is derived from `instanceID`, which is fixed for the process, so
    /// the socket path is **stable for the instance's lifetime**. That is what
    /// makes rebinding useful: a pane shell captures `ZENTTY_INSTANCE_SOCKET`
    /// when it spawns and its environment cannot be changed afterwards, so a
    /// replacement socket at a fresh path would leave every existing pane
    /// stranded and only help newly created ones.
    private func makeRuntimeDirectory() throws -> URL {
        let baseDirectory = baseRuntimeDirectoryURL()
        try fileManager.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        // Only the run directory is ours to lock down. Its parents (`~/.config`,
        // `~/.config/zentty`) are shared with the user's own files, so their
        // permissions are left exactly as found.
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: baseDirectory.path)

        let runtimeDirectory = baseDirectory.appendingPathComponent(
            runtimeDirectoryName,
            isDirectory: true
        )
        try fileManager.createDirectory(at: runtimeDirectory, withIntermediateDirectories: true)
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: runtimeDirectory.path)
        return runtimeDirectory
    }

    private var runtimeDirectoryName: String {
        "ipc-\(ProcessInfo.processInfo.processIdentifier)-\(instanceID.prefix(8))"
    }

    /// Whether the socket is still on disk *as a socket*. A plain existence
    /// check would accept any regular file left at the path and report the
    /// listener healthy, which is the precise failure this check exists to
    /// catch — clients would keep failing to connect and nothing would rebind.
    private func isBoundSocketPresent(atPath path: String) -> Bool {
        var status = stat()
        guard stat(path, &status) == 0 else {
            return false
        }
        return (status.st_mode & mode_t(S_IFMT)) == mode_t(S_IFSOCK)
    }

    /// Take the advisory lock marking this runtime directory as owned by a live
    /// process. Confined to `queue`.
    private func acquireRuntimeLockLocked(in runtimeDirectory: URL) throws {
        releaseRuntimeLockLocked()

        let lockPath = runtimeDirectory
            .appendingPathComponent(Self.lockFileName, isDirectory: false)
            .path
        // `O_CLOEXEC` is essential: without it every spawned agent inherits this
        // descriptor and keeps the lock held long after Zentty exits, so the
        // directory would never be reaped again.
        let descriptor = open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else {
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let failure = errno
            close(descriptor)
            throw POSIXError(.init(rawValue: failure) ?? .EIO)
        }
        runtimeLockFileDescriptor = descriptor
    }

    private func releaseRuntimeLockLocked() {
        guard runtimeLockFileDescriptor >= 0 else {
            return
        }
        // Closing releases the flock. The kernel does the same on process death,
        // which is what makes the reaper crash-proof.
        close(runtimeLockFileDescriptor)
        runtimeLockFileDescriptor = -1
    }

    private func acceptPendingConnections() {
        guard socketFileDescriptor >= 0 else {
            return
        }

        while true {
            let clientFileDescriptor = accept(socketFileDescriptor, nil, nil)
            if clientFileDescriptor >= 0 {
                configureAcceptedConnection(clientFileDescriptor)
                let diagnosticsEnabled = diagnosticsEnabled
                let authentication = authentication
                let runtimeDirectoryURL = runtimeDirectoryURL
                let instanceID = instanceID
                let bundle = Bundle.main
                DispatchQueue.global(qos: .utility).async {
                    Self.handleConnection(
                        clientFileDescriptor,
                        authentication: authentication,
                        diagnosticsEnabled: diagnosticsEnabled,
                        runtimeDirectoryURL: runtimeDirectoryURL,
                        bundle: bundle,
                        post: { payload in
                            AgentStatusHelper.post(payload, instanceID: instanceID)
                        },
                        writeError: { [weak self] message in
                            self?.logError(message)
                        }
                    )
                }
                continue
            }

            if errno == EWOULDBLOCK || errno == EAGAIN {
                return
            }

            agentIPCLogger.error("Socket accept failed: \(String(cString: strerror(errno)), privacy: .public)")
            return
        }
    }

    private func configureAcceptedConnection(_ fileDescriptor: Int32) {
        let flags = fcntl(fileDescriptor, F_GETFL)
        _ = fcntl(fileDescriptor, F_SETFL, flags & ~O_NONBLOCK)
        let descriptorFlags = fcntl(fileDescriptor, F_GETFD)
        _ = fcntl(fileDescriptor, F_SETFD, descriptorFlags | FD_CLOEXEC)

        var timeout = timeval(
            tv_sec: Self.connectionTimeoutSeconds,
            tv_usec: 0
        )
        withUnsafePointer(to: &timeout) { pointer in
            _ = setsockopt(
                fileDescriptor,
                SOL_SOCKET,
                SO_RCVTIMEO,
                pointer,
                socklen_t(MemoryLayout<timeval>.size)
            )
            _ = setsockopt(
                fileDescriptor,
                SOL_SOCKET,
                SO_SNDTIMEO,
                pointer,
                socklen_t(MemoryLayout<timeval>.size)
            )
        }
    }

    private static func handleConnection(
        _ fileDescriptor: Int32,
        authentication: AgentIPCAuthentication,
        diagnosticsEnabled: Bool,
        runtimeDirectoryURL: URL?,
        bundle: Bundle,
        post: @escaping (AgentStatusPayload) -> Void,
        writeError: @escaping (String) -> Void
    ) {
        // The consent (`awaitConsent`) path hands this descriptor off to a
        // dedicated thread that closes it once the panel resolves, so it must
        // not be closed here when ownership has been transferred.
        var fileDescriptorOwnedByHandler = true
        defer { if fileDescriptorOwnedByHandler { close(fileDescriptor) } }
        var requestForErrorResponse: AgentIPCRequest?

        do {
            let requestData = try readRequestData(from: fileDescriptor)
            let request = try JSONDecoder().decode(AgentIPCRequest.self, from: requestData)
            requestForErrorResponse = request
            if request.kind == .discover {
                let result = try DiscoveryIPCHandler.handle(request: request)
                if request.expectsResponse {
                    try writeResponse(
                        AgentIPCResponse(id: request.id, ok: true, result: result),
                        to: fileDescriptor
                    )
                }
                return
            }

            if request.kind == .history {
                // No selectors: the pane token identifies the calling pane, whose project is the
                // default scope. `--all` widens to every project only when the user turned on
                // "Allow agents to search all projects". The token routes and identifies the
                // caller; it is not a security boundary against other processes of the same user.
                let target = try authenticatedEnvironmentTarget(
                    environment: request.environment,
                    authentication: authentication
                )
                let result = try HistoryIPCHandler.handle(request: request, target: target)
                if request.expectsResponse {
                    try writeResponse(AgentIPCResponse(id: request.id, ok: true, result: result), to: fileDescriptor)
                }
                return
            }

            let canonicalRequest: AgentIPCRequest
            let target: AgentIPCTarget

            if request.kind == .pane || request.kind == .server {
                let resolved = try resolvedPaneRequest(
                    from: request,
                    authentication: authentication
                )
                canonicalRequest = resolved.request
                target = resolved.target
            } else {
                guard let validatedTarget = validatedTarget(
                    for: request.environment,
                    authentication: authentication,
                    diagnosticsEnabled: diagnosticsEnabled
                ) else {
                    return
                }
                target = validatedTarget
                canonicalRequest = request.canonicalized(for: validatedTarget)
            }

            if canonicalRequest.kind == .pane,
               canonicalRequest.subcommand == PaneControlIPC.eventsSubcommand {
                // Long-lived stream: acknowledge, then hand the descriptor to
                // the event monitor, which owns and closes it from here on.
                let options = try PaneEventsIPCOptions.parse(arguments: canonicalRequest.arguments)
                try writeResponse(
                    AgentIPCResponse(id: canonicalRequest.id, ok: true, result: AgentIPCResponseResult()),
                    to: fileDescriptor
                )
                fileDescriptorOwnedByHandler = false
                PaneEventMonitor.subscribe(fileDescriptor: fileDescriptor, filter: options.filter)
                return
            }

            if canonicalRequest.kind == .pane {
                let result = try PaneIPCHandler.handle(request: canonicalRequest, target: target)
                if canonicalRequest.expectsResponse {
                    try writeResponse(
                        AgentIPCResponse(id: canonicalRequest.id, ok: true, result: result),
                        to: fileDescriptor
                    )
                }
                return
            }

            if canonicalRequest.kind == .server {
                let result = try ServerIPCHandler.handle(request: canonicalRequest, target: target)
                if canonicalRequest.expectsResponse {
                    try writeResponse(
                        AgentIPCResponse(id: canonicalRequest.id, ok: true, result: result),
                        to: fileDescriptor
                    )
                }
                return
            }

            if canonicalRequest.kind == .tmuxCompat {
                let result = try TmuxCompatIPCHandler.handle(request: canonicalRequest, target: target)
                if canonicalRequest.expectsResponse {
                    try writeResponse(
                        AgentIPCResponse(id: canonicalRequest.id, ok: true, result: result),
                        to: fileDescriptor
                    )
                }
                return
            }

            if canonicalRequest.kind == .bootstrap {
                guard let runtimeDirectoryURL else {
                    throw AgentIPCError.invalidMessage
                }
                let response = try resolveConsentedBootstrap(
                    request: canonicalRequest,
                    target: target,
                    runtimeDirectoryURL: runtimeDirectoryURL,
                    bundle: bundle
                )
                if let response {
                    try writeResponse(response, to: fileDescriptor)
                }
                return
            }

            if canonicalRequest.kind == .awaitConsent {
                guard let runtimeDirectoryURL else {
                    throw AgentIPCError.invalidMessage
                }
                // Hand the descriptor to a dedicated thread for the (up to ~270s)
                // consent wait, so it never parks a shared GCD pool thread and
                // starves unrelated IPC (hooks, pane, discovery). The thread owns
                // and closes the descriptor once the panel resolves.
                fileDescriptorOwnedByHandler = false
                let descriptor = fileDescriptor
                let request = canonicalRequest
                Thread.detachNewThread {
                    defer { close(descriptor) }
                    do {
                        let plan = try awaitConsentPlan(
                            request: request,
                            target: target,
                            runtimeDirectoryURL: runtimeDirectoryURL,
                            bundle: bundle
                        )
                        if request.expectsResponse {
                            try writeResponse(
                                AgentIPCResponse(
                                    id: request.id,
                                    ok: true,
                                    result: AgentIPCResponseResult(launchPlan: plan)
                                ),
                                to: descriptor
                            )
                        }
                    } catch {
                        if request.expectsResponse {
                            try? writeResponse(errorResponse(for: request, error: error), to: descriptor)
                        }
                    }
                }
                return
            }

            // Only `.ipc` requests reach here: discover/pane/server/tmuxCompat,
            // `.bootstrap`, and `.awaitConsent` are all handled and returned
            // above. So no `bootstrap:` closure is needed — the default (which
            // throws `unsupportedSubcommand`) documents that there is a single
            // bootstrap path, in `resolveConsentedBootstrap`.
            let response = try AgentIPCBridge.handleSerializingAgentEvents(
                request: canonicalRequest,
                post: post,
                writeError: { error in
                    if diagnosticsEnabled {
                        writeError("IPC bridge error: \(error.localizedDescription)")
                    }
                }
            )
            if let response {
                try writeResponse(response, to: fileDescriptor)
            }
        } catch {
            if let request = requestForErrorResponse, request.expectsResponse {
                let response = errorResponse(for: request, error: error)
                try? writeResponse(response, to: fileDescriptor)
            }
            if diagnosticsEnabled {
                writeError("Malformed IPC request: \(error.localizedDescription)")
            }
        }
    }

    /// Phase 1 of the consent handshake (`bootstrap`): a decided agent — or one
    /// suppressed during restore — gets its plan immediately (≤2s, the wrapper's
    /// timeout); an undecided persistent agent gets a `consentRequired` response
    /// so the wrapper re-issues an `awaitConsent` request (phase 2).
    private static func resolveConsentedBootstrap(
        request: AgentIPCRequest,
        target: AgentIPCTarget,
        runtimeDirectoryURL: URL,
        bundle: Bundle
    ) throws -> AgentIPCResponse? {
        func planResponse(decision: AgentIntegrationDecision) throws -> AgentIPCResponse? {
            let plan = try AgentLaunchBootstrap.makePlan(
                request: request,
                target: target,
                runtimeDirectoryURL: runtimeDirectoryURL,
                bundle: bundle,
                fileManager: .default,
                integrationDecision: decision
            )
            notifyHooksDidChangeIfPersistent(decision: decision, tool: request.tool)
            guard request.expectsResponse else { return nil }
            return AgentIPCResponse(
                id: request.id,
                ok: true,
                result: AgentIPCResponseResult(launchPlan: plan)
            )
        }

        // No tool (or no gate): behave exactly as before — a normal plan.
        guard let gate = AgentLaunchBootstrap.integrationGate(for: request) else {
            return try planResponse(decision: .proceed)
        }

        if let immediate = gate.immediateDecision {
            return try planResponse(decision: immediate)
        }
        guard request.expectsResponse else { return nil }
        return AgentIPCResponse(
            id: request.id,
            ok: true,
            result: AgentIPCResponseResult(consentRequired: true)
        )
    }

    /// Phase 2 of the consent handshake (`awaitConsent`): block on the consent
    /// panel (re-checking in case the state was decided via Settings between the
    /// phases), persist the answer, and build the resolved launch plan. Runs on
    /// a dedicated thread (see the handoff in `handleConnection`), never a shared
    /// GCD pool thread.
    private static func awaitConsentPlan(
        request: AgentIPCRequest,
        target: AgentIPCTarget,
        runtimeDirectoryURL: URL,
        bundle: Bundle
    ) throws -> AgentLaunchPlan {
        let decision: AgentIntegrationDecision
        if let tool = request.tool, let gate = AgentLaunchBootstrap.integrationGate(for: request) {
            if let immediate = gate.immediateDecision {
                decision = immediate
            } else {
                let state = AgentConsentCoordinator.awaitDecisionBlocking(tool: tool)
                decision = AgentIntegrationConsent.decision(forConsentAnswer: state)
            }
        } else {
            decision = .proceed
        }
        let plan = try AgentLaunchBootstrap.makePlan(
            request: request,
            target: target,
            runtimeDirectoryURL: runtimeDirectoryURL,
            bundle: bundle,
            fileManager: .default,
            integrationDecision: decision
        )
        notifyHooksDidChangeIfPersistent(decision: decision, tool: request.tool)
        return plan
    }

    /// Signal the Agents settings panel to re-check on-disk hook status after a
    /// launch may have (re)installed hooks. Only `.proceed` reaches the per-tool
    /// installer switch in `makePlan`, and only persistent tools write disk hooks,
    /// so we gate on both — ephemeral and disabled/suppressed launches never post.
    /// The disk write inside `makePlan` is synchronous and already done by the time
    /// we post. We hop to the main thread because the observer (a `@MainActor`
    /// settings panel) is selector-based and runs on the posting thread, and this
    /// runs on a background IPC connection / consent thread.
    private static func notifyHooksDidChangeIfPersistent(
        decision: AgentIntegrationDecision,
        tool: AgentBootstrapTool?
    ) {
        guard decision == .proceed, tool?.integrationClass == .persistent else { return }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .agentIntegrationHooksDidChange, object: nil)
        }
    }

    private static func readRequestData(from fileDescriptor: Int32) throws -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)

        while true {
            let receivedCount = recv(fileDescriptor, &buffer, buffer.count, 0)
            if receivedCount > 0 {
                data.append(buffer, count: receivedCount)
                if let newlineIndex = data.firstIndex(of: UInt8(ascii: "\n")) {
                    return Data(data.prefix(upTo: newlineIndex))
                }
                if data.count > Self.maxRequestBytes {
                    throw AgentIPCError.requestTooLarge
                }
                continue
            }

            if receivedCount == 0 {
                if data.isEmpty {
                    throw AgentIPCError.invalidMessage
                }
                return data
            }

            if errno == EINTR {
                continue
            }

            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
    }

    private static func writeResponse(_ response: AgentIPCResponse, to fileDescriptor: Int32) throws {
        var payload = try JSONEncoder().encode(response)
        payload.append(UInt8(ascii: "\n"))

        try payload.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else {
                return
            }

            var bytesWritten = 0
            while bytesWritten < rawBuffer.count {
                let result = send(
                    fileDescriptor,
                    baseAddress.advanced(by: bytesWritten),
                    rawBuffer.count - bytesWritten,
                    0
                )
                if result > 0 {
                    bytesWritten += result
                    continue
                }
                if result < 0, errno == EINTR {
                    continue
                }
                throw POSIXError(.init(rawValue: errno) ?? .EIO)
            }
        }
    }

    private static func errorResponse(for request: AgentIPCRequest, error: Error) -> AgentIPCResponse {
        AgentIPCResponse(
            id: request.id,
            ok: false,
            error: AgentIPCResponseError(
                code: errorCode(for: error),
                message: error.localizedDescription
            )
        )
    }

    private static func errorCode(for error: Error) -> String {
        switch error {
        case AgentIPCError.invalidMessage:
            return "invalid_message"
        case AgentIPCError.unsupportedSubcommand:
            return "unsupported_subcommand"
        case AgentIPCError.commandFailed:
            return "command_failed"
        case AgentIPCError.requestTooLarge:
            return "request_too_large"
        case PaneRoutingError.invalidPaneToken:
            return "invalid_pane_token"
        case PaneRoutingError.missingTargetContext:
            return "missing_target_context"
        case PaneRoutingError.paneNotFound:
            return "pane_not_found"
        case PaneRoutingError.paneTargetAmbiguous:
            return "pane_target_ambiguous"
        case PaneNotificationIPCError.missingTitle:
            return "missing_title"
        case PaneNotificationIPCError.missingValue:
            return "missing_value"
        case PaneNotificationIPCError.unexpectedArgument:
            return "unexpected_argument"
        case PaneControlIPCError.agentBusy:
            return "agent_busy"
        case PaneControlIPCError.agentPrompting:
            return "agent_prompting"
        case PaneControlIPCError.paneUnavailable:
            return "pane_unavailable"
        case PaneControlIPCError.textTooLarge:
            return "request_too_large"
        case PaneControlIPCError.missingText, PaneControlIPCError.missingKeys,
             PaneControlIPCError.missingValue:
            return "missing_value"
        case PaneControlIPCError.invalidValue, PaneControlIPCError.unexpectedArgument,
             PaneControlIPCError.unknownEventType:
            return "unexpected_argument"
        case PaneKeyNameError.unknownKey:
            return "unknown_key"
        case let error as HistoryIPCError:
            return error.ipcCode
        default:
            return "internal_error"
        }
    }

    private static func resolvedPaneRequest(
        from request: AgentIPCRequest,
        authentication: AgentIPCAuthentication
    ) throws -> ResolvedPaneRequest {
        let selectors = try ParsedPaneSelectors.parse(arguments: request.arguments)

        let resolved: (target: AgentIPCTarget, isOnlyPaneWithItsID: Bool)
        let resolveTarget = {
            try MainActorShim.assumeIsolated {
                let target = try resolvePaneTarget(
                    selectors: selectors,
                    environment: request.environment
                )
                let appDelegate = NSApp.delegate as? AppDelegate
                return (target, appDelegate?.windowController(containingOnlyPane: target.paneID) != nil)
            }
        }
        if Thread.isMainThread {
            resolved = try resolveTarget()
        } else {
            resolved = try DispatchQueue.main.sync(execute: resolveTarget)
        }
        let target = resolved.target

        let token = selectors.paneToken ?? request.environment["ZENTTY_PANE_TOKEN"] ?? ""
        guard authentication.isValid(
            token: token,
            windowID: target.windowID,
            worklaneID: target.worklaneID,
            paneID: target.paneID
        ) || isOwnToken(
            token,
            for: target,
            isOnlyPaneWithItsID: resolved.isOnlyPaneWithItsID,
            environment: request.environment,
            authentication: authentication
        ) else {
            throw PaneRoutingError.invalidPaneToken
        }

        var canonicalEnvironment = request.environment
        if let windowID = target.windowID {
            canonicalEnvironment["ZENTTY_WINDOW_ID"] = windowID.rawValue
        } else {
            canonicalEnvironment.removeValue(forKey: "ZENTTY_WINDOW_ID")
        }
        canonicalEnvironment["ZENTTY_WORKLANE_ID"] = target.worklaneID.rawValue
        canonicalEnvironment["ZENTTY_PANE_ID"] = target.paneID.rawValue
        canonicalEnvironment["ZENTTY_PANE_TOKEN"] = token

        return ResolvedPaneRequest(
            request: AgentIPCRequest(
                version: request.version,
                id: request.id,
                kind: request.kind,
                arguments: selectors.arguments,
                standardInput: request.standardInput,
                environment: canonicalEnvironment,
                expectsResponse: request.expectsResponse,
                subcommand: request.subcommand,
                tool: request.tool
            ),
            target: target
        )
    }

    /// Whether `target` is the calling pane and `token` is the one its shell started with. That
    /// token names the window and worklane the pane started in, which no longer match once the
    /// pane moves. The same request without selectors already reaches the pane wherever it is
    /// now, so accepting the token when the selectors name the pane itself reaches nothing new.
    /// That holds only while no other live pane has the same ID, which a restored session can
    /// break; then the token has to match where the target is, as for any other pane.
    private static func isOwnToken(
        _ token: String,
        for target: AgentIPCTarget,
        isOnlyPaneWithItsID: Bool,
        environment: [String: String],
        authentication: AgentIPCAuthentication
    ) -> Bool {
        guard isOnlyPaneWithItsID,
              let worklaneID = environment["ZENTTY_WORKLANE_ID"],
              environment["ZENTTY_PANE_ID"] == target.paneID.rawValue else {
            return false
        }
        return authentication.isValid(
            token: token,
            windowID: environment["ZENTTY_WINDOW_ID"].map(WindowID.init),
            worklaneID: WorklaneID(worklaneID),
            paneID: target.paneID
        )
    }

    @MainActor
    private static func resolvePaneTarget(
        selectors: ParsedPaneSelectors,
        environment: [String: String]
    ) throws -> AgentIPCTarget {
        guard let appDelegate = NSApp.delegate as? AppDelegate else {
            throw PaneRoutingError.paneNotFound
        }

        let windows = appDelegate.orderedWindowControllersForDiscovery()
        let explicitWindowID = selectors.windowID
        let explicitWorklaneID = selectors.worklaneID
        let explicitPaneID = selectors.paneID
        let explicitPaneIndex = selectors.paneIndex
        let envWindowID = environment["ZENTTY_WINDOW_ID"].map(WindowID.init)
        let envWorklaneID = environment["ZENTTY_WORKLANE_ID"].map(WorklaneID.init)
        let envPaneID = environment["ZENTTY_PANE_ID"].map(PaneID.init)

        struct Candidate {
            let windowID: WindowID
            let worklaneID: WorklaneID
            let paneID: PaneID
        }

        func candidates(
            filteredByWindow windowID: WindowID? = nil,
            filteredByWorklane worklaneID: WorklaneID? = nil,
            filteredByPane paneID: PaneID? = nil
        ) -> [Candidate] {
            windows.flatMap { controller -> [Candidate] in
                if let windowID, controller.windowID != windowID {
                    return []
                }

                return controller.discoveryWorkspaceState.worklanes.flatMap { worklane -> [Candidate] in
                    if let worklaneID, worklane.id != worklaneID {
                        return []
                    }

                    return worklane.allPanes.compactMap { pane in
                        if let paneID, pane.id != paneID {
                            return nil
                        }
                        return Candidate(
                            windowID: controller.windowID,
                            worklaneID: worklane.id,
                            paneID: pane.id
                        )
                    }
                }
            }
        }

        func resolveSingle(_ matches: [Candidate]) throws -> Candidate {
            guard !matches.isEmpty else {
                throw PaneRoutingError.paneNotFound
            }
            guard matches.count == 1 else {
                throw PaneRoutingError.paneTargetAmbiguous
            }
            return matches[0]
        }

        // A pane keeps the ZENTTY_WINDOW_ID and ZENTTY_WORKLANE_ID its shell started with when it
        // moves, so selectors default to the window and worklane the calling pane is in now.
        let callerMatches = envPaneID.map { candidates(filteredByPane: $0) } ?? []
        let caller = callerMatches.count == 1 ? callerMatches[0] : nil
        let defaultWindowID = caller?.windowID ?? envWindowID
        let defaultWorklaneID = caller?.worklaneID ?? envWorklaneID

        if let explicitPaneID {
            let match = try resolveSingle(
                candidates(
                    filteredByWindow: explicitWindowID ?? defaultWindowID,
                    filteredByWorklane: explicitWorklaneID,
                    filteredByPane: explicitPaneID
                )
            )
            return AgentIPCTarget(
                windowID: match.windowID,
                worklaneID: match.worklaneID,
                paneID: match.paneID
            )
        }

        if let explicitPaneIndex {
            let targetWorklaneID = explicitWorklaneID ?? defaultWorklaneID
            guard let targetWorklaneID else {
                throw PaneRoutingError.missingTargetContext
            }

            let matchingWindows = windows.filter { controller in
                (explicitWindowID ?? defaultWindowID).map { controller.windowID == $0 } ?? true
                    && controller.discoveryWorkspaceState.worklanes.contains(where: { $0.id == targetWorklaneID })
            }
            guard matchingWindows.count == 1 else {
                throw PaneRoutingError.paneTargetAmbiguous
            }
            let controller = matchingWindows[0]
            guard let paneID = controller.resolvePaneID(String(explicitPaneIndex), in: targetWorklaneID) else {
                throw PaneRoutingError.paneNotFound
            }
            return AgentIPCTarget(
                windowID: controller.windowID,
                worklaneID: targetWorklaneID,
                paneID: paneID
            )
        }

        if let explicitWorklaneID {
            let matches = windows.compactMap { controller -> Candidate? in
                if let explicitWindowID, controller.windowID != explicitWindowID {
                    return nil
                }
                guard let worklane = controller.discoveryWorkspaceState.worklanes.first(where: { $0.id == explicitWorklaneID }),
                      let paneID = worklane.selectorRoutingPaneID(caller: envPaneID) else {
                    return nil
                }
                return Candidate(
                    windowID: controller.windowID,
                    worklaneID: explicitWorklaneID,
                    paneID: paneID
                )
            }
            let match = try resolveSingle(matches)
            return AgentIPCTarget(
                windowID: match.windowID,
                worklaneID: match.worklaneID,
                paneID: match.paneID
            )
        }

        if let explicitWindowID {
            guard let controller = windows.first(where: { $0.windowID == explicitWindowID }) else {
                throw PaneRoutingError.paneNotFound
            }
            guard let activeWorklaneID = controller.discoveryWorkspaceState.activeWorklaneID,
                  let worklane = controller.discoveryWorkspaceState.worklanes.first(where: { $0.id == activeWorklaneID }),
                  let paneID = worklane.selectorRoutingPaneID(caller: envPaneID) else {
                throw PaneRoutingError.paneNotFound
            }
            return AgentIPCTarget(
                windowID: controller.windowID,
                worklaneID: activeWorklaneID,
                paneID: paneID
            )
        }

        if let envWorklaneID, let envPaneID {
            return AgentIPCTarget(
                windowID: envWindowID,
                worklaneID: envWorklaneID,
                paneID: envPaneID
            )
        }

        throw PaneRoutingError.missingTargetContext
    }

    /// The pane the request's own environment names, when its token is valid. Unlike
    /// `resolvedPaneRequest` it parses no selector arguments, so it can't reach another pane.
    static func authenticatedEnvironmentTarget(
        environment: [String: String],
        authentication: AgentIPCAuthentication
    ) throws -> AgentIPCTarget {
        guard let worklaneID = environment["ZENTTY_WORKLANE_ID"], !worklaneID.isEmpty,
              let paneID = environment["ZENTTY_PANE_ID"], !paneID.isEmpty
        else {
            throw PaneRoutingError.missingTargetContext
        }
        let target = AgentIPCTarget(
            windowID: environment["ZENTTY_WINDOW_ID"].map(WindowID.init),
            worklaneID: WorklaneID(worklaneID),
            paneID: PaneID(paneID)
        )
        guard let token = environment["ZENTTY_PANE_TOKEN"], !token.isEmpty,
              authentication.isValid(
                  token: token,
                  windowID: target.windowID,
                  worklaneID: target.worklaneID,
                  paneID: target.paneID
              )
        else {
            throw PaneRoutingError.invalidPaneToken
        }
        return target
    }

    private static func validatedTarget(
        for environment: [String: String],
        authentication: AgentIPCAuthentication,
        diagnosticsEnabled: Bool
    ) -> AgentIPCTarget? {
        guard let worklaneID = environment["ZENTTY_WORKLANE_ID"] else {
            if diagnosticsEnabled {
                agentIPCLogger.debug("Rejecting IPC message without worklane id")
            }
            return nil
        }
        guard let paneID = environment["ZENTTY_PANE_ID"] else {
            if diagnosticsEnabled {
                agentIPCLogger.debug("Rejecting IPC message without pane id")
            }
            return nil
        }
        let windowID = environment["ZENTTY_WINDOW_ID"].map(WindowID.init)
        let token = environment["ZENTTY_PANE_TOKEN"] ?? ""
        let target = AgentIPCTarget(
            windowID: windowID,
            worklaneID: WorklaneID(worklaneID),
            paneID: PaneID(paneID)
        )
        guard authentication.isValid(
            token: token,
            windowID: target.windowID,
            worklaneID: target.worklaneID,
            paneID: target.paneID
        ) else {
            if diagnosticsEnabled {
                agentIPCLogger.debug("Rejecting IPC message with invalid pane token for pane=\(paneID)")
            }
            return nil
        }
        return target
    }

    private func logDebug(_ message: String) {
        guard diagnosticsEnabled else {
            return
        }
        agentIPCLogger.debug("\(message)")
    }

    private func logError(_ message: String) {
        guard diagnosticsEnabled else {
            return
        }
        agentIPCLogger.error("\(message)")
    }

    private func baseRuntimeDirectoryURL() -> URL {
        if let baseRuntimeDirectoryOverride {
            return baseRuntimeDirectoryOverride
        }

        return ZenttyRuntimePaths.currentRootURL(homeDirectory: fileManager.homeDirectoryForCurrentUser)
    }

    /// Where runtime directories lived before the move off `~/Library/Caches`.
    /// Swept alongside the current root so directories left by earlier builds
    /// are reaped instead of lingering forever.
    private func legacyBaseRuntimeDirectoryURL() -> URL {
        ZenttyRuntimePaths.legacyRootURL(homeDirectory: fileManager.homeDirectoryForCurrentUser)
    }

    private func cleanupStaleRuntimeDirectories(in baseDirectory: URL) {
        guard let directories = try? fileManager.contentsOfDirectory(
            at: baseDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        for directory in directories where directory.lastPathComponent.hasPrefix("ipc-") {
            guard directory.lastPathComponent != runtimeDirectoryName else {
                continue
            }
            guard isAbandonedRuntimeDirectory(directory) else {
                continue
            }
            do {
                try fileManager.removeItem(at: directory)
            } catch {
                let name = directory.lastPathComponent
                agentIPCLogger.error(
                    "Failed to reap stale IPC directory \(name, privacy: .public): \(error.localizedDescription, privacy: .public)"
                )
            }
        }
    }

    /// Whether no live process owns `directory`.
    ///
    /// Liveness is proven by trying to take the directory's advisory lock rather
    /// than by probing the pid encoded in its name. A pid can be recycled by an
    /// unrelated process, and the old `kill(pid, 0)` check then read the
    /// directory as owned forever, leaking it permanently. An `flock` is
    /// released by the kernel on exit and on crash, so acquiring it is proof
    /// that nobody is home.
    ///
    /// There is a microsecond-wide window in which another instance has created
    /// its lock file but not yet taken the lock, and would be reaped here. It is
    /// left unguarded deliberately: the two syscalls are adjacent, and the
    /// victim's own revalidation re-creates the directory at the same path
    /// within the interval, so the worst case is self-correcting.
    private func isAbandonedRuntimeDirectory(_ directory: URL) -> Bool {
        let lockPath = directory
            .appendingPathComponent(Self.lockFileName, isDirectory: false)
            .path
        let descriptor = open(lockPath, O_RDWR | O_CLOEXEC)
        guard descriptor >= 0 else {
            guard errno == ENOENT else {
                // Present but unreadable: no proof either way, so leave it be.
                return false
            }
            // Written by a build that predates locking — fall back to the pid.
            return hasDeadOwnerPid(directory)
        }
        defer { close(descriptor) }

        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            return false
        }
        flock(descriptor, LOCK_UN)
        return true
    }

    /// Legacy liveness probe, kept only for directories with no lock file.
    private func hasDeadOwnerPid(_ directory: URL) -> Bool {
        let components = directory.lastPathComponent.split(separator: "-")
        guard components.count >= 2, let pid = Int32(components[1]) else {
            return false
        }
        if pid == ProcessInfo.processInfo.processIdentifier {
            return false
        }
        if kill(pid, 0) == 0 || errno == EPERM {
            return false
        }
        return true
    }
}
