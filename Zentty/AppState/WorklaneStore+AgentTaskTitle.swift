import Foundation
import os

private let agentTaskTitleStoreLogger = Logger(subsystem: "be.zenjoy.zentty", category: "AgentTaskTitles")

/// Per-pane prompt history for one agent session, kept only in memory.
struct AgentTaskTitleSession: Equatable, Sendable {
    let tool: AgentTaskTitleTool
    let sessionID: String?
    var promptCount = 0
    var previousPrompt: String?
}

extension AgentTaskTitleTool {
    var agentTool: AgentTool {
        switch self {
        case .claude:
            .claudeCode
        case .codex:
            .codex
        }
    }
}

extension WorklaneStore {
    func scheduleAgentTaskTitleRefreshIfNeeded(
        payload: AgentStatusPayload,
        worklaneID: WorklaneID,
        auxiliaryState: PaneAuxiliaryState
    ) {
        guard payload.submitsUserPrompt else {
            return
        }
        let paneID = payload.paneID
        let sessionID = WorklaneContextFormatter.trimmed(payload.sessionID)
        // Always consume the prompt so it can never pair with a later payload.
        let prompt = agentTaskTitleMailbox.takePrompt(paneID: paneID, sessionID: sessionID)
        guard agentTaskTitlesEnabledProvider() else {
            cancelAgentTaskTitleRefresh(paneID: paneID)
            return
        }
        guard let agentTool = AgentTool.resolve(named: payload.toolName),
              let tool = AgentTaskTitleTool(agentTool),
              let prompt else {
            return
        }

        var session = agentTaskTitleSessions[paneID]
            .flatMap { $0.tool == tool && $0.sessionID == sessionID ? $0 : nil }
            ?? AgentTaskTitleSession(tool: tool, sessionID: sessionID)
        session.promptCount += 1
        let previousPrompt = session.previousPrompt
        session.previousPrompt = prompt
        agentTaskTitleSessions[paneID] = session

        // The agent names the task from the first prompt on its own.
        guard session.promptCount > 1,
              let pane = worklanes.first(where: { $0.id == worklaneID })?
                  .paneStripState.panes.first(where: { $0.id == paneID }),
              !PaneDisplayIdentityResolver.hasCustomTitle(for: pane),
              let launch = agentTaskTitleMailbox.launch(paneID: paneID, tool: tool) else {
            return
        }

        let request = AgentTaskTitleRequest(
            launch: launch,
            currentTitle: auxiliaryState.presentation.displayTitle,
            previousPrompt: previousPrompt,
            prompt: prompt
        )
        pendingAgentTaskTitleTasks[paneID]?.cancel()
        pendingAgentTaskTitleRequests[paneID] = request
        let resolver = agentTaskTitleResolver
        let debounce = agentTaskTitleDebounceNanoseconds
        pendingAgentTaskTitleTasks[paneID] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: debounce)
            guard !Task.isCancelled else {
                return
            }
            // Called directly (not detached) so cancelling this task reaches
            // the resolver and stops the agent process it started.
            let decision = await resolver(request)
            guard !Task.isCancelled else {
                return
            }
            await MainActor.run {
                guard let self, self.pendingAgentTaskTitleRequests[paneID] == request else {
                    return
                }
                self.pendingAgentTaskTitleTasks[paneID] = nil
                self.pendingAgentTaskTitleRequests[paneID] = nil
                agentTaskTitleStoreLogger.info(
                    "Task title for \(tool.rawValue, privacy: .public) pane \(paneID.rawValue, privacy: .public): \(Self.logDescription(decision), privacy: .public)"
                )
                guard case .retitle(let title)? = decision else {
                    return
                }
                self.applyAgentTaskTitle(title, tool: tool, sessionID: sessionID, paneID: paneID)
            }
        }
    }

    private static func logDescription(_ decision: AgentTaskTitleDecision?) -> String {
        switch decision {
        case .keep:
            "keep"
        case .retitle:
            "retitle"
        case nil:
            "no usable reply"
        }
    }

    func applyAgentTaskTitle(
        _ title: String,
        tool: AgentTaskTitleTool,
        sessionID: String?,
        paneID: PaneID
    ) {
        guard agentTaskTitlesEnabledProvider(),
              let worklaneIndex = worklanes.firstIndex(where: { $0.auxiliaryStateByPaneID[paneID] != nil }),
              let metadata = worklanes[worklaneIndex].auxiliaryStateByPaneID[paneID]?.raw.agentMetadata,
              metadata.tool == tool.agentTool,
              sessionID == nil || metadata.sessionID == nil || metadata.sessionID == sessionID,
              metadata.taskTitle != title else {
            return
        }

        let previousWorklane = worklanes[worklaneIndex]
        var worklane = previousWorklane
        worklane.auxiliaryStateByPaneID[paneID]?.raw.agentMetadata?.taskTitle = title
        recomputePresentation(for: paneID, in: &worklane)
        worklanes[worklaneIndex] = worklane
        let impacts = auxiliaryInvalidation(for: paneID, previousWorklane: previousWorklane, nextWorklane: worklane)
        if !impacts.isEmpty {
            notify(.auxiliaryStateUpdated(worklane.id, paneID, impacts))
        }
    }

    func cancelAgentTaskTitleRefresh(paneID: PaneID) {
        pendingAgentTaskTitleTasks.removeValue(forKey: paneID)?.cancel()
        pendingAgentTaskTitleRequests[paneID] = nil
    }

    /// Drops everything kept for a pane that is going away.
    func forgetAgentTaskTitleState(paneID: PaneID) {
        cancelAgentTaskTitleRefresh(paneID: paneID)
        agentTaskTitleSessions[paneID] = nil
        agentTaskTitleMailbox.forgetPane(paneID)
    }

    /// Called when the setting is switched off: pending calls stop and every
    /// refreshed title gives way to the agent's own title again.
    func clearAgentTaskTitles() {
        for paneID in Array(pendingAgentTaskTitleTasks.keys) {
            cancelAgentTaskTitleRefresh(paneID: paneID)
        }
        agentTaskTitleSessions.removeAll()
        for worklaneIndex in worklanes.indices {
            let paneIDs = worklanes[worklaneIndex].auxiliaryStateByPaneID.compactMap { paneID, auxiliaryState in
                auxiliaryState.raw.agentMetadata?.taskTitle == nil ? nil : paneID
            }
            guard !paneIDs.isEmpty else { continue }
            let previousWorklane = worklanes[worklaneIndex]
            var worklane = previousWorklane
            for paneID in paneIDs {
                worklane.auxiliaryStateByPaneID[paneID]?.raw.agentMetadata?.taskTitle = nil
                recomputePresentation(for: paneID, in: &worklane)
            }
            worklanes[worklaneIndex] = worklane
            for paneID in paneIDs {
                let impacts = auxiliaryInvalidation(for: paneID, previousWorklane: previousWorklane, nextWorklane: worklane)
                if !impacts.isEmpty {
                    notify(.auxiliaryStateUpdated(worklane.id, paneID, impacts))
                }
            }
        }
    }
}
