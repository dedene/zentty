import Foundation

enum PaneGitReference: Equatable, Sendable {
    case branch(String)
    case detached(String)
}

struct PaneGitContext: Equatable, Sendable {
    var workingDirectory: String
    var repositoryRoot: String?
    var reference: PaneGitReference?

    var repoRoot: String? { repositoryRoot }

    var branchName: String? {
        guard case .branch(let branch)? = reference else {
            return nil
        }
        return WorklaneContextFormatter.trimmed(branch)
    }

    var lookupBranch: String? {
        branchName
    }

    var branchDisplayText: String {
        switch reference {
        case .branch(let branch):
            return WorklaneContextFormatter.trimmed(branch) ?? ""
        case .detached(let sha):
            let shortSHA = WorklaneContextFormatter.trimmed(sha) ?? ""
            return shortSHA.isEmpty ? "" : "\(shortSHA) (detached)"
        case nil:
            return ""
        }
    }

    var isDetached: Bool {
        if case .detached? = reference {
            return true
        }
        return false
    }
}

enum PanePresentationPhase: String, Equatable, Sendable {
    case idle
    case starting
    case running
    case needsInput
    case unresolvedStop
}

enum PaneInteractionKind: String, Equatable, Sendable {
    case approval
    case question
    case decision
    case auth
    case genericInput = "generic-input"
}

extension PaneInteractionKind {
    init?(_ kind: PaneAgentInteractionKind) {
        switch kind {
        case .none:
            return nil
        case .approval:
            self = .approval
        case .question:
            self = .question
        case .decision:
            self = .decision
        case .auth:
            self = .auth
        case .genericInput:
            self = .genericInput
        }
    }

    var defaultLabel: String {
        switch self {
        case .approval:
            return "Requires approval"
        case .question:
            return "Needs decision"
        case .decision:
            return "Needs decision"
        case .auth:
            return "Needs sign-in"
        case .genericInput:
            return "Needs input"
        }
    }

    var defaultSymbolName: String? {
        switch self {
        case .approval:
            return "checkmark.shield"
        case .question:
            return "list.bullet"
        case .decision:
            return "list.bullet"
        case .auth:
            return "key.fill"
        case .genericInput:
            return "ellipsis.circle"
        }
    }
}

struct PanePresentationState: Equatable, Sendable {
    var cwd: String?
    var repoRoot: String?
    var branch: String?
    var branchDisplayText: String?
    var lookupBranch: String?
    var branchURL: URL?
    var identityText: String?
    var contextText: String?
    var rememberedTitle: String?
    var lastActivityTitle: String?
    var sshConnectionLabel: String? = nil
    var isRemoteShell = false
    var foregroundSSHDestination: SSHDestination? = nil
    var remoteHostLabel: String? = nil
    var remotePathLabel: String? = nil
    var remoteLocationLabel: String? = nil
    var recognizedTool: AgentTool?
    var agentModel: String? = nil
    var isClaudeRemoteControlActive = false
    var runtimePhase: PanePresentationPhase = .idle
    var statusText: String?
    var pullRequest: WorklanePullRequestSummary?
    var reviewChips: [WorklaneReviewChip] = []
    /// When the PR/review data was last fetched. Drives staleness dimming and the age tooltip.
    var reviewFetchedAt: Date?
    /// True when the last review refresh failed and the shown data is preserved (stale).
    var reviewRefreshFailed = false
    var attentionArtifactLink: WorklaneArtifactLink?
    var updatedAt: Date = .distantPast
    var isWorking = false
    var isReady = false
    var isCheckBack = false
    var statusSymbolName: String?
    var interactionKind: PaneInteractionKind?
    var interactionLabel: String?
    var interactionSymbolName: String?
    var taskProgress: PaneAgentTaskProgress? = nil
    /// Live subagents under this pane's agent session; `nil` or empty hides the badge.
    var subagents: PaneAgentSubagentSummary? = nil
    /// The OSC 9;4 status this pane presents; nil whenever an agent owns it.
    var programStatus: PaneProgramStatus? = nil
    /// Owner name for `programStatus` in attention surfaces.
    var programName: String? = nil

    var hasResolvedIdentity: Bool {
        identityText != nil || contextText != nil || rememberedTitle != nil
            || sshConnectionLabel != nil || branch != nil || cwd != nil
    }

    var visibleIdentityText: String? {
        identityText ?? contextText
    }

    var hasInferredSSHConnection: Bool {
        isRemoteShell == false && WorklaneContextFormatter.trimmed(sshConnectionLabel) != nil
    }

    var hasForegroundSSHProcess: Bool {
        foregroundSSHDestination != nil
    }

    var isRemotePane: Bool {
        isRemoteShell || hasInferredSSHConnection || hasForegroundSSHProcess
    }

    var prLookupKey: String? {
        guard let repoRoot, let lookupBranch else {
            return nil
        }

        return "\(repoRoot)::\(lookupBranch)"
    }
}

struct PaneCodexTranscriptContext: Equatable, Sendable {
    var sessionID: String?
    var path: String
}

/// Per-root-session facts survive idle status hiding without altering its clocks.
struct PaneAgentMetadata: Equatable, Sendable {
    var tool: AgentTool
    var sessionID: String?
    var pid: Int32?
    var model: String?
    var transcriptPath: String?
    var isClaudeRemoteControlActive = false
    var modelWasReportedByHook = false
    var transcriptModelOffset: UInt64 = 0
    var transcriptStamp: AgentMetadataFileStamp?
    var remoteControlStamp: AgentMetadataFileStamp?
    var hasObservedLocalRemoteControlRecord = false

    mutating func refresh(isProcessAlive: (Int32) -> Bool, homeDirectory: String = NSHomeDirectory(), localRuntimeFilesAvailable: Bool = true) -> Bool {
        // SSH hooks carry remote PIDs and paths; local lookups would compare
        // them to unrelated processes and could erase valid remote metadata.
        guard localRuntimeFilesAvailable else { return true }
        if let pid, !isProcessAlive(pid) { return false }
        if !modelWasReportedByHook || tool == .codex, let transcriptPath {
            let stamp = AgentRootMetadataResolver.stamp(path: transcriptPath)
            if stamp != transcriptStamp {
                transcriptStamp = stamp
                if let current = AgentRootMetadataResolver.currentModel(tool: tool, transcriptPath: transcriptPath, afterOffset: transcriptModelOffset) {
                    model = current
                }
            }
        }
        if tool == .claudeCode, let pid, let sessionID {
            let path = AgentRootMetadataResolver.claudeSessionPath(pid: pid, homeDirectory: homeDirectory)
            let stamp = AgentRootMetadataResolver.stamp(path: path)
            if stamp != remoteControlStamp || stamp == nil {
                remoteControlStamp = stamp
                if let active = AgentRootMetadataResolver.claudeRemoteControlState(path: path, pid: pid, sessionID: sessionID) {
                    hasObservedLocalRemoteControlRecord = true
                    isClaudeRemoteControlActive = active
                } else if hasObservedLocalRemoteControlRecord {
                    isClaudeRemoteControlActive = false
                }
            }
        }
        return true
    }
}

struct PaneRawState: Equatable, Sendable {
    var metadata: TerminalMetadata?
    var shellContext: PaneShellContext?
    var paneRootPID: Int32? = nil
    var foregroundSSHDestination: SSHDestination? = nil
    var agentStatus: PaneAgentStatus?
    var agentMetadata: PaneAgentMetadata? = nil
    var foregroundAgentSnapshot: PaneForegroundAgentSnapshot? = nil
    var agentReducerState: PaneAgentReducerState = .init()
    var shellActivityState: PaneShellActivityState = .unknown
    var hasCommandHistory = false
    var lastRunCommand: String?
    var restoredRerunnableCommand: String?
    var terminalProgress: TerminalProgressReport?
    /// Status the pane's program set through OSC 9;4; shown only while no
    /// agent owns the pane.
    var programStatus: PaneProgramStatus? = nil
    var restoredAgentRestoreDraft: PaneRestoreDraft?
    var restoredAgentAutoResumePending = false
    var reviewState: WorklaneReviewState?
    var gitContext: PaneGitContext?
    var wantsReadyStatus = false
    var showsReadyStatus = false
    var checkBackReminder: PaneCheckBackReminder?
    var codexCurrentRunHasObservedActivity = false
    /// Whether the terminal title has shown a Claude Code spinner since it
    /// last stopped being a Claude Code title. Claude Code writes a static
    /// "✳ <subject>" title under a terminal multiplexer (`TMUX`, which agent
    /// teams injects, `STY` or `ZELLIJ`), so "✳" only means the turn ended
    /// once the title is known to animate.
    var claudeCodeTitleHasAnimated = false
    var codexTitleIdleSuppressionUntil: Date?
    var codexInterruptSuppressionUntil: Date?
    var codexTranscriptContext: PaneCodexTranscriptContext?
    var lastDesktopNotificationText: String?
    var lastDesktopNotificationDate: Date?

    init(
        metadata: TerminalMetadata? = nil,
        shellContext: PaneShellContext? = nil,
        paneRootPID: Int32? = nil,
        foregroundSSHDestination: SSHDestination? = nil,
        agentStatus: PaneAgentStatus? = nil,
        agentReducerState: PaneAgentReducerState = .init(),
        shellActivityState: PaneShellActivityState = .unknown,
        hasCommandHistory: Bool = false,
        lastRunCommand: String? = nil,
        restoredRerunnableCommand: String? = nil,
        terminalProgress: TerminalProgressReport? = nil,
        restoredAgentRestoreDraft: PaneRestoreDraft? = nil,
        restoredAgentAutoResumePending: Bool = false,
        reviewState: WorklaneReviewState? = nil,
        gitContext: PaneGitContext? = nil,
        wantsReadyStatus: Bool = false,
        showsReadyStatus: Bool = false,
        codexTitleIdleSuppressionUntil: Date? = nil,
        codexInterruptSuppressionUntil: Date? = nil,
        codexTranscriptContext: PaneCodexTranscriptContext? = nil,
        lastDesktopNotificationText: String? = nil,
        lastDesktopNotificationDate: Date? = nil
    ) {
        self.metadata = metadata
        self.shellContext = shellContext
        self.paneRootPID = paneRootPID
        self.foregroundSSHDestination = foregroundSSHDestination
        self.agentStatus = agentStatus
        self.agentReducerState = agentReducerState
        self.shellActivityState = shellActivityState
        self.hasCommandHistory = hasCommandHistory
        self.lastRunCommand = lastRunCommand
        self.restoredRerunnableCommand = restoredRerunnableCommand
        self.terminalProgress = terminalProgress
        self.restoredAgentRestoreDraft = restoredAgentRestoreDraft
        self.restoredAgentAutoResumePending = restoredAgentAutoResumePending
        self.reviewState = reviewState
        self.gitContext = gitContext
        self.wantsReadyStatus = wantsReadyStatus
        self.showsReadyStatus = showsReadyStatus
        self.codexCurrentRunHasObservedActivity = false
        self.codexTitleIdleSuppressionUntil = codexTitleIdleSuppressionUntil
        self.codexInterruptSuppressionUntil = codexInterruptSuppressionUntil
        self.codexTranscriptContext = codexTranscriptContext
        self.lastDesktopNotificationText = lastDesktopNotificationText
        self.lastDesktopNotificationDate = lastDesktopNotificationDate
    }

    func codexInterruptSuppressionIsActive(now: Date = Date()) -> Bool {
        guard let deadline = codexInterruptSuppressionUntil else {
            return false
        }
        return now < deadline
    }

    /// Local PIDs of the pane's agent CLI process itself, never its ancestors
    /// or children, so a server in the same process tree still shows.
    /// Remote/SSH panes carry remote PIDs and must never match local sockets.
    var agentProcessIDs: Set<Int32> {
        guard shellContext?.scope != .remote, foregroundSSHDestination == nil else {
            return []
        }
        return Set([foregroundAgentSnapshot?.agent?.pid, agentMetadata?.pid].compactMap { $0 })
    }

    mutating func reconcileForegroundAgent(_ snapshot: PaneForegroundAgentSnapshot) {
        var owner = snapshot.agent
        // Some CLIs run entirely as `node` or `python`; their hook PID still
        // establishes ownership when it belongs to the foreground job.
        let storedTool = agentMetadata?.tool ?? agentStatus?.tool
        let storedPID = agentMetadata?.pid ?? agentStatus?.trackedPID
        if owner == nil, let storedTool, let storedPID, snapshot.foregroundPIDs.contains(storedPID) {
            owner = PaneForegroundAgent(tool: storedTool, pid: storedPID, launchPIDs: [storedPID])
        }
        let previousOwner = foregroundAgentSnapshot?.agent
        let changedOwner: Bool
        if let previousOwner, let owner {
            changedOwner = previousOwner.tool != owner.tool
                || (previousOwner.launchPIDs.isDisjoint(with: owner.launchPIDs))
        } else {
            changedOwner = previousOwner != nil && owner == nil
        }
        let mismatchedStatus: Bool
        let statusHasWrongTool: Bool
        if let owner {
            mismatchedStatus = storedTool.map { owner.owns(tool: $0, pid: storedPID) != true } ?? false
            statusHasWrongTool = agentStatus.map { $0.tool != owner.tool } ?? false
        } else {
            // An unnamed foreground job (`node`, `python`, a script) is unknown
            // ownership, not an empty pane. Only a stored PID that has left the
            // foreground proves the stored agent is gone.
            mismatchedStatus = storedPID.map { !snapshot.foregroundPIDs.contains($0) } ?? false
            statusHasWrongTool = false
        }
        if changedOwner || mismatchedStatus || statusHasWrongTool {
            let matchingMetadata = agentMetadata.flatMap { metadata in
                owner?.owns(tool: metadata.tool, pid: metadata.pid) == true ? metadata : nil
            }
            retireAgentSession()
            agentMetadata = matchingMetadata
        }
        foregroundAgentSnapshot = PaneForegroundAgentSnapshot(agent: owner, foregroundPIDs: snapshot.foregroundPIDs)
    }

    mutating func retireAgentSession() {
        agentMetadata = nil
        agentStatus = nil
        agentReducerState = .init()
        wantsReadyStatus = false
        showsReadyStatus = false
        checkBackReminder = nil
        terminalProgress = nil
        codexCurrentRunHasObservedActivity = false
        codexTitleIdleSuppressionUntil = nil
        codexInterruptSuppressionUntil = nil
        codexTranscriptContext = nil
        lastDesktopNotificationText = nil
        lastDesktopNotificationDate = nil
    }

    func acceptsForegroundAgentPayload(_ payload: AgentStatusPayload) -> Bool {
        guard payload.signalKind == .lifecycle || payload.signalKind == .pid || payload.signalKind == .agentMetadata,
              let snapshot = foregroundAgentSnapshot else { return true }
        let pid = payload.agentMetadataPID ?? payload.pid
        guard let owner = snapshot.agent else {
            // No named owner: hooks without a PID (node/python-hosted agents,
            // `zentty ipc agent-signal`) are accepted. A PID outside the
            // foreground job is a late hook from an agent that already exited.
            return pid.map(snapshot.foregroundPIDs.contains) ?? true
        }
        guard let tool = AgentTool.resolve(named: payload.toolName) else { return true }
        return owner.owns(tool: tool, pid: pid)
    }

    mutating func observeAgentMetadata(_ payload: AgentStatusPayload) {
        let tool = AgentTool.resolve(named: payload.toolName)
        let sessionID = AgentInteractionClassifier.trimmed(payload.sessionID)
        if payload.clearsStatus || (payload.signalKind == .pid && payload.pidEvent == .clear) {
            if payload.origin == .explicitHook, !payload.carriesRootMetadata { return }
            if (tool == nil || tool == agentMetadata?.tool),
               (sessionID == nil || sessionID == agentMetadata?.sessionID) {
                agentMetadata = nil
            }
            return
        }
        guard payload.carriesRootMetadata, let tool else { return }
        let pid = payload.agentMetadataPID ?? (payload.signalKind == .pid ? payload.pid : nil)
        let startsSession = payload.state == .starting || (payload.signalKind == .pid && payload.pidEvent == .attach)
        let sameSession = agentMetadata?.tool == tool
            && (sessionID == nil || agentMetadata?.sessionID == sessionID)
            && (pid == nil || agentMetadata?.pid == nil || agentMetadata?.pid == pid)

        if startsSession, agentMetadata != nil, !sameSession {
            retireAgentSession()
        }

        // A late child hook or model switch cannot replace or revive a root.
        if payload.signalKind == .agentMetadata, !sameSession { return }
        if agentMetadata != nil, !sameSession, !startsSession { return }
        var metadata = sameSession ? agentMetadata! : PaneAgentMetadata(tool: tool, sessionID: sessionID, pid: pid)
        metadata.sessionID = sessionID ?? metadata.sessionID
        metadata.pid = pid ?? metadata.pid
        metadata.transcriptPath = payload.agentTranscriptPath ?? metadata.transcriptPath
        if let reportedModel = payload.agentModel {
            let model = AgentRootMetadataResolver.normalizedModel(reportedModel)
            metadata.model = model
            metadata.modelWasReportedByHook = model != nil
            // A resumed rollout can end with the old model. Only newer turns
            // may replace the explicit selection reported by this hook. An
            // explicit default/auto selection clears the old value and lets
            // a later response reveal the actual model; omission changes none.
            metadata.transcriptModelOffset = metadata.transcriptPath.flatMap { AgentRootMetadataResolver.stamp(path: $0)?.size } ?? 0
            metadata.transcriptStamp = nil
        }
        if let active = payload.isClaudeRemoteControlActive, tool == .claudeCode {
            metadata.isClaudeRemoteControlActive = active
            // The next sweep must validate the hook hint against the live record.
            metadata.remoteControlStamp = nil
        }
        agentMetadata = metadata
    }
}

struct PaneTerminalLocationSnapshot: Equatable, Sendable {
    let scope: PaneShellContextScope?
    let workingDirectory: String?
    let isBootstrapOnly: Bool
}

enum PaneTerminalLocationResolver {
    static func snapshot(
        metadata: TerminalMetadata?,
        shellContext: PaneShellContext?,
        requestWorkingDirectory: String? = nil
    ) -> PaneTerminalLocationSnapshot {
        let metadataWorkingDirectory = WorklaneContextFormatter.trimmed(
            metadata?.currentWorkingDirectory)
        let contextWorkingDirectory = WorklaneContextFormatter.trimmed(shellContext?.path)
        let bootstrapWorkingDirectory = WorklaneContextFormatter.trimmed(requestWorkingDirectory)

        let terminalWorkingDirectory: String?
        if shellContext?.scope == .local {
            terminalWorkingDirectory = localWorkingDirectory(
                metadataWorkingDirectory: metadataWorkingDirectory,
                contextWorkingDirectory: contextWorkingDirectory,
                bootstrapWorkingDirectory: bootstrapWorkingDirectory
            )
        } else {
            terminalWorkingDirectory = metadataWorkingDirectory ?? contextWorkingDirectory
        }

        if let terminalWorkingDirectory {
            return PaneTerminalLocationSnapshot(
                scope: shellContext?.scope,
                workingDirectory: terminalWorkingDirectory,
                isBootstrapOnly: false
            )
        }

        return PaneTerminalLocationSnapshot(
            scope: shellContext?.scope,
            workingDirectory: bootstrapWorkingDirectory,
            isBootstrapOnly: bootstrapWorkingDirectory != nil
        )
    }

    private static func standardizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    private static func localWorkingDirectory(
        metadataWorkingDirectory: String?,
        contextWorkingDirectory: String?,
        bootstrapWorkingDirectory: String?
    ) -> String? {
        guard let metadataWorkingDirectory else {
            return contextWorkingDirectory ?? bootstrapWorkingDirectory
        }

        guard let contextWorkingDirectory else {
            return metadataWorkingDirectory
        }

        if standardizedPath(metadataWorkingDirectory) == standardizedPath(contextWorkingDirectory) {
            return metadataWorkingDirectory
        }

        if let bootstrapWorkingDirectory,
            standardizedPath(contextWorkingDirectory) == standardizedPath(bootstrapWorkingDirectory)
        {
            return metadataWorkingDirectory
        }

        return contextWorkingDirectory
    }
}

enum PanePresentationNormalizer {
    static func normalize(
        paneTitle: String?,
        raw: PaneRawState,
        previous: PanePresentationState?,
        sessionRequestWorkingDirectory: String? = nil
    ) -> PanePresentationState {
        let cwd = resolvedWorkingDirectory(
            from: raw,
            sessionRequestWorkingDirectory: sessionRequestWorkingDirectory
        )
        let gitContext = normalizedGitContext(raw.gitContext, fallbackWorkingDirectory: cwd)
        let repoRoot = gitContext?.repoRoot
        let branchDisplayText =
            WorklaneContextFormatter.trimmed(gitContext?.branchDisplayText)
            ?? provisionalShellBranchDisplayText(from: raw.shellContext)
        let lookupBranch = gitContext?.lookupBranch
        let cwdLabel = cwd.flatMap {
            WorklaneContextFormatter.formattedWorkingDirectory($0, branch: nil)
        }
        let remoteHostLabel = raw.shellContext?.remoteHostLabel
        let remotePathLabel = raw.shellContext?.remotePathLabel
        let remoteLocationLabel = raw.shellContext?.remoteLocationLabel
        let contextText = [branchDisplayText, cwdLabel]
            .compactMap(WorklaneContextFormatter.trimmed)
            .joined(separator: " · ")
            .nilIfEmpty
        let recognizedTool: AgentTool?
        if let owner = raw.foregroundAgentSnapshot?.agent {
            recognizedTool = owner.tool
        } else {
            // With the shell itself in the foreground no agent is running, so
            // a title left behind by an exited agent must not name the pane.
            let shellOwnsForeground = raw.paneRootPID.map { raw.foregroundAgentSnapshot?.foregroundPIDs.contains($0) == true } ?? false
            recognizedTool = raw.agentStatus?.tool ?? raw.agentMetadata?.tool
                ?? (shellOwnsForeground ? nil : AgentToolRecognizer.recognize(metadata: raw.metadata))
        }
        let sshConnectionLabel = inferredSSHConnectionLabel(
            metadata: raw.metadata,
            shellContext: raw.shellContext,
            previous: previous
        )
        let latestMeaningfulTitle = meaningfulTitle(
            metadata: raw.metadata,
            fallbackTitle: paneTitle,
            recognizedTool: recognizedTool,
            sshConnectionLabel: sshConnectionLabel
        )
        let rememberedTitle: String?
        if let latestMeaningfulTitle {
            rememberedTitle = latestMeaningfulTitle
        } else if recognizedTool != nil {
            rememberedTitle = previous?.rememberedTitle
        } else {
            rememberedTitle = nil
        }
        let lastActivityTitle = latestMeaningfulTitle == nil ? previous?.lastActivityTitle : nil
        let titlePhase = codexTitlePhase(from: raw.metadata, recognizedTool: recognizedTool)
        let copilotTitleNeedsInput = copilotTitleIndicatesNeedsInput(
            metadata: raw.metadata,
            recognizedTool: recognizedTool
        )
        let codexTitleInteractionKind =
            recognizedTool == .codex
            ? TerminalMetadataChangeClassifier.codexTitleInteractionKind(
                for: raw.metadata?.title
            )
            : nil
        let runtimePhase = normalizedRuntimePhase(
            from: raw,
            recognizedTool: recognizedTool,
            titlePhase: titlePhase,
            copilotTitleNeedsInput: copilotTitleNeedsInput
        )
        let programStatus = ProgramStatusReducer.displayedProgramStatus(
            raw: raw,
            recognizedTool: recognizedTool
        )
        let agentInteractionKind: PaneAgentInteractionKind =
            copilotTitleNeedsInput
            ? .question
            : (codexTitleInteractionKind ?? raw.agentStatus?.interactionKind ?? .none)
        let codexBackgroundWait =
            recognizedTool == .codex
            && TerminalMetadataChangeClassifier.codexWaitingTitleKind(for: raw.metadata?.title)
                == .backgroundWait
        let showsReadyStatus = raw.showsReadyStatus && !codexBackgroundWait
        let codexInterruptSuppressionIsActive = raw.codexInterruptSuppressionIsActive()
        let hasObservedRunning =
            !codexInterruptSuppressionIsActive
            && (
                raw.agentStatus?.hasObservedRunning == true
                || titlePhase == .running
                || (recognizedTool == .codex && titlePhase == .idle)
                || previous?.runtimePhase == .running
            )
        let taskProgress =
            (recognizedTool == .codex
                ? TerminalMetadataChangeClassifier.codexTaskProgress(for: raw.metadata?.title)
                : nil) ?? raw.agentStatus?.taskProgress ?? programStatus?.taskProgress
        // Mutually exclusive with `isReady` below, so a mark always shows.
        let isCheckBack = raw.checkBackReminder != nil
            && runtimePhase == .idle
            && recognizedTool != nil
            && !(showsReadyStatus && incompleteTaskProgress(taskProgress) == nil)
        let statusText = programStatus?.presentedStatusText ?? visibleStatusText(
            for: runtimePhase,
            interactionKind: agentInteractionKind,
            taskProgress: taskProgress,
            hasObservedRunning: hasObservedRunning,
            showsReadyStatus: showsReadyStatus,
            isCheckBack: isCheckBack,
            suppressIdleLabel: codexBackgroundWait,
            explicitStatusText: raw.agentStatus?.text,
            notificationText: raw.lastDesktopNotificationText,
            notificationDate: raw.lastDesktopNotificationDate
        )
        let interactionKind = PaneInteractionKind(agentInteractionKind)
        let interactionLabel: String?
        let interactionSymbolName: String?
        let titleDerivedNeedsInput =
            runtimePhase == .needsInput
            && (copilotTitleNeedsInput || codexTitleInteractionKind != nil)
        if let programStatus {
            // A program has no interaction kind; its own state names the row.
            interactionLabel = runtimePhase == .needsInput ? programStatus.statusText : nil
            interactionSymbolName = programStatus.symbolName
        } else if titleDerivedNeedsInput {
            // Some terminal-title driven needs-input states arrive before the
            // hook/API state catches up, or while a stale approval status is
            // still present. Derive the visible label from the current title
            // classifier so Codex Action Required shows "Needs input".
            interactionLabel = agentInteractionKind.statusLabel
            interactionSymbolName = agentInteractionKind.symbolName
        } else {
            interactionLabel = runtimePhase == .needsInput ? raw.agentStatus?.statusLabel : nil
            interactionSymbolName =
                runtimePhase == .needsInput ? raw.agentStatus?.statusSymbolName : nil
        }
        let statusSymbolName = statusSymbolName(
            for: runtimePhase,
            statusText: statusText,
            showsReadyStatus: showsReadyStatus,
            isCheckBack: isCheckBack,
            taskProgress: taskProgress
        )
        let pullRequest = derivePullRequest(
            from: raw,
            repoRoot: repoRoot,
            lookupBranch: lookupBranch
        )
        let reviewChips = deriveReviewChips(
            reviewState: raw.reviewState,
            pullRequest: pullRequest,
            repoRoot: repoRoot,
            lookupBranch: lookupBranch
        )
        let hasReviewContext = repoRoot != nil && lookupBranch != nil
        let reviewFetchedAt = hasReviewContext ? raw.reviewState?.reviewFetchedAt : nil
        let reviewRefreshFailed = hasReviewContext ? (raw.reviewState?.reviewRefreshFailed ?? false) : false
        let terminalFallback =
            WorklaneContextFormatter.displayTerminalIdentity(
                for: raw.metadata,
                fallbackTitle: paneTitle
            ) ?? WorklaneContextFormatter.trimmed(paneTitle)
        let identityText =
            WorklaneContextFormatter.trimmed(sshConnectionLabel)
            ?? WorklaneContextFormatter.trimmed(rememberedTitle)
            ?? contextText
            ?? terminalFallback
            ?? "Shell"
        let attentionArtifactLink = deriveAttentionArtifact(from: raw.agentStatus?.artifactLink)
        let updatedAt = raw.agentStatus?.updatedAt ?? .distantPast
        let branchURL = deriveBranchURL(from: raw, repoRoot: repoRoot, lookupBranch: lookupBranch)
        let isReady =
            runtimePhase == .idle
            && showsReadyStatus
            && incompleteTaskProgress(taskProgress) == nil

        return PanePresentationState(
            cwd: cwd,
            repoRoot: repoRoot,
            branch: gitContext?.branchName,
            branchDisplayText: branchDisplayText,
            lookupBranch: lookupBranch,
            branchURL: branchURL,
            identityText: identityText,
            contextText: contextText,
            rememberedTitle: rememberedTitle,
            lastActivityTitle: lastActivityTitle,
            sshConnectionLabel: sshConnectionLabel,
            isRemoteShell: raw.shellContext?.scope == .remote,
            foregroundSSHDestination: raw.foregroundSSHDestination,
            remoteHostLabel: remoteHostLabel,
            remotePathLabel: remotePathLabel,
            remoteLocationLabel: remoteLocationLabel,
            recognizedTool: recognizedTool,
            agentModel: raw.agentMetadata?.tool == recognizedTool ? raw.agentMetadata?.model : nil,
            isClaudeRemoteControlActive: recognizedTool == .claudeCode && raw.agentMetadata?.isClaudeRemoteControlActive == true,
            runtimePhase: runtimePhase,
            statusText: statusText,
            pullRequest: pullRequest,
            reviewChips: reviewChips,
            reviewFetchedAt: reviewFetchedAt,
            reviewRefreshFailed: reviewRefreshFailed,
            attentionArtifactLink: attentionArtifactLink,
            updatedAt: updatedAt,
            isWorking: runtimePhase == .running,
            isReady: isReady,
            isCheckBack: isCheckBack,
            statusSymbolName: statusSymbolName,
            interactionKind: interactionKind,
            interactionLabel: interactionLabel,
            interactionSymbolName: interactionSymbolName,
            taskProgress: taskProgress,
            subagents: raw.agentStatus?.subagents.flatMap { $0.isEmpty ? nil : $0 },
            programStatus: programStatus,
            programName: programStatus.map { _ in
                PaneProgramStatus.programName(metadata: raw.metadata, lastRunCommand: raw.lastRunCommand)
            }
        )
    }

    private static func provisionalShellBranchDisplayText(from shellContext: PaneShellContext?)
        -> String?
    {
        guard shellContext?.scope == .local else {
            return nil
        }

        return WorklaneContextFormatter.displayBranch(shellContext?.gitBranch)
    }

    private static func inferredSSHConnectionLabel(
        metadata: TerminalMetadata?,
        shellContext: PaneShellContext?,
        previous: PanePresentationState?
    ) -> String? {
        guard shellContext?.scope != .remote else {
            return nil
        }

        if let currentLabel = WorklaneContextFormatter.sshConnectionLabel(for: metadata) {
            return currentLabel
        }

        guard WorklaneContextFormatter.isSSHProcess(metadata?.processName) else {
            return nil
        }

        return WorklaneContextFormatter.trimmed(previous?.sshConnectionLabel)
    }

    private static func resolvedWorkingDirectory(
        from raw: PaneRawState,
        sessionRequestWorkingDirectory: String?
    ) -> String? {
        PaneTerminalLocationResolver.snapshot(
            metadata: raw.metadata,
            shellContext: raw.shellContext,
            requestWorkingDirectory: sessionRequestWorkingDirectory
        ).workingDirectory
    }

    private static func normalizedGitContext(
        _ gitContext: PaneGitContext?,
        fallbackWorkingDirectory: String?
    ) -> PaneGitContext? {
        guard let gitContext else {
            guard let fallbackWorkingDirectory else {
                return nil
            }
            return PaneGitContext(
                workingDirectory: fallbackWorkingDirectory,
                repositoryRoot: nil,
                reference: nil
            )
        }

        let workingDirectory =
            WorklaneContextFormatter.trimmed(gitContext.workingDirectory)
            ?? fallbackWorkingDirectory
        guard let workingDirectory else {
            return nil
        }

        return PaneGitContext(
            workingDirectory: workingDirectory,
            repositoryRoot: WorklaneContextFormatter.trimmed(gitContext.repositoryRoot),
            reference: gitContext.reference
        )
    }

    private static func normalizedRuntimePhase(
        from raw: PaneRawState,
        recognizedTool: AgentTool?,
        titlePhase: PanePresentationPhase?,
        copilotTitleNeedsInput: Bool
    ) -> PanePresentationPhase {
        let context = PresentationReducerContext(
            raw: raw,
            recognizedTool: recognizedTool,
            titlePhase: titlePhase,
            copilotTitleNeedsInput: copilotTitleNeedsInput
        )
        return PresentationPipeline.standard.resolve(context: context)
    }

    /// Detects Copilot CLI's "Asking ..."-style terminal title, emitted
    /// while an askuserquestion-style tool is awaiting user input. Copilot's
    /// LLM generates the phrase itself (gerund form), so we accept a set of
    /// common question verbs as the first word OR the word "question"
    /// anywhere in the title.
    ///
    /// Detection uses both the explicit session tool and
    /// `metadata.processName` via the full `AgentTool.resolve(named:)`.
    /// The process-name check keeps the heuristic working before hooks
    /// arrive; the explicit session check keeps it working after process
    /// metadata falls back to the shell while the terminal title is still
    /// showing Copilot's question state.
    private static func copilotTitleIndicatesNeedsInput(
        metadata: TerminalMetadata?,
        recognizedTool: AgentTool?
    ) -> Bool {
        guard (recognizedTool == .copilot || AgentTool.resolve(named: metadata?.processName) == .copilot),
            let rawTitle = WorklaneContextFormatter.trimmed(metadata?.title)
        else {
            return false
        }
        let normalized = rawTitle.lowercased()
        let firstWord = String(normalized.prefix(while: { $0.isLetter }))
        let questionVerbs: Set<String> = [
            "asking",
            "awaiting",
            "waiting",
            "requesting",
            "prompting",
            "confirming",
            "needing",
        ]
        if questionVerbs.contains(firstWord) {
            return true
        }
        let words = normalized.split(whereSeparator: { !$0.isLetter }).map(String.init)
        return words.contains("question")
    }

    private static func codexTitlePhase(
        from metadata: TerminalMetadata?,
        recognizedTool: AgentTool?
    ) -> PanePresentationPhase? {
        if let signature = TerminalMetadataChangeClassifier.volatileAgentStatusTitleSignature(
            metadata?.title,
            recognizedTool: recognizedTool
        ) {
            switch signature.phase {
            case .running:
                return .running
            case .starting:
                return .starting
            case .needsInput:
                return .needsInput
            case .idle:
                return .idle
            }
        }

        if recognizedTool == .claudeCode,
            let signature = TerminalMetadataChangeClassifier.diagnosticAgentStatusTitleSignature(
                metadata?.title,
                recognizedTool: .claudeCode
            )
        {
            switch signature.phase {
            case .running:
                return .running
            case .starting:
                return .starting
            case .needsInput:
                return .needsInput
            case .idle:
                return .idle
            }
        }

        return nil
    }

    private static let notificationVisibilityWindow: TimeInterval = 60

    private static func completionNotificationIndicatesReady(
        _ notificationText: String?,
        recognizedTool: AgentTool? = nil
    ) -> Bool {
        guard
            let notificationText = WorklaneContextFormatter.trimmed(notificationText)?.lowercased()
        else {
            return false
        }

        if notificationText.contains("agent run complete")
            || notificationText.contains("agent ready")
            || notificationText.contains("agent turn complete")
        {
            return true
        }

        return recognizedTool == .gemini && notificationText.contains("session complete")
    }

    private static func visibleStatusText(
        for phase: PanePresentationPhase,
        interactionKind: PaneAgentInteractionKind,
        taskProgress: PaneAgentTaskProgress?,
        hasObservedRunning: Bool,
        showsReadyStatus: Bool,
        isCheckBack: Bool,
        suppressIdleLabel: Bool = false,
        explicitStatusText: String? = nil,
        notificationText: String? = nil,
        notificationDate: Date? = nil,
        now: Date = Date()
    ) -> String? {
        switch phase {
        case .idle:
            if isCheckBack { return PaneCheckBackReminder.statusText }
            if let taskProgress = incompleteTaskProgress(taskProgress) {
                return idleStatusText(taskProgress: taskProgress)
            }
            if showsReadyStatus { return "Agent ready" }
            if suppressIdleLabel { return nil }
            if hasObservedRunning { return "Idle" }
            // Show fresh notification text as informational status when no agent state is active.
            if let notificationText, let notificationDate,
                now.timeIntervalSince(notificationDate) < notificationVisibilityWindow
            {
                return notificationText
            }
            return nil
        case .starting:
            return nil
        case .running:
            return WorklaneContextFormatter.trimmed(explicitStatusText)
                ?? runningStatusText(taskProgress: taskProgress)
        case .needsInput:
            return interactionKind.statusLabel
        case .unresolvedStop:
            return "Stopped early"
        }
    }

    private static func runningStatusText(taskProgress: PaneAgentTaskProgress?) -> String {
        guard let taskProgress = incompleteTaskProgress(taskProgress) else {
            return "Running"
        }

        return "Running\(taskProgress.statusSuffix)"
    }

    private static func idleStatusText(taskProgress: PaneAgentTaskProgress) -> String {
        "Idle\(taskProgress.statusSuffix)"
    }

    private static func incompleteTaskProgress(_ taskProgress: PaneAgentTaskProgress?)
        -> PaneAgentTaskProgress?
    {
        guard let taskProgress, taskProgress.doneCount < taskProgress.totalCount else {
            return nil
        }

        return taskProgress
    }

    private static func statusSymbolName(
        for phase: PanePresentationPhase,
        statusText: String?,
        showsReadyStatus: Bool,
        isCheckBack: Bool,
        taskProgress: PaneAgentTaskProgress?
    ) -> String? {
        guard
            phase == .idle
        else {
            return nil
        }

        if isCheckBack {
            return PaneCheckBackReminder.statusSymbolName
        }

        if showsReadyStatus, incompleteTaskProgress(taskProgress) == nil {
            return "checkmark.circle.fill"
        }

        if statusText?.hasPrefix("Idle") == true {
            return "moon.fill"
        }

        return nil
    }

    private static func meaningfulTitle(
        metadata: TerminalMetadata?,
        fallbackTitle: String?,
        recognizedTool: AgentTool?,
        sshConnectionLabel: String?
    ) -> String? {
        if let sshConnectionLabel = WorklaneContextFormatter.trimmed(sshConnectionLabel) {
            return sshConnectionLabel
        }

        if WorklaneContextFormatter.isSSHProcess(metadata?.processName) {
            return nil
        }

        let candidates = [
            WorklaneContextFormatter.normalizeDisplayIdentity(metadata?.title),
            WorklaneContextFormatter.normalizeDisplayIdentity(metadata?.processName),
        ]

        for candidate in candidates {
            guard let candidate else {
                continue
            }
            let resolvedCandidate: String
            if let displaySubject =
                TerminalMetadataChangeClassifier.volatileAgentStatusDisplaySubject(
                    candidate,
                    recognizedTool: recognizedTool
                )
            {
                resolvedCandidate = displaySubject
            } else {
                guard
                    TerminalMetadataChangeClassifier.isVolatileAgentStatusTitle(
                        candidate,
                        recognizedTool: recognizedTool
                    ) == false
                else {
                    continue
                }
                resolvedCandidate = candidate
            }
            guard rawShellLabelLooksMeaningful(resolvedCandidate) else {
                continue
            }
            guard
                let displayIdentity = WorklaneContextFormatter.displayMeaningfulTerminalIdentity(
                    for: TerminalMetadata(
                        title: resolvedCandidate,
                        currentWorkingDirectory: nil,
                        processName: nil,
                        gitBranch: nil
                    )
                )
            else {
                continue
            }
            if matchesRecognizedTool(resolvedCandidate, tool: recognizedTool) {
                continue
            }
            return displayIdentity
        }

        let normalizedFallbackTitle = WorklaneContextFormatter.normalizeDisplayIdentity(
            fallbackTitle)
        if let normalizedFallbackTitle,
            rawShellLabelLooksMeaningful(normalizedFallbackTitle),
            matchesRecognizedTool(normalizedFallbackTitle, tool: recognizedTool) == false
        {
            return normalizedFallbackTitle
        }

        return nil
    }

    private static func rawShellLabelLooksMeaningful(_ value: String) -> Bool {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized.isEmpty {
            return false
        }

        let genericPaneTitles: Set<String> = [
            "shell",
            "shell pane",
            "git",
            "agent",
            "terminal",
            "pane",
            "ssh",
        ]
        return genericPaneTitles.contains(normalized) == false
    }

    private static func matchesRecognizedTool(_ value: String, tool: AgentTool?) -> Bool {
        guard let tool else {
            return false
        }

        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch tool {
        case .zentty:
            return normalized == "zentty"
        case .amp:
            return normalized == "amp"
        case .claudeCode:
            return ["claude", "claude code"].contains(normalized)
        case .codex:
            return ["codex"].contains(normalized)
        case .copilot:
            return ["copilot"].contains(normalized)
        case .cursor:
            return ["cursor"].contains(normalized)
        case .droid:
            return ["droid"].contains(normalized)
        case .gemini:
            return ["gemini", "gemini cli"].contains(normalized)
        case .kimi:
            return ["kimi", "kimi-cli", "kimi cli"].contains(normalized)
        case .openCode:
            return ["opencode", "open code"].contains(normalized)
        case .pi:
            return ["pi", "π"].contains(normalized)
        case .omp:
            return normalized == "omp"
        case .grok:
            return ["grok", "grok build", "grok-build"].contains(normalized)
        case .agy:
            return ["agy", "antigravity"].contains(normalized)
        case .hermes:
            return ["hermes", "hermes agent"].contains(normalized)
        case .vibe:
            return ["vibe", "mistral vibe", "mistral-vibe"].contains(normalized)
        case .devin:
            return ["devin"].contains(normalized)
        case .muse:
            return ["muse", "muse code", "muse-code"].contains(normalized)
        case .kiro:
            return ["kiro", "kiro-cli", "kiro cli"].contains(normalized)
        case .smallHarness:
            return ["small-harness", "small harness", "smallharness"].contains(normalized)
        case .custom(let name):
            return normalized == name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
    }

    private static func deriveBranchURL(
        from raw: PaneRawState,
        repoRoot: String?,
        lookupBranch: String?
    ) -> URL? {
        guard repoRoot != nil, lookupBranch != nil else {
            return nil
        }
        return raw.reviewState?.branchURL
    }

    private static func derivePullRequest(
        from raw: PaneRawState,
        repoRoot: String?,
        lookupBranch: String?
    ) -> WorklanePullRequestSummary? {
        guard repoRoot != nil, lookupBranch != nil else {
            return nil
        }
        return raw.reviewState?.pullRequest
    }

    private static func deriveReviewChips(
        reviewState: WorklaneReviewState?,
        pullRequest: WorklanePullRequestSummary?,
        repoRoot: String?,
        lookupBranch: String?
    ) -> [WorklaneReviewChip] {
        guard repoRoot != nil, lookupBranch != nil else {
            return []
        }

        let reviewChips = reviewState?.reviewChips ?? []
        guard reviewChips.isEmpty, let pullRequest else {
            return reviewChips
        }

        switch pullRequest.state {
        case .draft:
            return [WorklaneReviewChip(text: "Draft", style: .info)]
        case .open:
            return [WorklaneReviewChip(text: "Ready", style: .success)]
        case .merged:
            return [WorklaneReviewChip(text: "Merged", style: .success)]
        case .closed:
            return [WorklaneReviewChip(text: "Closed", style: .neutral)]
        }
    }

    private static func deriveAttentionArtifact(from artifact: WorklaneArtifactLink?)
        -> WorklaneArtifactLink?
    {
        guard artifact?.kind != .pullRequest else {
            return nil
        }

        return artifact
    }
}

struct PaneAuxiliaryState: Equatable, Sendable {
    var raw: PaneRawState
    var presentation: PanePresentationState
    /// `.temporary` for overlay-style panes that close with their command.
    var lifetime: PaneLifetime = .persistent
    /// Exit status of the last finished command; cleared when a new one is
    /// submitted. `zentty overlay list` reports it.
    var lastCommandExitCode: Int?
    /// True when the pane was surfaced automatically (e.g. a needs-input pop).
    var autoPopped = false
    /// The session runs its command directly (an overlay's, and still once
    /// the overlay is docked or re-floated), so shell integration may never
    /// report it running: close prompts ask the terminal (`needsConfirmQuit`).
    var closePromptAsksTerminal = false

    init(
        raw: PaneRawState = PaneRawState(),
        presentation: PanePresentationState = PanePresentationState()
    ) {
        self.raw = raw
        self.presentation = presentation
    }

    init(
        metadata: TerminalMetadata? = nil,
        shellContext: PaneShellContext? = nil,
        paneRootPID: Int32? = nil,
        foregroundSSHDestination: SSHDestination? = nil,
        agentStatus: PaneAgentStatus? = nil,
        agentReducerState: PaneAgentReducerState = .init(),
        terminalProgress: TerminalProgressReport? = nil,
        reviewState: WorklaneReviewState? = nil,
        gitContext: PaneGitContext? = nil,
        presentation: PanePresentationState = PanePresentationState()
    ) {
        self.raw = PaneRawState(
            metadata: metadata,
            shellContext: shellContext,
            paneRootPID: paneRootPID,
            foregroundSSHDestination: foregroundSSHDestination,
            agentStatus: agentStatus,
            agentReducerState: agentReducerState,
            terminalProgress: terminalProgress,
            reviewState: reviewState,
            gitContext: gitContext
        )
        self.presentation = presentation
    }

    var metadata: TerminalMetadata? {
        get { raw.metadata }
        set { raw.metadata = newValue }
    }

    var shellContext: PaneShellContext? {
        get { raw.shellContext }
        set { raw.shellContext = newValue }
    }

    var agentStatus: PaneAgentStatus? {
        get { raw.agentStatus }
        set { raw.agentStatus = newValue }
    }

    var agentReducerState: PaneAgentReducerState {
        get { raw.agentReducerState }
        set { raw.agentReducerState = newValue }
    }

    var shellActivityState: PaneShellActivityState {
        get { raw.shellActivityState }
        set { raw.shellActivityState = newValue }
    }

    var hasCommandHistory: Bool {
        get { raw.hasCommandHistory }
        set { raw.hasCommandHistory = newValue }
    }

    var terminalProgress: TerminalProgressReport? {
        get { raw.terminalProgress }
        set { raw.terminalProgress = newValue }
    }

    var reviewState: WorklaneReviewState? {
        get { raw.reviewState }
        set { raw.reviewState = newValue }
    }

    var gitContext: PaneGitContext? {
        get { raw.gitContext }
        set { raw.gitContext = newValue }
    }

    var isWorking: Bool {
        presentation.isWorking
    }

    var localReviewWorkingDirectory: String? {
        let terminalLocation = PaneTerminalLocationResolver.snapshot(
            metadata: raw.metadata,
            shellContext: raw.shellContext
        )
        guard terminalLocation.scope != .remote else {
            return nil
        }

        return terminalLocation.workingDirectory
    }
}

extension WorklanePaneContext {
    var presentation: PanePresentationState {
        if let auxiliaryState, auxiliaryState.presentation.hasResolvedIdentity {
            return auxiliaryState.presentation
        }

        return PanePresentationNormalizer.normalize(
            paneTitle: pane.title,
            raw: auxiliaryState?.raw ?? PaneRawState(),
            previous: auxiliaryState?.presentation,
            sessionRequestWorkingDirectory: pane.sessionRequest.inheritFromPaneID == nil
                ? pane.sessionRequest.workingDirectory
                : nil
        )
    }
}

protocol PaneGitContextResolving: Sendable {
    func resolve(for workingDirectory: String) async -> PaneGitContext
}

extension PaneGitContextResolving {
    func resolve(path: String) async -> PaneGitContext? {
        guard WorklaneContextFormatter.trimmed(path) != nil else {
            return nil
        }

        return await resolve(for: path)
    }
}

struct WorklaneGitContextResolver: PaneGitContextResolving {
    func resolve(for workingDirectory: String) async -> PaneGitContext {
        guard let workingDirectory = WorklaneContextFormatter.trimmed(workingDirectory) else {
            return PaneGitContext(
                workingDirectory: "",
                repositoryRoot: nil,
                reference: nil
            )
        }

        guard
            let rawRepositoryRoot = await gitOutput(
                ["rev-parse", "--show-toplevel"],
                currentDirectoryPath: workingDirectory
            )
        else {
            return PaneGitContext(
                workingDirectory: workingDirectory,
                repositoryRoot: nil,
                reference: nil
            )
        }

        let repositoryRoot = canonicalRepositoryRoot(rawRepositoryRoot)

        let reference: PaneGitReference?
        if let branch = await gitOutput(
            ["rev-parse", "--abbrev-ref", "HEAD"],
            currentDirectoryPath: workingDirectory
        ) {
            if branch == "HEAD" {
                reference = await gitOutput(
                    ["rev-parse", "--short=7", "HEAD"],
                    currentDirectoryPath: workingDirectory
                ).map(PaneGitReference.detached)
            } else {
                reference = .branch(branch)
            }
        } else {
            reference = nil
        }

        return PaneGitContext(
            workingDirectory: workingDirectory,
            repositoryRoot: repositoryRoot,
            reference: reference
        )
    }

    private func gitOutput(
        _ arguments: [String],
        currentDirectoryPath: String
    ) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                do {
                    let result = try SubprocessRunner.run(
                        executableURL: URL(fileURLWithPath: "/usr/bin/env"),
                        arguments: ["git"] + arguments,
                        currentDirectoryURL: URL(fileURLWithPath: currentDirectoryPath, isDirectory: true),
                        timeout: 5
                    )
                    guard result.terminationStatus == 0 else {
                        continuation.resume(returning: nil)
                        return
                    }

                    let output = String(decoding: result.stdout, as: UTF8.self)
                    continuation.resume(returning: WorklaneContextFormatter.trimmed(output))
                } catch {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    /// Shared with Agent History so stored repository roots compare equal to pane git contexts.
    private func canonicalRepositoryRoot(_ value: String) -> String {
        AgentHistoryPath.canonical(value)
    }
}

extension String {
    fileprivate var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
