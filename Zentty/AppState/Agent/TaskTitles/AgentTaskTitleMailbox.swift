import Foundation
import os

/// In-process hand-off between the IPC server (background queue) and the
/// window stores (main actor) for task titles. Prompt text lives only here:
/// agent payloads are re-posted as distributed notifications, which any
/// process in the session can observe, so they carry just a flag.
final class AgentTaskTitleMailbox: Sendable {
    static let shared = AgentTaskTitleMailbox()

    private struct PendingPrompt {
        let sessionID: String?
        let text: String
    }

    private struct LaunchKey: Hashable {
        let paneID: PaneID
        let tool: AgentTaskTitleTool
    }

    private struct State {
        /// Keyed by tool too, so a `codex exec` run from a Claude pane's shell
        /// tool cannot replace the Claude launch.
        var launches: [LaunchKey: AgentTaskTitleLaunch] = [:]
        var prompts: [PaneID: [PendingPrompt]] = [:]
    }

    /// Hooks fire one at a time per pane; a few slots cover a burst that is
    /// deposited before the first notification is handled.
    private static let maximumPendingPrompts = 4

    private let state = OSAllocatedUnfairLock(initialState: State())

    /// Remembers how a Claude or Codex pane was launched so a later retitle
    /// can run the same binary with the same environment.
    func recordLaunch(
        request: AgentIPCRequest,
        paneID: PaneID,
        decision: AgentIntegrationDecision
    ) {
        guard decision == .proceed,
              let bootstrapTool = request.tool,
              let tool = AgentTaskTitleTool(bootstrapTool),
              let executablePath = WorklaneContextFormatter.trimmed(request.environment["ZENTTY_REAL_BINARY"]) else {
            return
        }
        let launch = AgentTaskTitleLaunch(
            tool: tool,
            executablePath: executablePath,
            environment: AgentTaskTitleRetitler.sanitizedEnvironment(request.environment)
        )
        state.withLock { $0.launches[LaunchKey(paneID: paneID, tool: tool)] = launch }
    }

    func launch(paneID: PaneID, tool: AgentTaskTitleTool) -> AgentTaskTitleLaunch? {
        state.withLock { $0.launches[LaunchKey(paneID: paneID, tool: tool)] }
    }

    func depositPrompt(from payload: AgentStatusPayload) {
        guard payload.submitsUserPrompt,
              let text = WorklaneContextFormatter.trimmed(payload.userPromptText) else {
            return
        }
        let prompt = PendingPrompt(sessionID: payload.sessionID, text: text)
        state.withLock { state in
            var queue = state.prompts[payload.paneID] ?? []
            queue.append(prompt)
            state.prompts[payload.paneID] = Array(queue.suffix(Self.maximumPendingPrompts))
        }
    }

    /// Hands out the oldest pending prompt, once. Prompts from another
    /// session are dropped on the way.
    func takePrompt(paneID: PaneID, sessionID: String?) -> String? {
        state.withLock { state in
            var queue = state.prompts[paneID] ?? []
            defer { state.prompts[paneID] = queue.isEmpty ? nil : queue }
            while !queue.isEmpty {
                let prompt = queue.removeFirst()
                if sessionID == nil || prompt.sessionID == nil || prompt.sessionID == sessionID {
                    return prompt.text
                }
            }
            return nil
        }
    }

    func forgetPane(_ paneID: PaneID) {
        state.withLock { state in
            state.launches = state.launches.filter { $0.key.paneID != paneID }
            state.prompts[paneID] = nil
        }
    }
}
