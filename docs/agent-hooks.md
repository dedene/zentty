# Agent Hooks

Zentty exports these environment variables into every pane:

- `ZENTTY_CLI_BIN`
- `ZENTTY_AGENT_EVENT_COMMAND`
- `ZENTTY_INSTANCE_SOCKET`
- `ZENTTY_PANE_TOKEN`
- `ZENTTY_WINDOW_ID`
- `ZENTTY_WORKLANE_ID`
- `ZENTTY_PANE_ID`

`ZENTTY_AGENT_EVENT_COMMAND` expands to the bundled Zentty helper for canonical agent events:

```sh
$ZENTTY_CLI_BIN ipc agent-event
```

## Pane Notifications

Any process running inside a Zentty pane can send an actionable local notification:

```sh
"$ZENTTY_CLI_BIN" notify --title "Build done" --subtitle "Tests passed"
```

The notification is routed through the pane's Zentty IPC context. The system notification stores the originating window, worklane, and pane IDs, so clicking the notification or choosing `Jump to Pane` brings focus back to the pane that sent it.

By default, `notify` also adds the item to Zentty's notification inbox and uses the configured notification sound. Use `--no-inbox` to only show the macOS notification, and `--silent` to suppress sound:

```sh
"$ZENTTY_CLI_BIN" notify --title "Deploy finished" --no-inbox --silent
```

`notify` is intentionally pane-local. It fails when required pane routing variables such as `ZENTTY_PANE_TOKEN`, `ZENTTY_WORKLANE_ID`, or `ZENTTY_PANE_ID` are missing.

## Pane Agent Metadata

Zentty tracks which agent owns a pane, the model that agent reports, and whether Claude Remote Control is connected. This section covers how that metadata is resolved. Nothing in the sidebar renders it yet.

A pane's main agent follows the outermost foreground process, so switching tools retires the previous agent's state instead of leaving its name attached to the pane. Node-wrapped Codex and native Claude version executables both resolve to their agent. When process inspection returns nothing usable, the known owner is kept rather than cleared. Agents that run as `node` or `python` cannot be named from the process table, so an unnamed foreground job counts as unknown ownership: their hooks and `zentty ipc agent-signal` still apply, and their state is retired only once the PID they reported leaves the foreground job.

Claude's `SessionStart.model` and `PostModelSwitch.to_model` provide the selected session model. Codex uses a reported hook model or the newest root `turn_context` in a bounded transcript tail. An explicit unresolved model clears the previous value until a newer response supplies it. Subagent hooks cannot replace the root identity or model. An unknown model is left unset rather than guessed.

Remote Control is distinct from an SSH shell. Claude hook environments expose `CLAUDE_CODE_BRIDGE_SESSION_ID` while Remote Control is active; only a connection boolean is recorded. Matching local session records refresh that boolean through the existing two-second agent sweep, including idle connect/disconnect changes. Remote SSH sessions use hook reports and do not probe unrelated local PIDs or files. Metadata changes do not change lifecycle state, activity clocks, or completion indicators.

## Claude Code

Register the same command for these Claude hook events:

- `Notification`
- `PermissionRequest`
- `UserPromptSubmit`
- `SessionStart`
- `Stop`
- `SessionEnd`
- `PreToolUse` with matcher `AskUserQuestion`
- `TaskCreated`
- `TaskCompleted`
- `SubagentStart`
- `SubagentStop`
- `PostModelSwitch`

Example config snippet:

```json
{
  "hooks": {
    "Notification": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "$ZENTTY_AGENT_EVENT_COMMAND --adapter=claude"
          }
        ]
      }
    ],
    "UserPromptSubmit": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "$ZENTTY_AGENT_EVENT_COMMAND --adapter=claude"
          }
        ]
      }
    ],
    "SessionStart": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "$ZENTTY_AGENT_EVENT_COMMAND --adapter=claude"
          }
        ]
      }
    ],
    "Stop": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "$ZENTTY_AGENT_EVENT_COMMAND --adapter=claude"
          }
        ]
      }
    ],
    "SessionEnd": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "$ZENTTY_AGENT_EVENT_COMMAND --adapter=claude"
          }
        ]
      }
    ],
    "PermissionRequest": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "$ZENTTY_AGENT_EVENT_COMMAND --adapter=claude"
          }
        ]
      }
    ],
    "PreToolUse": [
      {
        "matcher": "AskUserQuestion",
        "hooks": [
          {
            "type": "command",
            "command": "$ZENTTY_AGENT_EVENT_COMMAND --adapter=claude"
          }
        ]
      }
    ],
    "TaskCreated": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "$ZENTTY_AGENT_EVENT_COMMAND --adapter=claude"
          }
        ]
      }
    ],
    "TaskCompleted": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "$ZENTTY_AGENT_EVENT_COMMAND --adapter=claude"
          }
        ]
      }
    ]
  }
}
```

## Current Mapping

- `SessionStart` -> session/PID attach only
- `Notification`, `PermissionRequest`, `PreToolUse(AskUserQuestion)` -> `needs-input`
- `UserPromptSubmit` -> `running`
- `SubagentStart` / `SubagentStop` -> `running` plus the updated subagent set (see below)
- `Stop` -> `idle` and clears the subagent set
- `SessionEnd` -> clear session + PID mapping

This keeps Zentty’s sidebar and alerts aligned with Claude’s own lifecycle instead of terminal heuristics.

### Task Progress

Claude Code task hooks are used to maintain a per-session task registry. When a top-level session emits `TaskCreated` / `TaskCompleted`, Zentty can render running status as `Running (<done>/<total>)`.

Counts are intentionally scoped to the main session only. Subagent or nested task lists are ignored so the suffix stays stable.

Claude hook execution is best effort. If the Claude adapter fails internally, Zentty returns success to Claude and suppresses stderr so users do not see hook error banners.

### Subagents

`SubagentStart` / `SubagentStop` maintain a per-pane registry of running subagents (`AgentSubagentRegistryStore`, shared with Codex and Grok). The sidebar shows the count as a badge next to the status icon; clicking it unfolds a list grouped by model and agent type. Unknown and duplicate worker-stop events cannot resume an already completed parent.

For Claude subagents, Zentty resolves the model from the files written next to the subagent transcript: `agent-<id>.meta.json` (present at spawn, holds `model` only when the parent chose one explicitly) or the first assistant line of `agent-<id>.jsonl`. `SubagentStart` arrives before either exists, so hooks fired from inside the subagent (`PreToolUse`, `PostToolUse`, …, recognizable by `agent_id`) retry the lookup and carry the refreshed set. The parent's `Stop` broadcasts an explicit empty set, and entries older than six hours are dropped in case a `SubagentStop` never arrived.

The agent-bench `subagents` scenario is the regression check for this pipeline.

## Codex CLI

Zentty injects Codex hooks through per-launch `-c` config flags. It does not create a temporary `CODEX_HOME` overlay, so the user's real Codex home and config files stay untouched.
If a wrapped Codex session inherits a Zentty-managed nested `CODEX_HOME`, Zentty unsets it for the child launch so parent-session hook state does not leak into the new session.

The launch flags:

- enable Codex hooks with `features.hooks=true`
- register Zentty command hooks for the wrapped session
- pre-trust only those generated session-flag hooks with `hooks.state`

This avoids Codex's `/hooks review` prompt for Zentty's own hooks without changing the trust state for user, project, or plugin hooks.

Zentty registers these Codex hook events:

- `SessionStart`
- `UserPromptSubmit`
- `PreToolUse`
- `PermissionRequest`
- `PostToolUse`
- `PreCompact` / `PostCompact`
- `SubagentStart` / `SubagentStop`
- `Stop`

Each hook calls:

```sh
"$ZENTTY_CLI_BIN" ipc agent-event --adapter=codex <event>
```

### Current mapping

- `SessionStart` -> PID attach + `starting`
- `UserPromptSubmit` -> `running`
- `PreToolUse` -> `running`
- `PermissionRequest` -> `needs-input` with `approval`
- `PostToolUse` -> `running`
- `SubagentStart` / `SubagentStop` -> `running` plus the updated subagent set
- `Stop` -> `idle`; clears the subagent set when it is the parent thread's stop

Codex 0.153 fires subagent hooks with the parent `session_id` and the sub-thread id as `agent_id`; `agent_transcript_path` only arrives on `SubagentStop`. The model comes from the payload's `model` field at start and from the sub-thread rollout (`turn_context.model`, plus `agent_nickname` / `agent_role` from `session_meta`) once it exists.

Codex 0.129's built-in AskUserQuestion UI does not emit a `PreToolUse` hook.
When Codex switches the terminal title to `[ ! ] Action Required | ...`, Zentty
treats that title as `needs-input` so the sidebar still reflects the blocked
session.

## GitHub Copilot CLI

Zentty injects Copilot hooks via a temporary `COPILOT_HOME` overlay so the user's real `~/.copilot` stays untouched. Official reference: https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-hooks-reference.

Copilot loads user hooks from every `*.json` file in `$COPILOT_HOME/hooks/` (since 0.0.422) and no longer reads hooks from `config.json`. The overlay:

- symlinks every entry of the real Copilot home except `hooks/`, so `config.json`, `settings.json`, sign-in and trust state write through to the real home
- creates a real `hooks/` directory that symlinks the user's own hook files and adds Zentty's `hooks/zentty.json` (`{"version": 1, "hooks": {...}}`), so nothing is written into the user's `~/.copilot/hooks`; a user file already named `zentty.json` is linked as `user-zentty.json`

Zentty registers the bundled helper for these camelCase events (payloads arrive camelCase; `notification` also carries `hook_event_name` and a snake_case `notification_type`):

- `sessionStart`
- `sessionEnd`
- `userPromptSubmitted`
- `preToolUse`
- `postToolUse`
- `postToolUseFailure`
- `notification`
- `agentStop`
- `errorOccurred`

Entry format: `{"type": "command", "bash": "<command>", "timeoutSec": N}`.

### Current mapping

- `sessionStart` -> PID attach + seed agentStatus at `idle`
- `sessionEnd` -> clear session (lifecycle payload with `state: null`)
- `userPromptSubmitted` -> `running`
- `preToolUse` with the `ask_user` tool (or a Claude-format `AskUserQuestion`) -> `needs-input` (question) with the parsed question text
- `notification` with `notification_type: permission_prompt` -> `needs-input` (approval), text from `message`
- `notification` with `notification_type: elicitation_dialog` -> `needs-input` (question)
- both notification mappings use `strong` (not `explicit`) confidence: the hook is fire-and-forget, so a straggler landing within the post-stop grace window after `agentStop` is dropped
- other `notification` types (`shell_completed`, `agent_completed`, `agent_idle`, ...) -> no-op; they report background work
- `postToolUse` / `postToolUseFailure` -> `running` as `tool-activity` (an approved prompt or answered question resumes the turn). These also fire for subagents, so the reducer never lets Copilot tool activity wake a session that `agentStop` idled
- `agentStop` -> `idle` (turn complete)
- `errorOccurred` -> no-op for now

### Running detection

`userPromptSubmitted` and `agentStop` bracket each turn. libghostty's OSC 9;4 progress state (`TerminalProgressReport.indicatesActivity`) still promotes an `idle` Copilot pane to `running` (`CopilotOSCProgressReducer`), which covers activity that starts without a prompt hook. OSC activity does not resolve a Copilot needs-input state (Copilot keeps its progress up while a dialog waits); only its hooks do.

## Gemini CLI

Zentty injects Gemini hooks automatically for wrapped `gemini` launches by generating a per-pane system-settings overlay and pointing `GEMINI_CLI_SYSTEM_SETTINGS_PATH` at it. The user's real Gemini config is not modified.

The overlay:

- preserves any existing system settings that Gemini would have loaded
- forces `general.enableNotifications = true` for wrapped sessions
- appends Zentty hook commands without removing existing hook commands

Gemini hook commands use the hidden bundled CLI helper:

```sh
"$ZENTTY_CLI_BIN" gemini-hook
```

Zentty registers the helper for these Gemini hook events:

- `SessionStart`
- `SessionEnd`
- `BeforeAgent`
- `AfterAgent`
- `Notification`
- `BeforeTool`

### Current mapping

- `SessionStart` -> PID attach + `starting`
- `BeforeAgent` -> `running`
- `BeforeTool` -> `running` as a blocked-session recovery signal after approval
- `AfterAgent` -> `idle`
- `SessionEnd` -> clear session + PID mapping
- `Notification` with `notification_type = ToolPermission` -> `needs-input` with `approval`

### Terminal notifications

Gemini's built-in terminal notifications still matter for wrapped sessions. Zentty treats:

- `Action required` as approval-needed attention
- `Session complete` as a ready/completion signal

This gives Gemini first-class sidebar and notification behavior even when the hook payload is minimal.

## Kimi CLI

Wrapped `kimi` launches use a per-launch overlay config under Zentty's runtime directory. Zentty reads the active Kimi config source and merges in its hook block for that session.
- For the **legacy Kimi CLI**, it launches Kimi with `--config-file <overlay>`. The user's `~/.kimi/config.toml` is left untouched.
- For the **modern Kimi Code CLI**, because it no longer supports `--config-file`, Zentty creates a temporary home directory overlay, links non-config files, writes the merged config, and isolates the session by pointing the `KIMI_CODE_HOME` environment variable to it. The user's `~/.kimi-code/config.toml` is left untouched.

Kimi's own setup commands are stricter than normal chat turns:

- `kimi login` must run against Kimi's default config location. Zentty now passthroughs `kimi login` and the other Kimi management commands directly to the real Kimi binary so they keep using the default Kimi config.
- `/login` and `/model` inside a wrapped `kimi` session are not reliable because Kimi rejects those flows when launched with `--config` or `--config-file`.
- For model selection in wrapped sessions, prefer `kimi --model <model-id>` or update the default config directly (`~/.kimi/config.toml` or `~/.kimi-code/config.toml`).

Manual fallback commands:

```sh
zentty install kimi-hooks
zentty uninstall kimi-hooks
```

`zentty install kimi-hooks` remains available if you explicitly want a persistent global hook install for debugging or recovery. Set `ZENTTY_KIMI_HOOKS_DISABLED=1` to bypass Zentty's Kimi hook overlay and launch Kimi directly.

Zentty registers these Kimi hooks:

- `SessionStart`
- `SessionEnd`
- `UserPromptSubmit`
- `Stop`
- `Notification` with `matcher = "permission_prompt"`
- `PreToolUse` with `matcher = "AskUserQuestion"`
- `PostToolUse` with `matcher = "AskUserQuestion"`

Each hook calls:

```sh
"$ZENTTY_CLI_BIN" ipc agent-event --adapter=kimi
```

### Current mapping

- `SessionStart` -> PID attach + `starting`
- `UserPromptSubmit` -> `running`
- `Stop` -> `idle`
- `SessionEnd` -> clear session + PID mapping
- `Notification(permission_prompt)` -> `needs-input` with `approval`
- `PreToolUse(AskUserQuestion)` -> `needs-input` with `question`
- `PostToolUse(AskUserQuestion)` -> `running`


## Devin CLI

Wrapped `devin` launches use a per-launch overlay config under Zentty's runtime directory, passed via `devin --config <overlay>`. Devin's `--config` **replaces** the user config (`~/.config/devin/config.json`) rather than layering on top of it, so the overlay is the user's real config (parsed as JSONC) merged with the Zentty hook block for that session. Hooks are collected from every source, so project-level `.devin/hooks.v1.json` / `.devin/config.json` hooks still run alongside ours.

Two consequences worth knowing:

- Devin writes in-session settings changes (permission grants, `/config` edits) back to whatever `--config` path it was given — our disposable overlay. To keep them, Zentty writes a `config.launch.json` snapshot beside the overlay at launch, and after each Devin hook event the CLI diffs the overlay against that snapshot and merges the changed settings (everything except `hooks`) into the real config — `~/.config/devin/config.json` or the user's `--config` file. The real file is re-serialised as plain JSON, so JSONC comments in it are dropped the first time a setting is written back.
- A user-supplied `devin --config <path>` is consumed by the bootstrap and becomes the overlay's merge source, so the user's choice is preserved.

Devin management subcommands (`auth`, `mcp`, `models`, `doctor`, `rules`, `skills`, `plugins`, `cloud`, `list`, `update`, …) and early-exit flags (`--help`, `--version`) bypass Zentty bootstrap so the real `devin` binary handles them unchanged. `-p`/`--print` is intentionally **not** skipped — Devin fires hooks in print mode, so one-shot runs get pane status too. Set `ZENTTY_DEVIN_HOOKS_DISABLED=1` to bypass the overlay entirely.

Zentty registers these Devin hooks, each calling `zentty ipc agent-event --adapter=devin`:

- `SessionStart` -> session register (slug id) + PID attach + `starting`
- `SessionEnd` -> clear session + PID mapping
- `UserPromptSubmit` -> `running`
- `PreToolUse` -> `running`; `ask_user_question` -> `needs-input` with decision text; `run_subagent`/`sidekick` -> registers a subagent
- `PostToolUse` -> `running`; `todo_write` -> task progress from `tool_input.todos`; `run_subagent`/`sidekick`/`read_subagent` -> retires the subagent
- `PermissionRequest` -> `needs-input` with approval text
- `Stop` -> `idle`
- `PostCompaction` -> `running`

### Subagent tracking

Devin has no `SubagentStart`/`SubagentStop` events, so lifecycle is inferred from the `run_subagent` or `sidekick` tool call — which one the model uses depends on the configured model (Fusion models delegate via `sidekick`). `PreToolUse` registers an entry keyed by `tool_use_id` (`run_subagent_N` / `toolu_…`) with `profile` as the agent type and `title` as the nickname; `sidekick` calls carry no profile/title, so the entry is fixed to agent type `sidekick`, nickname `Sidekick`, no model badge. A foreground call's `PostToolUse` retires it; a background call's `PostToolUse` (`is_background: true` / `block: false`) re-keys the entry to the real `agent_id=` parsed from the output (`agent_id=sidekick` for the sidekick — there is exactly one per session, and `read_subagent` with `agent_id: "sidekick"` reads it) so a later `read_subagent` completion can retire it. `subagent_explore` maps to the `swe-1-6` model badge; `subagent_general` inherits the parent model and shows no label.

Hooks fired inside a subagent share the parent's `session_id`/`prompt_id` and carry no `agent_id`. A `Stop` arriving while any tool call is still open is therefore a subagent's own turn end — it stays `running` and retires the oldest tracked entry when the open call isn't `run_subagent`/`sidekick` itself. The parent's `Stop` only fires once it has no calls in flight, so `Stop` with an empty slot set is a real `idle`.

### Session restore

Devin session ids are word slugs (`thorn-angora`), resumable with `devin --resume <slug>`. Restore drafts keep the `.sessionID` identity requirement; the slug is validated (`[a-z0-9][a-z0-9-]*`) before it is interpolated into the resume command.


## Muse Code

Wrapped `muse` launches (Meta's Muse Code CLI) write a per-launch managed hooks file under Zentty's runtime directory and point `TBH_MANAGED_HOOKS_PATH` at it. Muse reads Claude Code-format hooks from that file. The env var **replaces** the `managed_hooks_path` from `~/.config/muse/settings.json` rather than layering on it, so the overlay starts from the managed file the user already had (a user-set env var first, then the settings key, with `~`/`$HOME` expanded) and appends the Zentty hooks. `~/.config/muse` is never written. A nested `muse` inherits its parent's overlay path; that is never used as a source.

Muse scrubs the hook environment down to `PATH`, `HOME`, `MUSE_*` and the names in `managed_hooks_env_vars`. The plan therefore passes `-c managed_hooks_env_vars=[…]` on every run with the Zentty routing variables (`ZENTTY_INSTANCE_SOCKET`, `ZENTTY_INSTANCE_ID`, `ZENTTY_WINDOW_ID`, `ZENTTY_WORKLANE_ID`, `ZENTTY_PANE_ID`, `ZENTTY_PANE_TOKEN`, `ZENTTY_MUSE_PID`). The list is unioned with any list from `settings.json` and any user `-c managed_hooks_env_vars=…`, because Muse refuses a run that sets one key twice. For `exec` the flag goes after the subcommand (Muse rejects it before); otherwise it is prepended (the TUI and `resume` accept it on either side).

Only the TUI, `resume` and `exec` bootstrap. Management subcommands (`login`, `auth`, `plugins`, `skills`, `mcp`, `config`, `serve`, …) and `--help`/`--version` pass straight through. Set `ZENTTY_MUSE_HOOKS_DISABLED=1` to bypass the overlay.

Zentty registers these hooks, each calling `zentty ipc agent-event --adapter=muse`:

- `SessionStart` -> session register (UUID) + PID attach + `starting`
- `SessionEnd` -> clear session + PID mapping
- `UserPromptSubmit`, `PreToolUse`, `PostToolUse`, `PostToolUseFailure` -> `running`
- `PostToolBatch` -> task progress from `write_todos`, and answers an open question when the batch holds `request_user_input`. Muse's own tools (`write_todos`, `request_user_input`) never fire `PreToolUse`/`PostToolUse`.
- `PermissionRequest` -> `needs-input` (approval)
- `Notification`: `permission_prompt` re-asserts a still-pending approval; `question_prompt` -> `needs-input` (decision). It is the only signal that `request_user_input` is waiting, and the question text only arrives with the answer.
- `ToolUseStart` (async) -> `running` once the approved call starts, which is the moment the prompt was answered
- `SubagentStart`/`SubagentStop` -> subagent badge (model from the payload, agent type from the `subagent_spawn` call's `role`)
- `PreCompact`/`PostCompact` -> `running` (`Compacting`)
- `Stop`, `StopFailure`, `Interrupt` (async) -> `idle`. An `Interrupt` whose `turn_id` is not the open turn is a late arrival and is dropped.

### Threads

Muse fires hooks for every thread, not just the root session. Delegated subagents and Muse's internal reminder agents (`skill-reminder`, `scope-reminder`, `goal-reminder`, `verify-reminder`) report their own thread id as `session_id`, and the reminder agents keep running *after* the root `Stop`. The root id is always in `MUSE_SESSION_ID`, which the CLI forwards, so only root-thread events drive the pane. The reminders' `submit_reminder_decision` traffic is always dropped, and so are `SubagentStart`/`SubagentStop` with a `-reminder` id.

A delegated subagent can still block the session. Its `PermissionRequest` or `question_prompt` raises `needs-input` on the root, keyed to the child's thread. Only that thread's `ToolUseStart`/`PostToolBatch` for the asked-about tool answers it, along with the child's next tool completion or its `SubagentStop`. The root's own tool traffic does not.

### Session restore

Muse session ids are UUIDs, resumable with `muse resume <uuid>`. Without one, restore falls back to `muse resume --last` in the pane's working directory.

## Kiro CLI

Wrapped `kiro-cli` launches inject Kiro V3 standalone hooks via a temporary `KIRO_HOME` overlay so the user's real `~/.kiro` stays untouched.

The overlay:

- symlinks every entry of the real Kiro home (`$KIRO_HOME` or `~/.kiro`) except `hooks/`, so settings, sessions, agents, skills and auth write through to the real home
- creates a real `hooks/` directory that symlinks the user's own hook files and adds Zentty's `hooks/zentty.json` (`{"version": "v1", "hooks": [...]}`); a user file already named `zentty.json` is linked as `user-zentty.json`

Only bare `kiro-cli` and `kiro-cli chat` bootstrap. Management subcommands (`login`, `logout`, `whoami`, `settings`, `mcp`, `agent`, `integrations`, …) and early-exit flags (`--help`, `--version`, `--list-models`, `--list-sessions`, `--delete-session`, `--sessions`) pass straight through. Set `ZENTTY_KIRO_HOOKS_DISABLED=1` to bypass the overlay.

Zentty registers these hooks, each calling `zentty ipc agent-event --adapter=kiro <event>`:

- `SessionStart` -> session register + PID attach (no `.starting` lifecycle payload, because Kiro V3 fires `SessionStart` and `UserPromptSubmit` concurrently on turn 1)
- `UserPromptSubmit` -> `running` + PID attach
- `PreToolUse` (matcher `.*`) -> `running`; question tools (`ask_user`, `ask_user_question`, `AskUserQuestion`) -> `needs-input` (`question`)
- `PermissionRequest` -> `needs-input` (`approval`) with tool name and input summary
- `PostToolUse` (matcher `.*`) -> `running` (`tool-activity`, clearing pending approval/question prompts)
- `Stop` -> `idle`
- `SessionEnd` -> clear session + PID mapping

### Session restore

Kiro CLI V3 session ids use `sess_<uuid>` (V2 uses bare UUIDs), resumable with `kiro-cli chat --resume-id <id>`. Without a session id, restore falls back to `kiro-cli chat --resume` in the pane's working directory.

## Pi

Wrapped `pi` launches inject an ephemeral coding-agent extension with `-e <bundle>/pi/extensions/zentty-pi-zentty.js`. The extension shares implementation with OMP via `shared/pi-family/zentty-pi-family-zentty.js` and emits canonical JSON through `zentty ipc agent-event`.

Pi management subcommands (`install`, `remove`, `update`, `list`, `config`, …) and early-exit flags (`--help`, `--version`, `--list-models`, …) bypass Zentty bootstrap so the real `pi` binary handles them unchanged. Set `ZENTTY_PI_HOOKS_DISABLED=1` to launch without the bridge.

### Current mapping

- `session_start` -> `session.start`
- `agent_start` -> `agent.running`
- `agent_end` -> `agent.idle`
- `session_shutdown` -> `session.end`

## Oh My Pi (OMP)

OMP uses the same Pi-lineage extension host and ephemeral `-e` injection pattern as Pi. Zentty prepends `-e <bundle>/omp/extensions/zentty-omp-zentty.js`, sets `ZENTTY_AGENT_CANONICAL_NAME=OMP`, and does not modify the user's OMP config. Management commands from `omp --help` (including `plugin`, `install`, `config`, …) passthrough without bootstrap; set `ZENTTY_OMP_HOOKS_DISABLED=1` to skip the bridge.

### Current mapping

Same lifecycle events as Pi (`session.start`, `agent.running`, `agent.idle`, `session.end`). OMP is a distinct tool in the sidebar (`agent.name` **OMP**, title match leading token `omp` only—not Pi's `π` rules).

## OpenCode

Zentty injects a local OpenCode plugin overlay via the shared agent wrapper. The plugin forwards `session.status`, `session.idle`, permission/question events, and `todo.updated`.

`todo.updated` is normalized inside the plugin into `taskProgressDoneCount` / `taskProgressTotalCount`. The Swift bridge treats those as the authoritative OpenCode task counts and uses them only for the main session's running label.

## Kilo Code

Kilo (Kilo Code CLI, an OpenCode fork) is a bundled manifest agent of family `opencode-plugin`. Zentty injects the same `zentty-opencode-zentty.js` plugin through a per-launch overlay pointed to by `KILO_CONFIG_DIR` — mirroring the OpenCode overlay with the `KILO` env prefix (`KILO_CONFIG`, `KILO_CONFIG_DIR`, `KILO_TUI_CONFIG`, `ZENTTY_KILO_BASE_CONFIG_DIR`).

- `KILO_CONFIG_DIR` is additive in Kilo: the user's `~/.config/kilo` still merges underneath the overlay, and auth/state stay in `~/.local/share/kilo`.
- Theme sync shares the **Sync OpenCode Theme** setting; when enabled, Zentty redirects `XDG_CONFIG_HOME` / `XDG_STATE_HOME` / `KILO_TUI_CONFIG` at the overlay roots and writes `tui.json` + `themes/` there.
- Management subcommands and early-exit flags passthrough unchanged (`kilo auth`, `kilo --version`, …). `kilo run` is intentionally wrapped.
- Set `ZENTTY_KILO_HOOKS_DISABLED=1` to bypass the plugin overlay.
- Resume uses `kilo --session <sessionId>`; session ids match `^ses_[A-Za-z0-9]+$`.
- The sidebar icon is the bundled `AgentIconKilo` template asset.

## Hermes Agent

Wrapped `hermes` launches get persistent status hooks in the active Hermes home (`$HERMES_HOME` or `~/.hermes`). Zentty writes a managed block to `config.yaml` and matching approvals to `shell-hooks-allowlist.json`; foreign hooks and settings are preserved.

Zentty registers these Hermes events:

- `on_session_start` / `on_session_reset` -> `session.start`
- `pre_llm_call`, non-clarify `pre_tool_call`, `post_tool_call`, `post_approval_response` -> `running`
- `post_llm_call` -> `idle`
- `pre_tool_call(clarify)` -> `needs-input` with question or decision text
- `pre_approval_request` -> `needs-input` with approval text
- `on_session_end` / `on_session_finalize` -> `session.end`

Manual control is available with `zentty install hermes-hooks` and `zentty uninstall hermes-hooks`. Disable automatic hook setup with `ZENTTY_HERMES_HOOKS_DISABLED=1`.

When Hermes provides a real session id, Zentty can restore the pane with `hermes --resume <session_id>` and preserves the captured `HERMES_HOME` value.

## Grok Build (Early Beta — May 2026)

Grok Build (the `grok` CLI from xAI) is in early beta. Per Grok's official docs (`~/.grok/docs/user-guide/10-hooks.md`), its "Always trusted" global hook source is `~/.grok/hooks/*.json` — a single JSON file there registers hooks that fire on every grok session with no `/hooks-trust` ceremony and no `/plugins enable`.

Zentty's `GrokHooksInstaller` writes exactly two files into that location:

| Path | Purpose |
|---|---|
| `~/.grok/hooks/zentty-status.json` | Registers all managed events. JSON only — Grok ignores `.sh` files at this depth. |
| `~/.grok/hooks/zentty-status/01-zentty-status.sh` | Thin forwarder that `exec`s `zentty ipc agent-event --adapter=grok`. Lives in a subdirectory so the `*.json` glob doesn't pick it up. |

Zentty provides first-class support:

- **Automatic on first run**: the first time `grok` (or `zentty launch grok`) runs inside a Zentty pane, Zentty drops the two files above. You get "Running (N/M)" for `TodoWrite` task lists and proper `needs-input` badges immediately.
- **Manual**: `zentty install grok-hooks` / `zentty uninstall grok-hooks`.
- `--adapter=grok` plus a Swift-side re-emitter produces canonical `task.progress`, `agent.needs-input`, and `session.start` events alongside the raw forward.
- `SubagentStart` / `SubagentStop` (`subagentId`, `subagentType`) feed the sidebar subagent badge. Grok exposes no per-subagent transcript, so the list shows the agent type without a model.

Disable with `ZENTTY_GROK_HOOKS_DISABLED=1`.

### Schema gotcha (lifecycle events vs tool-use events)

Grok's hook schema strictly forbids a `matcher` field on lifecycle events. From the binary's own runtime log: `"lifecycle hooks () must not specify a matcher in v0"`. Including a matcher on `SessionStart`, `Stop`, `Notification`, etc. silently invalidates the entry — Grok loads the file, drops the bogus event, and you see no firings.

Only `PreToolUse` and `PostToolUse` may specify a `matcher`. Our installer enforces this split: the lifecycle events come out matcher-free; the tool-use events get `matcher: ".*"`. There are Logic tests that pin this shape (`test_grok_hooks_installer_lifecycle_events_have_no_matcher_field`, `test_grok_hooks_installer_tool_use_events_have_matcher_dot_star`).

### Zero external runtime dependencies

The forwarder is a single `exec "$ZENTTY_BIN" ipc agent-event --adapter=grok` line. All payload parsing lives in Swift — see [`GrokCanonicalReEmitter`](../Zentty/AppState/Agent/GrokCanonicalReEmitter.swift). The CLI inspects the forwarded payload and, when it represents a TodoWrite update, an ask/permission prompt, or a SessionStart, fans out an additional `zentty ipc agent-event` request carrying the canonical Agent Status Protocol envelope.

### Diagnostic commands

```bash
grok inspect          # should list our entries under Hooks
# In the Grok TUI:
# /hooks               # opens the hooks/plugins modal
```

`grok inspect`'s Hooks section primarily lists plugin-derived entries, so our settings-file hooks may not show up by name there. The easiest end-to-end check is to launch grok and watch the Zentty sidebar — `Running` ↔ `Idle` transitions plus task progress confirm the forwarders are firing.

### Events with smart detection

Detection runs in Swift inside the `zentty ipc agent-event --adapter=grok` CLI; the shell scripts only forward stdin.

- `PreToolUse` — when `tool_name`/`tool_use.name` resolves to `TodoWrite`/`todo_write`/`WriteTodos`, emits canonical `task.progress` with `done`/`total` derived from the `todos[]` shape (top-level or nested under `tool_use.input` / `tool_input` / `input`).
- `PreToolUse` — when the tool is `AskUserQuestion`/`ask_user_question`/similar, emits canonical `agent.needs-input` with `kind: "question"`.
- `Notification` — emits `agent.needs-input` when `notification_type` is on a structured allowlist (`permission`, `ask`, `question`, …) or the message contains unambiguous words (`permission`, `approve`, `needs input`). Uses word-boundary matching so "Task completed" never falsely triggers needs-input.
- `SessionStart` — emits canonical `session.start` with the session id resolved from any of `session_id`, `session.id`, `context.session_id`, `data.id`, etc.
- `SessionEnd`, `UserPromptSubmit`, `Stop`, `PostToolUse`, etc. — forwarded raw; the `grokAdapter` updates lifecycle state.

### Uninstall cleans up legacy artifacts

Earlier Zentty versions wrote to several places that Grok does not actually read as hook sources: `~/.grok/user-settings.json`, `~/.grok/hooks-paths`, and a plugin manifest at `~/.grok/plugins/zentty-status/`. None of these fire hooks, but they linger on disk for users upgrading. `zentty uninstall grok-hooks` removes the current layout AND all of those legacy artifacts so re-installing leaves a clean state.

See the [Agent Status Protocol](agent-status-protocol.md) for the canonical events Zentty expects.

Feedback via `/feedback` inside Grok is welcome.

## Custom agents (manifests)

Zentty supports declarative agent manifests: a JSON file that describes how to wrap an agent CLI without touching Zentty's source. Manifests are loaded from, in order (later sources override earlier ones by `id`):

1. The bundled `ZenttyResources/agents/*.json` directory (`kilo.json` ships there).
2. Each directory in `ZENTTY_AGENT_MANIFEST_DIRS` (colon-separated, in order).
3. `~/.config/zentty/agents/*.json`.

Malformed manifests are logged and skipped. At launch, Zentty materializes a thin wrapper per manifest under its runtime directory (`agent-wrappers/<id>/<binary>`) and puts those directories on `PATH`, so typing the binary name inside a pane resolves through Zentty's bootstrap.

### Schema

```jsonc
{
  "schemaVersion": 1,                // required, must be 1
  "id": "my-agent",                  // ^[a-z0-9][a-z0-9-]*$; must not collide with a builtin agent id
  "displayName": "My Agent",         // unique across manifests and builtin display names; no ';', '=', ','
  "binaries": ["my-agent"],          // non-empty; no ';', '=', ','; these names get wrapper shims
  "family": "canonical",             // "canonical" or "opencode-plugin"
  "canonical": {                     // optional, canonical family only
    "env": {"MY_AGENT_EVENT_COMMAND": "{cliBin} ipc agent-event"},
    "prependArguments": []
  },
  "opencodePlugin": {                // required when family is "opencode-plugin"
    "envPrefix": "MYAGENT",          // produces MYAGENT_CONFIG_DIR, MYAGENT_TUI_CONFIG, ZENTTY_MYAGENT_BASE_CONFIG_DIR
    "configDirName": "my-agent",     // ~/.config/my-agent, xdg-config-home/my-agent, xdg-state-home/my-agent
    "siblingBinary": ".my-agent"     // optional; launcher-side sibling binary like .opencode/.kilo
  },
  "passthrough": {                   // optional; bypasses the bootstrap
    "subcommands": ["auth", "help"],
    "flags": ["-h", "--help", "--version"]
  },
  "resume": {                        // optional; enables session restore
    "command": "my-agent --resume {sessionId}",
    "sessionIdPattern": "^ses_[A-Za-z0-9]+$"
  },
  "fork": {                          // optional; enables Fork Agent Conversation
    "command": "my-agent --resume {sessionId} --fork",
    "sessionIdPattern": "^ses_[A-Za-z0-9]+$"
  },
  "icon": "AgentIconMyAgent"         // optional; asset-catalog image name for the menu-bar icon
}
```

`{sessionId}` and `{workingDirectory}` are the only template variables in `resume.command`; when `sessionIdPattern` is set, captured ids are validated against it before substitution (a non-matching id makes the restore ineligible rather than building a bad command). `fork.command` uses the same variables and validation, but must contain `{sessionId}`: a fork branches one specific conversation, so a template without it leaves the agent not forkable. `id` must not equal a builtin agent id; `displayName` must not equal a builtin display name or another manifest's. Both rules are enforced at load time — a violating manifest is skipped.

### `opencode-plugin` family

For OpenCode forks that share the plugin/config-dir layout (OpenCode, Kilo, …). Zentty builds a per-launch overlay containing a copy of the source config plus `plugins/zentty-opencode-zentty.js`, then sets `<ENVPREFIX>_CONFIG_DIR` at it. The plugin emits canonical events via `zentty ipc agent-event`. The bundled Kilo manifest (passthrough list abridged) is an example:

```json
{
  "schemaVersion": 1,
  "id": "kilo",
  "displayName": "Kilo Code",
  "binaries": ["kilo"],
  "family": "opencode-plugin",
  "icon": "AgentIconKilo",
  "opencodePlugin": {
    "envPrefix": "KILO",
    "configDirName": "kilo",
    "siblingBinary": ".kilo"
  },
  "passthrough": {
    "subcommands": ["auth", "session", "help"],
    "flags": ["-h", "--help", "-v", "--version"]
  },
  "resume": {
    "command": "kilo --session {sessionId}",
    "sessionIdPattern": "^ses_[A-Za-z0-9]+$"
  },
  "fork": {
    "command": "kilo --session {sessionId} --fork",
    "sessionIdPattern": "^ses_[A-Za-z0-9]+$"
  }
}
```

### `canonical` family

For agents that can emit the [Agent Status Protocol](agent-status-protocol.md) themselves. Zentty sets `ZENTTY_AGENT_TOOL`, `ZENTTY_AGENT_CANONICAL_NAME`, and the manifest's `canonical.env` (with `{cliBin}` expanded to `ZENTTY_CLI_BIN`), prepends `canonical.prependArguments`, and emits a `session.start` event before exec. The agent's hooks are expected to call `$ZENTTY_AGENT_EVENT_COMMAND` (or an env var it points at) per the protocol doc. Example:

```json
{
  "schemaVersion": 1,
  "id": "my-agent",
  "displayName": "My Agent",
  "binaries": ["my-agent"],
  "family": "canonical",
  "canonical": {
    "env": { "MY_AGENT_EVENT_COMMAND": "{cliBin} ipc agent-event" }
  },
  "passthrough": { "flags": ["--version", "--help"] },
  "resume": {
    "command": "my-agent --resume {sessionId}",
    "sessionIdPattern": "^agent_[a-z0-9]+$"
  }
}
```

If `ZENTTY_CLI_BIN` is not in the launch environment, the canonical plan degrades to a direct launch (no env expansion, no prelaunch `session.start`).
