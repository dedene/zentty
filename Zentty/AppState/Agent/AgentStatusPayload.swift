import Foundation

struct AgentLaunchSnapshot: Codable, Equatable, Sendable {
    var arguments: [String]
    var environment: [String: String]?

    init(arguments: [String], environment: [String: String]? = nil) {
        self.arguments = arguments
        self.environment = environment
    }
}

enum AgentStatusPayloadError: Error {
    case missingPaneID
    case missingPID
    case missingWorklaneID
    case missingState
    case invalidArguments(String)
    case invalidArtifactURL(String)
    case invalidNotificationPayload
    case invalidHookPayload
}

enum AgentSignalKind: String, Equatable, Sendable {
    case lifecycle
    /// Observational facts only; never starts, completes, or clears a run.
    case agentMetadata = "agent-metadata"
    case shellState = "shell-state"
    case pid
    case paneRootPID = "pane-root-pid"
    case paneContext = "pane-context"
}

enum AgentPIDSignalEvent: String, Equatable, Sendable {
    case attach
    case clear
}

struct AgentStatusPayload: Equatable, Sendable {
    let windowID: WindowID?
    let worklaneID: WorklaneID
    let paneID: PaneID
    let signalKind: AgentSignalKind
    let state: PaneAgentState?
    let shellActivityState: PaneShellActivityState?
    let shellCommand: String?
    let pid: Int32?
    let pidEvent: AgentPIDSignalEvent?
    let paneContext: PaneShellContext?
    let origin: AgentSignalOrigin
    let toolName: String?
    let text: String?
    let lifecycleEvent: AgentLifecycleEvent?
    let interactionKind: PaneAgentInteractionKind?
    let confidence: AgentSignalConfidence?
    let sessionID: String?
    let parentSessionID: String?
    let taskProgress: PaneAgentTaskProgress?
    /// Authoritative set of live subagents. `nil` leaves the pane's current set
    /// untouched; an empty summary clears it.
    let subagents: PaneAgentSubagentSummary?
    let artifactKind: WorklaneArtifactKind?
    let artifactLabel: String?
    let artifactURL: URL?
    let agentWorkingDirectory: String?
    var agentTranscriptPath: String?
    let agentLaunchSnapshot: AgentLaunchSnapshot?
    var agentModel: String? = nil
    var agentMetadataPID: Int32? = nil
    var isClaudeRemoteControlActive: Bool? = nil
    /// Only root hooks may attach pane metadata. Child hooks share the pane.
    var carriesRootMetadata = false
    /// Set on a root agent's `UserPromptSubmit`.
    var submitsUserPrompt = false
    /// The submitted prompt. Never encoded into `notificationUserInfo`: the
    /// IPC server hands it to `AgentTaskTitleMailbox` in-process instead.
    var userPromptText: String? = nil

    var clearsStatus: Bool {
        signalKind == .lifecycle && state == nil
    }

    var clearsPaneContext: Bool {
        signalKind == .paneContext && paneContext == nil
    }

    var notificationUserInfo: [AnyHashable: Any]? {
        var userInfo: [AnyHashable: Any] = [
            "worklaneID": worklaneID.rawValue,
            "paneID": paneID.rawValue,
            "kind": signalKind.rawValue,
            "origin": origin.rawValue,
        ]
        if let windowID {
            userInfo["windowID"] = windowID.rawValue
        }
        if let state {
            userInfo["state"] = state.rawValue
        }
        if let shellActivityState {
            userInfo["shellActivityState"] = shellActivityState.rawValue
        }
        if let shellCommand {
            userInfo["shellCommand"] = shellCommand
        }
        if let pid {
            userInfo["pid"] = NSNumber(value: pid)
        }
        if let pidEvent {
            userInfo["pidEvent"] = pidEvent.rawValue
        }
        if let paneContext {
            userInfo["paneContextScope"] = paneContext.scope.rawValue
            if let path = paneContext.path {
                userInfo["paneContextPath"] = path
            }
            if let home = paneContext.home {
                userInfo["paneContextHome"] = home
            }
            if let user = paneContext.user {
                userInfo["paneContextUser"] = user
            }
            if let host = paneContext.host {
                userInfo["paneContextHost"] = host
            }
            if let gitBranch = paneContext.gitBranch {
                userInfo["paneContextGitBranch"] = gitBranch
            }
        }
        if let toolName {
            userInfo["toolName"] = toolName
        }
        if let text {
            userInfo["text"] = text
        }
        if let lifecycleEvent {
            userInfo["lifecycleEvent"] = lifecycleEvent.rawValue
        }
        if let interactionKind {
            userInfo["interactionKind"] = interactionKind.rawValue
        }
        if let confidence {
            userInfo["confidence"] = confidence.rawValue
        }
        if let sessionID {
            userInfo["sessionID"] = sessionID
        }
        if let parentSessionID {
            userInfo["parentSessionID"] = parentSessionID
        }
        if let taskProgress {
            userInfo["taskProgressDoneCount"] = NSNumber(value: taskProgress.doneCount)
            userInfo["taskProgressTotalCount"] = NSNumber(value: taskProgress.totalCount)
            if let itemsJSON = taskProgress.itemsTransportJSON {
                userInfo["taskProgressItems"] = itemsJSON
            }
        }
        if let subagents, let json = subagents.transportJSON {
            userInfo["subagents"] = json
        }
        if let artifactKind {
            userInfo["artifactKind"] = artifactKind.rawValue
        }
        if let artifactLabel {
            userInfo["artifactLabel"] = artifactLabel
        }
        if let artifactURL {
            userInfo["artifactURL"] = artifactURL.absoluteString
        }
        if let agentWorkingDirectory {
            userInfo["agentWorkingDirectory"] = agentWorkingDirectory
        }
        if let agentTranscriptPath {
            userInfo["agentTranscriptPath"] = agentTranscriptPath
        }
        if let agentLaunchSnapshot,
           let data = try? JSONEncoder().encode(agentLaunchSnapshot),
           let json = String(data: data, encoding: .utf8) {
            userInfo["agentLaunchSnapshot"] = json
        }
        if carriesRootMetadata { userInfo["carriesRootMetadata"] = true }
        if submitsUserPrompt { userInfo["submitsUserPrompt"] = true }
        if let agentModel { userInfo["agentModel"] = agentModel }
        if let agentMetadataPID { userInfo["agentMetadataPID"] = NSNumber(value: agentMetadataPID) }
        if let isClaudeRemoteControlActive { userInfo["isClaudeRemoteControlActive"] = isClaudeRemoteControlActive }
        return userInfo
    }

    init(
        windowID: WindowID? = nil,
        worklaneID: WorklaneID,
        paneID: PaneID,
        signalKind: AgentSignalKind = .lifecycle,
        state: PaneAgentState?,
        shellActivityState: PaneShellActivityState? = nil,
        shellCommand: String? = nil,
        pid: Int32? = nil,
        pidEvent: AgentPIDSignalEvent? = nil,
        paneContext: PaneShellContext? = nil,
        origin: AgentSignalOrigin = .compatibility,
        toolName: String?,
        text: String?,
        lifecycleEvent: AgentLifecycleEvent? = nil,
        interactionKind: PaneAgentInteractionKind? = nil,
        confidence: AgentSignalConfidence? = nil,
        sessionID: String? = nil,
        parentSessionID: String? = nil,
        taskProgress: PaneAgentTaskProgress? = nil,
        subagents: PaneAgentSubagentSummary? = nil,
        artifactKind: WorklaneArtifactKind?,
        artifactLabel: String?,
        artifactURL: URL?,
        agentWorkingDirectory: String? = nil,
        agentTranscriptPath: String? = nil,
        agentLaunchSnapshot: AgentLaunchSnapshot? = nil
    ) {
        self.windowID = windowID
        self.worklaneID = worklaneID
        self.paneID = paneID
        self.signalKind = signalKind
        self.state = state
        self.shellActivityState = shellActivityState
        self.shellCommand = shellCommand
        self.pid = pid
        self.pidEvent = pidEvent
        self.paneContext = paneContext
        self.origin = origin
        self.toolName = toolName
        self.text = text
        self.lifecycleEvent = lifecycleEvent
        self.interactionKind = interactionKind
        self.confidence = confidence
        self.sessionID = sessionID
        self.parentSessionID = parentSessionID
        self.taskProgress = taskProgress
        self.subagents = subagents
        self.artifactKind = artifactKind
        self.artifactLabel = artifactLabel
        self.artifactURL = artifactURL
        self.agentWorkingDirectory = agentWorkingDirectory
        self.agentTranscriptPath = agentTranscriptPath
        self.agentLaunchSnapshot = agentLaunchSnapshot
    }

    init(userInfo: [AnyHashable: Any]) throws {
        guard
            let worklaneID = userInfo["worklaneID"] as? String,
            let paneID = userInfo["paneID"] as? String
        else {
            throw AgentStatusPayloadError.invalidNotificationPayload
        }

        let signalKind = (userInfo["kind"] as? String).flatMap(AgentSignalKind.init(rawValue:)) ?? .lifecycle
        let state = (userInfo["state"] as? String).flatMap(PaneAgentState.transportValue(_:))
        let shellActivityState = (userInfo["shellActivityState"] as? String)
            .flatMap(PaneShellActivityState.init(rawValue:))
        let shellCommand = userInfo["shellCommand"] as? String
        let pid = (userInfo["pid"] as? NSNumber)?.int32Value
        let pidEvent = (userInfo["pidEvent"] as? String).flatMap(AgentPIDSignalEvent.init(rawValue:))
        let paneContext = (userInfo["paneContextScope"] as? String)
            .flatMap(PaneShellContextScope.init(rawValue:))
            .map {
                PaneShellContext(
                    scope: $0,
                    path: userInfo["paneContextPath"] as? String,
                    home: userInfo["paneContextHome"] as? String,
                    user: userInfo["paneContextUser"] as? String,
                    host: userInfo["paneContextHost"] as? String,
                    gitBranch: userInfo["paneContextGitBranch"] as? String
                )
            }
        let artifactURL = (userInfo["artifactURL"] as? String).flatMap(URL.init(string:))
        let taskProgress = PaneAgentTaskItem.transportItems(fromJSON: userInfo["taskProgressItems"] as? String)
            .flatMap { PaneAgentTaskProgress(items: $0) }
            ?? PaneAgentTaskProgress(
                doneCount: (userInfo["taskProgressDoneCount"] as? NSNumber)?.intValue ?? 0,
                totalCount: (userInfo["taskProgressTotalCount"] as? NSNumber)?.intValue ?? 0
            )
        let agentLaunchSnapshot = (userInfo["agentLaunchSnapshot"] as? String)
            .flatMap { $0.data(using: .utf8) }
            .flatMap { try? JSONDecoder().decode(AgentLaunchSnapshot.self, from: $0) }

        self.init(
            windowID: (userInfo["windowID"] as? String).map(WindowID.init),
            worklaneID: WorklaneID(worklaneID),
            paneID: PaneID(paneID),
            signalKind: signalKind,
            state: state,
            shellActivityState: shellActivityState,
            shellCommand: shellCommand,
            pid: pid,
            pidEvent: pidEvent,
            paneContext: paneContext,
            origin: (userInfo["origin"] as? String).flatMap(AgentSignalOrigin.init(rawValue:)) ?? .compatibility,
            toolName: userInfo["toolName"] as? String,
            text: userInfo["text"] as? String,
            lifecycleEvent: (userInfo["lifecycleEvent"] as? String).flatMap(AgentLifecycleEvent.init(rawValue:)),
            interactionKind: (userInfo["interactionKind"] as? String).flatMap(PaneAgentInteractionKind.init(rawValue:)),
            confidence: (userInfo["confidence"] as? String).flatMap(AgentSignalConfidence.init(rawValue:)),
            sessionID: userInfo["sessionID"] as? String,
            parentSessionID: userInfo["parentSessionID"] as? String,
            taskProgress: taskProgress,
            subagents: PaneAgentSubagentSummary(transportJSON: userInfo["subagents"] as? String),
            artifactKind: (userInfo["artifactKind"] as? String).flatMap(WorklaneArtifactKind.init(rawValue:)),
            artifactLabel: userInfo["artifactLabel"] as? String,
            artifactURL: artifactURL,
            agentWorkingDirectory: userInfo["agentWorkingDirectory"] as? String,
            agentTranscriptPath: userInfo["agentTranscriptPath"] as? String,
            agentLaunchSnapshot: agentLaunchSnapshot
        )
        agentModel = userInfo["agentModel"] as? String
        agentMetadataPID = (userInfo["agentMetadataPID"] as? NSNumber)?.int32Value
        isClaudeRemoteControlActive = userInfo["isClaudeRemoteControlActive"] as? Bool
        carriesRootMetadata = userInfo["carriesRootMetadata"] as? Bool ?? false
        submitsUserPrompt = userInfo["submitsUserPrompt"] as? Bool ?? false
    }
}

extension AgentStatusPayload {
    /// Copy of the payload carrying an authoritative subagent snapshot.
    func with(subagents: PaneAgentSubagentSummary?) -> AgentStatusPayload {
        var copy = AgentStatusPayload(
            windowID: windowID,
            worklaneID: worklaneID,
            paneID: paneID,
            signalKind: signalKind,
            state: state,
            shellActivityState: shellActivityState,
            shellCommand: shellCommand,
            pid: pid,
            pidEvent: pidEvent,
            paneContext: paneContext,
            origin: origin,
            toolName: toolName,
            text: text,
            lifecycleEvent: lifecycleEvent,
            interactionKind: interactionKind,
            confidence: confidence,
            sessionID: sessionID,
            parentSessionID: parentSessionID,
            taskProgress: taskProgress,
            subagents: subagents,
            artifactKind: artifactKind,
            artifactLabel: artifactLabel,
            artifactURL: artifactURL,
            agentWorkingDirectory: agentWorkingDirectory,
            agentTranscriptPath: agentTranscriptPath,
            agentLaunchSnapshot: agentLaunchSnapshot
        )
        copy.agentModel = agentModel
        copy.agentMetadataPID = agentMetadataPID
        copy.isClaudeRemoteControlActive = isClaudeRemoteControlActive
        copy.carriesRootMetadata = carriesRootMetadata
        copy.submitsUserPrompt = submitsUserPrompt
        copy.userPromptText = userPromptText
        return copy
    }
}

enum AgentStatusTransport {
    static let instanceIDEnvironmentKey = "ZENTTY_INSTANCE_ID"
    private static let notificationNamePrefix = "be.zenjoy.zentty.agent-status"

    static func notificationName(instanceID: String?) -> Notification.Name {
        guard let instanceID = trimmed(instanceID) else {
            return Notification.Name(notificationNamePrefix)
        }

        return Notification.Name("\(notificationNamePrefix).\(instanceID)")
    }

    private static func trimmed(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }

        return value
    }
}

private extension PaneAgentState {
    static func transportValue(_ rawValue: String) -> PaneAgentState? {
        switch rawValue {
        case "completed", "idle":
            return .idle
        default:
            return PaneAgentState(rawValue: rawValue)
        }
    }
}
