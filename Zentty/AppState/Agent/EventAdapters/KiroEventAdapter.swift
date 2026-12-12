import Foundation

// MARK: - Kiro CLI Adapter

/// Kiro CLI (V3+) standalone hook files (`$KIRO_HOME/hooks/*.json`) fire
/// PascalCase lifecycle and tool events (`SessionStart`, `UserPromptSubmit`,
/// `PreToolUse`, `PostToolUse`, `PermissionRequest`, `Stop`, `SessionEnd`)
/// with a JSON payload on stdin carrying `hook_event_name`, `session_id`
/// (`sess_<uuid>` in V3 or `<uuid>` in V2), `cwd`, and tool metadata.
///
/// Important ordering detail observed in Kiro CLI V3: on turn 1, `SessionStart`
/// and `UserPromptSubmit` fire concurrently, so `SessionStart` can arrive after
/// `UserPromptSubmit`. `SessionStart` therefore registers the session and
/// attaches PID monitoring without emitting a `.starting` lifecycle state that
/// would regress an already-`.running` pane.
extension AgentEventBridge {
    static func kiroAdapter(
        data: Data,
        defaultEventName: String? = nil,
        environment: [String: String],
        sessionStore: ClaudeHookSessionStore = ClaudeHookSessionStore()
    ) throws -> [AgentStatusPayload] {
        let json: [String: Any]
        if data.isEmpty {
            json = [:]
        } else {
            guard let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw AgentStatusPayloadError.invalidHookPayload
            }
            json = parsed
        }

        guard let hookEventName = JSONKeyAccess.firstString(in: json, keys: ["hook_event_name", "hookEventName"])
            ?? defaultEventName?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyOrNil else {
            throw AgentStatusPayloadError.invalidHookPayload
        }

        let sessionID = JSONKeyAccess.firstString(in: json, keys: ["session_id", "sessionId"])
            ?? environment["KIRO_SESSION_ID"]?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyOrNil
        let cwd = JSONKeyAccess.firstString(in: json, keys: ["cwd", "working_directory", "workingDirectory"])
        let toolName = JSONKeyAccess.firstString(in: json, keys: ["tool_name", "toolName"])
        let toolInput = (json["tool_input"] as? [String: Any]) ?? [:]
        let toolUseID = JSONKeyAccess.firstString(in: json, keys: ["tool_use_id", "toolUseId"])
        let displayName = AgentTool.kiro.displayName
        let pid = parseAgentPID(from: environment, key: "ZENTTY_KIRO_PID")

        switch hookEventName {
        case "SessionStart", "agentSpawn":
            let target = try currentTarget(from: environment)
            if let sessionID {
                try sessionStore.upsert(
                    sessionID: sessionID,
                    windowID: target.windowID,
                    worklaneID: target.worklaneID,
                    paneID: target.paneID,
                    cwd: cwd,
                    pid: pid,
                    resetsPreToolUseSlots: true
                )
            }
            guard let pid else { return [] }
            return [pidPayload(target: target, toolName: displayName, pid: pid, event: .attach, sessionID: sessionID)]

        case "UserPromptSubmit", "userPromptSubmit":
            let target = try kiroResolvedTarget(sessionID: sessionID, environment: environment, sessionStore: sessionStore)
            if let sessionID {
                try sessionStore.upsert(
                    sessionID: sessionID,
                    windowID: target.windowID,
                    worklaneID: target.worklaneID,
                    paneID: target.paneID,
                    cwd: cwd,
                    pid: pid
                )
                try sessionStore.clearInteractionContext(sessionID: sessionID)
            }
            var payloads: [AgentStatusPayload] = [
                lifecyclePayload(target: target, toolName: displayName, state: .running, sessionID: sessionID, cwd: cwd),
            ]
            if let pid {
                payloads.append(pidPayload(target: target, toolName: displayName, pid: pid, event: .attach, sessionID: sessionID))
            }
            return payloads

        case "PreToolUse", "preToolUse":
            let target = try kiroResolvedTarget(sessionID: sessionID, environment: environment, sessionStore: sessionStore)
            if kiroIsQuestionTool(toolName) {
                let message = kiroQuestionText(toolInput: toolInput) ?? "Kiro is asking a question"
                if let sessionID {
                    try sessionStore.rememberStructuredInteraction(
                        sessionID: sessionID,
                        windowID: target.windowID,
                        worklaneID: target.worklaneID,
                        paneID: target.paneID,
                        cwd: cwd,
                        pid: pid,
                        text: message,
                        kind: .question,
                        confidence: .explicit,
                        toolUseID: toolUseID,
                        toolName: toolName
                    )
                }
                return [kiroInteractionPayload(target: target, text: message, kind: .question, sessionID: sessionID, cwd: cwd)]
            }

            if let sessionID {
                try sessionStore.rememberPreToolUse(sessionID: sessionID, toolUseID: toolUseID, toolName: toolName, agentID: nil)
            }
            return [lifecyclePayload(target: target, toolName: displayName, state: .running, sessionID: sessionID, cwd: cwd)]

        case "PermissionRequest":
            let target = try kiroResolvedTarget(sessionID: sessionID, environment: environment, sessionStore: sessionStore)
            let existing = try sessionID.flatMap { try sessionStore.lookup(sessionID: $0) }
            let slots = existing?.preToolUseSlots(agentID: nil) ?? []
            let resolvedToolUseID = toolUseID
                ?? slots.first(where: { $0.toolName == toolName })?.toolUseID
                ?? slots.first?.toolUseID
            let message = kiroPermissionText(toolName: toolName, toolInput: toolInput)
            if let sessionID {
                try sessionStore.rememberStructuredInteraction(
                    sessionID: sessionID,
                    windowID: target.windowID,
                    worklaneID: target.worklaneID,
                    paneID: target.paneID,
                    cwd: cwd ?? existing?.cwd,
                    pid: pid ?? existing?.pid,
                    text: message,
                    kind: .approval,
                    confidence: .explicit,
                    toolUseID: resolvedToolUseID,
                    toolName: toolName,
                    consumedPreToolUseID: resolvedToolUseID
                )
            }
            return [kiroInteractionPayload(target: target, text: message, kind: .approval, sessionID: sessionID, cwd: cwd)]

        case "PostToolUse", "postToolUse":
            let target = try kiroResolvedTarget(sessionID: sessionID, environment: environment, sessionStore: sessionStore)
            if let sessionID {
                try sessionStore.forgetPreToolUse(sessionID: sessionID, toolUseID: toolUseID, agentID: nil)
            }
            if let sessionID,
               let existing = try sessionStore.lookup(sessionID: sessionID),
               claudeShouldKeepPendingInteraction(
                   existing: existing,
                   completedToolUseID: toolUseID,
                   completedToolName: toolName
               ) {
                return []
            }
            if let sessionID {
                try sessionStore.clearInteractionContext(sessionID: sessionID, keepsPreToolUseSlots: true)
            }
            return [lifecyclePayload(
                target: target,
                toolName: displayName,
                state: .running,
                lifecycleEvent: .toolActivity,
                sessionID: sessionID,
                cwd: cwd
            )]

        case "Stop", "stop":
            let target = try kiroResolvedTarget(sessionID: sessionID, environment: environment, sessionStore: sessionStore)
            if let sessionID {
                try sessionStore.clearInteractionContext(sessionID: sessionID)
            }
            return [lifecyclePayload(target: target, toolName: displayName, state: .idle, sessionID: sessionID, cwd: cwd)]

        case "SessionEnd":
            let current = currentTargetIfAvailable(from: environment)
            let record = try sessionStore.consume(
                sessionID: sessionID,
                fallbackWindowID: current?.windowID,
                fallbackWorklaneID: current?.worklaneID,
                fallbackPaneID: current?.paneID
            )
            if let record {
                let target = (record.windowID, record.worklaneID, record.paneID)
                return [
                    AgentStatusPayload(
                        windowID: target.0,
                        worklaneID: target.1,
                        paneID: target.2,
                        state: nil,
                        origin: .explicitHook,
                        toolName: displayName,
                        text: nil,
                        sessionID: record.sessionID,
                        artifactKind: nil,
                        artifactLabel: nil,
                        artifactURL: nil,
                        agentWorkingDirectory: cwd
                    ),
                    pidPayload(target: target, toolName: displayName, pid: nil, event: .clear, sessionID: record.sessionID),
                ]
            }
            guard let current else { return [] }
            return [
                AgentStatusPayload(
                    windowID: current.windowID,
                    worklaneID: current.worklaneID,
                    paneID: current.paneID,
                    state: nil,
                    origin: .explicitHook,
                    toolName: displayName,
                    text: nil,
                    sessionID: sessionID,
                    artifactKind: nil,
                    artifactLabel: nil,
                    artifactURL: nil,
                    agentWorkingDirectory: cwd
                ),
                pidPayload(target: current, toolName: displayName, pid: nil, event: .clear, sessionID: sessionID),
            ]

        default:
            return []
        }
    }

    // MARK: - Helpers

    private static func kiroResolvedTarget(
        sessionID: String?,
        environment: [String: String],
        sessionStore: ClaudeHookSessionStore
    ) throws -> (windowID: WindowID?, worklaneID: WorklaneID, paneID: PaneID) {
        if let sessionID, let record = try sessionStore.lookup(sessionID: sessionID) {
            return (record.windowID, record.worklaneID, record.paneID)
        }
        return try currentTarget(from: environment)
    }

    private static func kiroIsQuestionTool(_ toolName: String?) -> Bool {
        guard let normalized = toolName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return false
        }
        return normalized == "ask_user" || normalized == "ask_user_question" || normalized == "askuserquestion"
    }

    private static func kiroQuestionText(toolInput: [String: Any]) -> String? {
        if let direct = JSONKeyAccess.firstString(in: toolInput, keys: ["question", "prompt", "message", "text"]) {
            return direct
        }
        if let questions = toolInput["questions"] as? [[String: Any]] {
            for question in questions {
                if let text = JSONKeyAccess.firstString(in: question, keys: ["question", "header", "text", "prompt"]) {
                    return text
                }
            }
        }
        return nil
    }

    private static func kiroPermissionText(toolName: String?, toolInput: [String: Any]) -> String {
        let name = toolName?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyOrNil
        let detail = JSONKeyAccess.firstString(
            in: toolInput,
            keys: ["command", "cmd", "path", "file_path", "filePath", "pattern", "url", "description"]
        )
        switch (name, detail) {
        case let (name?, detail?):
            return "Kiro wants to run \(name): \(detail)"
        case let (name?, nil):
            return "Kiro wants to run \(name)"
        default:
            return "Kiro needs approval"
        }
    }

    private static func kiroInteractionPayload(
        target: (windowID: WindowID?, worklaneID: WorklaneID, paneID: PaneID),
        text: String,
        kind: PaneAgentInteractionKind,
        sessionID: String?,
        cwd: String?
    ) -> AgentStatusPayload {
        AgentStatusPayload(
            windowID: target.windowID,
            worklaneID: target.worklaneID,
            paneID: target.paneID,
            state: .needsInput,
            origin: .explicitHook,
            toolName: AgentTool.kiro.displayName,
            text: text,
            lifecycleEvent: .update,
            interactionKind: kind,
            confidence: .explicit,
            sessionID: sessionID,
            artifactKind: nil,
            artifactLabel: nil,
            artifactURL: nil,
            agentWorkingDirectory: cwd
        )
    }
}

private extension String {
    var nonEmptyOrNil: String? {
        isEmpty ? nil : self
    }
}

// MARK: - Adapter conformance

enum KiroEventAdapter: AgentEventAdapting {
    static let adapterName = "kiro"
    static let suppressesErrors = true
    static func makePayloads(
        data: Data,
        positionalArguments: [String],
        environment: [String: String]
    ) throws -> [AgentStatusPayload] {
        try AgentEventBridge.kiroAdapter(
            data: data,
            defaultEventName: positionalArguments.first,
            environment: environment
        )
    }
}
