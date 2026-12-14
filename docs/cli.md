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

The destination must be named, with a positional pane index or ID, or with `--pane-id`, `--pane-index`, or `--worklane-id`. To send to your own pane, pass its ID.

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

### Rename Pane

Give a pane a title, or clear it. The title replaces the labels Zentty derives from the working directory in the sidebar, the titlebar, and the pane border. Without `--pane-id` or `--worklane-id` it renames the calling pane.

```bash
zentty pane rename [<title>] [--pane-id <pane-id>] [--worklane-id <worklane-id>] [--clear]
```

- `--pane-id <pane-id>`: rename this pane. It is looked up in the calling pane's worklane, or in the one `--worklane-id` names.
- `--worklane-id <worklane-id>`: without `--pane-id`, rename the focused pane of that worklane. It can be in another window.
- `--clear`: remove the title. Give either a title or `--clear`, not both.

Examples:

```bash
zentty pane rename "api server"
zentty pane rename --pane-id pn_123 "tests"
zentty pane rename --clear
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

### Rename Worklane

Give a worklane a title, or clear it. The title shows as a header above the worklane in the sidebar and to the left of the proxy icon in the titlebar. Defaults to the calling pane's worklane.

```bash
zentty worklane rename [<title>] [--id <worklane-id>] [--clear]
```

- `--id <worklane-id>`: rename this worklane. It can be in another window.
- `--clear`: remove the title. Give either a title or `--clear`, not both.

Examples:

```bash
zentty worklane rename "release"
zentty worklane rename --id wl_123 "docs"
zentty worklane rename --clear
```

## Window Commands

### List Windows

List windows.

```bash
zentty window list [--json]
```

## Floating Panes

A pane can leave the tiled layout and float above its worklane. A float can also be put away as picture in picture (a small live view in a corner) or minimized to a pill in the bottom bar. Every change keeps the same pane and process; nothing restarts.

```bash
zentty pane float [<pane-index|pane-id>] [selectors]
zentty pane dock [<pane-index|pane-id>] [selectors]
zentty pane pip [<pane-index|pane-id>] [--corner <corner>] [selectors]
zentty pane minimize [<pane-index|pane-id>] [selectors]
zentty pane restore [<pane-index|pane-id>] [selectors]
zentty float new [--cwd <dir>] [--temporary] [selectors] [-- <command> ...]
zentty float list [--json] [selectors]
zentty float hide [selectors]
zentty float show [selectors]
```

- `pane float|dock|pip|minimize|restore` take a pane index or ID and default to the calling pane. Indexes follow `pane list`: tiles first, then floats in the order they were created.
- Each command sets a target state, so repeating it does nothing. `pip` and `minimize` float a tile first. The only tile left in a worklane stays a tile: `float`, `pip` and `minimize` on it fail with "Pane … is the only tile in its worklane and stays docked", so split or open another pane first.
- `pane float` floats a tile, or brings a picture-in-picture pane or pill back as a float and focuses it. `pane restore` brings those back the same way, and also raises and focuses a pane that is already floating; on a tile it fails. `pane dock` puts a float back in the column it came from.
- `--corner <corner>`: where `pane pip` puts the pane, one of `top-left`, `top-right`, `bottom-left`, `bottom-right`. Without it a pane already in a corner stays there and others go bottom-right. A corner holds two panes; a third sends the oldest to the bottom bar. Picture-in-picture panes and pills never hold keyboard focus.
- `float new` opens a focused float in the calling pane's worklane and prints its pane ID. It starts in that pane's directory unless `--cwd` is given. A command after `--` is typed into its shell, so the float stays open when the command ends.
- `--temporary`: the float is not restored when Zentty relaunches and does not keep its worklane open.
- `float list` lists the worklane's floats. `--json` gives `index`, `id`, `worklaneID`, `title`, `mode` (`floating`, `pip`, `minimized`), `frame` for a float (fractions of the canvas, origin top-left), `corner` for a picture-in-picture pane, `status` (`working`, `needs-input`, `done`, `stopped`, `check-back`, `running`, `idle`), `isFocused`, `isHidden`, and `isTemporary`, plus `windowID`, `workingDirectory` and `agentTool` when known. `pane list` also reports `mode` for floats.
- `float hide` hides the worklane's floats and picture-in-picture panes (pills stay). `float show` brings them back. Hidden panes keep running.

These commands act on the pane's own worklane even when you are looking at another one, and never switch worklanes. While a pane is being dragged they fail with a message to retry.

Examples:

```bash
zentty pane float 2
zentty pane pip 2 --corner top-left
zentty float new --cwd ../api -- npm run dev
zentty float new --temporary -- htop
zentty float list --json
```

## Overlays

An overlay runs a command in a temporary float over its worklane or over one pane, without changing the layout. The default placement fills the visible worklane content with a 16 point inset.

```bash
zentty overlay open [--wait] [--follow] [--notify] [--cwd <dir>] [--placement <worklane|pane>] [--size-percent <n>] [selectors] -- <command> ...
zentty overlay list [selectors]
zentty overlay show [selectors]
zentty overlay close [selectors]
```

- `--wait`: keep the overlay open after its command exits, so short commands leave their output until you close it.
- `--follow`: select the target worklane and focus the overlay.
- `--notify`: post a notification, also in Zentty's inbox, that shows the overlay when followed.
- `--cwd <dir>`: start in this directory. A relative path resolves against the caller's directory. The default is the target pane's current directory.
- `--placement <worklane|pane>`: `pane` covers only the target pane.
- `--size-percent <n>`: make either placement smaller, from 30 to 100.

`overlay open` prints the overlay's pane ID and never waits for the command. The default target is the calling pane, even if you switch worklanes while the command runs.

Each worklane has at most one worklane overlay, and each pane at most one pane overlay. Opening one that already exists returns its ID instead of a second overlay. A pane overlay follows its pane to another worklane and closes with it. A worklane overlay moves to another pane when its owner closes, and closes with the last pane. Opening an overlay on the visible worklane gives it keyboard focus. On another worklane it waits there as a pill.

`overlay show` and `overlay close` prefer the target pane's pane overlay, otherwise its worklane overlay. Run from inside an overlay, they act on that overlay. `overlay list` prints a JSON array of the overlays for the calling or selected pane and its worklane, each with `id`, `paneID` (the owner), `worklaneID`, `placement` and `mode`, and an `exitCode` when Zentty has recorded one. Pane selectors and a control token address another pane.

Overlays are floats, so `pane pip`, `pane minimize`, `pane restore`, and `float list` work on them by their pane ID. `pane dock` turns an overlay into a normal pane: it stays after its command and no longer belongs to its owner. Overlays are never restored on relaunch. Turning off "Show overlays in worklane info" in Settings hides them from the sidebar. `zentty` commands and agent status work inside them. Quitting Zentty, closing its window, or closing the pane or worklane an overlay belongs to asks first while an overlay still runs a process.

Examples:

```bash
zentty overlay open --wait --notify -- git log --oneline --decorate --color --graph --all
zentty overlay open --follow -- lazygit
zentty overlay open --placement pane --wait -- git diff --color
zentty overlay close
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

## Theme

Switch Zentty between its selected light and dark themes.

```bash
zentty theme toggle
zentty theme dark
zentty theme light
zentty theme auto
```

- `toggle`: switch between the selected light and dark themes. From `auto` it flips away from the current macOS appearance.
- `dark`, `light`: always use the selected dark or light theme.
- `auto`: follow the macOS light and dark appearance.

Each command prints the resulting mode (`dark`, `light` or `auto`). The themes themselves are chosen in Settings.

## Dev Servers

Register, list and open the web servers running in a worklane. Zentty also detects servers on its own; these commands add to that. Run them from a Zentty pane.

```bash
zentty server set <url|origin|port> [--pid <pid>] [--json]
zentty server clear [--json]
zentty server list [--json]
zentty server open [<url|origin|port>] [--browser <target>] [--json]
zentty server watch -- <command> ...
```

- `set` registers a web server for this pane. A bare port such as `3000` is enough and means `http://localhost:3000/`. Anything else needs a port from 1 to 65535. The scheme must be `http` or `https` and defaults to `http`. The host must be `localhost`, a `.local` name, or a loopback, private-network or link-local address. A value that does not fit, such as `localhost` with no port, is not registered.
- `--pid <pid>`: the server's process ID. Zentty does not store it. Giving it makes the server's `confidence` read `pid` instead of `explicit`.
- `clear` removes this pane's registrations.
- `list` shows the detected servers in this worklane.
- `open` opens the server whose origin matches the URL, origin or port you pass. With no argument, or when nothing matches, it opens the primary server, and with none of those it does nothing. `--browser <target>` picks the browser, for example `bundle:com.google.Chrome`.
- `watch` runs a command, passes its output through, and registers the web server URLs it prints. Its registrations are cleared when the command ends, and `watch` exits with the command's status. The `--` before the command is optional.
- `--json`: print the result as JSON, an object with `version` and `servers`, plus `primaryServerID` when there is a primary server. Each server has `id`, `origin`, `url`, `display`, `worklaneID`, `source`, `ports`, `confidence`, `updatedAt`, `tier` (`primary`, `shown` or `hidden`) and `reasons`, plus `paneID` when it has one. Without it `set`, `clear`, `list` and `open` print nothing, not even when `set` rejects its value, so add `--json` to see the result.

Outside a Zentty pane, `set`, `clear`, `list` and `open` print `zentty server commands must run inside a Zentty pane.` and fail. `watch` still runs the command, prints that message to stderr each time it tries to reach Zentty, and exits with the command's status.

Examples:

```bash
zentty server set 3000
zentty server watch -- npm run dev
zentty server list --json
zentty server open --browser bundle:com.google.Chrome
zentty server clear
```

## Notifications

Send a pane-local Zentty notification.

```bash
zentty notify --title <title> [--subtitle <subtitle>] [--body <body>] [--no-inbox] [--silent]
```

Options:

- `--title <title>`: notification title.
- `--subtitle <subtitle>`: optional notification subtitle.
- `--body <body>`: optional notification body.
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
zentty install <target>
zentty uninstall <target>
```

`zentty install --help` lists the supported targets, such as `cursor-hooks` and `kimi-hooks`.

Examples:

```bash
zentty install cursor-hooks
zentty uninstall kimi-hooks
```
