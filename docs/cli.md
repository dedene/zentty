# Zentty CLI

Zentty includes an embedded `zentty` CLI for scripting windows, worklanes, and panes.

Most commands must run inside a Zentty pane because they use pane environment variables such as `ZENTTY_INSTANCE_SOCKET`, `ZENTTY_WINDOW_ID`, `ZENTTY_WORKLANE_ID`, `ZENTTY_PANE_ID`, and `ZENTTY_PANE_TOKEN`. Commands that target another pane can use selector flags when a control token is available.

## Open a Folder From Outside Zentty

To open a new window at a directory from a script, a URL handler, or another app, hand the folder to Zentty through LaunchServices:

```bash
open -a Zentty ~/Development/my-project
```

This reaches the running instance, or launches Zentty first if it is not running. Finder's "Open With" and dropping a folder on the Dock icon do the same. A file opens its parent folder.

## Common Selectors

Pane and layout commands accept these selector flags unless noted otherwise:

- `--window-id <window-id>`: target a specific window.
- `--worklane-id <worklane-id>`: target a specific worklane.
- `--pane-id <pane-id>`: target a specific pane by ID.
- `--pane-index <pane-index>`: target a specific 1-based pane index within the selected worklane.
- `--pane-token <pane-token>`: authorize out-of-pane control. The token only authenticates; it does not pick the pane. Outside the target pane, also pass `--pane-id` (or `--worklane-id` / `--window-id`) to say which pane you mean.

Discovery commands accept:

- `--window-id <window-id>`: filter by window.
- `--worklane-id <worklane-id>`: filter by worklane.
- `--include-control-token`: include pane control tokens in JSON output.
- `--json`: output JSON.

## Version

Show the running Zentty version and bundled git commit.

```bash
zentty version
```

## Discovery

List windows, worklanes, and panes.

```bash
zentty list [--window-id <window-id>] [--worklane-id <worklane-id>] [--include-control-token] [--json]
zentty list windows [--json]
zentty list worklanes [--window-id <window-id>] [--worklane-id <worklane-id>] [--include-control-token] [--json]
zentty list panes [--window-id <window-id>] [--worklane-id <worklane-id>] [--include-control-token] [--json]
```

Aliases:

```bash
zentty window list [--json]
zentty worklane list [--window-id <window-id>] [--worklane-id <worklane-id>] [--include-control-token] [--json]
zentty pane list [--window-id <window-id>] [--worklane-id <worklane-id>] [--include-control-token] [--json]
```

`zentty pane list` defaults to the calling pane's current worklane when no window or worklane filter is provided. Use `zentty list panes` for broader discovery.

Examples:

```bash
zentty list
zentty list panes --json
zentty list panes --worklane-id wl_123 --include-control-token --json
```

## Select

Resolve a single pane target and print its IDs.

```bash
zentty select pane [--window-id <window-id>] [--worklane-id <worklane-id>] [--pane-id <pane-id>] [--pane-index <pane-index>] [--shell] [--include-control-token]
```

Options:

- `--shell`: print `export ...` lines for the selected pane.
- `--include-control-token`: include `ZENTTY_PANE_TOKEN` when printing shell exports.

Examples:

```bash
zentty select pane --pane-index 2
zentty select pane --pane-index 2 --shell --include-control-token
```

## Split

Split a pane in a direction. `hsplit` is an alias for `split right`; `vsplit` is an alias for `split down`.

```bash
zentty split [right|left|up|down] [--equal|--golden|--ratio <ratio>] [selectors] [-- <command> ...]
zentty hsplit [--equal|--golden|--ratio <ratio>] [selectors] [-- <command> ...]
zentty vsplit [--equal|--golden|--ratio <ratio>] [selectors] [-- <command> ...]
```

Options:

- `--equal`: split into equal halves.
- `--golden`: split using the golden ratio, with the focused pane around 62%.
- `--ratio <ratio>`: set the focused pane percentage, for example `60`.

To run a program in the new pane, put `--` before the program name and its
arguments, for example `zentty split right -- claude`. With `split`, always
write the direction before `--`. With `hsplit` or `vsplit`, omit the direction:
`zentty hsplit -- claude`.

Put Zentty options, such as `--equal` or `--pane-index 2`, before `--`.
Everything after it is passed to the program, not treated as a Zentty option.

If you leave out the program (`zentty split right --`), the new pane opens a
normal shell.

Examples:

```bash
zentty split right
zentty split down --equal
zentty hsplit --ratio 70
zentty vsplit --pane-index 2
zentty split right -- claude
zentty split down --equal -- codex --model gpt-5.2
zentty hsplit --pane-index 2 -- npm run dev
zentty vsplit -- python3 -m http.server 8000
```

## Grid

Turn the selected pane into a fixed rows-by-columns grid.

```bash
zentty grid <rows>x<columns> [options] [-- <command> ...]
```

By default, a command after `--` runs in every grid pane, including the source pane. Use `--new-only` to leave the source pane untouched and run the command only in panes Zentty creates for the grid.

Options:

- `--focus source|first|last`: choose the focused pane after the grid is created. Default: `source`.
- `--new-only`: run the command only in newly-created panes.
- `--include-source`: explicitly run the command in the source pane too. This is the default.
- `--window-id <window-id|new>`: target an existing window, or use `new` to create a new window for the grid.
- `--worklane-id <worklane-id|new>`: target an existing worklane, or use `new` to create a new worklane for the grid.
- `--pane-id <pane-id>`: select the source pane by ID.
- `--pane-index <pane-index>`: select the source pane by 1-based index within the selected worklane.
- `--pane-token <pane-token>`: authorize out-of-pane control. Pair it with `--pane-id` (or `--worklane-id` / `--window-id`) when running outside the source pane.

When `--window-id new` or `--worklane-id new` is used, Zentty still uses the selected source pane as the context for the new grid. A new worklane inherits the source pane's working directory and local Ghostty configuration where possible. A new window inherits the source pane's working directory.

Examples:

```bash
zentty grid 2x2
zentty grid 3x3 -- claude
zentty grid 2x3 -- codex --model gpt-5.2
zentty grid 2x2 --new-only -- claude
zentty grid 2x2 --worklane-id new -- claude
zentty grid 2x2 --window-id new -- claude
```

## Layout

Apply a layout preset to the selected pane's worklane.

```bash
zentty layout <preset> [-v|--vertical] [selectors]
```

Presets:

- `full`
- `halves`
- `thirds`
- `quarters`
- `golden-wide`
- `golden-narrow`
- `golden-tall`
- `golden-short`
- `reset`

Options:

- `-v, --vertical`: apply vertically as panes per column instead of horizontally as columns.

Examples:

```bash
zentty layout halves
zentty layout thirds --vertical
zentty layout reset
```

## Pane Commands

### List Panes

List panes in the current worklane by default.

```bash
zentty pane list [--window-id <window-id>] [--worklane-id <worklane-id>] [--include-control-token] [--json]
```

### Focus

Focus a pane by index, pane ID, or direction.

```bash
zentty pane focus [<pane-index|pane-id|left|right|up|down>] [selectors]
```

Examples:

```bash
zentty pane focus 2
zentty pane focus left
zentty pane focus --pane-id pn_123
```

### Close

Close a pane. With no positional target, closes the current or selected pane.

```bash
zentty pane close [<pane-index|pane-id>] [selectors]
```

Examples:

```bash
zentty pane close
zentty pane close 2
zentty pane close --pane-id pn_123
```

### Fork

Fork the agent conversation running in a pane into a new pane. The new pane runs the agent's own fork command in the agent's working directory, so the original conversation keeps running. With no positional target, forks the current or selected pane. Prints the new pane ID.

```bash
zentty pane fork [<pane-index|pane-id>] [--down | --worklane] [selectors]
```

Options:

- `--down`: open the fork below the source pane.
- `--worklane`: open the fork in a new worklane.

Without either flag the fork opens to the right of the source pane, or wherever `agents.fork_destination` in `config.toml` points.

Forkable agents and the command Zentty runs:

| Agent | Fork command |
| --- | --- |
| Claude Code | `claude --resume <id> --fork-session` |
| Codex | `codex fork <id>` |
| OpenCode | `opencode --session <id> --fork` |
| Droid | `droid --fork <id>` |
| Grok Build | `grok --resume <id> --fork-session` |
| Pi | `pi --fork <id>` |
| Kilo Code | `kilo --session <id> --fork` |
| Other agent definitions with a `fork` block | the definition's `fork.command` |

Other agents have no fork command. Forking also needs the session ID the agent reports to Zentty and a local pane; otherwise the command fails with the reason.

Examples:

```bash
zentty pane fork
zentty pane fork 2 --down
zentty pane fork --pane-id pn_123 --worklane
```

### Zoom

Toggle zoomed-out pane view for the selected pane.

```bash
zentty pane zoom [selectors]
```

### Resize

Resize the focused pane by direction or set a column width percentage.

```bash
zentty pane resize <left|right|up|down|percentage> [selectors]
```

Examples:

```bash
zentty pane resize left
zentty pane resize 60%
```

### Move

Move a pane to another worklane, in the same window or in another one. With no positional target, moves the current or selected pane.

```bash
zentty pane move [<pane-index|pane-id>] --to-worklane <worklane-id|new> [--follow] [selectors]
```

- `--to-worklane <worklane-id>`: an existing worklane, in the pane's window or in another window. Find IDs with `zentty list worklanes`.
- `--to-worklane new`: a new worklane in the pane's window. Prints the ID of the worklane the pane is in afterwards.
- `--follow`: select the destination worklane and focus the moved pane.

The pane keeps running: its terminal is moved, not restarted.

Without `--follow` the view stays where it is: no window is raised, each window keeps its active worklane, and the destination worklane keeps its focused pane. If the moved pane had the focus on screen, focus passes to a neighbouring pane. One more thing changes the view: when the move leaves the worklane that was on screen without panes, a move within a window selects the destination instead, and a move to another window leaves that window showing its first worklane (see below). Within a window, a worklane left without panes goes away, unless it still holds a float opened with `float new --temporary`, which keeps it in the background. A move to another window removes such a worklane too, its `--temporary` floats included. With `--follow` the destination worklane is selected and the moved pane is focused (in another window it selects and focuses there, and that window is not raised either).

The command fails and changes nothing when:

- the pane is floating, picture-in-picture, or minimized. Dock it first with `zentty pane dock --pane-id <pane-id>`.
- the pane's window or the destination window has a pane drag, a divider drag, a float or picture-in-picture drag or resize, or a worklane preview in progress. The error names the window; try again once it ends. Nothing was moved, so retrying is safe.
- no window has the destination worklane, or two or more other windows have a worklane with that ID. A worklane in the pane's own window wins over the same ID elsewhere.

Moving a pane to the worklane it is already in, or the only pane of a worklane to `new`, succeeds and changes nothing, except that with `--follow` it still selects that worklane and focuses the pane, as `zentty pane focus` would. Overlays do not count as panes, so a pane that owns one is still alone; a floating pane counts, unless it was opened with `float new --temporary`, so a tile next to such a float is alone too. The CLI gives up on a request after 2 seconds, and the move may have completed by then.

Repeating a move is safe when it runs inside the pane it moves, with no pane argument: the second call finds the pane in its new worklane and does nothing. From anywhere else, list panes again before you retry. A pane index names whichever pane holds that place now, so a retry by index can move a different pane. A pane's ID does not change when it moves, but its token stays bound to where it was (see below).

Overlays:

- Within a window, a pane overlay (`zentty overlay open --placement pane`) moves with its pane. A worklane overlay (the default placement) stays in its worklane, held by another pane there, and closes with the worklane when the pane was the last one in it.
- Moving a pane to another window closes its pane overlays. Its worklane overlays stay in the source window on the same terms.
- A worklane overlay that stays is held by a pane that is still in the worklane. `zentty overlay list` shows it for that pane, `zentty overlay close` from that pane closes it, and, like every overlay, it is not saved with the workspace.
- The "Move to worklane" menu does the same: both go through the same worklane store code.

Moving a pane to another window also:

- closes the source window when that was its last pane. A floating pane counts, unless it was opened with `float new --temporary`: a window left with only such floats closes, and they close with it. Overlays still open in that window close with it.
- makes the source window show its first worklane when the pane was the last one in the worklane it displayed.

Known limitation: the moved pane's shell keeps its old `ZENTTY_WORKLANE_ID` and `ZENTTY_WINDOW_ID`, and its pane token stays bound to the old location. Run inside the pane without a pane selector, `zentty pane` commands such as `pane focus` and `pane close` still reach it. With `--pane-id`, the token from before the move, including the shell's own `ZENTTY_PANE_TOKEN`, is refused: `invalid_pane_token` after a move within a window, and after a move to another window too once `--window-id` names the new window (without it, `pane_not_found`). Find the pane's new location and a token for it with `zentty list panes --include-control-token --json`. `zentty pane list`, `zentty select pane`, `zentty server`, and the tmux shim, run from inside the moved pane, act on the old location.

Examples:

```bash
zentty pane move --to-worklane wl_123
zentty pane move 2 --to-worklane wl_123 --follow
zentty pane move --pane-id pn_123 --pane-token "$TOKEN" --to-worklane new
```

### Send Text

Type text into a pane, then press Enter.

```bash
zentty pane send [<pane-index|pane-id>] [--no-enter] [--paste] [--force] [selectors] -- <text...>
```

The text after `--` is typed as if from the keyboard. Without `--`, the text is read from stdin when stdin is a pipe or a file, and one trailing newline is dropped. Empty text is an error, so an empty variable never turns into a bare Enter; to press Enter alone, use `pane send-key <pane> Enter`. Enter follows after a short pause, so programs that read input in chunks see a submit instead of a pasted newline.

Text with more than one line is always delivered as a paste, so a shell does not run each line as it arrives.

- `--no-enter`: type the text without pressing Enter.
- `--paste`: deliver the text as a paste. The program receives a bracketed paste when it asked for one.
- `--force`: send even when the agent in the target pane is mid-turn or showing a prompt.

The destination must be named, with a positional pane index or ID, or with `--pane-id`, `--pane-index`, or `--worklane-id`. To send to your own pane, pass its ID. If you moved that pane since its shell started, list panes again first: its old token no longer matches (see [Move](#move)).

If an agent in the target pane is mid-turn, or is showing an approval, decision, or sign-in prompt, the command fails and sends nothing unless you pass `--force`. Typed characters can act as menu hotkeys in those prompts, and Enter picks the highlighted option. An agent asking a question or waiting for plain input, an idle agent, and a stopped agent are fine to send to. A pane whose terminal has not started yet, for example right after a restore, fails with `pane_unavailable` instead of losing the text.

Examples:

```bash
zentty pane send 2 -- npm test
zentty pane send 2 --no-enter -- 'git commit -m "'
git diff | zentty pane send 3 --paste
zentty pane send --pane-id pn_123 --pane-token "$TOKEN" -- yes
```

### Send Keys

Press one or more keys in a pane.

```bash
zentty pane send-key [<pane-index|pane-id>] <key>... [--force] [selectors]
```

Key names are case-insensitive: `Enter`, `Escape`, `Tab`, `BTab`, `Space`, `BSpace`, `Up`, `Down`, `Left`, `Right`, `S-Up` (and the other arrows), `Home`, `End`, `PageUp`, `PageDown`, `Insert`, `Delete`, `F1` to `F12`, `C-<letter>` for Control, and `M-<key>` for Meta. Any single character is sent as typed. An unknown name fails instead of being typed.

Named keys go through the terminal's key encoder, so arrows and function keys produce the sequences the running program expects. A leading pane index or ID picks the pane; as with `pane send`, the destination must be named.

`pane send-key` follows the same agent rule as `pane send`, and `--force` overrides it. `C-c` and `Escape` on their own always go through, so interrupting an agent never needs `--force`.

Examples:

```bash
zentty pane send-key 2 C-c
zentty pane send-key 2 Up Enter
zentty pane send-key --pane-id pn_123 --pane-token "$TOKEN" Escape
```

### Read

Print a pane's screen. Defaults to the calling pane.

```bash
zentty pane read [<pane-index|pane-id>] [--lines <n>] [--scrollback] [--json] [selectors]
```

- `--lines <n>`: only the last `n` lines.
- `--scrollback`: include scrollback history, not just the visible screen.
- `--json`: output an object with `paneID`, `worklaneID`, `windowID`, `columns`, `rows`, `includesScrollback`, `lineLimit`, and `text`.

Examples:

```bash
zentty pane read 2 --lines 20
zentty pane read --pane-id pn_123 --pane-token "$TOKEN" --scrollback > pane.log
```

## Worklane Commands

### List Worklanes

List worklanes.

```bash
zentty worklane list [--window-id <window-id>] [--worklane-id <worklane-id>] [--include-control-token] [--json]
```

### Color

Set, clear, or list sidebar colors for worklanes.

```bash
zentty worklane color [<color|reset|default>] [--id <worklane-id>] [--list]
```

Colors:

```text
red orange amber yellow lime green teal cyan blue indigo purple pink
```

Examples:

```bash
zentty worklane color blue
zentty worklane color reset
zentty worklane color --id wl_123 purple
zentty worklane color --list
```

## Window Commands

### List Windows

List windows.

```bash
zentty window list [--json]
```

## Events

Stream workspace events until interrupted.

```bash
zentty events [--json] [--type <type>]... [selectors]
```

- `--json`: print one JSON object per line (NDJSON). Without it, each event is one readable line.
- `--type <type>`: only events of this type (`agent.phase`) or family (`pane`, also written `pane.*`). Repeat it to select several. A name that matches no event type fails.

Every JSON event has a versioned envelope, `{"v":1,"type":"...","ts":"..."}`, with ISO 8601 UTC timestamps. The other fields depend on the type, and absent fields are left out:

| Type | Fields |
| --- | --- |
| `stream.ready` | First line. Every change after it is reported. |
| `stream.dropped` | `count`. Events were dropped because the reader fell behind. |
| `worklane.created`, `worklane.closed` | `window`, `worklane` |
| `worklane.activated` | `window`, `worklane`, `pane` |
| `pane.created`, `pane.closed`, `pane.focused` | `window`, `worklane`, `pane` |
| `pane.moved` | `window`, `worklane`, `pane`, `from_worklane` |
| `agent.phase` | `window`, `worklane`, `pane`, `agent`, `phase`, `previous_phase`, `interaction` |
| `attention.raised` | `window`, `worklane`, `pane`, `agent`, `attention`, `interaction` |
| `attention.cleared` | `window`, `worklane`, `pane`, `agent`, `previous_attention` |

`pane.focused` reports a worklane's focused pane changing, in background worklanes too. `worklane.activated` reports a window switching to another worklane, with that worklane's focused pane. Together they tell which pane each window shows.

`phase` is `starting`, `running`, `needs-input`, `unresolved-stop`, `idle`, or `exited` when the agent leaves the pane. `interaction` is `approval`, `question`, `decision`, `auth`, or `generic-input` while an agent needs input. `attention` is `needs-input`, `unresolved-stop`, `ready`, or `check-back`.

The stream covers every window of the Zentty instance the command talks to, and only that instance. It needs a pane token, like the pane commands: inside a pane the environment provides one, and from outside pass `--pane-id` and `--pane-token`. A reader that stops reading loses events rather than slowing Zentty down, and finds a `stream.dropped` line with the count when it catches up.

Examples:

```bash
zentty events --json --type agent.phase --type attention
zentty events --json | jq -c 'select(.type == "attention.raised")'
```

## Agent History

Search earlier Claude Code, Codex, Grok and opencode sessions that Agent History has indexed. Run these from a Zentty pane, with Agent History turned on in Settings › Agent History. [Agent History settings](configuration.md#agent-history-settings) explains what the index holds and what it redacts.

```bash
zentty history search <query...> [--all] [--agent <name>] [--limit <n>] [--json]
zentty history show <session-id> [--all] [--agent <name>] [--turns <n>] [--json]
```

- `search` matches session titles, branches, repository and folder names, the files, commands, commits and pull requests a session touched, and the conversation itself. The query takes the palette's operators: `agent:`, `repo:`, `branch:`, `before:YYYY-MM-DD` and `after:YYYY-MM-DD`. Dates are local; `before:` leaves that day out and `after:` includes it. Text in double quotes is matched as one phrase, so quote it for the shell too: `'"connection reset"'`. A query can be up to 200 characters. Put terms that start with `-` after `--`. `--limit` defaults to 10 and goes up to 50.
- `show` prints the most recent turns of one session, oldest first. `--turns` defaults to 20 and goes up to 200. A turn over 4 KB is cut and marked `[truncated]`. If the answer would still be too large, the oldest turns are dropped and the output says how many it shows.
- `--agent <name>`: only sessions from `claude`, `codex`, `grok` or `opencode`. For `show`, use it when two agents have a session with the same ID; without it you get the one updated most recently.
- `--all`: look in every project. This only works when **Allow agents to search all projects** is on in Settings › Agent History. It's off by default.
- `--json`: print JSON instead of text.

Without `--all`, both commands only see sessions from the calling pane's project. In a git repository that's the repository and all its worktrees. Outside one, it's the pane's folder and the folders below it; in your home folder, only sessions started in the home folder itself count. The commands take no pane selectors, so the project always comes from the pane they run in. A pane on another machine has no local project, so only `--all` works there. Sessions you removed from Agent History and sessions in excluded folders never appear.

The text output lists each session with its agent, branch, folder, last update and `live` if it's running in a Zentty pane right now. Under that comes what matched (`You: …`, `Branch: …`, `Ran: …`) and a resume command (or the session ID when there is none). Titles, snippets and turns are quoted from past sessions. Control characters in them are printed escaped, and the output ends with a reminder to treat that text as data, not instructions.

JSON output uses ISO 8601 UTC timestamps and leaves out absent values:

- `search`: `scope` (`project` or `all`), `project` (the project's root folder), `indexedSessions`, `complete`, `contentIsUntrusted` (always `true`) and `results`. `complete` is `false` while the index is still being built, so older sessions may be missing. Each result has `agent`, `sessionId`, `title`, `cwd`, `branch`, `updatedAt`, `live`, `match` and `resumeCommand`. `match` is `{role, at, snippet}` when the conversation matched, otherwise `{field, value}` with `field` set to `title`, `branch`, `repo`, `folder`, `path`, `command`, `commit` or `pr`.
- `show`: `scope`, `project`, `agent`, `sessionId`, `title`, `cwd`, `branch`, `model`, `effort`, `createdAt`, `updatedAt`, `live`, `totalTurns`, `omittedTurns`, `turns`, `resumeCommand` and `contentIsUntrusted`. Each turn has `role` (`user` or `agent`), `at`, `text` and `truncated`.

`resumeCommand` reopens the session in its agent. Run it from the session's folder (`cwd`). It's left out when Zentty can't build a safe resume command for the session.

Bad arguments, such as `--limit 99` or an unknown agent, fail with a usage error before the CLI contacts Zentty. Other failures print one line to stderr starting with `zentty history` and exit with a non-zero status:

| Situation | Message |
| --- | --- |
| Not run from a Zentty pane | `zentty history must run inside a Zentty pane.` |
| Agent History is off | `Agent History is turned off. …` |
| `--all` while the setting is off | `Searching all projects is turned off. …` |
| A remote pane, or a pane with no known folder | `… so its project is unknown.` |
| The session is unknown or outside the project | `No session <id> in this project's Agent History.` |
| The index is still starting, damaged, or from a newer Zentty | A line that says which, usually pointing to Settings › Agent History |
| `config.toml` was unreadable when Zentty started | `Agent History is paused because Zentty's config.toml can't be read, …` |
| No answer within about 5 seconds | `Agent History didn't answer in time. Try a narrower query.` |
| The running Zentty predates Agent History | `This Zentty version doesn't support Agent History. …` |

Examples:

```bash
zentty history search "virtual display timeout"
zentty history search agent:codex branch:feat/agent-history migration --json
zentty history show 3f2a9c1e-6d1b-4c7e-9a2f-0b1c2d3e4f50 --turns 40
```

## Notifications

Send a pane-local Zentty notification.

```bash
zentty notify --title <title> [--subtitle <subtitle>] [--no-inbox] [--silent]
```

Options:

- `--title <title>`: notification title.
- `--subtitle <subtitle>`: optional notification subtitle.
- `--no-inbox`: do not add the notification to Zentty's inbox.
- `--silent`: suppress the notification sound.

Example:

```bash
zentty notify --title "Agent ready" --subtitle "Review the result"
```

## Agent Teams

Start an agent or a tmux-based orchestrator so its teammates open as Zentty panes. Run these from a Zentty pane. See [Agent Teams and tmux-based agent tools](agent-teams.md) for supported tools and tmux commands.

```bash
zentty launch --teams claude [ARGS...]
zentty launch claude --teams [ARGS...]
zentty launch --tmux-shim [--] [COMMAND [ARGS...]]
```

- `--teams` launches an integrated agent with Zentty's tmux command on `PATH`. For Claude Code it also turns on agent teams.
- `--tmux-shim` runs any command the same way, or your login shell when no command is given.

Examples:

```bash
zentty launch --teams claude
zentty launch --tmux-shim -- omc team 2:claude "review the auth flow"
zentty launch --tmux-shim
```

## Agent Integrations

Install or remove shell hook integrations managed by Zentty.

```bash
zentty install <cursor-hooks|kimi-hooks>
zentty uninstall <cursor-hooks|kimi-hooks>
```

Examples:

```bash
zentty install cursor-hooks
zentty uninstall kimi-hooks
```
