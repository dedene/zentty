import Foundation
import XCTest
@testable import Zentty

/// Kiro CLI launch plan: a per-pane `KIRO_HOME` overlay that symlinks the
/// user's real `~/.kiro` entries (except `hooks/`), symlinks the user's own
/// hook files into the overlay's `hooks/` directory, and writes Zentty's
/// `hooks/zentty.json` in Kiro V3 v1 hook schema.
final class KiroLaunchBootstrapTests: XCTestCase {

    private var temporaryDirectories: [URL] = []

    override func tearDownWithError() throws {
        for directory in temporaryDirectories {
            try? FileManager.default.removeItem(at: directory)
        }
        temporaryDirectories = []
        try super.tearDownWithError()
    }

    private func makeTemporaryDirectory(named name: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let resolved = directory.resolvingSymlinksInPath()
        temporaryDirectories.append(resolved)
        return resolved
    }

    private func makePlan(
        arguments: [String] = [],
        environment extraEnvironment: [String: String] = [:],
        home: URL? = nil
    ) throws -> AgentLaunchPlan {
        let runtimeDirectory = try makeTemporaryDirectory(named: "agent-launch-kiro-runtime")
        let homeDirectory = try home ?? makeTemporaryDirectory(named: "agent-launch-kiro-home")
        var environment = [
            "HOME": homeDirectory.path,
            "ZENTTY_REAL_BINARY": "/Users/test/.local/bin/kiro-cli",
            "ZENTTY_CLI_BIN": "/tmp/zentty",
        ]
        environment.merge(extraEnvironment) { _, new in new }
        let request = AgentIPCRequest(
            kind: .bootstrap,
            arguments: arguments,
            standardInput: nil,
            environment: environment,
            expectsResponse: true,
            tool: .kiro
        )
        return try AgentLaunchBootstrap.makePlan(
            request: request,
            target: AgentIPCTarget(
                windowID: WindowID("window-main"),
                worklaneID: WorklaneID("worklane-main"),
                paneID: PaneID("pane-main")
            ),
            runtimeDirectoryURL: runtimeDirectory
        )
    }

    private func hooksDocument(of plan: AgentLaunchPlan) throws -> [String: Any] {
        let overlayHome = try XCTUnwrap(plan.setEnvironment[AgentLaunchBootstrap.kiroHomeKey])
        let hooksFile = URL(fileURLWithPath: overlayHome, isDirectory: true)
            .appendingPathComponent("hooks", isDirectory: true)
            .appendingPathComponent("zentty.json", isDirectory: false)
        let data = try Data(contentsOf: hooksFile)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func test_kiro_plan_creates_overlay_home_and_writes_v1_hooks_file() throws {
        let home = try makeTemporaryDirectory(named: "kiro-user-home")
        let realKiroHome = home.appendingPathComponent(".kiro", isDirectory: true)
        let realSettings = realKiroHome.appendingPathComponent("settings", isDirectory: true)
        let realHooks = realKiroHome.appendingPathComponent("hooks", isDirectory: true)
        try FileManager.default.createDirectory(at: realSettings, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: realHooks, withIntermediateDirectories: true)
        try Data("{\"version\":\"v1\",\"hooks\":[]}".utf8)
            .write(to: realHooks.appendingPathComponent("custom.json"))

        let plan = try makePlan(arguments: ["chat", "--model", "claude-sonnet-4.6"], home: home)

        XCTAssertEqual(plan.executablePath, "/Users/test/.local/bin/kiro-cli")
        XCTAssertEqual(plan.arguments, ["chat", "--model", "claude-sonnet-4.6"])
        XCTAssertEqual(plan.setEnvironment["ZENTTY_AGENT_TOOL"], "kiro")

        let overlayHome = try XCTUnwrap(plan.setEnvironment[AgentLaunchBootstrap.kiroHomeKey])
        XCTAssertNotEqual(overlayHome, realKiroHome.path)

        // Real ~/.kiro/hooks was NOT modified.
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: realHooks.appendingPathComponent("zentty.json").path
            )
        )

        // Sibling entries like `settings/` are symlinked through to real ~/.kiro.
        let overlaySettings = URL(fileURLWithPath: overlayHome).appendingPathComponent("settings")
        XCTAssertEqual(
            URL(fileURLWithPath: try FileManager.default.destinationOfSymbolicLink(atPath: overlaySettings.path)).resolvingSymlinksInPath().path,
            realSettings.resolvingSymlinksInPath().path
        )

        // User's own hook file is symlinked into the overlay's hooks/.
        let overlayCustomHook = URL(fileURLWithPath: overlayHome)
            .appendingPathComponent("hooks")
            .appendingPathComponent("custom.json")
        XCTAssertEqual(
            URL(fileURLWithPath: try FileManager.default.destinationOfSymbolicLink(atPath: overlayCustomHook.path)).resolvingSymlinksInPath().path,
            realHooks.appendingPathComponent("custom.json").resolvingSymlinksInPath().path
        )

        // Zentty's hooks/zentty.json follows Kiro V3's v1 schema.
        let doc = try hooksDocument(of: plan)
        XCTAssertEqual(doc["version"] as? String, "v1")
        let hooks = try XCTUnwrap(doc["hooks"] as? [[String: Any]])
        let triggers = Set(hooks.compactMap { $0["trigger"] as? String })
        XCTAssertEqual(triggers, [
            "SessionStart",
            "UserPromptSubmit",
            "PreToolUse",
            "PostToolUse",
            "PermissionRequest",
            "Stop",
            "SessionEnd",
        ])

        for hook in hooks {
            let trigger = try XCTUnwrap(hook["trigger"] as? String)
            let action = try XCTUnwrap(hook["action"] as? [String: Any])
            XCTAssertEqual(action["type"] as? String, "command")
            XCTAssertEqual(
                action["command"] as? String,
                "\"/tmp/zentty\" ipc agent-event --adapter=kiro \(trigger)"
            )
            if trigger == "PreToolUse" || trigger == "PostToolUse" || trigger == "PermissionRequest" {
                XCTAssertEqual(hook["matcher"] as? String, ".*")
            } else {
                XCTAssertNil(hook["matcher"])
            }
        }
    }

    func test_kiro_plan_preserves_colliding_user_zentty_json_under_renamed_symlink() throws {
        let home = try makeTemporaryDirectory(named: "kiro-collision-home")
        let realHooks = home
            .appendingPathComponent(".kiro", isDirectory: true)
            .appendingPathComponent("hooks", isDirectory: true)
        try FileManager.default.createDirectory(at: realHooks, withIntermediateDirectories: true)
        let userCollision = realHooks.appendingPathComponent("zentty.json")
        try Data("{\"version\":\"v1\",\"hooks\":[]}".utf8).write(to: userCollision)

        let plan = try makePlan(home: home)
        let overlayHome = try XCTUnwrap(plan.setEnvironment[AgentLaunchBootstrap.kiroHomeKey])
        let renamed = URL(fileURLWithPath: overlayHome)
            .appendingPathComponent("hooks")
            .appendingPathComponent("user-zentty.json")

        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: renamed.path),
            userCollision.path
        )
    }

    func test_kiro_plan_honors_user_configured_kiro_home_as_source() throws {
        let customHome = try makeTemporaryDirectory(named: "kiro-custom-home")
        let customSessions = customHome.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: customSessions, withIntermediateDirectories: true)

        let plan = try makePlan(environment: [AgentLaunchBootstrap.kiroHomeKey: customHome.path])
        let overlayHome = try XCTUnwrap(plan.setEnvironment[AgentLaunchBootstrap.kiroHomeKey])
        let overlaySessions = URL(fileURLWithPath: overlayHome).appendingPathComponent("sessions")

        XCTAssertEqual(
            URL(fileURLWithPath: try FileManager.default.destinationOfSymbolicLink(atPath: overlaySessions.path)).resolvingSymlinksInPath().path,
            customSessions.resolvingSymlinksInPath().path
        )
    }

    func test_kiro_plan_disabled_unsets_inherited_zentty_overlay_kiro_home() throws {
        let inheritedOverlay = "/Users/test/.config/zentty/run/launch/kiro/pane-1/home"
        let plan = try makePlan(environment: [
            "ZENTTY_KIRO_HOOKS_DISABLED": "1",
            AgentLaunchBootstrap.kiroHomeKey: inheritedOverlay,
        ])

        XCTAssertNil(plan.setEnvironment[AgentLaunchBootstrap.kiroHomeKey])
        XCTAssertEqual(plan.unsetEnvironment, [AgentLaunchBootstrap.kiroHomeKey])
    }

    func test_kiro_plan_disabled_keeps_user_set_kiro_home() throws {
        let plan = try makePlan(environment: [
            "ZENTTY_KIRO_HOOKS_DISABLED": "1",
            AgentLaunchBootstrap.kiroHomeKey: "/Users/test/work-kiro",
        ])

        XCTAssertNil(plan.setEnvironment[AgentLaunchBootstrap.kiroHomeKey])
        XCTAssertTrue(plan.unsetEnvironment.isEmpty)
    }
}
