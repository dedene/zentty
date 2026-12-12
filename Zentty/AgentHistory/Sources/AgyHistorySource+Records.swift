import Foundation

/// Reads one batch of Antigravity CLI `transcript.jsonl` records into an `AgentHistoryBatchBuilder`.
///
/// - `USER_INPUT` (`source == "USER_EXPLICIT"`): extracts the inner `<USER_REQUEST>…</USER_REQUEST>`
///   body (falling back to the raw `content` if unwrapped) and indexes it as a `.user` message.
/// - `PLANNER_RESPONSE` (`source == "MODEL"`): records the reported `model`, indexes visible
///   `content` (skipping `thinking`-only steps), extracts PR URLs, and reads `tool_calls`
///   (`run_command` → `.command`, `write_file`/`edit_file` → `.path`).
/// - All other step types (`GENERIC`, `SYSTEM_MESSAGE`, etc.) are skipped.
struct AgyTranscriptReader {
    struct Progress {
        var committedOffset: Int64
        var hasMore: Bool
        var malformedLines: Int
        var oversizedLines: Int
    }

    var builder: AgentHistoryBatchBuilder
    var state: AgyCursorState
    let pathBase: String?
    let fallbackAtMs: Int64

    private var malformedLines = 0

    init(
        builder: AgentHistoryBatchBuilder,
        state: AgyCursorState,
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

    // MARK: - Records

    private mutating func handle(_ line: UnsafeRawBufferPointer) {
        guard
            let top = JSONLineSniffer.topLevel(in: line, stringKeys: ["type", "source"], flagKeys: [], presenceKeys: []),
            let type = top.strings["type"]
        else {
            malformedLines += 1
            return
        }

        switch type {
        case "USER_INPUT":
            if let source = top.strings["source"], source != "USER_EXPLICIT" {
                return
            }
            guard let record = decode(line) else { return }
            handleUserInput(record)

        case "PLANNER_RESPONSE":
            guard let record = decode(line) else { return }
            handlePlannerResponse(record)

        default:
            return
        }
    }

    private mutating func decode(_ line: UnsafeRawBufferPointer) -> [String: Any]? {
        guard
            let base = line.baseAddress,
            let object = try? JSONSerialization.jsonObject(with: Data(bytes: base, count: line.count)) as? [String: Any]
        else {
            malformedLines += 1
            return nil
        }
        return object
    }

    private func resolvedTimestampMs(from rawTimestamp: String?) -> Int64 {
        if let rawTimestamp, let parsed = AgentHistoryTimestamp.milliseconds(iso8601: rawTimestamp) {
            return parsed
        }
        return state.lastTimestampMs ?? fallbackAtMs
    }

    private mutating func handleUserInput(_ record: [String: Any]) {
        guard let rawContent = record["content"] as? String,
              let typed = Self.extractUserRequest(from: rawContent) else {
            return
        }
        let atMs = resolvedTimestampMs(from: record["created_at"] as? String)
        state.lastTimestampMs = atMs
        if builder.addMessage(role: .user, atMs: atMs, rawText: typed) {
            if state.promptCount == 0 {
                builder.noteFirstPrompt(AgentHistoryDisplayText.displayText(typed) ?? typed)
            }
            state.promptCount += 1
        }
    }

    private mutating func handlePlannerResponse(_ record: [String: Any]) {
        let atMs = resolvedTimestampMs(from: record["created_at"] as? String)
        state.lastTimestampMs = atMs

        if let model = (record["model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty {
            state.lastModel = model
            builder.session.model = AgentRootMetadataResolver.normalizedModel(model)
        }

        if let content = (record["content"] as? String) ?? (record["response"] as? String) {
            if builder.addMessage(role: .agent, atMs: atMs, rawText: content) {
                for url in AgentHistoryArtifactExtractor.pullRequestURLs(in: content) {
                    builder.addArtifact(.pr, rawValue: url, atMs: atMs)
                }
            }
        }

        for call in record["tool_calls"] as? [[String: Any]] ?? [] {
            handleToolCall(call, atMs: atMs)
        }
    }

    private mutating func handleToolCall(_ call: [String: Any], atMs: Int64) {
        guard let name = (call["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              let args = call["args"] as? [String: Any] else {
            return
        }

        switch name {
        case "run_command":
            guard let command = Self.decodeArgString(args["CommandLine"] ?? args["command"]),
                  let value = AgentHistoryArtifactExtractor.command(command) else {
                return
            }
            builder.addArtifact(.command, rawValue: value, atMs: atMs)

        case "write_file", "edit_file":
            guard let rawPath = Self.decodeArgString(args["Path"] ?? args["path"]),
                  let value = AgentHistoryArtifactExtractor.path(rawPath, relativeTo: pathBase) else {
                return
            }
            builder.addArtifact(.path, rawValue: value, atMs: atMs)

        default:
            return
        }
    }

    /// Antigravity CLI wraps explicit user prompts in `<USER_REQUEST>…</USER_REQUEST>` followed
    /// by `<ADDITIONAL_METADATA>…`. Extract only the user's actual prompt text.
    static func extractUserRequest(from raw: String) -> String? {
        let openTag = "<USER_REQUEST>"
        let closeTag = "</USER_REQUEST>"
        let candidate: String
        if let start = raw.range(of: openTag),
           let end = raw.range(of: closeTag, range: start.upperBound..<raw.endIndex) {
            candidate = String(raw[start.upperBound..<end.lowerBound])
        } else {
            candidate = raw
        }
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Antigravity stores each value in `tool_calls[].args` as a JSON-encoded string (e.g.
    /// `"\"/path/to/file\""`). Unwrap one JSON string layer when present.
    static func decodeArgString(_ rawValue: Any?) -> String? {
        guard let raw = rawValue as? String else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("\""), trimmed.hasSuffix("\""),
           let data = trimmed.data(using: .utf8),
           let decoded = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) as? String {
            return decoded
        }
        return trimmed
    }
}
