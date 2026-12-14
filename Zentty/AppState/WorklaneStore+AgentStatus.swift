import Darwin
import Foundation
import os

private let worklaneStoreLogger = Logger(subsystem: "be.zenjoy.zentty", category: "WorklaneStore")
private let stopSignalLogger = Logger(subsystem: "be.zenjoy.zentty", category: "StopSignals")
private let codexRestartLogger = Logger(subsystem: "be.zenjoy.zentty", category: "CodexRestart")
@MainActor private var loggedUnclassifiedCodexDesktopNotifications: Set<String> = []

final class AgentSessionSweepContext {
    private let processAliveResolver: (Int32) -> Bool
    private let workingDirectoryResolver: (Int32) -> String?
    private let foregroundAgentResolver: (Int32) -> PaneForegroundAgentSnapshot?
    private var processAliveByPID: [Int32: Bool] = [:]
    private var workingDirectoryByPID: [Int32: String] = [:]
    private var missingWorkingDirectoryPIDs: Set<Int32> = []
    private var foregroundByRootPID: [Int32: PaneForegroundAgentSnapshot] = [:]
    private var unreadableForegroundRootPIDs: Set<Int32> = []

    init(
        processAliveResolver: @escaping (Int32) -> Bool = WorklaneStore.defaultIsProcessAlive(pid:),
        workingDirectoryResolver: @escaping (Int32) -> String? = ProcessCWDResolver.workingDirectory(for:),
        foregroundAgentResolver: ((Int32) -> PaneForegroundAgentSnapshot?)? = nil
    ) {
        self.processAliveResolver = processAliveResolver
        self.workingDirectoryResolver = workingDirectoryResolver
        let probe = PaneForegroundAgentProbe()
        self.foregroundAgentResolver = foregroundAgentResolver ?? probe.scan(rootPID:)
    }

    func foregroundAgent(rootPID: Int32) -> PaneForegroundAgentSnapshot? {
        if let cached = foregroundByRootPID[rootPID] { return cached }
        if unreadableForegroundRootPIDs.contains(rootPID) { return nil }
        guard let value = foregroundAgentResolver(rootPID) else {
            unreadableForegroundRootPIDs.insert(rootPID)
            return nil
        }
        foregroundByRootPID[rootPID] = value
        return value
    }

    func isProcessAlive(pid: Int32) -> Bool {
        if let cached = processAliveByPID[pid] {
            return cached
        }

        let resolved = processAliveResolver(pid)
        processAliveByPID[pid] = resolved
        return resolved
    }

    func workingDirectory(for pid: Int32) -> String? {
        if missingWorkingDirectoryPIDs.contains(pid) {
            return nil
        }
        if let cached = workingDirectoryByPID[pid] {
            return cached
        }

        guard let resolved = workingDirectoryResolver(pid) else {
            missingWorkingDirectoryPIDs.insert(pid)
            return nil
        }

        workingDirectoryByPID[pid] = resolved
        return resolved
    }
}

extension WorklaneStore {
    func handleTerminalEvent(paneID: PaneID, event: TerminalEvent) {
        guard let worklaneIndex = self.worklaneIndex(containingPane: paneID) else {
            return
        }

        var worklane = worklanes[worklaneIndex]
        let previousWorklane = worklane
        var suppressReadyAfterRecompute = false
        logCodexRestartTerminalEvent(
            stage: "terminalEvent.begin",
            paneID: paneID,
            event: event,
            auxiliaryState: worklane.auxiliaryStateByPaneID[paneID]
        )
        switch event {
        case .commandFinished(let exitCode, _):
            worklane.auxiliaryStateByPaneID[paneID]?.lastCommandExitCode = exitCode
        case .userSubmittedInput:
            worklane.auxiliaryStateByPaneID[paneID]?.lastCommandExitCode = nil
        default:
            break
        }
        switch event {
        case .shellReady:
            clearProgramStatus(.shellReady, paneID: paneID, in: &worklane)
            clearTransientAgentStateForFreshShellIfNeeded(paneID: paneID, in: &worklane)
        case .progressReport(let report):
            applyProgramStatusReport(report, paneID: paneID, in: &worklane)
            let now = currentDateProvider()
            if report.state == .remove {
                let wasBusy = worklane.auxiliaryStateByPaneID[paneID]?.terminalProgress?.state.indicatesActivity == true
                worklane.auxiliaryStateByPaneID[paneID]?.terminalProgress = nil
                // Claude Code clears its OSC 9;4 progress the moment a turn
                // ends, interrupts included, while Escape that only closes an
                // overlay (`/btw`) leaves it alone. Under a static title this
                // is the only interrupt signal; an animated title flips to
                // "✳" on its own, so it is left to the title.
                if wasBusy,
                   worklane.auxiliaryStateByPaneID[paneID]?.raw.claudeCodeTitleHasAnimated == false,
                   beginClaudeCodeInterruptGrace(paneID: paneID, in: &worklane) {
                    suppressReadyAfterRecompute = true
                }
            } else {
                let existingStatus = worklane.auxiliaryStateByPaneID[paneID]?.agentStatus
                let showsReadyStatus = worklane.auxiliaryStateByPaneID[paneID]?.raw.showsReadyStatus == true
                worklane.auxiliaryStateByPaneID[paneID, default: PaneAuxiliaryState()].terminalProgress = report
                if report.state.indicatesActivity {
                    clearCodexTitleIdleSuppression(for: paneID, in: &worklane)
                    if shouldClearReadyStatusForProgressReport(
                        existingStatus: existingStatus,
                        showsReadyStatus: showsReadyStatus
                    ) {
                        clearReadyStatusIfNeeded(for: paneID, in: &worklane)
                    }
                    promoteCodexAgentStateFromUserInput(
                        paneID: paneID,
                        allowNeedsInputResume: false,
                        allowIdleResume: !codexInterruptSuppressionIsActive(for: paneID, in: worklane, now: now),
                        now: now,
                        in: &worklane
                    )
                    resumeBlockedAgentStateIfWorkResumed(
                        paneID: paneID,
                        now: now,
                        in: &worklane
                    )
                    promoteCodexRunningIfCurrentTitleAndProgressIndicateRunning(
                        paneID: paneID,
                        now: now,
                        in: &worklane
                    )
                }
            }
        case .userSubmittedInput:
            let now = currentDateProvider()
            let allowCodexNeedsInputResume = shouldAllowCodexNeedsInputResumeFromUserSubmittedInput(
                paneID: paneID,
                now: now,
                in: worklane
            )
            worklane.auxiliaryStateByPaneID[paneID]?.raw.codexInterruptSuppressionUntil = nil
            clearProgramStatus(.userSubmittedInput, paneID: paneID, in: &worklane)
            clearCodexTitleIdleSuppression(for: paneID, in: &worklane)
            clearReadyStatusIfNeeded(for: paneID, in: &worklane)
            promoteCodexAgentStateFromUserInput(
                paneID: paneID,
                allowNeedsInputResume: allowCodexNeedsInputResume,
                allowIdleResume: !codexInterruptSuppressionIsActive(for: paneID, in: worklane, now: now),
                now: now,
                in: &worklane
            )
            resumeBlockedAgentStateFromUserInput(
                paneID: paneID,
                allowCodexNeedsInputResume: allowCodexNeedsInputResume,
                now: now,
                in: &worklane
            )
            promoteVibeAgentStateFromUserInput(
                paneID: paneID,
                now: now,
                in: &worklane
            )
        case .userEditedInput:
            // Typing alone (a letter, backspace, etc.) is not the same as
            // submitting an answer. For TUI-native agents like pi the user
            // is just composing their reply inside the app's input widget;
            // flipping "Needs decision" → "Running" on the first keystroke
            // loses the attention signal before they've actually replied.
            // Keep the lightweight UI-cleanup bookkeeping but do NOT resume
            // blocked state until the user submits.
            let now = currentDateProvider()
            clearCodexTitleIdleSuppression(for: paneID, in: &worklane)
            clearReadyStatusIfNeeded(for: paneID, in: &worklane)
            promoteCodexAgentStateFromUserInput(
                paneID: paneID,
                allowNeedsInputResume: false,
                allowIdleResume: false,
                now: now,
                in: &worklane
            )
        case .userInterrupted:
            let now = currentDateProvider()
            clearProgramStatus(.userInterrupted, paneID: paneID, in: &worklane)
            clearReadyStatusIfNeeded(for: paneID, in: &worklane)
            var auxiliaryState = worklane.auxiliaryStateByPaneID[paneID, default: PaneAuxiliaryState()]
            auxiliaryState.terminalProgress = nil
            auxiliaryState.agentReducerState = AgentStatusReconciliation.seededReducerState(
                auxiliaryState.agentReducerState,
                from: auxiliaryState.agentStatus
            )
            let didMarkKimiIdle = auxiliaryState.agentReducerState.markExplicitKimiSessionIdleFromUserInterrupt(
                now: now
            )
            let hadCodexStatus = auxiliaryState.agentStatus?.tool == .codex
            let didClearCodex = auxiliaryState.agentReducerState.clearCodexSessionsFromUserInterrupt(
                now: now
            )
            if hadCodexStatus || didClearCodex {
                auxiliaryState.raw.codexInterruptSuppressionUntil = now.addingTimeInterval(CodexToolStatusResolver.interruptSuppressionWindow)
                auxiliaryState.raw.lastDesktopNotificationText = nil
                auxiliaryState.raw.lastDesktopNotificationDate = nil
                auxiliaryState.raw.codexTranscriptContext = nil
                auxiliaryState.raw.codexCurrentRunHasObservedActivity = false
                auxiliaryState.raw.wantsReadyStatus = false
                auxiliaryState.raw.showsReadyStatus = false
                auxiliaryState.agentStatus = AgentStatusReconciliation.hydratedStatus(
                    auxiliaryState.agentReducerState.reducedStatus(),
                    existingStatus: auxiliaryState.agentStatus,
                    payloadWorkingDirectory: nil
                )
                worklane.auxiliaryStateByPaneID[paneID] = auxiliaryState
                suppressReadyAfterRecompute = true
            } else if didMarkKimiIdle {
                auxiliaryState.agentStatus = AgentStatusReconciliation.hydratedStatus(
                    auxiliaryState.agentReducerState.reducedStatus(),
                    existingStatus: auxiliaryState.agentStatus,
                    payloadWorkingDirectory: nil
                )
                worklane.auxiliaryStateByPaneID[paneID] = auxiliaryState
                suppressReadyAfterRecompute = true
            }
        case .commandFinished:
            worklane.auxiliaryStateByPaneID[paneID]?.terminalProgress = nil
            clearProgramStatus(.commandFinished, paneID: paneID, in: &worklane)
            if clearStaleCodexStateAfterShellReturnIfNeeded(
                paneID: paneID,
                metadata: worklane.auxiliaryStateByPaneID[paneID]?.metadata,
                in: &worklane
            ) {
                codexRestartLogger.notice(
                    "terminalEvent.commandFinished clearedShellReturn pane=\(paneID.rawValue, privacy: .public)"
                )
                break
            }

            let preFinishStatus = worklane.auxiliaryStateByPaneID[paneID]?.agentStatus
            if preFinishStatus?.tool == .openCode,
               preFinishStatus?.state == .idle,
               var auxiliaryState = worklane.auxiliaryStateByPaneID[paneID] {
                auxiliaryState.agentReducerState = AgentStatusReconciliation.seededReducerState(
                    auxiliaryState.agentReducerState,
                    from: auxiliaryState.agentStatus
                )
                auxiliaryState.agentReducerState.sweep(now: Date(), isProcessAlive: Self.isProcessAlive(pid:))
                auxiliaryState.agentStatus = AgentStatusReconciliation.hydratedStatus(
                    auxiliaryState.agentReducerState.reducedStatus(),
                    existingStatus: auxiliaryState.agentStatus
                )
                if auxiliaryState.agentStatus == nil {
                    auxiliaryState.terminalProgress = nil
                }
                worklane.auxiliaryStateByPaneID[paneID] = auxiliaryState
            }

            let existingStatus = worklane.auxiliaryStateByPaneID[paneID]?.agentStatus
            if let trackedPID = existingStatus?.trackedPID,
               Self.isProcessAlive(pid: trackedPID) {
                break
            }
            if shouldPromoteIdleStatusToReadyOnCommandFinished(existingStatus) {
                requestReadyStatusIfNeeded(for: paneID, in: &worklane)
                break
            }
            if shouldClearWeakCodexStatusOnCommandFinished(existingStatus) {
                clearTransientCodexState(
                    paneID: paneID,
                    in: &worklane,
                    reason: "commandFinished.weakCodex"
                )
                break
            }
            if existingStatus?.state != .idle,
               existingStatus?.state != .needsInput,
               existingStatus?.state != .starting,
               existingStatus?.state != .unresolvedStop,
               existingStatus?.source == .explicit {
                var auxiliaryState = worklane.auxiliaryStateByPaneID[paneID, default: PaneAuxiliaryState()]
                auxiliaryState.agentReducerState = AgentStatusReconciliation.seededReducerState(
                    auxiliaryState.agentReducerState,
                    from: existingStatus
                )
                auxiliaryState.agentReducerState.markUnresolvedStop(
                    sessionID: existingStatus?.sessionID,
                    now: Date()
                )
                auxiliaryState.agentStatus = auxiliaryState.agentReducerState.reducedStatus()
                worklane.auxiliaryStateByPaneID[paneID] = auxiliaryState
            }
        case .surfaceClosed, .userPasteHold, .openURL:
            return
        case .desktopNotification(let notification):
            let title = AgentInteractionClassifier.trimmed(notification.title)
            let body = AgentInteractionClassifier.trimmed(notification.body)
            let combined = [title, body].compactMap { $0 }.joined(separator: ": ")
            let notificationText: String? = combined.isEmpty ? nil : combined
            let recognizedTool = worklane.auxiliaryStateByPaneID[paneID]?.agentStatus?.tool
                ?? AgentToolRecognizer.recognize(metadata: worklane.auxiliaryStateByPaneID[paneID]?.metadata)
                ?? AgentTool.resolveKnown(named: title)
            let suppressCodexNotification = recognizedTool == .codex
                && codexInterruptSuppressionIsActive(for: paneID, in: worklane, now: currentDateProvider())

            if let notificationText, !suppressCodexNotification {
                var auxiliaryState = worklane.auxiliaryStateByPaneID[paneID, default: PaneAuxiliaryState()]
                auxiliaryState.raw.lastDesktopNotificationText = notificationText
                auxiliaryState.raw.lastDesktopNotificationDate = currentDateProvider()
                worklane.auxiliaryStateByPaneID[paneID] = auxiliaryState
                if completionNotificationIndicatesReady(notificationText, recognizedTool: recognizedTool) {
                    if recognizedTool != .codex || codexReadyPromotionAllowed(in: auxiliaryState) {
                        requestReadyStatusIfNeeded(for: paneID, in: &worklane)
                    } else {
                        stopSignalLogger.debug(
                            "desktop.ready skip=noCurrentRunEvidence pane=\(paneID.rawValue, privacy: .public)"
                        )
                    }
                }
            }

            let payload = terminalDesktopNotificationPayload(
                paneID: paneID,
                notification: notification,
                in: worklane
            )
            logCodexDesktopNotificationIfNeeded(
                paneID: paneID,
                worklane: worklane,
                recognizedTool: recognizedTool,
                notificationText: notificationText,
                interactionKind: suppressCodexNotification ? nil : payload?.interactionKind
            )

            if let payload, !suppressCodexNotification {
                var auxiliaryState = worklane.auxiliaryStateByPaneID[paneID, default: PaneAuxiliaryState()]
                if recognizedTool == .codex,
                   payload.state == .running || payload.state == .needsInput {
                    auxiliaryState.raw.codexCurrentRunHasObservedActivity = true
                }
                auxiliaryState.agentReducerState = AgentStatusReconciliation.seededReducerState(
                    auxiliaryState.agentReducerState,
                    from: auxiliaryState.agentStatus
                )
                auxiliaryState.agentReducerState.apply(payload)
                auxiliaryState.agentStatus = auxiliaryState.agentReducerState.reducedStatus()
                worklane.auxiliaryStateByPaneID[paneID] = auxiliaryState
            }
        }

        recomputePresentation(for: paneID, in: &worklane)
        if suppressReadyAfterRecompute {
            clearReadyStatusIfNeeded(for: paneID, in: &worklane)
        }
        logCodexRestartTerminalEvent(
            stage: "terminalEvent.end",
            paneID: paneID,
            event: event,
            auxiliaryState: worklane.auxiliaryStateByPaneID[paneID]
        )
        worklanes[worklaneIndex] = worklane
        let impacts = auxiliaryInvalidation(for: paneID, previousWorklane: previousWorklane, nextWorklane: worklane)
        if !impacts.isEmpty {
            notify(.auxiliaryStateUpdated(worklane.id, paneID, impacts))
        }
    }

    func applyAgentStatusPayload(_ payload: AgentStatusPayload) {
        let ownsPayloadPane = self.worklaneIndex(containingPane: payload.paneID) != nil
        if let payloadWindowID = payload.windowID, payloadWindowID != windowID, !ownsPayloadPane {
            return
        }

        stopSignalLogger.debug(
            "applyPayload pane=\(payload.paneID.rawValue, privacy: .public) kind=\(payload.signalKind.rawValue, privacy: .public) state=\(payload.state?.rawValue ?? "<nil>", privacy: .public) origin=\(payload.origin.rawValue, privacy: .public) tool=\(payload.toolName ?? "<nil>", privacy: .public) lifecycle=\(payload.lifecycleEvent?.rawValue ?? "<nil>", privacy: .public) interaction=\(payload.interactionKind?.rawValue ?? "<nil>", privacy: .public) shellActivity=\(payload.shellActivityState?.rawValue ?? "<nil>", privacy: .public) session=\(payload.sessionID ?? "<nil>", privacy: .public)"
        )

        if payload.origin == .explicitAPI,
           payload.state == .needsInput,
           AgentTool.resolve(named: payload.toolName) == .codex {
            worklaneStoreLogger.debug(
                "Codex blocked signal pane=\(payload.paneID.rawValue, privacy: .public) interaction=\(payload.interactionKind?.rawValue ?? "none", privacy: .public)"
            )
        }

        let worklaneIndex: Int
        if let exact = worklanes.firstIndex(where: { worklane in
            worklane.id == payload.worklaneID
                && worklane.containsPane(id: payload.paneID)
        }) {
            worklaneIndex = exact
        } else if let fallback = self.worklaneIndex(containingPane: payload.paneID) {
            worklaneStoreLogger.debug(
                "Agent status fallback routing payload pane=\(payload.paneID.rawValue, privacy: .public) payloadWorklane=\(payload.worklaneID.rawValue, privacy: .public) actualWorklane=\(self.worklanes[fallback].id.rawValue, privacy: .public)"
            )
            worklaneIndex = fallback
        } else {
            return
        }

        var worklane = worklanes[worklaneIndex]
        let previousWorklane = worklane
        let forceReviewRefreshOnStart = agentStartRequiresReviewRefresh(
            payload: payload,
            previousWorklane: previousWorklane,
            nextWorklane: worklane
        )

        var ownershipState = worklane.auxiliaryStateByPaneID[payload.paneID, default: PaneAuxiliaryState()]
        refreshForegroundAgent(in: &ownershipState.raw, context: foregroundAgentContext())
        if !ownershipState.raw.acceptsForegroundAgentPayload(payload) {
            // A cached probe can predate a tool switch, and dropping a payload is
            // silent. Pay for one fresh scan rather than lose a new agent's start.
            refreshForegroundAgent(in: &ownershipState.raw, context: foregroundAgentContext(forcingRefresh: true))
        }
        worklane.auxiliaryStateByPaneID[payload.paneID] = ownershipState
        guard ownershipState.raw.acceptsForegroundAgentPayload(payload) else {
            recomputePresentation(for: payload.paneID, in: &worklane)
            worklanes[worklaneIndex] = worklane
            let impacts = auxiliaryInvalidation(for: payload.paneID, previousWorklane: previousWorklane, nextWorklane: worklane)
            if !impacts.isEmpty { notify(.auxiliaryStateUpdated(worklane.id, payload.paneID, impacts)) }
            return
        }

        worklane.auxiliaryStateByPaneID[payload.paneID, default: PaneAuxiliaryState()].raw.observeAgentMetadata(payload)
        if payload.signalKind == .agentMetadata {
            recomputePresentation(for: payload.paneID, in: &worklane)
            worklanes[worklaneIndex] = worklane
            let impacts = auxiliaryInvalidation(for: payload.paneID, previousWorklane: previousWorklane, nextWorklane: worklane)
            if !impacts.isEmpty {
                notify(.auxiliaryStateUpdated(worklane.id, payload.paneID, impacts))
            }
            return
        }

        if payload.clearsStatus {
            var auxiliaryState = worklane.auxiliaryStateByPaneID[payload.paneID, default: PaneAuxiliaryState()]
            auxiliaryState.agentReducerState = AgentStatusReconciliation.seededReducerState(auxiliaryState.agentReducerState, from: auxiliaryState.agentStatus)
            auxiliaryState.agentReducerState.apply(payload)
            auxiliaryState.agentStatus = auxiliaryState.agentReducerState.reducedStatus()
            auxiliaryState.raw.wantsReadyStatus = false
            auxiliaryState.raw.showsReadyStatus = false
            auxiliaryState.terminalProgress = nil
            worklane.auxiliaryStateByPaneID[payload.paneID] = auxiliaryState
            cancelPendingReadyStatus(for: payload.paneID)
            recomputePresentation(for: payload.paneID, in: &worklane)
            worklanes[worklaneIndex] = worklane
            let impacts = auxiliaryInvalidation(for: payload.paneID, previousWorklane: previousWorklane, nextWorklane: worklane)
            if !impacts.isEmpty {
                notify(.auxiliaryStateUpdated(worklane.id, payload.paneID, impacts))
            }
            return
        }

        if payload.clearsPaneContext {
            worklane.auxiliaryStateByPaneID[payload.paneID]?.shellContext = nil
            invalidateGitContextIfNeeded(for: payload.paneID, in: &worklane)
            recomputePresentation(for: payload.paneID, in: &worklane)
            worklanes[worklaneIndex] = worklane
            refreshLastFocusedLocalWorkingDirectoryIfNeeded(worklane: worklane, paneID: payload.paneID)
            let impacts = auxiliaryInvalidation(for: payload.paneID, previousWorklane: previousWorklane, nextWorklane: worklane)
            if !impacts.isEmpty {
                notify(.auxiliaryStateUpdated(worklane.id, payload.paneID, impacts))
            }
            if auxiliaryUpdateRequiresGitContextRefresh(for: payload.paneID, previousWorklane: previousWorklane, nextWorklane: worklane) {
                refreshGitContextIfNeeded(for: PaneReference(worklaneID: worklane.id, paneID: payload.paneID))
            }
            return
        }

        if payload.signalKind == .paneRootPID {
            guard let pidEvent = payload.pidEvent else {
                return
            }

            switch pidEvent {
            case .attach:
                guard let pid = payload.pid, pid > 0 else {
                    return
                }
                worklane.auxiliaryStateByPaneID[payload.paneID, default: PaneAuxiliaryState()].raw.paneRootPID = pid
            case .clear:
                worklane.auxiliaryStateByPaneID[payload.paneID]?.raw.paneRootPID = nil
            }

            worklanes[worklaneIndex] = worklane
            let impacts = auxiliaryInvalidation(for: payload.paneID, previousWorklane: previousWorklane, nextWorklane: worklane)
            if !impacts.isEmpty {
                notify(.auxiliaryStateUpdated(worklane.id, payload.paneID, impacts))
            }
            return
        }

        let existingStatus = worklane.auxiliaryStateByPaneID[payload.paneID]?.agentStatus
        let tool = AgentTool.resolve(named: payload.toolName)
            ?? existingStatus?.tool
            ?? AgentToolRecognizer.recognize(metadata: worklane.auxiliaryStateByPaneID[payload.paneID]?.metadata)
        logCodexRestartPayload(
            stage: "payload.begin",
            payload: payload,
            resolvedTool: tool,
            auxiliaryState: worklane.auxiliaryStateByPaneID[payload.paneID]
        )
        if shouldClearReadyStatusForSupersededTool(
            existingStatus: existingStatus,
            incomingTool: tool,
            payload: payload
        ) {
            clearReadyStatusIfNeeded(for: payload.paneID, in: &worklane)
        }
        if codexResolver.shouldClearTitleIdleSuppression(
            existingStatus: existingStatus,
            incomingTool: tool,
            payload: payload
        ) {
            clearCodexTitleIdleSuppression(for: payload.paneID, in: &worklane)
        }
        var auxiliaryState = worklane.auxiliaryStateByPaneID[payload.paneID, default: PaneAuxiliaryState()]
        codexResolver.updateTranscriptContext(payload: payload, tool: tool, aux: &auxiliaryState)
        if codexResolver.shouldSuppressTurnCompleteForCurrentNeedsInputTitle(
            payload: payload,
            tool: tool,
            aux: auxiliaryState
        ) {
            logCodexRestartPayload(
                stage: "payload.skip.currentNeedsInputTitle",
                payload: payload,
                resolvedTool: tool,
                auxiliaryState: auxiliaryState
            )
            stopSignalLogger.debug(
                "codex.turnComplete skip=currentNeedsInputTitle pane=\(payload.paneID.rawValue, privacy: .public)"
            )
            // Only the status change is suppressed; the transcript path still
            // feeds question enrichment. Another session's path would fail
            // that enrichment's session guard, so it is not kept.
            let payloadSessionID = WorklaneContextFormatter.trimmed(payload.sessionID)
            if payloadSessionID == nil
                || payloadSessionID == WorklaneContextFormatter.trimmed(existingStatus?.sessionID) {
                worklane.auxiliaryStateByPaneID[payload.paneID] = auxiliaryState
                recomputePresentation(for: payload.paneID, in: &worklane)
                worklanes[worklaneIndex] = worklane
                let impacts = auxiliaryInvalidation(for: payload.paneID, previousWorklane: previousWorklane, nextWorklane: worklane)
                if !impacts.isEmpty {
                    notify(.auxiliaryStateUpdated(worklane.id, payload.paneID, impacts))
                }
                scheduleCodexQuestionEnrichmentIfPossible(
                    worklaneID: worklane.id,
                    paneID: payload.paneID,
                    auxiliaryState: auxiliaryState
                )
            }
            return
        }
        if codexResolver.shouldSuppressPayloadDuringInterrupt(payload: payload, tool: tool, aux: auxiliaryState) {
            logCodexRestartPayload(
                stage: "payload.skip.interruptSuppression",
                payload: payload,
                resolvedTool: tool,
                auxiliaryState: auxiliaryState
            )
            auxiliaryState.agentReducerState.clearCodexSessionsFromUserInterrupt()
            if auxiliaryState.agentStatus?.tool == .codex {
                auxiliaryState.agentStatus = nil
            }
            auxiliaryState.terminalProgress = nil
            auxiliaryState.raw.wantsReadyStatus = false
            auxiliaryState.raw.showsReadyStatus = false
            if payload.lifecycleEvent == .interrupt {
                // Ctrl-C opened the window. Codex's hook for the same stop
                // holds it past the handlers' cap, as when the hook comes first.
                auxiliaryState.raw.codexInterruptSuppressionUntil = currentDateProvider()
                    .addingTimeInterval(CodexToolStatusResolver.interruptHookSuppressionWindow)
            }
            worklane.auxiliaryStateByPaneID[payload.paneID] = auxiliaryState
            recomputePresentation(for: payload.paneID, in: &worklane)
            worklanes[worklaneIndex] = worklane
            let impacts = auxiliaryInvalidation(for: payload.paneID, previousWorklane: previousWorklane, nextWorklane: worklane)
            if !impacts.isEmpty {
                notify(.auxiliaryStateUpdated(worklane.id, payload.paneID, impacts))
            }
            return
        }
        if codexResolver.shouldClearInterruptSuppression(payload: payload, tool: tool) {
            codexRestartLogger.notice(
                "payload.clearSuppression pane=\(payload.paneID.rawValue, privacy: .public) state=\(payload.state?.rawValue ?? "<nil>", privacy: .public) origin=\(payload.origin.rawValue, privacy: .public) lifecycle=\(payload.lifecycleEvent?.rawValue ?? "<nil>", privacy: .public)"
            )
            auxiliaryState.raw.codexInterruptSuppressionUntil = nil
        }
        auxiliaryState.agentReducerState = AgentStatusReconciliation.seededReducerState(auxiliaryState.agentReducerState, from: existingStatus)

        switch payload.signalKind {
        case .lifecycle:
            guard payload.state != nil, let tool else {
                if forceReviewRefreshOnStart {
                    notify(.auxiliaryStateUpdated(worklane.id, payload.paneID, [.reviewRefresh]))
                }
                return
            }
            if tool == .codex,
               payload.state == .running || payload.state == .needsInput {
                auxiliaryState.raw.codexCurrentRunHasObservedActivity = true
            }
            let museIdleHeld = Self.museIdleIsHeldByBusyTitle(payload, tool: tool, auxiliaryState: auxiliaryState)
            if museIdleHeld {
                stopSignalLogger.debug(
                    "payload.museIdleHeld pane=\(payload.paneID.rawValue, privacy: .public) title=\(auxiliaryState.metadata?.title ?? "<nil>", privacy: .public) => running"
                )
            }
            auxiliaryState.agentReducerState.apply(
                AgentStatusPayload(
                    windowID: payload.windowID ?? windowID,
                    worklaneID: payload.worklaneID,
                    paneID: payload.paneID,
                    signalKind: payload.signalKind,
                    state: museIdleHeld ? .running : payload.state,
                    shellActivityState: payload.shellActivityState,
                    pid: payload.pid,
                    pidEvent: payload.pidEvent,
                    paneContext: payload.paneContext,
                    origin: payload.origin,
                    toolName: tool.displayName,
                    text: payload.text,
                    lifecycleEvent: payload.lifecycleEvent,
                    interactionKind: payload.interactionKind,
                    interactionPromptID: payload.interactionPromptID,
                    confidence: payload.confidence,
                    sessionID: payload.sessionID,
                    parentSessionID: payload.parentSessionID,
                    taskProgress: payload.taskProgress,
                    subagents: payload.subagents,
                    artifactKind: payload.artifactKind,
                    artifactLabel: payload.artifactLabel,
                    artifactURL: payload.artifactURL,
                    agentWorkingDirectory: payload.agentWorkingDirectory,
                    agentTranscriptPath: payload.agentTranscriptPath,
                    agentLaunchSnapshot: payload.agentLaunchSnapshot
                )
            )
            auxiliaryState.agentStatus = AgentStatusReconciliation.hydratedStatus(
                auxiliaryState.agentReducerState.reducedStatus(),
                existingStatus: existingStatus,
                payloadWorkingDirectory: payload.agentWorkingDirectory
            )
            worklane.auxiliaryStateByPaneID[payload.paneID] = auxiliaryState
            reconcileReadyStatus(
                existingStatus: existingStatus,
                payload: payload,
                paneID: payload.paneID,
                in: &worklane
            )
        case .shellState:
            guard let shellActivityState = payload.shellActivityState else {
                return
            }

            // Ignore internal `_zentty_*` bootstrap / DEBUG-trap noise so it
            // neither shows as live activity nor sticky-marks session history.
            if shellActivityState == .commandRunning,
               !Self.shouldRecordShellCommandHistory(payload) {
                return
            }

            // Pane-level state: always persisted, independent of agent status.
            auxiliaryState.shellActivityState = shellActivityState
            switch shellActivityState {
            case .promptIdle:
                auxiliaryState.raw.programStatus = auxiliaryState.raw.programStatus?.surviving(.commandFinished)
            case .commandRunning:
                auxiliaryState.raw.programStatus = auxiliaryState.raw.programStatus?.surviving(.commandStarted)
            case .unknown:
                break
            }
            if shellActivityState == .commandRunning {
                auxiliaryState.hasCommandHistory = true
                auxiliaryState.raw.lastRunCommand = Self.trimmedShellCommand(payload.shellCommand)
                auxiliaryState.raw.restoredRerunnableCommand = nil
                auxiliaryState.presentation.lastActivityTitle = nil
                if let restoredDraft = auxiliaryState.raw.restoredAgentRestoreDraft {
                    if auxiliaryState.raw.restoredAgentAutoResumePending {
                        auxiliaryState.raw.restoredAgentAutoResumePending = false
                    } else if Self.shouldClearRestoredAgentRestoreDraftOnCommandRunning(
                        restoredDraft: restoredDraft,
                        payload: payload,
                        pane: worklane.pane(id: payload.paneID),
                        auxiliaryState: auxiliaryState
                    ) {
                        auxiliaryState.raw.restoredAgentRestoreDraft = nil
                        auxiliaryState.raw.restoredAgentAutoResumePending = false
                    } else {
                        auxiliaryState.raw.restoredAgentAutoResumePending = false
                    }
                } else {
                    auxiliaryState.raw.restoredAgentAutoResumePending = false
                }
            }

            if shouldClearAmpStatusForNonAgentCommand(existingStatus, payload: payload) {
                auxiliaryState.agentStatus = nil
                auxiliaryState.agentReducerState = PaneAgentReducerState()
                auxiliaryState.terminalProgress = nil
                auxiliaryState.raw.wantsReadyStatus = false
                auxiliaryState.raw.showsReadyStatus = false
                worklane.auxiliaryStateByPaneID[payload.paneID] = auxiliaryState
                cancelPendingReadyStatus(for: payload.paneID)
                recomputePresentation(for: payload.paneID, in: &worklane)
                worklanes[worklaneIndex] = worklane
                let impacts = auxiliaryInvalidation(for: payload.paneID, previousWorklane: previousWorklane, nextWorklane: worklane)
                if !impacts.isEmpty {
                    notify(.auxiliaryStateUpdated(worklane.id, payload.paneID, impacts))
                }
                return
            }

            if var existingStatus {
                existingStatus.shellActivityState = shellActivityState
                existingStatus.updatedAt = Date()

                if shouldClearCodexStatusFromShellPrompt(existingStatus) {
                    switch shellActivityState {
                    case .commandRunning:
                        break
                    case .promptIdle:
                        auxiliaryState.terminalProgress = nil
                        auxiliaryState.agentStatus = nil
                        // The sweep trusts the reducer, so a weak session left
                        // here would write this status straight back.
                        auxiliaryState.agentReducerState.clearWeakCodexSessions()
                        if existingStatus.tool == .codex {
                            auxiliaryState.raw.codexCurrentRunHasObservedActivity = false
                        }
                        worklane.auxiliaryStateByPaneID[payload.paneID] = auxiliaryState
                        recomputePresentation(for: payload.paneID, in: &worklane)
                        worklanes[worklaneIndex] = worklane
                        let impacts = auxiliaryInvalidation(for: payload.paneID, previousWorklane: previousWorklane, nextWorklane: worklane)
                        if !impacts.isEmpty {
                            notify(.auxiliaryStateUpdated(worklane.id, payload.paneID, impacts))
                        }
                        return
                    case .unknown:
                        break
                    }
                }

                auxiliaryState.agentStatus = existingStatus
                auxiliaryState.agentReducerState.apply(payload)
                auxiliaryState.agentStatus = AgentStatusReconciliation.hydratedStatus(
                    auxiliaryState.agentReducerState.reducedStatus() ?? existingStatus,
                    existingStatus: existingStatus,
                    payloadWorkingDirectory: payload.agentWorkingDirectory
                )
            }

            worklane.auxiliaryStateByPaneID[payload.paneID] = auxiliaryState
            reconcileReadyStatus(
                existingStatus: existingStatus,
                payload: payload,
                paneID: payload.paneID,
                in: &worklane
            )
        case .pid:
            guard let pidEvent = payload.pidEvent else {
                return
            }

            switch pidEvent {
            case .attach:
                guard let tool, let pid = payload.pid else {
                    return
                }
                auxiliaryState.agentReducerState.apply(
                    AgentStatusPayload(
                        windowID: payload.windowID ?? windowID,
                        worklaneID: payload.worklaneID,
                        paneID: payload.paneID,
                        signalKind: .pid,
                        state: nil,
                        pid: pid,
                        pidEvent: .attach,
                        origin: payload.origin,
                        toolName: tool.displayName,
                        text: nil,
                        confidence: payload.confidence,
                        sessionID: payload.sessionID,
                        parentSessionID: payload.parentSessionID,
                        artifactKind: nil,
                        artifactLabel: nil,
                        artifactURL: nil,
                        agentWorkingDirectory: payload.agentWorkingDirectory,
                        agentTranscriptPath: payload.agentTranscriptPath,
                        agentLaunchSnapshot: payload.agentLaunchSnapshot
                    )
                )
                var status = AgentStatusReconciliation.hydratedStatus(
                    auxiliaryState.agentReducerState.reducedStatus(),
                    existingStatus: existingStatus,
                    payloadWorkingDirectory: payload.agentWorkingDirectory
                )
                if status?.workingDirectory == nil,
                   let processCwd = ProcessCWDResolver.workingDirectory(for: pid),
                   WorklaneContextFormatter.trimmed(processCwd) != nil {
                    status?.workingDirectory = processCwd
                }
                if existingStatus?.trackedPID != pid {
                    auxiliaryState.presentation.rememberedTitle = nil
                }
                auxiliaryState.agentStatus = status
                worklane.auxiliaryStateByPaneID[payload.paneID] = auxiliaryState
                reconcileReadyStatus(
                    existingStatus: existingStatus,
                    payload: payload,
                    paneID: payload.paneID,
                    in: &worklane
                )
            case .clear:
                guard existingStatus != nil else {
                    return
                }
                auxiliaryState.agentReducerState.apply(payload)
                auxiliaryState.agentStatus = AgentStatusReconciliation.hydratedStatus(
                    auxiliaryState.agentReducerState.reducedStatus(),
                    existingStatus: existingStatus,
                    payloadWorkingDirectory: payload.agentWorkingDirectory
                )
                worklane.auxiliaryStateByPaneID[payload.paneID] = auxiliaryState
                reconcileReadyStatus(
                    existingStatus: existingStatus,
                    payload: payload,
                    paneID: payload.paneID,
                    in: &worklane
                )
            }
        case .agentMetadata, .paneRootPID:
            break
        case .paneContext:
            guard let paneContext = payload.paneContext else {
                return
            }

            let previousAuxiliaryState = worklane.auxiliaryStateByPaneID[payload.paneID]
            let requestWorkingDirectory = nonInheritedSessionWorkingDirectory(for: payload.paneID, in: worklane)
            worklane.auxiliaryStateByPaneID[payload.paneID, default: PaneAuxiliaryState()].shellContext = paneContext
            if paneContextChangesBranchContext(
                previous: previousAuxiliaryState,
                next: paneContext,
                metadata: worklane.auxiliaryStateByPaneID[payload.paneID]?.metadata,
                requestWorkingDirectory: requestWorkingDirectory
            ) {
                clearBranchDerivedState(for: payload.paneID, in: &worklane)
                worklane.auxiliaryStateByPaneID[payload.paneID]?.gitContext = nil
                invalidateCachedGitContext(path: PaneTerminalLocationResolver.snapshot(
                    metadata: worklane.auxiliaryStateByPaneID[payload.paneID]?.metadata,
                    shellContext: paneContext,
                    requestWorkingDirectory: requestWorkingDirectory
                ).workingDirectory)
            } else {
                invalidateGitContextIfNeeded(for: payload.paneID, in: &worklane)
            }
        }

        if tool == .codex,
           payload.signalKind == .lifecycle,
           payload.lifecycleEvent == .interrupt,
           var auxiliaryState = worklane.auxiliaryStateByPaneID[payload.paneID] {
            // Codex keeps drawing the stopped turn's title until every
            // `Interrupt` handler is done. Ignore those frames with the window
            // Ctrl-C uses, held past the handlers' cap, so none of them
            // revives the turn or asks for "Agent ready".
            auxiliaryState.raw.codexInterruptSuppressionUntil = currentDateProvider()
                .addingTimeInterval(CodexToolStatusResolver.interruptHookSuppressionWindow)
            auxiliaryState.raw.lastDesktopNotificationText = nil
            auxiliaryState.raw.lastDesktopNotificationDate = nil
            auxiliaryState.raw.codexCurrentRunHasObservedActivity = false
            worklane.auxiliaryStateByPaneID[payload.paneID] = auxiliaryState
        }

        promoteCodexRunningIfCurrentTitleIndicatesRunning(
            paneID: payload.paneID,
            in: &worklane
        )

        recomputePresentation(for: payload.paneID, in: &worklane)
        if payload.signalKind == .lifecycle, payload.lifecycleEvent == .interrupt {
            // Roll back the "Agent ready" the idle transition requested.
            clearReadyStatusIfNeeded(for: payload.paneID, in: &worklane)
        }
        let forceGitContextRefreshOnCompletion = agentCompletionRequiresGitContextRefresh(
            previousWorklane: previousWorklane,
            nextWorklane: worklane,
            paneID: payload.paneID
        )
        worklanes[worklaneIndex] = worklane
        logCodexRestartPayload(
            stage: "payload.end",
            payload: payload,
            resolvedTool: tool,
            auxiliaryState: worklanes[worklaneIndex].auxiliaryStateByPaneID[payload.paneID]
        )
        refreshLastFocusedLocalWorkingDirectoryIfNeeded(worklane: worklane, paneID: payload.paneID)
        var impacts = auxiliaryInvalidation(for: payload.paneID, previousWorklane: previousWorklane, nextWorklane: worklane)
        if forceReviewRefreshOnStart {
            impacts.insert(.reviewRefresh)
        }
        if !impacts.isEmpty {
            notify(.auxiliaryStateUpdated(worklane.id, payload.paneID, impacts))
        }
        if let auxiliaryState = worklanes[worklaneIndex].auxiliaryStateByPaneID[payload.paneID] {
            scheduleCodexQuestionEnrichmentIfPossible(
                worklaneID: worklane.id,
                paneID: payload.paneID,
                auxiliaryState: auxiliaryState
            )
        }
        if auxiliaryUpdateRequiresGitContextRefresh(for: payload.paneID, previousWorklane: previousWorklane, nextWorklane: worklane) {
            refreshGitContextIfNeeded(for: PaneReference(worklaneID: worklane.id, paneID: payload.paneID))
        } else if forceGitContextRefreshOnCompletion {
            refreshGitContextIfNeeded(
                for: PaneReference(worklaneID: worklane.id, paneID: payload.paneID),
                forceReload: true
            )
        }
    }

    private func paneContextChangesBranchContext(
        previous: PaneAuxiliaryState?,
        next: PaneShellContext,
        metadata: TerminalMetadata?,
        requestWorkingDirectory: String?
    ) -> Bool {
        let previousScope = previous?.shellContext?.scope
        if previousScope != next.scope {
            return true
        }

        guard next.scope == .local else {
            return false
        }

        let previousWorkingDirectory = PaneTerminalLocationResolver.snapshot(
            metadata: previous?.metadata,
            shellContext: previous?.shellContext,
            requestWorkingDirectory: requestWorkingDirectory
        ).workingDirectory
        let nextWorkingDirectory = PaneTerminalLocationResolver.snapshot(
            metadata: metadata,
            shellContext: next,
            requestWorkingDirectory: requestWorkingDirectory
        ).workingDirectory
        if previousWorkingDirectory != nextWorkingDirectory {
            return true
        }

        let previousBranchDisplay = WorklaneContextFormatter.trimmed(previous?.presentation.branchDisplayText)
        let nextBranchDisplay = WorklaneContextFormatter.displayBranch(next.gitBranch)
        return previousBranchDisplay != nextBranchDisplay
    }

    private func agentStartRequiresReviewRefresh(
        payload: AgentStatusPayload,
        previousWorklane: WorklaneState,
        nextWorklane: WorklaneState
    ) -> Bool {
        guard payload.signalKind == .lifecycle,
              payload.state == .starting
        else {
            return false
        }

        return hasReviewLookupContext(previousWorklane.auxiliaryStateByPaneID[payload.paneID])
            || hasReviewLookupContext(nextWorklane.auxiliaryStateByPaneID[payload.paneID])
    }

    private func hasReviewLookupContext(_ auxiliaryState: PaneAuxiliaryState?) -> Bool {
        if auxiliaryState?.presentation.prLookupKey != nil {
            return true
        }

        guard let gitContext = auxiliaryState?.gitContext else {
            return false
        }

        return gitContext.repoRoot != nil && gitContext.lookupBranch != nil
    }

    private func logCodexRestartTerminalEvent(
        stage: String,
        paneID: PaneID,
        event: TerminalEvent,
        auxiliaryState: PaneAuxiliaryState?
    ) {
        guard shouldLogCodexRestartDiagnostics(auxiliaryState: auxiliaryState, event: event) else {
            return
        }

        codexRestartLogger.notice(
            "\(stage, privacy: .public) pane=\(paneID.rawValue, privacy: .public) event=\(Self.codexRestartEventDescription(event), privacy: .public) title=\(auxiliaryState?.metadata?.title ?? "<nil>", privacy: .private) process=\(auxiliaryState?.metadata?.processName ?? "<nil>", privacy: .public) status=\(Self.codexRestartStatusDescription(auxiliaryState?.agentStatus), privacy: .public) sessions=\(auxiliaryState?.agentReducerState.sessionsByID.count ?? -1, privacy: .public) suppression=\(Self.codexRestartSuppressionDescription(auxiliaryState?.raw), privacy: .public)"
        )
    }

    private func logCodexRestartPayload(
        stage: String,
        payload: AgentStatusPayload,
        resolvedTool: AgentTool?,
        auxiliaryState: PaneAuxiliaryState?
    ) {
        guard resolvedTool == .codex
            || auxiliaryState?.agentStatus?.tool == .codex
            || auxiliaryState?.raw.codexInterruptSuppressionUntil != nil else {
            return
        }

        codexRestartLogger.notice(
            "\(stage, privacy: .public) pane=\(payload.paneID.rawValue, privacy: .public) signal=\(payload.signalKind.rawValue, privacy: .public) state=\(payload.state?.rawValue ?? "<nil>", privacy: .public) shellActivity=\(payload.shellActivityState?.rawValue ?? "<nil>", privacy: .public) origin=\(payload.origin.rawValue, privacy: .public) lifecycle=\(payload.lifecycleEvent?.rawValue ?? "<nil>", privacy: .public) resolved=\(resolvedTool?.displayName ?? "<nil>", privacy: .public) session=\(payload.sessionID ?? "<nil>", privacy: .public) pid=\(payload.pid.map(String.init) ?? "<nil>", privacy: .public) pidEvent=\(payload.pidEvent.map { String(describing: $0) } ?? "<nil>", privacy: .public) transcript=\(payload.agentTranscriptPath ?? "<nil>", privacy: .private) title=\(auxiliaryState?.metadata?.title ?? "<nil>", privacy: .private) process=\(auxiliaryState?.metadata?.processName ?? "<nil>", privacy: .public) status=\(Self.codexRestartStatusDescription(auxiliaryState?.agentStatus), privacy: .public) sessions=\(auxiliaryState?.agentReducerState.sessionsByID.count ?? -1, privacy: .public) suppression=\(Self.codexRestartSuppressionDescription(auxiliaryState?.raw), privacy: .public)"
        )
    }

    private func shouldLogCodexRestartDiagnostics(
        auxiliaryState: PaneAuxiliaryState?,
        event: TerminalEvent
    ) -> Bool {
        if auxiliaryState?.agentStatus?.tool == .codex
            || auxiliaryState?.raw.codexInterruptSuppressionUntil != nil
            || AgentToolRecognizer.recognize(metadata: auxiliaryState?.metadata) == .codex {
            return true
        }

        switch event {
        case .userInterrupted, .commandFinished, .userSubmittedInput, .progressReport:
            return true
        case .shellReady, .desktopNotification, .userEditedInput, .userPasteHold, .surfaceClosed, .openURL:
            return false
        }
    }

    private static func codexRestartEventDescription(_ event: TerminalEvent) -> String {
        switch event {
        case .openURL:
            return "openURL"
        case .shellReady:
            return "shellReady"
        case .progressReport(let report):
            return "progressReport:\(report.state)"
        case .commandFinished(let exitCode, let durationNanoseconds):
            return "commandFinished:exit=\(exitCode.map(String.init) ?? "<nil>"):durationNs=\(durationNanoseconds)"
        case .desktopNotification(let notification):
            return "desktopNotification:titlePresent=\(notification.title != nil):bodyPresent=\(notification.body != nil)"
        case .userInterrupted:
            return "userInterrupted"
        case .userEditedInput:
            return "userEditedInput"
        case .userSubmittedInput:
            return "userSubmittedInput"
        case .userPasteHold(let hold):
            return "userPasteHold:\(hold)"
        case .surfaceClosed:
            return "surfaceClosed"
        }
    }

    private func agentCompletionRequiresGitContextRefresh(
        previousWorklane: WorklaneState,
        nextWorklane: WorklaneState,
        paneID: PaneID
    ) -> Bool {
        let previousAuxiliaryState = previousWorklane.auxiliaryStateByPaneID[paneID]
        let nextAuxiliaryState = nextWorklane.auxiliaryStateByPaneID[paneID]

        guard previousAuxiliaryState?.presentation.isWorking == true,
              nextAuxiliaryState?.presentation.runtimePhase == .idle
        else {
            return false
        }

        return localReviewWorkingDirectory(for: paneID, in: nextWorklane) != nil
    }

    private func clearTransientAgentStateForFreshShellIfNeeded(
        paneID: PaneID,
        in worklane: inout WorklaneState
    ) {
        guard var auxiliaryState = worklane.auxiliaryStateByPaneID[paneID] else {
            return
        }

        if let trackedPID = auxiliaryState.agentStatus?.trackedPID,
           Self.isProcessAlive(pid: trackedPID) {
            return
        }

        guard auxiliaryState.agentStatus != nil
            || !auxiliaryState.agentReducerState.sessionsByID.isEmpty
            || auxiliaryState.terminalProgress != nil
            || auxiliaryState.raw.wantsReadyStatus
            || auxiliaryState.raw.showsReadyStatus
            || auxiliaryState.raw.codexCurrentRunHasObservedActivity
            || auxiliaryState.raw.lastDesktopNotificationText != nil
            || auxiliaryState.raw.codexTranscriptContext != nil
            || auxiliaryState.raw.agentMetadata != nil
        else {
            return
        }

        auxiliaryState.agentStatus = nil
        auxiliaryState.raw.agentMetadata = nil
        auxiliaryState.agentReducerState = PaneAgentReducerState()
        auxiliaryState.terminalProgress = nil
        auxiliaryState.raw.wantsReadyStatus = false
        auxiliaryState.raw.showsReadyStatus = false
        auxiliaryState.raw.codexCurrentRunHasObservedActivity = false
        auxiliaryState.raw.codexTitleIdleSuppressionUntil = nil
        auxiliaryState.raw.codexInterruptSuppressionUntil = nil
        auxiliaryState.raw.codexTranscriptContext = nil
        auxiliaryState.raw.lastDesktopNotificationText = nil
        auxiliaryState.raw.lastDesktopNotificationDate = nil
        worklane.auxiliaryStateByPaneID[paneID] = auxiliaryState
    }

    private func shouldClearWeakCodexStatusOnCommandFinished(_ status: PaneAgentStatus?) -> Bool {
        guard let status,
              status.tool == .codex,
              status.state != .idle,
              status.state != .needsInput,
              status.state != .starting else {
            return false
        }

        return status.origin == .shell || status.source == .inferred
    }

    private func shouldClearCodexStatusFromShellPrompt(_ status: PaneAgentStatus) -> Bool {
        status.tool == .codex && (status.origin == .shell || status.source == .inferred)
    }

    private func clearTransientCodexState(
        paneID: PaneID,
        in worklane: inout WorklaneState,
        reason: String
    ) {
        guard var auxiliaryState = worklane.auxiliaryStateByPaneID[paneID] else {
            return
        }
        codexResolver.clearTransientState(&auxiliaryState, paneID: paneID, reason: reason)
        worklane.auxiliaryStateByPaneID[paneID] = auxiliaryState
    }

    private func reconcileReadyStatus(
        existingStatus: PaneAgentStatus?,
        payload: AgentStatusPayload,
        paneID: PaneID,
        in worklane: inout WorklaneState
    ) {
        let nextStatus = worklane.auxiliaryStateByPaneID[paneID]?.agentStatus

        if shouldEnterReadyStatus(from: existingStatus, to: nextStatus) {
            stopSignalLogger.debug(
                "reconcile.enter pane=\(paneID.rawValue, privacy: .public) prev=\(existingStatus?.state.rawValue ?? "<nil>", privacy: .public) next=\(nextStatus?.state.rawValue ?? "<nil>", privacy: .public) => requestReady"
            )
            requestReadyStatusIfNeeded(for: paneID, in: &worklane)
            return
        }

        // Note: we deliberately do NOT re-promote to ready when an
        // explicit-API idle lifecycle payload lands on an already-idle
        // session. The Codex title-interrupt suppression path intentionally
        // leaves the session in `Idle` (no ready label) because title +
        // notify are not reliable enough to tell a natural completion apart
        // from an interrupt, and the user-visible cost of a false "Agent
        // ready" after Esc is worse than a false "Idle" after completion.

        if shouldClearReadyStatus(for: nextStatus, payload: payload) {
            stopSignalLogger.debug(
                "reconcile.clear pane=\(paneID.rawValue, privacy: .public) next=\(nextStatus?.state.rawValue ?? "<nil>", privacy: .public) payloadState=\(payload.state?.rawValue ?? "<nil>", privacy: .public)"
            )
            clearReadyStatusIfNeeded(for: paneID, in: &worklane)
        }
    }

    private func shouldEnterReadyStatus(
        from existingStatus: PaneAgentStatus?,
        to nextStatus: PaneAgentStatus?
    ) -> Bool {
        guard let nextStatus,
              nextStatus.state == .idle,
              nextStatus.hasObservedRunning,
              let existingStatus,
              existingStatus.state != .idle,
              existingStatus.origin != .shell,
              nextStatus.origin != .shell,
              existingStatus.source == .explicit,
              nextStatus.source == .explicit else {
            return false
        }

        return true
    }

    private func shouldClearReadyStatus(
        for nextStatus: PaneAgentStatus?,
        payload: AgentStatusPayload
    ) -> Bool {
        if payload.clearsStatus {
            return true
        }

        guard let nextStatus else {
            return false
        }

        return nextStatus.state != .idle
    }

    private func shouldPromoteIdleStatusToReadyOnCommandFinished(_ status: PaneAgentStatus?) -> Bool {
        guard let status,
              status.tool == .amp,
              status.state == .idle,
              status.hasObservedRunning,
              status.origin != .shell,
              status.source == .explicit else {
            return false
        }

        return true
    }

    private func shouldClearAmpStatusForNonAgentCommand(
        _ status: PaneAgentStatus?,
        payload: AgentStatusPayload
    ) -> Bool {
        guard payload.signalKind == .shellState,
              payload.shellActivityState == .commandRunning,
              let status,
              status.tool == .amp,
              status.source == .explicit,
              status.origin != .shell,
              status.state == .idle || status.state == .unresolvedStop else {
            return false
        }

        if AgentTool.resolveKnown(named: payload.toolName) == .amp {
            return false
        }
        if AgentTool.resolveKnown(named: payload.shellCommand) == .amp {
            return false
        }
        return true
    }

    private func shouldClearReadyStatusForProgressReport(
        existingStatus: PaneAgentStatus?,
        showsReadyStatus: Bool
    ) -> Bool {
        guard showsReadyStatus,
              existingStatus?.state == .idle else {
            return true
        }

        return false
    }

    private func shouldClearReadyStatusForSupersededTool(
        existingStatus: PaneAgentStatus?,
        incomingTool: AgentTool?,
        payload: AgentStatusPayload
    ) -> Bool {
        guard let existingTool = existingStatus?.tool,
              let incomingTool,
              existingTool != incomingTool else {
            return false
        }

        switch payload.signalKind {
        case .lifecycle:
            guard let state = payload.state else {
                return false
            }
            return state == .starting || state == .running || state == .needsInput
        case .pid:
            return payload.pidEvent == .attach
        case .agentMetadata, .shellState, .paneRootPID, .paneContext:
            return false
        }
    }

    private func clearCodexTitleIdleSuppression(
        for paneID: PaneID,
        in worklane: inout WorklaneState
    ) {
        worklane.auxiliaryStateByPaneID[paneID]?.raw.codexTitleIdleSuppressionUntil = nil
    }

    private func completionNotificationIndicatesReady(
        _ notificationText: String?,
        recognizedTool: AgentTool?
    ) -> Bool {
        guard let notificationText = AgentInteractionClassifier.trimmed(notificationText)?.lowercased() else {
            return false
        }

        if notificationText.contains("agent run complete")
            || notificationText.contains("agent ready")
            || notificationText.contains("agent turn complete") {
            return true
        }

        return recognizedTool == .gemini && notificationText.contains("session complete")
    }

    func invalidateCachedGitContext(path: String?) {
        guard let path = WorklaneContextFormatter.trimmed(path) else {
            return
        }

        cachedGitContextByPath.removeValue(forKey: path)
        knownNonRepositoryPaths.remove(path)
        nonRepositoryRetryDeadlineByPath.removeValue(forKey: path)
    }

    func clearStaleAgentSessions() {
        // The sweep's fresh probes also replace the payload cache: a payload
        // reconciling a probe older than the sweep's would undo what it saw.
        clearStaleAgentSessions(sweepContext: foregroundAgentContext(forcingRefresh: true))
    }

    /// Shared by every payload inside one agent turn and by the sweep. Without
    /// it each hook walked the pane's entire process tree synchronously on the
    /// main actor. There is one current context and each caches a pane's probe
    /// once, so a pane never reconciles a probe older than the last it used.
    func foregroundAgentContext(forcingRefresh: Bool = false) -> AgentSessionSweepContext {
        let now = currentDateProvider()
        if !forcingRefresh, let cached = cachedForegroundAgentContext,
           now.timeIntervalSince(cached.stamp) < foregroundAgentContextTTL {
            return cached.context
        }
        let context = AgentSessionSweepContext(foregroundAgentResolver: foregroundAgentResolver)
        cachedForegroundAgentContext = (context, now)
        return context
    }

    private func refreshForegroundAgent(in raw: inout PaneRawState, context: AgentSessionSweepContext) {
        guard raw.shellContext?.scope != .remote, raw.foregroundSSHDestination == nil else {
            raw.foregroundAgentSnapshot = nil
            return
        }
        guard let rootPID = raw.paneRootPID, let snapshot = context.foregroundAgent(rootPID: rootPID) else { return }
        raw.reconcileForegroundAgent(snapshot)
    }

    func clearStaleAgentSessions(sweepContext: AgentSessionSweepContext) {
        let now = currentDateProvider()
        for worklaneIndex in worklanes.indices {
            var worklane = worklanes[worklaneIndex]
            let previousWorklane = worklane
            var changedPaneIDs = Set<PaneID>()

            for (paneID, previousAux) in worklane.auxiliaryStateByPaneID {
                var aux = previousAux
                refreshForegroundAgent(in: &aux.raw, context: sweepContext)
                if aux != previousAux {
                    worklane.auxiliaryStateByPaneID[paneID] = aux
                    changedPaneIDs.insert(paneID)
                    recomputePresentation(for: paneID, in: &worklane)
                }
                if var metadata = aux.raw.agentMetadata {
                    let remainsLive = metadata.refresh(
                        isProcessAlive: sweepContext.isProcessAlive(pid:),
                        localRuntimeFilesAvailable: aux.raw.shellContext?.scope != .remote && aux.raw.foregroundSSHDestination == nil
                    )
                    let refreshed = remainsLive ? metadata : nil
                    if refreshed != aux.raw.agentMetadata {
                        worklane.auxiliaryStateByPaneID[paneID]?.raw.agentMetadata = refreshed
                        changedPaneIDs.insert(paneID)
                        recomputePresentation(for: paneID, in: &worklane)
                    }
                }
                if !aux.agentReducerState.sessionsByID.isEmpty {
                    var reducerState = aux.agentReducerState
                    reducerState.sweep(now: now, isProcessAlive: sweepContext.isProcessAlive(pid:))
                    var reducedStatus = AgentStatusReconciliation.hydratedStatus(
                        reducerState.reducedStatus(now: now),
                        existingStatus: aux.agentStatus
                    )
                    if let trackedPID = reducedStatus?.trackedPID,
                       (reducedStatus?.state == .starting || reducedStatus?.state == .running),
                       reducedStatus?.workingDirectory == nil,
                       let processCwd = sweepContext.workingDirectory(for: trackedPID),
                       WorklaneContextFormatter.trimmed(processCwd) != nil {
                        reducedStatus?.workingDirectory = processCwd
                    }
                    if reducerState != aux.agentReducerState || reducedStatus != aux.agentStatus {
                        changedPaneIDs.insert(paneID)
                        worklane.auxiliaryStateByPaneID[paneID]?.agentReducerState = reducerState
                        worklane.auxiliaryStateByPaneID[paneID]?.agentStatus = reducedStatus
                        if reducedStatus == nil {
                            worklane.auxiliaryStateByPaneID[paneID]?.terminalProgress = nil
                        }
                        recomputePresentation(for: paneID, in: &worklane)
                    }
                    continue
                }

                guard let status = aux.agentStatus else {
                    continue
                }

                guard let trackedPID = status.trackedPID, !sweepContext.isProcessAlive(pid: trackedPID) else {
                    continue
                }

                changedPaneIDs.insert(paneID)
                // PID is dead → clear the badge regardless of state. The
                // reducer-state branch above takes the same line; this
                // fallback only fires when no reducer session exists, so
                // there is no visibility window to honour.
                worklane.auxiliaryStateByPaneID[paneID]?.agentStatus = nil
                worklane.auxiliaryStateByPaneID[paneID]?.terminalProgress = nil
                recomputePresentation(for: paneID, in: &worklane)
            }

            worklanes[worklaneIndex] = worklane
            for paneID in changedPaneIDs {
                let impacts = auxiliaryInvalidation(
                    for: paneID,
                    previousWorklane: previousWorklane,
                    nextWorklane: worklane
                )
                if !impacts.isEmpty {
                    notify(.auxiliaryStateUpdated(worklane.id, paneID, impacts))
                }
            }
        }
    }

    private func terminalDesktopNotificationPayload(
        paneID: PaneID,
        notification: TerminalDesktopNotification,
        in worklane: WorklaneState
    ) -> AgentStatusPayload? {
        let title = AgentInteractionClassifier.trimmed(notification.title)
        let body = AgentInteractionClassifier.trimmed(notification.body)
        let combinedParts = [title, body].compactMap { $0 }
        let combinedMessage = combinedParts.isEmpty ? nil : combinedParts.joined(separator: "\n")

        let existingStatus = worklane.auxiliaryStateByPaneID[paneID]?.agentStatus
        let tool = existingStatus?.tool
            ?? AgentToolRecognizer.recognize(metadata: worklane.auxiliaryStateByPaneID[paneID]?.metadata)
            ?? AgentTool.resolveKnown(named: title)
        guard let tool else {
            return nil
        }

        if tool == .codex,
           AgentInteractionClassifier.isCodexAutoApprovalLifecycleMessage(combinedMessage) {
            return nil
        }

        guard AgentInteractionClassifier.requiresHumanInput(message: combinedMessage) else {
            return nil
        }

        let interactionKind = AgentInteractionClassifier.interactionKind(forWaitingMessage: combinedMessage)
            ?? .genericInput

        return AgentStatusPayload(
            windowID: windowID,
            worklaneID: worklane.id,
            paneID: paneID,
            signalKind: .lifecycle,
            state: .needsInput,
            origin: .heuristic,
            toolName: tool.displayName,
            text: body ?? combinedMessage,
            interactionKind: interactionKind,
            confidence: .strong,
            sessionID: existingStatus?.sessionID,
            parentSessionID: existingStatus?.parentSessionID,
            artifactKind: nil,
            artifactLabel: nil,
            artifactURL: nil
        )
    }

    private func logCodexDesktopNotificationIfNeeded(
        paneID: PaneID,
        worklane: WorklaneState,
        recognizedTool: AgentTool?,
        notificationText: String?,
        interactionKind: PaneAgentInteractionKind?
    ) {
        guard recognizedTool == .codex else {
            return
        }

        let isActivelyViewed = worklane.id == activeWorklaneID
            && worklane.focusedPaneID == paneID
        let shellActivity = worklane.auxiliaryStateByPaneID[paneID]?.agentStatus?.shellActivityState.rawValue ?? "unknown"
        let progressState = worklane.auxiliaryStateByPaneID[paneID]?.terminalProgress?.state
        let progressLabel = progressState.map(String.init(describing:)) ?? "none"
        let interactionLabel = interactionKind?.rawValue ?? "none"

        worklaneStoreLogger.debug(
            "Codex desktop notification pane=\(paneID.rawValue, privacy: .public) activelyViewed=\(isActivelyViewed, privacy: .public) shellActivity=\(shellActivity, privacy: .public) progress=\(progressLabel, privacy: .public) interaction=\(interactionLabel, privacy: .public)"
        )

        guard
            interactionKind == .genericInput,
            let notificationText = AgentInteractionClassifier.trimmed(notificationText),
            !AgentInteractionClassifier.isGenericNeedsInputMessage(notificationText),
            !AgentInteractionClassifier.isGenericNeedsInputContent(notificationText),
            !loggedUnclassifiedCodexDesktopNotifications.contains(notificationText)
        else {
            return
        }

        loggedUnclassifiedCodexDesktopNotifications.insert(notificationText)
        worklaneStoreLogger.notice(
            "Unclassified Codex desktop notification text=\(notificationText, privacy: .private)"
        )
    }

    private func resumeBlockedAgentStateIfWorkResumed(
        paneID: PaneID,
        now: Date,
        in worklane: inout WorklaneState
    ) {
        guard var auxiliaryState = worklane.auxiliaryStateByPaneID[paneID],
              auxiliaryState.agentStatus?.state == .needsInput
        else {
            return
        }

        auxiliaryState.agentReducerState = AgentStatusReconciliation.seededReducerState(
            auxiliaryState.agentReducerState,
            from: auxiliaryState.agentStatus
        )
        guard auxiliaryState.agentReducerState.resumeBlockedSessionFromActivity(now: now) else {
            return
        }

        auxiliaryState.agentStatus = auxiliaryState.agentReducerState.reducedStatus(now: now)
        worklane.auxiliaryStateByPaneID[paneID] = auxiliaryState
    }

    private func resumeBlockedAgentStateFromUserInput(
        paneID: PaneID,
        allowCodexNeedsInputResume: Bool,
        now: Date,
        in worklane: inout WorklaneState
    ) {
        guard var auxiliaryState = worklane.auxiliaryStateByPaneID[paneID],
              auxiliaryState.agentStatus?.state == .needsInput
        else {
            return
        }

        auxiliaryState.agentReducerState = AgentStatusReconciliation.seededReducerState(
            auxiliaryState.agentReducerState,
            from: auxiliaryState.agentStatus
        )
        guard auxiliaryState.agentReducerState.resumeBlockedSessionFromUserInput(
            allowCodexNeedsInputResume: allowCodexNeedsInputResume,
            now: now
        ) else {
            return
        }

        auxiliaryState.agentStatus = auxiliaryState.agentReducerState.reducedStatus(now: now)
        worklane.auxiliaryStateByPaneID[paneID] = auxiliaryState
    }

    private func promoteCodexAgentStateFromUserInput(
        paneID: PaneID,
        allowNeedsInputResume: Bool,
        allowIdleResume: Bool,
        now: Date,
        in worklane: inout WorklaneState
    ) {
        guard var auxiliaryState = worklane.auxiliaryStateByPaneID[paneID] else {
            return
        }
        if codexResolver.promoteFromUserInput(
            &auxiliaryState,
            paneID: paneID,
            allowNeedsInputResume: allowNeedsInputResume,
            allowIdleResume: allowIdleResume,
            now: now
        ) {
            worklane.auxiliaryStateByPaneID[paneID] = auxiliaryState
        }
    }

    /// Mistral Vibe has no turn-start hook, so a user submit (Enter) is our
    /// only "the agent just started a turn" signal. Flip an explicit Vibe
    /// session running from idle/needs-input/starting; `post_agent_turn`
    /// returns it to idle at turn end.
    private func promoteVibeAgentStateFromUserInput(
        paneID: PaneID,
        now: Date,
        in worklane: inout WorklaneState
    ) {
        guard var auxiliaryState = worklane.auxiliaryStateByPaneID[paneID],
              auxiliaryState.agentStatus?.tool == .vibe,
              auxiliaryState.agentStatus?.source == .explicit
        else {
            return
        }

        auxiliaryState.agentReducerState = AgentStatusReconciliation.seededReducerState(
            auxiliaryState.agentReducerState,
            from: auxiliaryState.agentStatus
        )
        guard auxiliaryState.agentReducerState.promoteExplicitVibeSessionFromUserInput(now: now) else {
            return
        }

        auxiliaryState.agentStatus = AgentStatusReconciliation.hydratedStatus(
            auxiliaryState.agentReducerState.reducedStatus(now: now),
            existingStatus: auxiliaryState.agentStatus
        )
        worklane.auxiliaryStateByPaneID[paneID] = auxiliaryState
    }

    private func promoteCodexRunningIfCurrentTitleIndicatesRunning(
        paneID: PaneID,
        in worklane: inout WorklaneState
    ) {
        guard var auxiliaryState = worklane.auxiliaryStateByPaneID[paneID] else {
            return
        }
        if codexResolver.promoteRunningFromCurrentTitle(
            &auxiliaryState,
            paneID: paneID,
            now: Date()
        ) {
            worklane.auxiliaryStateByPaneID[paneID] = auxiliaryState
        }
    }

    private func promoteCodexRunningIfCurrentTitleAndProgressIndicateRunning(
        paneID: PaneID,
        now: Date,
        in worklane: inout WorklaneState
    ) {
        guard var auxiliaryState = worklane.auxiliaryStateByPaneID[paneID] else {
            return
        }
        if codexResolver.promoteRunningFromCurrentTitleAndProgress(
            &auxiliaryState,
            paneID: paneID,
            now: now
        ) {
            worklane.auxiliaryStateByPaneID[paneID] = auxiliaryState
        }
    }

    private func shouldAllowCodexNeedsInputResumeFromUserSubmittedInput(
        paneID: PaneID,
        now: Date,
        in worklane: WorklaneState
    ) -> Bool {
        codexResolver.needsInputResumeAllowedFromUserSubmit(
            status: worklane.auxiliaryStateByPaneID[paneID]?.agentStatus,
            now: now
        )
    }

    private func codexInterruptSuppressionIsActive(
        for paneID: PaneID,
        in worklane: WorklaneState,
        now: Date = Date()
    ) -> Bool {
        worklane.auxiliaryStateByPaneID[paneID]?.raw.codexInterruptSuppressionIsActive(now: now) == true
    }

    nonisolated fileprivate static func defaultIsProcessAlive(pid: Int32) -> Bool {
        guard pid > 0 else {
            return false
        }

        if kill(pid, 0) == 0 {
            return true
        }

        return errno == EPERM
    }

    private static func isProcessAlive(pid: Int32) -> Bool {
        defaultIsProcessAlive(pid: pid)
    }

    private static func shouldClearRestoredAgentRestoreDraftOnCommandRunning(
        restoredDraft: PaneRestoreDraft,
        payload: AgentStatusPayload,
        pane: PaneState?,
        auxiliaryState: PaneAuxiliaryState
    ) -> Bool {
        guard AgentTool.resolve(named: restoredDraft.toolName) == .codex else {
            return true
        }

        if let pane,
           SessionRestoreDraftExporter.makeLivePaneDraft(
               paneID: payload.paneID,
               pane: pane,
               auxiliary: auxiliaryState,
               isProcessAlive: Self.isProcessAlive(pid:)
           ) != nil {
            return true
        }

        if AgentTool.resolve(named: payload.toolName) == .codex {
            return false
        }

        if trimmedShellCommand(payload.shellCommand) == AgentResumeCommandBuilder.command(for: restoredDraft) {
            return false
        }

        return true
    }

    static func trimmedShellCommand(_ value: String?) -> String? {
        guard let value else {
            return nil
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Shell-integration bootstrap can emit transient `command-running` for internal
    /// helpers. Those must not sticky-mark session history (or scripted quit blocks).
    static func shouldRecordShellCommandHistory(_ payload: AgentStatusPayload) -> Bool {
        if let toolName = payload.toolName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !toolName.isEmpty {
            return true
        }

        guard let command = trimmedShellCommand(payload.shellCommand) else {
            // Preserve prior behavior for agent/shell paths that mark running without `--command`.
            return true
        }

        let firstToken = command.prefix {
            !$0.isWhitespace && $0 != ";" && $0 != "|" && $0 != "&"
        }
        return !firstToken.hasPrefix("_zentty_")
    }
}
