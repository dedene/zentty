import Foundation

// MARK: - Kiro CLI ephemeral KIRO_HOME overlay

/// Kiro CLI (V3+) loads standalone hook files (`{"version":"v1","hooks":[...]}`)
/// from every `*.json` in `$KIRO_HOME/hooks/` (default `~/.kiro/hooks/`).
/// Zentty injects its status hooks via a per-pane `KIRO_HOME` overlay — mirroring
/// the Copilot overlay — so the user's real `~/.kiro` is never modified:
///
/// - every entry in the real Kiro home except `hooks/` is symlinked through, so
///   settings, sessions, agents, skills and auth keep writing to the real home
/// - `hooks/` is a real directory that symlinks all of the user's own hook files
///   (renaming a colliding `zentty.json` to `user-zentty.json`) and adds
///   `hooks/zentty.json`
extension AgentLaunchBootstrap {
    static let kiroHomeKey = "KIRO_HOME"
    static let kiroHooksDirectoryName = "hooks"
    static let kiroHooksFileName = "zentty.json"

    private struct KiroHookSpec {
        let name: String
        let trigger: String
        let matcher: String?
        let timeout: Int
    }

    private static let kiroHookSpecs: [KiroHookSpec] = [
        KiroHookSpec(name: "zentty-session-start", trigger: "SessionStart", matcher: nil, timeout: 10),
        KiroHookSpec(name: "zentty-user-prompt-submit", trigger: "UserPromptSubmit", matcher: nil, timeout: 10),
        KiroHookSpec(name: "zentty-pre-tool-use", trigger: "PreToolUse", matcher: ".*", timeout: 10),
        KiroHookSpec(name: "zentty-post-tool-use", trigger: "PostToolUse", matcher: ".*", timeout: 10),
        KiroHookSpec(name: "zentty-permission-request", trigger: "PermissionRequest", matcher: ".*", timeout: 10),
        KiroHookSpec(name: "zentty-stop", trigger: "Stop", matcher: nil, timeout: 10),
        KiroHookSpec(name: "zentty-session-end", trigger: "SessionEnd", matcher: nil, timeout: 5),
    ]

    static func kiroPlan(
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        target: AgentIPCTarget,
        runtimeDirectoryURL: URL,
        fileManager: FileManager
    ) throws -> AgentLaunchPlan {
        if environment["ZENTTY_KIRO_HOOKS_DISABLED"] == "1" {
            return directPlan(
                executablePath: executablePath,
                arguments: arguments,
                unsetEnvironment: kiroInheritedOverlayKeys(environment: environment)
            )
        }
        guard let cliPath = environment["ZENTTY_CLI_BIN"]?.nilIfBlank else {
            return AgentLaunchPlan(
                executablePath: executablePath,
                arguments: arguments,
                setEnvironment: ["ZENTTY_AGENT_TOOL": "kiro"],
                unsetEnvironment: kiroInheritedOverlayKeys(environment: environment),
                preLaunchActions: []
            )
        }

        // Resolve the real Kiro home before preparing the overlay directory: a
        // nested `kiro-cli` launch inherits our parent overlay path, which
        // `prepareToolDirectory` wipes.
        let sourceHomeURL = kiroSourceHomeURL(environment: environment)
        let overlayDirectoryURL = try prepareToolDirectory(
            toolID: AgentBootstrapTool.kiro.id,
            target: target,
            runtimeDirectoryURL: runtimeDirectoryURL,
            fileManager: fileManager
        )
        let overlayHomePath = try prepareKiroOverlay(
            sourceHomeURL: sourceHomeURL,
            overlayDirectoryURL: overlayDirectoryURL,
            cliPath: cliPath,
            fileManager: fileManager
        )

        return AgentLaunchPlan(
            executablePath: executablePath,
            arguments: arguments,
            setEnvironment: [
                "ZENTTY_AGENT_TOOL": "kiro",
                kiroHomeKey: overlayHomePath,
            ],
            unsetEnvironment: [],
            preLaunchActions: []
        )
    }

    /// A launch without our hooks must shed an overlay `KIRO_HOME` inherited
    /// from a parent Zentty-launched `kiro-cli`; a user-set `KIRO_HOME` stays.
    static func kiroInheritedOverlayKeys(environment: [String: String]) -> [String] {
        guard let inherited = environment[kiroHomeKey]?.nilIfBlank,
              isZenttyRuntimeHomePath(inherited) else {
            return []
        }
        return [kiroHomeKey]
    }

    private static func kiroSourceHomeURL(environment: [String: String]) -> URL {
        if let configured = environment[kiroHomeKey]?.nilIfBlank,
           !isZenttyRuntimeHomePath(configured) {
            return URL(fileURLWithPath: configured, isDirectory: true)
        }
        let home = environment["HOME"]?.nilIfBlank ?? NSHomeDirectory()
        return URL(fileURLWithPath: home, isDirectory: true)
            .appendingPathComponent(".kiro", isDirectory: true)
    }

    private static func prepareKiroOverlay(
        sourceHomeURL: URL,
        overlayDirectoryURL: URL,
        cliPath: String,
        fileManager: FileManager
    ) throws -> String {
        let overlayHomeURL = overlayDirectoryURL.appendingPathComponent("home", isDirectory: true)
        try fileManager.createDirectory(at: overlayHomeURL, withIntermediateDirectories: true)

        try symlinkDirectoryContentsSkipping(
            from: sourceHomeURL,
            to: overlayHomeURL,
            skippingNames: [kiroHooksDirectoryName],
            fileManager: fileManager
        )

        let sourceHooksURL = sourceHomeURL.appendingPathComponent(kiroHooksDirectoryName, isDirectory: true)
        let overlayHooksURL = overlayHomeURL.appendingPathComponent(kiroHooksDirectoryName, isDirectory: true)
        try fileManager.createDirectory(at: overlayHooksURL, withIntermediateDirectories: true)

        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: sourceHooksURL.path, isDirectory: &isDirectory), isDirectory.boolValue {
            try symlinkDirectoryContentsSkipping(
                from: sourceHooksURL,
                to: overlayHooksURL,
                skippingNames: [kiroHooksFileName],
                fileManager: fileManager
            )
            // Preserve a user hook file that happens to share Zentty's filename.
            let collidingUserHooksURL = sourceHooksURL.appendingPathComponent(kiroHooksFileName, isDirectory: false)
            let renamedUserHooksURL = overlayHooksURL.appendingPathComponent("user-\(kiroHooksFileName)", isDirectory: false)
            if fileManager.fileExists(atPath: collidingUserHooksURL.path),
               (try? fileManager.destinationOfSymbolicLink(atPath: renamedUserHooksURL.path)) == nil,
               !fileManager.fileExists(atPath: renamedUserHooksURL.path) {
                try fileManager.createSymbolicLink(at: renamedUserHooksURL, withDestinationURL: collidingUserHooksURL)
            }
        }

        let hooksJSON = try kiroHooksFileJSON(cliPath: cliPath)
        try hooksJSON.write(
            to: overlayHooksURL.appendingPathComponent(kiroHooksFileName, isDirectory: false),
            options: .atomic
        )

        return overlayHomeURL.path
    }

    static func kiroHookCommand(cliPath: String, event: String) -> String {
        "\"\(shellEscapedDoubleQuoted(cliPath))\" ipc agent-event --adapter=kiro \(event)"
    }

    private static func kiroHooksFileJSON(cliPath: String) throws -> Data {
        let hooks: [[String: Any]] = kiroHookSpecs.map { spec in
            var entry: [String: Any] = [
                "name": spec.name,
                "trigger": spec.trigger,
                "action": [
                    "type": "command",
                    "command": kiroHookCommand(cliPath: cliPath, event: spec.trigger),
                ],
                "timeout": spec.timeout,
            ]
            if let matcher = spec.matcher {
                entry["matcher"] = matcher
            }
            return entry
        }
        let document: [String: Any] = [
            "version": "v1",
            "hooks": hooks,
        ]
        return try JSONSerialization.data(
            withJSONObject: document,
            options: [.prettyPrinted, .sortedKeys]
        )
    }
}

private extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
