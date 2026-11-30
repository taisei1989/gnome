# 00 - Gnome task board: architecture overview (v0.2.0)

Start here. This file covers how the system fits together and which parts are compatibility contracts. Exhaustive detail lives in the sibling files, which this document cites by section number:

- `01-domain-mcp.md`: data model, MCP tools, JSON-RPC, file protocol, T3 bridge, golden transcripts index
- `02-design-system.md`: tokens, layout, components, icons, every UI string
- `03-app-behavior.md`: app state, sync loop, every feature, host API inventory

Version: this overview describes the reference app **v0.2.0** (the embedded MCP server reports `serverInfo.version` `0.2.0`). Anything added or changed since v0.1 is marked "(v0.2.0)"; statements that stopped being true were deleted. v0.2.0 is mostly a task-model and detail-panel release: tasks gain `due`, `source`, `parent` and a `timeline` (replacing `runs`), the panel gains checklists in descriptions, a due row, sub-issues and an Activity timeline with comments, cards gain a meta row, and the MCP server gains `complete_task`. The architecture (one JSON file, lock directories, polling, two kinds of writer, the T3 bridge) is unchanged.

Source-file and line references in this historical specification refer to taskboard v0.2.0.

---

## Overview

Gnome is a four-column kanban board styled after Linear. Tasks are called "Issues" and have ids `TB-n`. All of its state is in one JSON file, `~/.taskboard/board.json`. There is no daemon, socket, database or IPC channel. Two kinds of program read and write that file:

1. **The Gnome app.** Today it is a claude.ai desktop "artifact": one HTML page (`docs/spec/reference/artifact.html`, script body = `docs/spec/reference/app.js`) that reaches the disk and the shell through `window.claude.use('desktop')`. Only one instance runs.
2. **The `taskboard` MCP server.** This is `node ~/.taskboard/mcp-server.mjs`, a stdio JSON-RPC process. Claude Code (two profiles) and Codex each spawn one per agent session, so at any moment there may be zero, one or many of these processes.

They coordinate only through files in `~/.taskboard/`. Each shared file has a `mkdir`-based lock directory, every write is an atomic tmp+rename, and the app polls file mtimes every 1.5 s. Two more files carry the app-to-agent handshakes. `notifications.json` holds agent-to-user notices, which the app acknowledges by setting `deliveredAt`. `config.json` is a kill switch for the MCP tools, written by the app and read by the server on every call.

**The most useful fact for the port:** the domain logic is literally the same code on both sides. The `core` IIFE (`docs/spec/reference/app.js` L2-789 and the embedded `mcp-server.mjs` L6-793) was diffed again at v0.2.0 and is still byte-identical. Parsing, normalization, validation, mutations, the lock and the notification functions are all shared. `core`'s mutations are pure `(board, args) -> {board, task}` functions, and all I/O goes through an injected `fsa` adapter. That maps directly onto **one Swift core library used by two executables** (the app and the MCP server).

A third piece, the **T3 bridge** (`~/.taskboard/t3-bridge.mjs`, a standalone node CLI), serves only the app. The app shells out to it for "エージェントで実行", which hands a task to a T3 Code agent thread. Agents never call it.

```mermaid
flowchart LR
  subgraph Agents
    CC1["Claude Code (~/.claude.json)"]
    CC2["Claude Code (~/.claude_personal/.claude.json)"]
    CX["Codex (~/.codex/config.toml)"]
  end
  S["mcp-server.mjs x N (one per agent session)"]
  CC1 -->|"stdio NDJSON JSON-RPC"| S
  CC2 --> S
  CX --> S
  subgraph D["~/.taskboard/"]
    B[("board.json + board.lock dir")]
    N[("notifications.json + notifications.lock dir")]
    C[("config.json")]
    F[("favicons.json")]
    M["mcp-server.mjs, t3-bridge.mjs"]
  end
  S -->|"locked write: add_task, update_task, complete_task. lock-free read: list_tasks, get_task"| B
  S -->|"append notice, then poll deliveredAt"| N
  S -->|"read on every tools/call"| C
  A["Gnome app"] -->|"stat poll 1.5 s. locked write: all UI edits (incl. comments, sub-issues, due, checklist toggles), delete, runs, link metadata"| B
  A -->|"poll 1.5 s, markDelivered"| N
  A -->|"MCP switch"| C
  A -->|"favicon cache"| F
  A -->|"rewritten on every launch if text differs"| M
  A -->|"node t3-bridge.mjs catalog / start"| T["t3 CLI + T3 Code"]
  A -->|"gh, curl, claude.ai connectors"| L["link titles, favicons"]
```

---

## Key Concepts

### Data model (full rules: `01` section 1)

- **Board** `{version:1, nextNumber, tasks[]}`. New ids are `TB-<nextNumber>`. `nextNumber` only increases, so ids are never reused (`parseBoard` repairs it to `max(declared, maxId+1)`).
- **Task** `{id, title, description, status, tags, links, timeline, due, source, parent, createdAt, updatedAt}`, in that key order (v0.2.0: `runs` became `timeline`; `due`, `source`, `parent` are new). `status` is one of `backlog | todo | in_progress | done` (default `todo`), which is also the column order. `title` is trimmed and must be non-empty; `description` is stored verbatim.
- **Link** `{url, title, kind, state[, error]}`. `url` is the WHATWG-normalized `href`. Only http and https are accepted. `kind` (`github | notion | slack | web`) is always recomputed from the host. Everyone creates links as `state:"pending", title:null`. **Only the app** turns them `ok` or `error`.
- **Timeline item (v0.2.0)** `{kind, at, ...}`, kept sorted by `at` (stable): `run` `{threadId, projectId, providerId, modelId, options, url}` (one T3 Code agent thread launched from the task; **only the app adds runs**), `completed` `{report}`, `reopened`, `comment` `{body}`. Entering `done` records `completed` (empty report unless an agent used `complete_task`), leaving `done` records `reopened`, other transitions are silent. Boards written by v0.1 (`runs[{..., startedAt}]`) are migrated on read. **Only the app creates comments and sub-issues; agents add `due`/`source` and completion reports.** Rules: `01`.
- **Due, source, parent (v0.2.0)** `due` is `null`, `YYYY-MM-DD` or `YYYY-MM-DDTHH:MM` (local time); a task is overdue when it is not `done` and its due end (date-only = 23:59) is before now. `source` is a free provenance key (max 200 chars) that the app never shows. `parent` is a task id (sub-issues); readers detach a missing parent or a loop (`resolveParents`), and deleting a task detaches its children.
- **Notification** `{id, message, createdAt, deliveredAt}`. The file keeps the last 50 entries. `deliveredAt: null` means "not yet shown".
- **Config** `{"mcp":{"enabled":bool}}`. Only a literal JSON `false` disables the tools. A missing, corrupt or odd file means enabled.

Two rules shape everything else:

- **Order is `updatedAt` descending, and nothing else.** There is no manual ordering. Every mutation bumps `updatedAt`, even a no-op patch or re-adding an existing tag, so an edited card jumps to the top of its column. The only exceptions are link-metadata writes (`setLinkMeta`, `resetLinkMeta`), which deliberately do not bump it so that background title resolution never reshuffles the board.
- **Reads repair but never persist, and writes always normalize.** Every reader runs `parseBoard`, which drops invalid tasks, dedupes, fixes statuses and recomputes link kinds (v0.2.0: it also migrates `runs` to `timeline`, canonicalizes `due`, and detaches orphan or looping `parent`s). Every mutation rewrites the entire file in normalized form, even when nothing changed. Unknown fields are therefore dropped on the next write, and a corrupt `board.json` is read as an empty board and overwritten by the next mutation (`01` section 4.4).

### The two-writer concurrency model

There are two kinds of writer, one app and N MCP processes, and both use exactly the same `core.mutateFile`:

1. **An in-process FIFO queue keyed by lock path** (`queues` Map). Within one process, mutations run one at a time, and a failed op does not poison the chain. In the app this serializes user edits against the 2-wide link-resolution pool.
2. **A cross-process lock:** a non-recursive `mkdir ~/.taskboard/board.lock`.
3. **Re-read the file under the lock**, apply the pure op to *that* fresh board, write atomically, then `rmdir` the lock.

Because no writer ever applies an op to a cached copy, operations are never lost. Ops are field-level patches (`title`, `status`, `addTags`/`removeTags`, `addLinks`/`removeLinks`, `addRun`), so two writers editing different fields of the same task both win. On the *same* field, the last writer wins. There is no version number or compare-and-swap; the lock is the only serialization. Readers (the app's poll, `list_tasks`, `get_task`, `notify`'s poll) never take the lock and rely on rename atomicity to see either the whole old file or the whole new one.

| File | Written by | Lock | Read by |
|---|---|---|---|
| `board.json` | app (every UI edit, delete, `addRun`, `setLinkMeta`, `resetLinkMeta`; v0.2.0: comments, sub-issues, due, checklist toggles); MCP (`add_task`, `update_task`, `complete_task`) | `board.lock/` | app poll; MCP `list_tasks`/`get_task` (lock-free); every writer under the lock |
| `notifications.json` | MCP (append); app (`markDelivered`) | `notifications.lock/` | MCP `notify` poll; app poll |
| `config.json` | app only (MCP switch) | none (atomic write only) | MCP on every `tools/call`; app Settings |
| `favicons.json` | app only | none | app |
| `mcp-server.mjs`, `t3-bridge.mjs` | app, at launch, only if the text differs | none | `node` |

### Compatibility tiers

The brief asks what must be preserved bit-for-bit. The honest answer has three tiers.

**Tier 1: hard contract.** Breaking any of these breaks a party that is already running.
- *The agent-facing MCP surface.* That covers the server name `taskboard`, the six tools in order (`list_tasks, get_task, add_task, update_task, complete_task, notify`; v0.2.0 added `complete_task`, and `add_task`/`update_task` gained `due` and `source`), their input schemas and descriptions (agents read the descriptions as prompts), annotations (`readOnlyHint` only on the two readers), the result envelope (pretty JSON in `content[0].text` plus `structuredContent`; plain text with no `structuredContent` for `notify`; errors returned as `isError:true` *results* rather than JSON-RPC errors), the result shapes (the `list_tasks` summary fields and the 4-key `counts`), the error strings, `initialize.instructions`, and the env knobs `TASKBOARD_FILE` and `TASKBOARD_NOTIFY_WAIT_MS`. Exact bytes: `01` section 2 and `mcp-transcripts/01-*.out.jsonl` id 20.
- *File-protocol semantics.* That covers the paths, the lock directory names and algorithm (non-recursive `mkdir`, `EEXIST` means contended, 50-75 ms retry, 3 s timeout, 10 s stale, `rmdir` to release), the tmp file in the same directory plus `rename`, `ENOENT` meaning an empty board, the rule that every writer re-reads under the lock, the `deliveredAt` handshake and its timing (4 s wait, 200 ms poll), and the config default-enabled rule. **Why this is Tier 1 even though both sides are being rewritten:** old `node mcp-server.mjs` processes stay alive inside agent sessions that are already running (the session that produced this document has one connected), and the old artifact app may be launched again. During and after the migration the new app and server must interoperate with the old ones on the same files (v0.2.0: the protocol interoperates, the task data is lossy in one direction, Gotcha 16).
- *Core data semantics.* Same board in, same answers out: the parse and normalize rules, validation, URL normalization, tag dedupe, filtering and sorting. (v0.2.0) This now includes the v0.2.0 task shape (`timeline`, `due`, `source`, `parent`), the `completed`/`reopened` recording rule, `canonicalDue`/`isOverdue` (minute resolution, local time), `resolveParents`, the checklist parser (`descriptionLines`, `checklistProgress`, `toggleChecklistItem`) and `filterTasks`' `source`/`overdue`/`dueBy` options. **Mixed versions are lossy:** a v0.1 writer (an app or an `mcp-server.mjs` still running in an old agent session) rebuilds every task from the v0.1 field list, so its next write drops `timeline`, `due`, `source` and `parent` from the whole board (Gotcha 16).

**Tier 2: fidelity.** No running component depends on these, but an "EXACT" port and the golden transcripts do.
- File byte layout: `JSON.stringify(x, null, 2) + "\n"` for board and notifications, compact plus `\n` for config, compact with no newline for favicons, and the key orders. Every reader parses and re-normalizes, so readers don't care, but the goldens are byte-level.
- Validation *order* (which error wins), JSON escaping in results, UTF-16 length semantics, WHATWG `href` output, JS `trim`/`toLowerCase` behavior, `Date.parse` leniency, and out-of-order response delivery (`01` Non-Obvious 4-9).
- The entire UI spec (`02`) and UI behavior (`03`). (v0.2.0) That covers the card meta row, the description read view with checkboxes, the due row, the sub-issue list, the Activity timeline and the composer: none of them is read by another program, so they are fidelity, not contract. What the app WRITES for them is Tier 1 (above): the exact `due` strings, the `timeline` item shapes, the empty-report `completed` that a status change records, `parent` ids.

**Tier 3: incidental to the artifact sandbox.** Drop or replace these.
- The full-access permission gate, denied and blocked screens, and the `settleFullAccess` 6 x 1 s retry. Keep only an error state for "`~/.taskboard` unreadable" (`ファイルにアクセスできません: <reason>` + `再試行`).
- Browser/local mode: the `localStorage['taskboard.board.v1']` board, the seed board, the banner and the install button.
- The narrow layout below 720 px and the coarse-pointer sizes. These can never be reached, because the window's minimum width is 720.
- The claude.ai connector permission rows (`mcp:Notion`, `mcp:Slack`) and their host error codes (`server_not_connected`, `needs_reauth`, `not_in_manifest`, `approval_required`), plus `no_childprocess`.
- `dragHeight: 6`, the `innerHTML` re-render machinery (scroll and focus restore), and the `localStorage` prefs. Prefs move to `UserDefaults`; they cannot be shared with the artifact anyway.
- The JSON-RPC `METHODS` Object.prototype quirks (`constructor`, `toString`, ...).
- (v0.2.0) Browser mechanics behind the new UI: native `<input type=date|time lang=ja>` rendering and `showPicker()`, `document.caretRangeFromPoint` for click-to-edit caret placement, `scrollIntoView`, `color-mix()` (one use, resolved to `#9da4e3` / `#3e4685`, `02` A.1), the `[hidden]` attribute, `appearance:none` checkbox drawing. Re-implement with `DatePicker`, text-view hit testing and fixed colours.

**Bugs worth fixing deliberately**, each a divergence that is strictly better: readline splitting on U+2028/U+2029/lone CR (Gotcha 5), the notification mtime race (Gotcha 7), external-add highlights being absorbed by the app's own writes (Gotcha 8), the stale-lock double-removal race (Gotcha 9), and a missing `gh` being classified as `gh_not_found` (Gotcha 14).

---

## How It Works

### Write path: `mutateFile` (code: `docs/spec/reference/app.js` L488-550)

1. Queue behind any earlier op on the same lock path in this process.
2. `mkdir -p ~/.taskboard`.
3. Loop on `mkdir board.lock`. On success the lock is held. Any error other than `EEXIST` is thrown. On `EEXIST`: if 3000 ms have passed, throw `Board is locked by another process (<lock>)`. If the lock's mtime is more than 10000 ms old, `rmdir` it and retry immediately. Otherwise sleep 50 ms plus `rand*25` ms and retry.
4. Read and parse `board.json` (`ENOENT` gives the empty board; any other error such as `EISDIR` propagates).
5. Run the op. If it throws, nothing is written, so a single bad link aborts the whole patch.
6. Write `board.json.tmp-<≤8 base36>` and `rename` it over `board.json`. There is no fsync and no tmp cleanup on failure.
7. `rmdir board.lock` in a `finally`.

`mutateNotifications` follows the same recipe with `notifications.lock`.

### Read path: the app's 1.5 s tick (`docs/spec/reference/app.js` L1224-1329)

`setInterval(1500)` calls `pollOnce()` (the board) and `pollNotices()`. The two pollers run only in `file` mode, and each has its own re-entrancy guard. (v0.2.0) The same tick also calls `refreshDueMarks()` (L1450) in every mode: it compares a signature of every card's due label and overdue flag with the one from the last board render and redraws the board and panel when the clock has changed one, so `明日` becomes `今日` and a due turns red without any file write.

- `pollOnce`: `stat` the board for `mtimeMs` (`ENOENT` counts as 0). If it equals `lastMtime`, do nothing. **If a card is being dragged, return without updating `lastMtime`**, so the read is retried after the drop. Otherwise `readBoard`, set `lastMtime`, and if `JSON.stringify(next) !== JSON.stringify(state.board)`: compute `addedTasks(old, new)` (ids not in memory), replace the state, flag the additions (a 6 s accent ring if the window is active, otherwise increment the Dock badge), and run `afterBoardChange()` (re-render, enqueue link resolution and favicons).
- The app's own writes set `state.board = result.board` but **do not update `lastMtime`**. Each own write therefore costs one redundant read and compare on the next tick, which has no visible effect.

### Sequence: an agent's `add_task` observed by the app

```mermaid
sequenceDiagram
    autonumber
    participant Ag as Agent
    participant S as mcp-server.mjs
    participant FS as ~/.taskboard
    participant App as Gnome app
    Ag->>S: tools/call add_task (title, links)
    S->>S: type-check args in key order (title, description, status, tags, links)
    S->>FS: read config.json (every call)
    alt mcp.enabled is literal false
        S-->>Ag: isError result "Gnome の設定で MCP がオフになっています"
    else enabled (missing or corrupt file counts as enabled)
        S->>FS: mkdir -p, then mkdir board.lock (retry 50-75 ms, 3 s timeout)
        S->>FS: read + parseBoard(board.json)
        S->>S: core.addTask gives TB-nextNumber, links pending, appended at end
        S->>FS: write board.json.tmp-xxxx, rename to board.json, rmdir lock
        S-->>Ag: content[0].text (pretty JSON) + structuredContent (full task)
    end
    loop every 1500 ms
        App->>FS: stat board.json
    end
    App->>FS: mtime differs from lastMtime, so readBoard (no lock)
    App->>App: JSON diff, addedTasks(old, new)
    alt window active
        App->>App: card gets is-new ring for 6 s
    else window inactive
        App->>App: Dock badge = unseen count
    end
    App->>App: enqueue title resolution (pool 2) and favicons (pool 2)
    App->>FS: under board.lock, setLinkMeta(title, ok or error), no updatedAt bump
    Note over S,App: The agent can now see resolved titles via get_task (title/state/error) or list_tasks (url, title)
```

What to notice:

- The MCP server never resolves titles. The `add_task` schema text even promises that "GitHub, Notion and Slack links get titles resolved by the desktop app", so if the app is closed, links stay `pending`.
- The card appears within one 1.5 s tick of the write (steps 10-12). The highlight is best-effort (Gotcha 8).
- `setLinkMeta` rewrites the file. That changes the mtime, so every other reader sees a change, but `updatedAt` is untouched, so cards do not reorder.

### Sequence: the `notify` handshake

```mermaid
sequenceDiagram
    autonumber
    participant Ag as Agent
    participant S as mcp-server.mjs
    participant NF as notifications.json
    participant App as Gnome app
    Ag->>S: tools/call notify (message)
    S->>S: validateNotice: trim, 1 to 300 UTF-16 units
    S->>NF: under notifications.lock, append entry with deliveredAt null, keep last 50
    Note over S: deadline = now + TASKBOARD_NOTIFY_WAIT_MS (default 4000)
    loop sleep 200 ms, then read without lock and find entry by id
        S->>NF: read
    end
    App->>NF: next 1.5 s tick: stat, mtime differs from noticeMtime, read
    App->>App: pending = entries with falsy deliveredAt, body = messages joined by newline, cut to 299 + ellipsis
    alt window inactive and notification permission granted
        App->>App: system notification (body only, no title)
    else otherwise
        App->>App: in-app toast for 3.6 s
    end
    App->>NF: under notifications.lock, markDelivered(ids), deliveredAt = now
    App->>NF: noticeMtime = stat after its own write
    S->>NF: poll sees deliveredAt
    S-->>Ag: "通知しました"
    Note over S,App: App closed: at the first tick past the deadline S returns "Gnome アプリが開いていないため、次に開いたときに表示します" (plain text, not isError). The entry stays undelivered and the app shows it at next launch, because pollNotices runs once in enterFile.
```

The timing budget is a protocol constant. The server waits 4 s, the app ticks every 1.5 s, and the app marks delivery only *after* showing the notice, so a native app must set `deliveredAt` within about 4 s of the append for the agent to hear `通知しました`. One combined notice is shown per tick, however many entries are pending. A notice is marked delivered even when it was only toasted into a hidden window. Requests sent while a `notify` is waiting are not blocked (`mcp-transcripts/16-*`).

### Sequence: an app edit racing an MCP write

Scenario: the user is editing the title of TB-7 in the detail panel while an agent calls `update_task TB-7 {status:"done", add_tags:["x"]}`.

```mermaid
sequenceDiagram
    autonumber
    participant U as User
    participant App as Gnome app
    participant L as board.lock (dir)
    participant B as board.json
    participant S as mcp-server.mjs
    U->>App: focus title field and type (nothing saved yet)
    S->>L: mkdir succeeds, lock acquired
    S->>B: re-read, updateTask(TB-7, status done, addTags x), tmp + rename
    U->>App: blur fires change, so updateTask(TB-7, title)
    App->>L: mkdir fails with EEXIST
    loop sleep 50-75 ms (throws after 3 s, removes lock older than 10 s)
        App->>L: mkdir
    end
    S->>L: rmdir (release)
    App->>L: mkdir succeeds
    App->>B: re-read (already has done + x), apply title, bump updatedAt, tmp + rename
    App->>L: rmdir
    App->>App: state.board = result (has both edits), renderAll, card moves to top of Done
    Note over App: next tick: mtime changed, re-read, JSON equal, nothing to do
    Note over U,S: Variant: S writes a new TITLE while the field is focused. The poll updates state, but syncPanel skips the focused field. On blur the user's text is written over the agent's title: last writer wins per field, silently.
```

What is guaranteed: no operation is lost, writes are serialized, and readers never see a torn file. What is not: same-field merges (last writer wins), any user-facing conflict signal, and success under sustained contention (after 3 s the app shows the lock error as a toast and `syncPanel()` reverts the field).

Three behaviors a native app must copy exactly:

- **Commit only when the user actually changed the field.** Commit on blur, compared with the value at focus time, which is what the DOM `change` event does. A SwiftUI `onSubmit` or focus-loss handler that always writes would push the stale on-screen value back and revert concurrent agent edits.
- **Never overwrite the field that has focus** during a sync (`setFieldValue`, L1477; v0.2.0: also the open description textarea, due inputs, comment draft and sub-issue add input).
- **Freeze the board while dragging.** Polls are skipped without consuming the mtime, and there is no re-render. The drop then goes through the same re-read-under-lock path.

### Config gate

The Settings > MCP switch flips `!state.settings.mcpEnabled` and writes `{"mcp":{"enabled":<bool>}}\n` atomically, with no lock. This drops any other keys. The switch renders only if `config.json` was readable when Settings opened. The server reads the file at the start of *every* `tools/call`, after the two `-32602` checks (unknown tool, non-object `arguments`) but *before* the tool's own validation. The switch therefore takes effect on the next call, without restarting any agent. `initialize`, `ping` and `tools/list` are never gated, so agents still see the tools while they are switched off.

### Link metadata: resolved only by the app (`03` section J, `01` section 7.3)

After every board change, `enqueueLinkResolution` walks every link. It skips links that are already `ok` and any `(taskId, url)` pair tried earlier in this session. The rest go to a pool of 2. Resolvers are chosen by `kind`:

- `github`: a repo URL becomes `owner/repo` with no network call; an issue or PR becomes `#n title` via `gh api repos/O/R/issues/N --jq .title`.
- `notion`: the claude.ai connector `Notion/notion-fetch`.
- `slack`: the connector `Slack/slack_read_thread`, for archive permalinks only.
- `web`: `curl` the page, then take `og:title`, falling back to `<title>`, cut to 200 chars.

The result is written with `setLinkMeta` under the board lock. Failures store a short code in `link.error`, and the UI maps it to Japanese help text. Error links are retried at the next launch or via Settings > 連携 > `リンク情報を再取得` (`resetLinkMeta` sets every link back to pending). Favicons are a separate pool of 2: Google s2 favicons via `curl | base64`, cached in `favicons.json` as `host -> data:image/png;base64,...`. **Notion and Slack have no native equivalent of the claude.ai connectors.** This is the largest feature gap (see Open decisions).

### Running a task with an agent: the T3 bridge (`01` section 6, `03` section I)

This is available only when the app can exec processes. "エージェントで実行" opens a dialog pre-filled with `ticketPrompt(task)`. The app runs `PATH=$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH node ~/.taskboard/t3-bridge.mjs catalog` (30 s timeout). The bridge issues a short-lived `t3 auth session`, calls T3 Code's HTTP MCP (`t3_project_list`, `orchestrator_capabilities`) and always revokes the session. The app caches the catalog in memory, refreshes it every time the dialog opens, and passes the user's choice through `core.reconcileRun` so the selection is always valid. "実行" runs `... start` (90 s timeout) with a JSON body on stdin. The bridge runs `t3 thread start ... -` and then `open t3code://threads/<env>/<thread>`. Back in the app, a single mutation does `updateTask(id, {addRun, status:"in_progress" only if it was backlog or todo})` (v0.2.0: the run is stored as a `run` item of the task's timeline with `at` instead of `startedAt`, and the backlog/todo to in_progress step records nothing), and the chosen selection is saved to `gnome-agent-run`. The bridge is already a clean seam: a native app can keep shelling out to it unchanged or reimplement the contract in `01` sections 6.2-6.4.

### The MCP server process (`01` section 3)

The server reads newline-delimited JSON on stdin and writes one compact response line per request on stdout. **Each line is handled concurrently**, so responses can come back out of order, including synchronous errors overtaking slower calls. Clients match responses by `id`. `-32700`, `-32600` and `-32601` are produced for parse errors, invalid requests and unknown methods. A message with a valid method but no `id`, or `id:null`, gets no reply, not even for `ping` (full matrix in `01` section 3). `tools/call` works before `initialize` because there is no session state. On stdin EOF the server finishes in-flight work and exits. It reads only `TASKBOARD_FILE` and `TASKBOARD_NOTIFY_WAIT_MS`. If you use the official Swift MCP SDK (0.12.1, see `environment.md`), check that it allows all of this: unvalidated `additionalProperties`, errors returned as results, concurrent out-of-order replies, and `tools/call` before `initialize`. A small hand-rolled JSON-RPC loop may be the easier way to match the goldens.

### The app: surfaces and features (`03`, sections in brackets)

- **Window** [M]: transparent hidden-inset title bar, 1280 x 800 default, 720 x 480 minimum. Menu: the standard Edit menu plus `Gnome > 設定…` (⌘,). The Dock icon is drawn in code in a dark or light variant (`02` A.9), and the Dock badge counts external additions not yet seen.
- **Sidebar**: the "Gnome" workspace mark; `Issues` (total count; clicking clears all filters); a tag list (count descending, then `localeCompare`; single-select filter); `設定`.
- **Topbar**: a tag crumb chip, `Search issues` (live substring search over id, title, description and tags), and the `New issue` button.
- **Board** [E]: four fixed columns, each with a filtered count and a "+" button. Cards show id, an agent sparkle if the task has runs (timeline `run` items), (v0.2.0) a right-aligned meta row (checklist progress `done/total` from the description, and the due label `今日`/`明日`/`M/D`/`Y/M/D` + optional time, red once overdue), the title, and tag and link chips. The meta row repaints with the clock. Dragging a card between columns changes only its status, so it lands at the top of the target column (v0.2.0: crossing `done` also records `completed`/`reopened`).
- **Detail panel** [G]: a 520 pt sheet *over* the board, with no scrim. Header: (v0.2.0) parent crumb (`TB-3 title › TB-7`, click opens the parent) + id. Body: title (commit on blur); (v0.2.0) description READ view where `- [ ]`/`- [x]` lines are real checkboxes (a click toggles and saves at once; any other click or Enter opens the textarea, which commits on blur); status; (v0.2.0) due date and time inputs (time appears after a date; clearing the date clears the due; red when overdue); tags (Enter, `,` or `、`); links (Enter; the field clears only on success; only `https://` links are clickable); (v0.2.0) Sub-issues (count `done/total`, rows that open the sub-issue, an inline add row creating Todo sub-issues); (v0.2.0) Activity timeline (`作成`, runs with `T3 Code で開く`, `完了` with its report card, `再開`, comment cards) and a comment composer (Cmd/Ctrl+Enter or the send button); `Delete` with a confirmation step. (Runs are no longer a separate list in the properties.)
- **New issue modal** [H]: title, description and status. ⌘Enter creates the task and opens its panel.
- **Run dialog** [I]: the phases loading, ready, starting and error; a custom provider picker with keyboard navigation; per-model option selects.
- **Settings** [K]: `一般` (theme system/dark/light, app icon, notification permission); `連携` (GitHub/Notion/Slack status, `リンク情報を再取得`, a per-code error summary); `MCP` (the switch, paths, and copyable `claude mcp add` / `codex mcp add` / JSON install snippets).
- **Keyboard** [L]: `c` opens a new issue, `/` focuses search, ⌘, opens settings, ⌘Enter submits (v0.2.0: also sends a comment from the composer; plain Enter in the composer is a newline). Esc closes layers in order: picker, overlay, (v0.2.0) description edit, a non-blank focused comment draft (blur only), the open sub-issue add row, delete confirmation, panel, then clears search. IME composition is respected everywhere (v0.2.0: including Esc and the new Enter handlers).

### Design system in brief (`02`)

The look is a Linear clone with fixed point sizes:

- **Type:** Inter 13 pt / 1.45 base, in only three weights (400, 500, 600), falling back to Hiragino Sans for Japanese.
- **Colour:** 1 pt hairline borders throughout. Light and dark token sets, where dark overrides only 12 tokens; accent `#5e6ad2` is the same in both themes.
- **Depth and motion:** almost no shadows (the provider dropdown is the only drop shadow) and no animation except the switch knob (0.12 s). Panel, modals and toast appear instantly.
- **Layout:** sidebar 232, topbar 44, columns flexible with a 232 minimum and a 10 gap, cards 6 radius, modals 10 radius.
- **Tag colours:** an 8-colour palette indexed by a uint32 `h*31+codepoint` hash of the lowercased tag (`02` A.8, with test vectors).
- **Strings:** the UI is deliberately mixed English and Japanese and must be kept verbatim (`02` A.13).
- **Icons:** all SVGs, including provider logos, are extracted in `docs/spec/icons/` (36 files; v0.2.0 added `ui-calendar`, `ui-send`, `ui-checklist`, `ui-checklist-done` and the derived `DERIVED-desc-checkbox-check`).
- **New in v0.2.0:** colour tokens and fonts are unchanged; the new components reuse them (checked boxes and the send button use `--accent`, overdue uses `--danger`, timeline/composer cards use `--card` with 8 radius and 1 pt `--border`). The only new computed colour is `color-mix(in srgb, var(--accent) 60%, var(--bg))` for checked boxes in read-only timeline cards. Still no new shadows and no new animation.

### Host capabilities a native app must replace (`03` section A has the full table)

| Artifact host API | Used for | Native replacement |
|---|---|---|
| `desktop.fs` readFile/writeFile/rename/mkdir/rmdir/stat | all file I/O, lock, mtime poll | POSIX `mkdir(2)` (must surface `EEXIST`), `rename(2)`, `rmdir(2)`, `stat(2)` mtime in ms. Expand `~` yourself. |
| `desktop.childProcess.exec` | `gh api`, `gh auth status`, two `curl`s, `node t3-bridge.mjs`, `open` | `Process` with an explicit PATH (`/opt/homebrew/bin:/usr/local/bin` + `~/.local/bin` for node), or `URLSession` for the curls (8 s / 6 s, gzip, redirects, 300 KB cap, UA `Mozilla/5.0 Gnome`), and `NSWorkspace.open` |
| `desktop.os.homedir` | displayed paths, bridge path | `FileManager.homeDirectoryForCurrentUser` |
| `desktop.window.setOptions`, `Menu.setApplicationMenu` | chrome, ⌘, menu | `NSWindow` (`fullSizeContentView`, transparent titlebar, min 720 x 480), SwiftUI `.commands` |
| `desktop.app.dock.setBadge` / `setIcon` | unseen-additions badge, icon variant | `NSApp.dockTile.badgeLabel`, `NSApp.applicationIconImage` |
| `desktop.notification.show`, `permissions.state/request/manage('notifications')` | `notify` delivery when the window is inactive | `UNUserNotificationCenter` (body only), `getNotificationSettings`, open System Settings |
| `permissions('full-access')` | gate screens | none: a non-sandboxed app (Tier 3) |
| `use('mcp').callTool` + `use('permissions')` `mcp:<Server>` | Notion and Slack titles, Integrations rows | **no equivalent**: decision needed |
| `localStorage` | `gnome-theme`, `gnome-icon`, `gnome-agent-run` | `UserDefaults` |
| `navigator.clipboard`, `DOMParser`, `canvas`, HTML5 DnD, `document.hasFocus/hidden`, `setInterval` | copy buttons, HTML title parsing, icon drawing, card drag, active-window test, polling | `NSPasteboard`, an HTML parser with entity decoding, CoreGraphics, `.draggable`/`.dropDestination`, `NSApp.isActive` + key/occlusion state, a `DispatchSourceTimer` or FSEvents |

The app execs `gh`, `node`, `t3`, `curl` and `open`, and writes outside its container (`~/.taskboard`). **The native app therefore cannot be App-Sandboxed** in practice; plan for Developer ID distribution. The MCP server is a CLI spawned by agents and is unaffected.

### Drop-in migration mechanics

Legacy agent registrations launch Node with the path to the installed MCP server. Change only the taskboard entry when migrating.

- **(a)** Keep the path and turn `mcp-server.mjs` into a node shim that execs the native binary with stdio inherited.
- **(b)** Point all three registrations at the native binary, and change the install commands shown in Settings > MCP to match.

Either way, `installSources()` in the old artifact app rewrites `mcp-server.mjs` and `t3-bridge.mjs` at every launch whenever the text differs. Because the file protocol is Tier 1, that is functionally harmless for the file protocol: an old (v0.1) server writing next to a v0.2.0 app still works, but it strips the v0.2.0 task fields from every task it writes (Gotcha 16). Running the old and the new *app* at the same time is the case to avoid. Both would poll, show the same notice (each reads before the other marks it), and resolve the same links twice.

---

## Where Things Live

| What | Where |
|---|---|
| Shared core (domain, lock, notifications, run and label helpers, v0.2.0 due/timeline/checklist helpers) | `docs/spec/reference/app.js` L2-789 = embedded `mcp-server.mjs` L6-793 (lock and mutate app L488-550 / mcp L492-554, notifications app L582-652 / mcp L586-656; v0.2.0 helpers: due L107-160, timeline L162-239, parents L282-296, `completeTask`/`addComment`/`subIssues` L369-392, checklist parser L441-480) |
| MCP server (tools, envelope, gate, JSON-RPC) | embedded `mcp-server.mjs` L795-1100 (`TOOLS` L861, `notify` L1005-1027, `callTool` L1046, `handleLine` L1073) |
| App runtime | `docs/spec/reference/app.js`: icons L865 (`ICON`) and L887 (`PROVIDER_ICONS`), `tagColor` L913, `RESOLVERS` L968, `resolveLink` L1037, backends L1181, `mutate` L1197, `pollOnce` L1224, `showNotice` L1269, `noteAdded` L1284, `pollNotices` L1306, `dueLabel` L1398, `cardMetaHtml` L1407, `refreshDueMarks` L1450, `renderBoard` L1456, `setFieldValue` L1477, `buildPanel` L1482, `descLinesHtml` L1553, `TIMELINE_ROW` L1571, `renderSubs` L1596, `renderDesc` L1610, `descCaret` L1623, `renderDue` L1658, `syncPanel` L1671, `refreshIntegrations` L1828, `runBridge` L1923, `startRun` L2147, `installSources` L2309-2329, `enterFile` L2331, `drawIcon` L2380, `closeTop` L2237, `openSubAdd`/`addSubIssue`/`sendComment` L2480-2520, `ACTIONS` L2524, `KEY_HANDLERS` L2692, `onKeydown` L2747, `boot` L2855 |
| Markup, CSS, embedded sources | `docs/spec/reference/artifact.html` (manifest L8, `<style>` L9-481, markup L482-526 unchanged since v0.1, module script from L529, `#mcp-server-source` and `#t3-bridge-source` JSON blobs), `docs/spec/reference/style.css` (472 lines) |
| T3 bridge | `ref/t3-bridge.mjs` (= `~/.taskboard/t3-bridge.mjs`) |
| Golden MCP transcripts (byte-level conformance) | `grounding/mcp-transcripts/` (index at the end of `01`); harness in `work/mcp-conf/` (`drive.mjs`, `freeze.cjs` frozen clock + seeded random, `s01..s09.mjs`, `urls.mjs` URL matrix, `core-probe.mjs`, `bridge-probe.mjs`, `swiftprobe/`) |
| Icons (SVG and derived) | `docs/spec/icons/` (index `02` A.12) |
| Board and companion data | `~/.taskboard/` |
| Agent registrations | `~/.claude.json`, `~/.claude_personal/.claude.json`, `~/.codex/config.toml` |
| T3 runtime files read by the bridge | `~/.t3/userdata/server-runtime.json` (`origin`), `~/.t3/userdata/environment-id` |

---

## Gotchas

1. **A corrupt board means silent data loss.** A `board.json` that fails `JSON.parse`, including an empty file or one starting with a UTF-8 BOM, reads as an empty board, and the next `add_task` overwrites it. No UI warns about this. Decide consciously whether to keep it.
2. **Every mutation rewrites the file,** including empty patches and link-metadata writes. Mtime changes do not imply content changes, which is why the app compares JSON after every read.
3. **Validation order is observable.** All argument *type* checks run first in key order, then the core checks; `Task X not found` beats patch errors; the MCP-off gate beats tool validation but loses to the `-32602` envelope errors. A failing mutation still takes and releases the lock (`01` section 2).
4. **JavaScript semantics leak into the data.** Lengths are UTF-16 code units (the notify limit of 300, the 80-char slice in `Invalid link`, `noticeBody`, `hostPathLabel`). Slack titles are the one exception and count code points. Swift `String.count` gives the wrong numbers, so use `utf16.count`. JS `trim` differs from Foundation trimming on BOM, ZWSP and NEL. JS `toLowerCase` applies the final-sigma rule. `Foundation.URL` is not a WHATWG parser (`01` section 1.4 table). `JSONSerialization` pretty output (`"k" : v`, escaped `/`) differs from `JSON.stringify`. Plan a custom ordered JSON writer and a vetted WHATWG URL implementation pinned against `urls.mjs`.
5. **Readline splits lines on U+2028, U+2029 and a lone CR,** so a request whose JSON contains a raw U+2028 is never answered (`mcp-transcripts/28-*`). The native server should split only on `\n` (tolerating `\r\n`) and could escape U+2028/2029 in its output.
6. **Concurrent requests are not ordered.** With 15 simultaneous `add_task`s, ids follow the order in which each call's `config.json` read completed, not arrival order. Replies must not be serialized, but writes still must be, through the queue and the lock.
7. **The notice race.** `pollNotices` reads the list, shows it, marks those ids, then stores `noticeMtime` from a `stat` taken *after* its own write. An entry appended between the read and that `stat` is folded into the stored mtime and is not seen until the file changes again: the agent gets "not open" and the user sees the notice later. A native app should track delivered ids rather than rely on mtime equality.
8. **The external-add highlight and badge are best-effort.** Only `pollOnce` calls `addedTasks`. Every app mutation, including the background `setLinkMeta` writes from link resolution, re-reads the board under the lock and silently absorbs any task an agent added in the meantime. The next poll then finds no diff, so that task never gets the ring or badge. This happens readily when an agent adds several linked tasks in a row. A native app can fix it by diffing ids on every board replacement.
9. **Locks have no owner, and the stale threshold exceeds the timeout.** A process that crashes while holding `board.lock` leaves the directory behind. For up to about 10 s every writer times out after 3 s with `Board is locked by another process`; after that the first contender removes it. Two waiters can also both judge a lock stale and delete a freshly re-created one. The window is tiny but real.
10. **A drop momentarily re-renders the pre-move state.** The card appears in its old column until the async `moveTask` returns. Dropping on the same column is a no-op. There is no in-column reordering.
11. **The run row's `T3 Code で開く` only appears when `run.url` starts with `t3code://`.** `parseRun` stores any other URL as `""`. The `projectId` recorded in the run comes from the bridge output, not the request.
12. **Strings mix languages and are kept verbatim.** Core errors are English and shown raw in toasts (`title must not be empty`; the app's lock error shows the literal `~/.taskboard/board.lock`, while the server's uses the absolute path); `Delete`, `New issue` and `Create issue` are English, while the confirmations are Japanese. There is no i18n layer to hook into.
13. **The panel overlays the board instead of resizing it.** At the 720 pt minimum window it covers all but 200 pt of the board, and it always covers the topbar's search field and `New issue` button. Test layouts at 720 x 480.
14. **A missing `gh` reports the wrong error.** `ghFailureCode` matches `/Not Found/i` against "command not found" and yields `gh_not_found` ("GitHubで見つかりません…"). Only the Settings check tells the cases apart (it suggests `brew install gh`).
15. **Explorer discrepancy, reconciled against the code:** `02` A.5 says link labels truncate "to 28 chars + …". The code (`docs/spec/reference/app.js` L710-711) keeps the path whole while it is 28 chars or shorter, and otherwise emits the first 27 chars plus `…`. `01` section 5 is correct.
16. **(v0.2.0) Mixed versions lose data.** A v0.2.0 board has `timeline`, `due`, `source`, `parent` on tasks and no `runs`. A v0.1 `parseTask` rebuilds each task from `{id,title,description,status,tags,links,runs,createdAt,updatedAt}`, so a v0.1 app or an `mcp-server.mjs` still alive in an old agent session silently drops the new fields from the whole board on its next write (and shows no runs, because they moved into `timeline`). The reverse direction is lossless apart from `runs[].startedAt` being renamed `at` on the first v0.2.0 write. The v0.2.0 app rewrites `~/.taskboard/mcp-server.mjs` on launch, so only already-running agent sessions are exposed. Cut over by restarting agent sessions, and never run the old and new apps together.
17. **(v0.2.0) Checklists are text.** There is no checklist field: items are `- [ ]` / `- [x]` lines of `description` (any bullet or number marker, any indentation, not inside code fences). The card progress, the panel checkboxes and the toggle all come from one parser (`core.descriptionLines`), and a checkbox click rewrites the description and bumps `updatedAt` like any edit.
18. **(v0.2.0) Due is a local-time string compared as text.** `isOverdue` compares `YYYY-MM-DDTHH:MM` strings (date-only = `T23:59`), so it has minute resolution and no time zone; the app redraws overdue state from the clock every 1.5 s. `done` tasks are never overdue.
19. **(v0.2.0) The app records `completed` itself.** Any status change into `done` (select or drag) writes a `completed` item with an empty report, and out of `done` a `reopened` item; `complete_task` later attaches a report to that empty item. The UI cannot write or edit reports, and there is no comment tool for agents.

### Open decisions for the architecture

1. **How agents launch the new server:** a node shim at the old path, or re-registering all three configs. Both are compatible at the file-protocol level, because old servers and the old app keep working against the same files; the data caveat is that a v0.1 writer drops the v0.2.0 task fields (Gotcha 16), so retire old agent sessions after the cut-over.
2. **Notion and Slack title resolution without claude.ai connectors:** API tokens in the Keychain, a CLI, or degrading to the web `<title>` resolver. This also decides what Settings > 連携 shows and which `ERROR_HELP` codes remain. GitHub (`gh`) and web (`curl` or `URLSession`) port directly.
3. **The T3 bridge:** keep `node t3-bridge.mjs` (it depends on node) or port it to Swift. Its contract is fully specified, but the real `start` path was never executed by the explorers, only faked (`mcp-transcripts/50-*`).
4. **Which quirks to replicate and which to fix:** Gotchas 5, 7, 8, 9 and 14, plus V8 `Date.parse` leniency (real data is always `toISOString()`; it matters only for hand-edited files).
5. **Polling or FSEvents:** either is fine if the notice is still marked within 4 s, the board stays frozen during drags, and redundant events are absorbed by the content comparison.
6. **Bundling Inter:** the artifact loads it from Google Fonts. Without it, SF Pro shifts widths and truncation points.
7. **Host details nobody could observe from source:** what `dragHeight: 6` means, the exact traffic-light inset, the notification title the host shows, and which shell `exec` uses. The PATH prefixes in the code are the only evidence. Each is listed in the Open Questions of `02` and `03`.
