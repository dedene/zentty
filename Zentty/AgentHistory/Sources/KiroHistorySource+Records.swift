import Foundation

/// Reads one batch of Kiro V3 `messages.jsonl` records into an `AgentHistoryBatchBuilder`.
///
/// Record shape: `{"id": ..., "timestamp": "<iso8601>", "payload": {"type": ..., ...}}`.
/// - `user`: indexes `payload.content`; the first user prompt sets the `first_prompt` fallback title.
/// - `assistant`: indexes `payload.content` when `payload.operationType != "Reasoning"` (skipping
///   internal reasoning blocks) and extracts PR URLs.
/// - `tool_call`: extracts command artifacts (`execute_bash`, `execute_cmd`, `shell`) and edited
///   file paths (`fs_write`, `write`, `str_replace`, `edit_file`, `create_file`).
/// - `tool_result`: extracts git commit hashes when answering a tracked `git commit` call.
/// - All other payload types (`ContextualHookInvoked`, `agent_note`, `turn_start`, `turn_end`,
///   `steering_inclusion`, `usage_summary`, `session_metadata`, `session_event`, `session_start`)
///   are skipped.
struct KiroMessagesReader {
    struct Progress {
        var committedOffset: Int64
        var hasMore: Bool
        var malformedLines: Int
        var oversizedLines: Int
    }

    var builder: AgentHistoryBatchBuilder
    var state: KiroCursorState
    let pathBase: String?
    let fallbackAtMs: Int64

    private var malformedLines = 0

    init(
        builder: AgentHistoryBatchBuilder,
        state: KiroCursorState,
        pathBase: String?,
        fallbackAtMs: Int64
    ) {
        self.builder = builder
        self.state = state
        self.pathBase = pathBase
        self.fallbackAtMs = fallbackAtMs
    }

    mutating func read(path: String, from startOffset: Int64, context: AgentHistoryIngestContext) throws -> Progress {
        let byteLimit = Int64(context.limits.sourceBytes)
        var reader = JSONLTailReader(
            source: try FileByteSource(path: path, offset: startOffset),
            startOffset: startOffset,
            isCancelled: context.isCancelled
        )
        var stoppedEarly = false
        let stats = try reader.readLines { line, endOffset in
            handle(line)
            if builder.isFull || endOffset - startOffset >= byteLimit {
                stoppedEarly = true
                return .stop
            }
            return .continue
        }
        let fileSize = AgentHistoryFileIdentity.stat(path: path)?.size ?? stats.committedOffset
        let hasMore = (stoppedEarly || stats.cancelled) && stats.committedOffset < fileSize
        return Progress(
            committedOffset: stats.committedOffset,
            hasMore: hasMore,
            malformedLines: malformedLines,
            oversizedLines: stats.oversizedLines
        )
    }

    // MARK: - Record dispatch

    private mutating func handle(_ line: UnsafeRawBufferPointer) {
        // Fast skip for lines that cannot be user, assistant, tool_call, or a pending tool_result.
        let interesting = JSONLineSniffer.contains("\"user\"", in: line)
            || JSONLineSniffer.contains("\"assistant\"", in: line)
            || JSONLineSniffer.contains("\"tool_call\"", in: line)
            || (!state.pendingCommitCallIDs.isEmpty && JSONLineSniffer.contains("\"tool_result\"", in: line))
        guard interesting else {
            return
        }
        guard
            let base = line.baseAddress,
            let record = try? JSONSerialization.jsonObject(with: Data(bytes: base, count: line.count)) as? [String: Any],
            let payload = record["payload"] as? [String: Any],
            let payloadType = payload["type"] as? String
        else {
            malformedLines += 1
            return
        }

        let atMs = resolvedTimestampMs(from: record["timestamp"] as? String)
        state.lastTimestampMs = atMs

        switch payloadType {
        case "user":
            handleUser(payload, atMs: atMs)
        case "assistant":
            handleAssistant(payload, atMs: atMs)
        case "tool_call":
            handleToolCall(payload, atMs: atMs)
        case "tool_result":
            handleToolResult(payload, atMs: atMs)
        default:
            return
        }
    }

    private func resolvedTimestampMs(from rawTimestamp: String?) -> Int64 {
        if let rawTimestamp, let parsed = AgentHistoryTimestamp.milliseconds(iso8601: rawTimestamp) {
            return parsed
        }
        return state.lastTimestampMs ?? fallbackAtMs
    }

    private mutating func handleUser(_ payload: [String: Any], atMs: Int64) {
        guard let content = payload["content"] as? String else {
            return
        }
        if builder.addMessage(role: .user, atMs: atMs, rawText: content) {
            if state.promptCount == 0 {
                builder.noteFirstPrompt(AgentHistoryDisplayText.displayText(content) ?? content)
            }
            state.promptCount += 1
        }
    }

    private mutating func handleAssistant(_ payload: [String: Any], atMs: Int64) {
        // Kiro V3 records internal chain-of-thought as `assistant` with `operationType: "Reasoning"`.
        if let operationType = payload["operationType"] as? String,
           operationType.caseInsensitiveCompare("Reasoning") == .orderedSame {
            return
        }
        guard let content = payload["content"] as? String else {
            return
        }
        if builder.addMessage(role: .agent, atMs: atMs, rawText: content) {
            for url in AgentHistoryArtifactExtractor.pullRequestURLs(in: content) {
                builder.addArtifact(.pr, rawValue: url, atMs: atMs)
            }
        }
    }

    private mutating func handleToolCall(_ payload: [String: Any], atMs: Int64) {
        guard let toolName = (payload["toolName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              let args = payload["args"] as? [String: Any] else {
            return
        }

        switch toolName {
        case "execute_bash", "execute_cmd", "shell":
            guard let command = (args["command"] as? String) ?? (args["cmd"] as? String) else {
                return
            }
            if let value = AgentHistoryArtifactExtractor.command(command) {
                builder.addArtifact(.command, rawValue: value, atMs: atMs)
            }
            if AgentHistoryArtifactExtractor.isGitCommitCommand(command),
               let callID = payload["toolCallId"] as? String, !callID.isEmpty {
                state.pendingCommitCallIDs.append(callID)
                if state.pendingCommitCallIDs.count > KiroCursorState.maxPendingCommitCalls {
                    state.pendingCommitCallIDs.removeFirst(
                        state.pendingCommitCallIDs.count - KiroCursorState.maxPendingCommitCalls
                    )
                }
            }

        case "fs_write", "write", "str_replace", "edit_file", "create_file":
            guard let rawPath = (args["path"] as? String) ?? (args["file_path"] as? String) ?? (args["filePath"] as? String),
                  let value = AgentHistoryArtifactExtractor.path(rawPath, relativeTo: pathBase) else {
                return
            }
            builder.addArtifact(.path, rawValue: value, atMs: atMs)

        default:
            return
        }
    }

    private mutating func handleToolResult(_ payload: [String: Any], atMs: Int64) {
        guard let callID = payload["toolCallId"] as? String,
              let index = state.pendingCommitCallIDs.firstIndex(of: callID) else {
            return
        }
        state.pendingCommitCallIDs.remove(at: index)
        guard let content = payload["content"] as? String else {
            return
        }
        for hash in AgentHistoryArtifactExtractor.commitHashes(inGitOutput: content) {
            builder.addArtifact(.commit, rawValue: hash, atMs: atMs)
        }
    }
}
