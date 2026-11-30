# 01 - Domain model, MCP server, on-disk protocol, T3 bridge

Explorer angle: data model + `mcp-server.mjs` + file protocol + `t3-bridge.mjs`.
**This file describes the reference MCP server v0.2.0** (`serverInfo.version "0.2.0"`), pinned in `conformance/reference/` (sha256 of every pinned file: `conformance/reference/SNAPSHOT.sha256`). Things that changed since v0.1.0 are marked "(v0.2.0)"; v0.1.0 statements that are no longer true were removed.
Everything below was read from source AND verified by running the reference server (`node v26.8.1`) against scratch boards with a pinned `TZ` and a frozen clock. Raw golden transcripts: `conformance/goldens/` (index at the end of this file; `node conformance/harness/refresh.mjs` regenerates all of them byte-identically). Harness: `conformance/harness/` (`drive.mjs`, `freeze.cjs`, `s01..s11.mjs`, `core-probe.mjs`, `core-probe-localtime.mjs`, `bridge-probe.mjs`, `urls.mjs`, `refresh.mjs`; see `conformance/README.md`).

Notation: "JS string length" = UTF-16 code units. "trim" = ECMAScript `String.prototype.trim`. All error strings are verbatim. "local time" = the time zone of the server/app process (`TZ` env var, else the system zone); the goldens are generated with `TZ=Asia/Tokyo` unless the file name says `tz-utc`.

---

## Components Found

### 0. Component map

| Component | Where | Role |
|---|---|---|
| `core` IIFE | `conformance/reference/mcp-server.mjs` L6-793, identical copy in `docs/spec/reference/app.js` L2-789 | All domain logic (parse/normalize/mutate/lock/notifications, v0.2.0: timeline, due, source, parent, checklists). **Verified byte-identical** (v0.2.0): `diff` of the 786 body lines (`app.js` 3-788 vs `mcp-server.mjs` 7-792) is empty. The app and the MCP server are the same logic. |
| MCP server | `mcp-server.mjs` L795-1099 (stdio JSON-RPC, **6 tools** (v0.2.0: +`complete_task`)) | Spawned per agent session as `node ~/.taskboard/mcp-server.mjs`. Identical (sha256 `dc1e68ef...`) to `~/.taskboard/mcp-server.mjs` and to the copy embedded in the artifact HTML (`<script id="mcp-server-source">`, JSON-string, verified equal for v0.2.0). |
| T3 bridge | `conformance/reference/t3-bridge.mjs` (258 lines, **unchanged since v0.1.0**) = `~/.taskboard/t3-bridge.mjs` = embedded `#t3-bridge-source` (verified equal) | Standalone node CLI the app runs for `catalog` and `start`. |
| The app | `docs/spec/reference/app.js` L790+ | Claude-Artifact "desktop" app. Uses `core` through `window.claude.use('desktop')` fs/childProcess capabilities; `DIR = '~/.taskboard'`. |

The reference stores board data and notifications under `~/.taskboard/`. The configuration and lock directories are optional.

Example agent registrations (substitute the absolute installation paths):
- `~/.claude.json` `mcpServers.taskboard` = `{"type":"stdio","command":"/Users/example/.local/bin/node","args":["/Users/example/.taskboard/mcp-server.mjs"],"env":{}}`
- `~/.codex/config.toml`: `[mcp_servers.taskboard]` `command = "/Users/example/.local/bin/node"`, `args = ["/Users/example/.taskboard/mcp-server.mjs"]`
- The app's Settings > MCP tab shows: `claude mcp add -s user taskboard -- node <home>/.taskboard/mcp-server.mjs`, `codex mcp add taskboard -- node <home>/.taskboard/mcp-server.mjs`, and the JSON snippet `{"mcpServers":{"taskboard":{"command":"node","args":["<home>/.taskboard/mcp-server.mjs"]}}}` (2-space pretty).
- The app (`installSources`) rewrites `~/.taskboard/mcp-server.mjs` and `t3-bridge.mjs` from its embedded copies at every launch when the on-disk text differs (atomic write). A native replacement either keeps that path as a node shim that execs the native binary (stdio inherited), or reconfigures both agents.

### 1. Data model (exact)

#### 1.1 Enums / constants
```
STATUSES (ordered; this order is the column order and the `counts` key order):
  backlog     label "Backlog"
  todo        label "Todo"
  in_progress label "In Progress"
  done        label "Done"
DEFAULT_STATUS = "todo"
LINK_STATES = pending | ok | error
LINK_KINDS (checked in this order, first hit wins; fallback "web"):
  github -> hosts [github.com]
  notion -> hosts [notion.so, notion.site, app.notion.com]
  slack  -> hosts [slack.com]
  host matches iff  hostname.toLowerCase() === h  ||  hostname.toLowerCase().endsWith("." + h)
THREAD_URL_PREFIX = "t3code://"
NOTICE_MAX = 300, NOTICE_KEEP = 50
Lock defaults: retryMs 50, timeoutMs 3000, staleMs 10000
SOURCE_MAX = 200                                                   (v0.2.0)
DUE_PATTERN = ^(\d{4})-(\d{2})-(\d{2})(?:[T ](\d{2}):(\d{2})(?::(\d{2}))?)?$   (v0.2.0; applied to raw.trim())
timeline item kinds: run | completed | reopened | comment          (v0.2.0)
```
`isStatus(v)` = exact, case-sensitive membership (`"Todo"` is invalid, `""` is invalid).

`linkKind(url)` is computed from `new URL(url).hostname`: IPv6 hosts keep brackets; IDN hosts are the punycode form; a trailing-dot host (`github.com.`) is `web`; `notgithub.com`, `github.com.evil.com`, `myslack.com` are `web`; `gist.github.com`, `www.slack.com`, `foo.notion.site`, `app.notion.com` hit. Verified in `06-add-task-success-normalization`.

#### 1.2 Board (`board.json`)
```
{ "version": 1, "nextNumber": <int >= 1>, "tasks": [Task, ...] }      // key order exactly this
```
Written as `JSON.stringify(board, null, 2) + "\n"` (2-space indent, `"key": value`, trailing newline, empty arrays `[]`, empty object `{}`).
`emptyBoard()` = `{version:1,nextNumber:1,tasks:[]}`.

`parseBoard(text)` (every read goes through it; reads do NOT write back):
1. `JSON.parse` failure (incl. empty file, BOM-prefixed file, trailing garbage) => emptyBoard.
2. Not an object, or `tasks` not an array (`[]` top level, `{"tasks":{}}`) => emptyBoard.
3. Each `tasks[i]` -> `parseTask`; `null`-result entries are silently dropped; duplicates by `id` -> first wins. (v0.2.0) The surviving tasks then go through `resolveParents` (see 1.3) as the very last step.
4. `floor = max over tasks of (Number(id.slice(3)) + 1)`, starting at 1. `declared = raw.nextNumber` if `Number.isInteger(raw.nextNumber) && raw.nextNumber >= 1` else 1. Result `nextNumber = max(declared, floor)`. `version` is always written as 1 (input ignored). Unknown top-level keys dropped.
   Verified: `5.5`->ignored (1), `5.0`->5, `"9"`->ignored, `0`/`-4`->ignored, `1e3`->1000, missing->1, declared 2 with TB-9 present -> next id `TB-10`, declared 50 with only TB-3 -> next id `TB-50` (gaps are fine).
   Huge ids lose precision (`TB-9007199254740993` -> next id `TB-9007199254740992`, because `Number()` is a double).
Deleting tasks never lowers `nextNumber`; ids are never reused unless the file is hand-edited.

#### 1.3 Task
Output key order (parseTask / addTask) (v0.2.0): `id, title, description, status, tags, links, timeline, due, source, parent, createdAt, updatedAt`.
```
id          "TB-<digits>"   regex ^TB-\d+$  (ASCII digits only; leading zeros allowed: "TB-007" is valid and distinct from "TB-7"; "tb-1", "TB-", "TB-1x", "TB-9\n", numeric id => task dropped)
title       trimmed (JS trim); must be a non-empty string after trim, else the whole task is DROPPED on parse (add/update throw "title must not be empty")
description string verbatim (NOT trimmed, may contain \n); non-string on parse => ""
status      one of the 4 ids; invalid/missing on parse => "todo"
tags        see 1.5
links       see 1.4 (deduped by normalized url, first wins)
timeline    (v0.2.0) array of timeline items, see 1.6. Replaces v0.1.0 `runs`; on parse it is also fed from a legacy `runs` field
due         (v0.2.0) null | "YYYY-MM-DD" | "YYYY-MM-DDTHH:MM" (local wall-clock time, no zone). Parse: canonicalDue(raw.due); non-string / invalid => null (see 1.7)
source      (v0.2.0) null | trimmed non-empty string of at most 200 UTF-16 units. Parse: trim; non-string, blank or LONGER THAN 200 after trim => null (dropped, never truncated)
parent      (v0.2.0) null | id of another task. Parse: any string is kept as is, anything else => null; then resolveParents (below) validates it
createdAt   string kept VERBATIM if Date.parse() is not NaN, else replaced by "now" (current time, regenerated on EVERY read until a write persists it)
updatedAt   same rule; if invalid/missing => equals the (already normalized) createdAt
```
Unknown task fields are dropped on parse (and therefore on the next write). In particular the v0.1.0 field `runs` is READ (migrated into `timeline`, see 1.6) but never written again.

`resolveParents(tasks)` (v0.2.0; the last step of `parseBoard`, so it sees only surviving tasks after invalid tasks and duplicate ids were dropped): a task's effective parent is its `parent` if a surviving task has exactly that id, else null (so non-string, `""`, unknown, parent-was-dropped, wrong case `"tb-1"`, `" TB-1"` and `"TB-1\n"` all become null). Then each task's chain is walked; if the walk revisits an id (self parent, 2-cycle, longer cycle) the task is detached (null). The walk uses the ORIGINAL parent map, so every task ON a cycle and every task whose chain LEADS INTO a cycle (any depth) is detached, while valid chains of any depth are untouched. Verified `44-resolve-parents-on-read` (22 get_task probes) and `44-resolve-parents-persisted-by-write`.

`addTask(board, input, now)`: `id = "TB-" + board.nextNumber`; then, in this key order (the first failing check throws): `title = requireTitle` (trim, non-empty) -> `description` (`undefined` => "", else `String(...)`) -> `status = requireStatus(input.status ?? "todo")` (so `status:""` is an error) -> `tags = normalizeTags(input.tags ?? [])` -> `links = strictUrls(input.links ?? []).map(newLink)` -> `timeline: []` -> (v0.2.0) `due = dueInput(input.due)` -> `source = parseSource(input.source)` -> `parent = parentInput(board, input.parent)`; `createdAt = updatedAt = now`; board `nextNumber += 1`; task appended at the END of `tasks`.
- `dueInput(raw)`: `undefined`/`null`/`""` => null; otherwise `parseDue(raw)` (1.7). A BLANK `"   "` is not empty: it throws.
- `parseSource(raw)`: `undefined`/`null` => null; non-string => `source must be a string`; `s = raw.trim()`; `s.length > 200` (UTF-16 units of the TRIMMED value) => `source must be at most 200 characters`; `s === ""` => null; else `s`. (Verified `40-core-probe`: 100 emoji = 200 units ok, 101 = 202 rejected; `e`+U+0301 x101 = 202 units rejected although it is 101 grapheme clusters; BOM-wrapped is trimmed, ZWSP-prefixed is not.)
- `parentInput(board, raw)`: `undefined`/`null`/`""` => null; otherwise `findTask(board, raw).id` => `Task ${raw} not found` (so `5` gives `Task 5 not found`; the match is exact, no trim/case-fold).
- **The MCP `add_task` tool has no `parent` argument** (an extra `parent` is ignored, `37-source-add-task`), so only the app creates sub-issues: `core.addTask(board, {title, status:'todo', parent})`.
- A task created with `status:"done"` gets NO timeline item: only status CHANGES record `completed`/`reopened` (verified `34-complete-task-matrix` TB-20, `40-core-probe`).

`updateTask(board, id, patch, now)` — application order (matters when several fields are present) (v0.2.0):
`findTask` (throws `Task ${id} not found` FIRST, before any patch validation) -> title (`requireTitle`) -> description (`String`) -> status (`requireStatus`, then `moveToStatus`, below) -> **`due`** (only if `patch.due !== undefined`: `dueInput`, so `null`/`""` clear) -> **`source`** (only if `!== undefined`: `parseSource`, so `null`/`""`/blank clear) -> `tags` replace (`normalizeTags`) -> `addTags` (`normalizeTags([...current, ...add])`) -> `removeTags` (lowercase+trim compare) -> `removeLinks` (each `normalizeUrl`'d, invalid ones silently ignored, then filtered out) -> `addLinks` (`strictUrls`, then only those not already present are appended as new pending links) -> `addRun` (app only; `parseRun` else throws `Invalid run`; skipped if a run item with the same `threadId` exists; appended with `appendItem`) -> `updatedAt = now` ALWAYS (an empty patch still bumps it and rewrites the file). An error anywhere aborts the whole mutation (nothing is written, e.g. `{status:'done', due:'bad'}` leaves the status unchanged). Patch keys that are not listed (`parent`, `timeline`, `runs`, ...) are ignored by core, so a task can NOT be re-parented after creation.
Note: `removeLinks` then `addLinks` of the same URL in one call yields a brand-new link record (title null, state pending) appended at the end.

`moveToStatus(task, status, now, report = "")` (v0.2.0, internal; used by `updateTask` and `completeTask`) — the single rule for what a status change records: `status === task.status` => the task unchanged (no item); entering `done` => status set and a `completed` item `{kind:"completed", at:now, report}` appended; leaving `done` => `{kind:"reopened", at:now}` appended; any other move (backlog/todo/in_progress among themselves) is silent. So `update_task {status:"done"}` always writes `completed` with `report: ""`. Verified for all 16 transitions in `40-core-probe` and for the MCP in `35-update-task-status-timeline`.

`completeTask(board, id, {report} = {}, now)` (v0.2.0; MCP tool `complete_task`): `findTask` (not found throws FIRST) -> `text = String(report ?? "").trim()` (so a non-string passed by non-MCP callers is stringified: `5` => `"5"`, `["a","b"]` => `"a,b"`; the MCP layer rejects non-strings earlier) ->
1. `task.status !== "done"` => `moveToStatus(task, "done", now, text)` (a `completed` item with the report, possibly `""`), `updatedAt = now`.
2. else (already done): `at = timeline.findLastIndex(isStatusItem)` where a status item is `completed` or `reopened` (comments/runs are skipped); `last = timeline[at]`:
   - `last.kind === "completed"`: if `text === ""` or `text === last.report` => **no-op** (returns the SAME `{board, task}`; `updatedAt` untouched); else if `last.report` is non-empty => throws `${id} is already done with a different completion report`; else (`last.report === ""`) the report is ATTACHED: that item is replaced by `completedItem(item.at, text)` (its original `at` is kept), `updatedAt = now`.
   - otherwise (`last` is `reopened`, or there is no status item at all, e.g. a hand-edited board or a task created with `status:"done"`): `text === ""` => no-op; else a NEW `completed` item `{at: now, report: text}` is appended, `updatedAt = now`.
   `mutateFile` still rewrites the whole file after a no-op (normalizing/migrating everything), the returned task is just unchanged. Verified `34-complete-task-matrix`, `34-complete-task-equal-timestamps`, `34-complete-task-validation`, `40-core-probe` (about 40 core-level cases).

`addComment(board, id, body, now)` (v0.2.0, **app-only**, no MCP tool): `findTask` (not found first) -> `text = typeof body === "string" ? body.trim() : ""`; `text === ""` => throws `comment must not be empty` (so non-strings are "empty") -> appends `{kind:"comment", at:now, body:text}` via `appendItem`, `updatedAt = now`.

`subIssues(tasks, id)` (v0.2.0): `tasks.filter(t => t.parent === id)`, board order, direct children only (`subIssues(tasks, null)` therefore returns the ROOT tasks; `undefined` matches nothing for parsed tasks).

`deleteTask(board, id)` (app only): `findTask` (`Task ${id} not found`), removes the task, and (v0.2.0) **detaches its children**: every task with `parent === id` gets `parent: null` (its `updatedAt` is NOT bumped; grandchildren keep their parent). Returns `{board, task}`; `nextNumber` is unchanged.

`setLinkMeta(board, id, url, meta)` (app only): task must exist (`Task ${id} not found`) and the exact (already normalized) `url` must be on it (`Link not found on ${id}: ${url}`); the link becomes `{...rest-without-error, title: meta.title ?? null, state: meta.state}` plus `error: meta.error` only if `state === 'error' && meta.error` truthy. **Does NOT bump `updatedAt`** (so cards don't reorder) but the file is still rewritten (mtime changes). Key order stays `url,title,kind,state[,error]`.

`resetLinkMeta(board)` (app, "リンク情報を再取得"): every link -> `{url, title:null, kind, state:'pending'}` (error dropped). Returns `{board}` only (no `task`). Does not touch `updatedAt`.

`addedTasks(prev, next)`: tasks of `next` whose id is not in `prev` (order of `next`). Used by the app's poller to flash/badge external additions.

`filterTasks(tasks, {status, tag, query, source, sourcePrefix, overdue, dueBy, now = localStamp()})` (v0.2.0: +source, sourcePrefix, overdue, dueBy, now). Checks run per task in this order; all must hold (AND):
- `status` truthy => exact equality.
- `tag` truthy => some tag with `x.toLowerCase() === tag.toLowerCase()` (NOT trimmed: `" bug"` matches nothing). Empty-string tag/status = no filter.
- `query`: `q = query.trim().toLowerCase()`; empty/whitespace-only => no filter; haystack = `[id, title, description, ...tags].join("\n").toLowerCase()`; `hay.includes(q)`. So a query containing `\n` can match ACROSS fields (`"Gamma\nline1"` matches title "Gamma" + description "line1..."). Dates, link URLs/titles, source, due and the timeline are NOT searched. `"tb-1"` also matches `TB-10`.
- (v0.2.0) `source` truthy => `task.source === source` (exact, case-sensitive, not trimmed; tasks without source never match; `""` = no filter).
- (v0.2.0) `sourcePrefix` truthy => `task.source?.startsWith(sourcePrefix)` (case-sensitive; JS `startsWith` compares UTF-16 code units: a lone high surrogate `"\ud83d"` matches a source starting with an emoji, and `"e"` matches a source `e`+U+0301+`x`; a precomposed `"é"` does not match the decomposed form; `""` = no filter).
- (v0.2.0) `overdue` is a boolean (`typeof overdue === 'boolean'`; any other value, including `"true"`, `1`, `null`, is ignored by core) => `isOverdue(task, now) === overdue`.
- (v0.2.0) `dueBy` truthy (already canonical) => requires `task.due` and `dueEnd(task.due) <= dueEnd(dueBy)` (text comparison; inclusive; tasks without due never match; done tasks are NOT excluded).
`now` defaults to `localStamp()` evaluated per call from the process's local clock; the MCP server never passes it. Verified `40-core-probe` (explicit `now`), `38-*`, `39-*`.

#### 1.4 Link
Output key order `url, title, kind, state[, error]`:
```
url    normalizeUrl(raw.url) must be non-null else the link is dropped
title  non-empty string else null
kind   ALWAYS recomputed from the URL on parse (stored kind is ignored)
state  pending|ok|error else "pending"
error  present ONLY if state === "error" AND typeof raw.error === "string" (the empty string IS kept: "error": "")
```
New links (`newLink`): `{url, title:null, kind, state:'pending'}`. Parse accepts only objects with a usable `.url` (a bare string element or `null` is dropped).
App-side `error` codes are short lowercase codes (see section 7.4).

`normalizeUrl(raw)`: non-string -> null; `new URL(raw.trim())` (no base URL; throws -> null); accept only `protocol === 'http:' || 'https:'`; return `u.href`.
JS `trim` removes: TAB LF VT FF CR SPACE U+00A0 U+1680 U+2000-U+200A U+2028 U+2029 U+202F U+205F U+3000 U+FEFF. It does NOT remove U+200B (ZWSP), U+0085 (NEL) or U+180E. (Foundation's `.whitespacesAndNewlines` is different: it removes U+200B but NOT U+FEFF — verified in Swift 6.3 — so implement JS `trim` by hand.)
**WHATWG `href` results observed (Node 26 / ada) — a Swift port needs a real WHATWG URL parser; `Foundation.URL` does NOT do these (verified: it keeps `HTTPS://EXAMPLE.COM/Path`, `:443`, `0x7f.1`, returns nil for backslashes/newlines, has no host for `https:example.org`):**

| input | href / result |
|---|---|
| `https://example.com` | `https://example.com/` (bare host gets `/`) |
| `HTTPS://EXAMPLE.COM/Path` | `https://example.com/Path` (scheme+host lowercased, path case kept) |
| `http://example.com:80/`, `https://example.com:443` | default port dropped; `https://a.com:80/` and `http://a.com:443/` keep it; `https://example.com:/` -> `https://example.com/`; `:0` kept; `:65536` -> invalid |
| `https://example.com:443/a/../b/./c?x=1&y=2#frag` | `https://example.com/b/c?x=1&y=2#frag` (dot segments resolved, also `%2e%2e`; query+fragment kept) |
| `https://example.net?x` / `https://a.com?#` | `https://example.net/?x` / `https://a.com/?#` |
| `https://a.com/?` , `https://a.com/#` | kept (`?` and `#` retained) |
| `https://münchen.de/straße` | `https://xn--mnchen-3ya.de/stra%C3%9Fe` (IDNA/punycode; `faß.de` -> `xn--fa-hia.de`; fullwidth `ＥＸＡＭＰＬＥ.com` -> `example.com`) |
| `https://日本.jp/パス?q=値` | `https://xn--wgv71a.jp/%E3%83%91%E3%82%B9?q=%E5%80%A4` |
| `https://example.com/a b?q=a b#h h` | `.../a%20b?q=a%20b#h%20h` |
| `https://a.com/<>"\`{}|^` | `https://a.com/%3C%3E%22%60%7B%7D\|%5E` (`\|` NOT encoded in path; `^` encoded) |
| `https://a.com/?q='x'` | `?q=%27x%27` (query encode set includes `'` for special schemes) |
| `https://a.com/%zz`, `%E3%81` | kept as is (no percent-decoding/normalizing; `%7e` stays lowercase) |
| `https://user:pw@example.com/`, `https://u:p@A.com:8080/x` | userinfo kept: `https://u:p@a.com:8080/x` |
| `https:example.org`, `https:/a.com`, `https:\\a.com`, `https:///three.example/path` | `https://example.org/`, `https://a.com/`, `https://a.com/`, `https://three.example/path` (special-scheme slash leniency) |
| `https://a.com\path\x` | `https://a.com/path/x` (backslash = slash) |
| `https://exa\nmple.com/p\tq` | `https://example.com/pq` (TAB/LF stripped anywhere) |
| `\thttps://a.com/\n`, NBSP-wrapped, BOM-prefixed | accepted (JS trim + parser strip) |
| `http://0x7f.1/`, `http://127.1/`, `http://2130706433/`, `https://1.2.3/` | `http://127.0.0.1/`, `http://127.0.0.1/`, `http://127.0.0.1/`, `https://1.2.0.3/` (IPv4 parser) |
| `http://[2001:DB8::1]/`, `http://[::1]:80/`, `http://[::ffff:1.2.3.4]/` | `http://[2001:db8::1]/`, `http://[::1]/`, `http://[::ffff:102:304]/` |
| `https://%41.com/` | `https://a.com/` (host percent-decoded) |
| `https://a_b.com/`, `https://a.com./x`, `https://-a.com/`, `https://a..b/`, `https://./` | accepted as-is |
| `https://a b.com/`, `https://a<b.com/`, `https://`, `https:///`, `https://:pw@` etc. | null |
| `ftp://`, `file:///`, `mailto:`, `data:`, `javascript:`, `ws://`, `a.com`, `//a.com`, `/path`, ``, `   `, `http`, `http:` | null |
| non-strings (`5`, `null`, `undefined`, `{}`) | null |
Full matrix: `49-url-normalization-matrix.txt` (regenerated by `conformance/harness/urls.mjs`). Note the percent-encode sets depend on the ada/WHATWG spec revision of the Node that runs the reference (here Node 26.8.1).

#### 1.5 Tags
`normalizeTags(list)`: for each element `String(raw).trim()`; skip empty; dedupe by `tag.toLowerCase()` keeping FIRST spelling and original order. (`String()` coercion matters only for non-MCP callers; on board parse only `typeof t === 'string'` elements are kept first.)
`toLowerCase` is full Unicode lowercasing WITH context rules: `ΑΣ` and `ας` dedupe in JS (final sigma) but Swift's `lowercased()` gives `ασ` (verified) — a port should special-case final sigma or accept the divergence. `İ` lowercases to `i̇` (2 scalars) in both. `ß` vs `SS` stay distinct in both. Fullwidth `Ｕｉ` is distinct from `Ui`.
App-side tag input splits on `/[,、]/`, trims, drops empties, then `addTags`. Tag colors/UI are another explorer's topic (`tagColor` hash = `h*31 + codePoint` on `tag.toLowerCase()`).

#### 1.6 Timeline (v0.2.0; replaces the v0.1.0 `runs` array)
`task.timeline` is an array of items kept sorted by time. Four kinds; every item has `kind` and `at`. Output key orders:
```
run        kind, at, threadId, projectId, providerId, modelId, options, url
completed  kind, at, report
reopened   kind, at
comment    kind, at, body
```
Per-item parsing (`TIMELINE_PARSERS`, selected by exact case-sensitive `raw.kind`; unknown/missing kind, `null`, numbers, strings, arrays, `{}` => dropped):
- all kinds: `at` must be a string with `Date.parse(at) !== NaN` and is kept VERBATIM (no canonical form: `+09:00`, `Z`, `2026-02-01`, `Jan 1, 2026` all survive as written) else the item is dropped.
- `run`: `threadId, projectId, providerId, modelId` non-empty strings (all required); `options` only when `raw.options` is a plain object (not array/null): entries whose value is string or boolean are kept in insertion order, everything else dropped, otherwise `{}`; `url` kept only if a string starting with `"t3code://"`, else `""`. Extra fields are dropped. **`parseRun` reads `at`, not `startedAt`** (`updateTask {addRun}` with only `startedAt` throws `Invalid run`).
- `completed`: `report` = `raw.report.trim()` if a string, else `""`.
- `reopened`: nothing else.
- `comment`: `body` = `raw.body.trim()`; non-string or blank => dropped.
- Dedupe: a `run` is dropped when an earlier accepted run has the same `threadId` (first wins); `completed`/`reopened`/`comment` are never deduped.

`parseTimeline(rawItems, legacyRuns)`: items are processed in this order: the elements of `raw.timeline` (non-array => none) FOLLOWED BY the legacy runs (non-array `raw.runs` => none), so a run already in `timeline` wins over a legacy run with the same `threadId`. **Legacy migration** (`legacyRunItems`): every legacy element that is a non-null object becomes `{...r, kind: "run", at: r.startedAt}` before `parseRun` (so `kind` is forced to `"run"`, an existing `at` is overwritten by `startedAt`, an element with `at` but no valid `startedAt` is dropped; non-object elements are dropped). The result is `sortedTimeline`.
`sortedTimeline(items)` = `[...items].sort((a, b) => Date.parse(a.at) - Date.parse(b.at))`: ordered by the NUMERIC instant, **not by text**. Different spellings of one instant (`2026-01-10T09:00:00+09:00`, `...00:00:00.000Z`, `...00:00:00Z`) tie, and `Array#sort` is stable, so ties keep the processing order (recorded order). For zone-less spellings the instant depends on the process TZ (1.7): under `Asia/Tokyo`, `2026-02-01T00:00:00` / `Feb 1, 2026` / `2026-02-01 00:00:00` (local midnight) sort BEFORE the date-only `2026-02-01` (UTC midnight), under `UTC` all of them tie (`43-timeline-repair-on-read-tz-asia-tokyo` vs `-tz-utc`).
`appendItem(task, item)` = timeline sorted again after appending, so a new item can land BEFORE existing items whose `at` is later (hand-edited / future times, e.g. a comment dated 2099) and AFTER existing items with an equal instant.
Reads migrate in memory only; the next mutation of ANY task writes the whole board in v0.2.0 form (every task gets `timeline/due/source/parent`, `runs` disappears) (`41-legacy-runs-migration-on-read`, `42-legacy-runs-migration-persisted-by-*`).
Runs are appended ONLY by the app (`updateTask(..., {addRun})` with a run whose time field is `at`); the MCP server has no tool for it (an `add_run` argument is ignored). Since v0.2.0 runs are NOT in the `list_tasks` summary; `get_task` returns them inside `timeline`. The app additionally draws a synthetic "created" row from `createdAt` (not stored).
A synthetic run uses identifiers such as `example-thread`, `example-project` and `t3code://threads/example-environment/example-thread`.

#### 1.7 Date handling and local time (v0.2.0: rewritten)
Two families of values: **instants** (`createdAt`, `updatedAt`, timeline `at`) and **local calendar strings** (`due`).

**Instants.** `Date.parse` is V8's legacy-tolerant parser. Accepts (verified, `40-core-probe` under TZ=Asia/Tokyo, `40-core-probe-localtime` under 4 zones): `2026-01-01T00:00:00.000Z`, `2026-01-01` (UTC midnight), `2026-01-01T00:00:00` (LOCAL time), `+09:00` offsets, `2026-01-01 00:00:00` (local), `2026-1-1`, `Jan 1, 2026`, RFC 2822, `2026/01/01`, `01/02/2026` (US), bare numbers (`0`->year 2000, `1`, `12`, `2026`), `2026-02-30` (rolls over), `T24:00:00Z`; rejects `""`, `garbage`, `2026-13-01`, `T25:00:00Z`. Accepted strings are stored **verbatim** (not re-formatted). Everything the app/MCP writes is `new Date().toISOString()` (`YYYY-MM-DDTHH:mm:ss.sssZ`, always UTC, ms precision).
- Zone-less spellings are interpreted in the process's LOCAL zone, date-only ISO (`2026-01-01`) in UTC. `Date.parse("2026-01-01T00:00:00")` = `2025-12-31T15:00:00.000Z` in Asia/Tokyo, `2026-01-01T00:00:00.000Z` in UTC. In America/Los_Angeles a zone-less time inside the spring-forward gap resolves FORWARD (`2026-03-08T02:30:00` = `10:30Z` = 03:30 PDT) and an ambiguous fall-back time resolves to the FIRST (daylight) occurrence (`2026-11-01T01:30:00` = `08:30Z`); `localStamp` of `08:30Z` and `09:30Z` on that day are both `01:30` (`40-core-probe-localtime`).
- (v0.2.0) `Date.parse` is now load-bearing beyond validation: timeline items are ordered by its numeric value (1.6). `list_tasks` still sorts by `updatedAt` with `b.updatedAt.localeCompare(a.updatedAt)` on the raw strings, so for non-ISO or mixed spellings the two orders can disagree. A Swift port should (a) always write the exact `toISOString()` format, (b) treat ISO-8601 (date-only, with/without fraction, Z/offset, zone-less = local) as valid and keep the original string, and (c) decide consciously about legacy V8-only formats (they only matter for hand-edited files).

**`due` (v0.2.0)** is wall-clock text, never converted to an instant and stored without a zone ("whatever clock evaluates it").
- `canonicalDue(raw)`: not a string => null; `m = DUE_PATTERN.exec(raw.trim())` (JS trim; `\d` is ASCII only; separator is an uppercase `T` or ONE space; seconds optional; fractions, `Z` and offsets are not allowed) else null; month 1-12 and day `1..daysInMonth(year, month)` (Gregorian rule `year % 4 === 0 && (year % 100 !== 0 || year % 400 === 0)`, so `0000-02-29` and `2000-02-29` are valid, `1900-02-29`/`2100-02-29`/`2026-02-29` are not; `0000`-`9999` accepted) else null; with a time part: hour <= 23, minute <= 59, second <= 59 else null; result is `YYYY-MM-DD` (no time part) or `YYYY-MM-DDTHH:MM` (**seconds dropped**, space becomes `T`). No other normalization (a `T00:00` time stays distinct from the bare date).
- `parseDue(raw)` = `canonicalDue` or throws `due must be YYYY-MM-DD or YYYY-MM-DDTHH:MM (local time): ${String(raw).slice(0, 80)}` (the RAW value, UTF-16 slice, `String()` of non-strings, so `null` => `null`, `[]` => empty text, `["2026-03-15"]` => `2026-03-15`).
- `dueEnd(due)` = `due` if it contains `T` else `due + "T23:59"` (a bare date means the END of that day at MINUTE granularity).
- `pad(n, width = 2)` = `String(n).padStart(width, '0')`; `localStamp(date = new Date())` = `${pad(getFullYear(), 4)}-${pad(getMonth()+1)}-${pad(getDate())}T${pad(getHours())}:${pad(getMinutes())}` from the LOCAL getters (seconds dropped; DST is whatever the platform reports, nothing special; around a fall-back hour the stamp repeats).
- `isOverdue(task, now = localStamp())` = `task.status !== "done" && Boolean(task.due) && dueEnd(task.due) < now`: strict `<` on two same-shaped strings (plain text comparison). So a task due `T09:30` is not overdue during the whole 09:30 minute, a bare date turns overdue at 00:00 of the next day, and `done` is never overdue. `now` is read per call (the MCP server evaluates it at each `list_tasks`).
- `due_by` filter: `dueEnd(task.due) <= dueEnd(canonical due_by)`.
- **TZ dependence is observable**: with frozen now `2026-01-15T16:30:45Z` the same 11-task board has 6 overdue tasks under `Asia/Tokyo` (`localStamp` = `2026-01-16T01:30`) and 3 under `UTC` (`2026-01-15T16:30`); `due_by` results are identical (pure text). Goldens `39-list-tasks-overdue-due-by-tz-asia-tokyo` / `-tz-utc`. A port must read the SYSTEM local zone (`TimeZone.current`), not UTC.

#### 1.8 Config (`config.json`)
`{"mcp":{"enabled":true|false}}`. `parseConfig(text)`: JSON.parse failure -> treated as null; `enabled = raw?.mcp?.enabled !== false`. So ONLY literal JSON `false` disables; `0`, `"false"`, `null`, missing key, `{}`, `[]`, `"s"`, corrupt, empty file, BOM-prefixed file => ENABLED (verified, fixtures `18-config-variant-*`). Missing file (ENOENT) => enabled. Other read errors (e.g. path is a directory: `EISDIR: illegal operation on a directory, read '<path>'`) propagate as an `isError` tool result.
Written only by the app (toggle): `core.writeConfig` -> `JSON.stringify({mcp:{enabled}}) + "\n"` = `{"mcp":{"enabled":false}}\n` (COMPACT, unlike board/notifications), via atomic tmp+rename. The server never writes it. Extra keys in an existing file are not preserved by the app's rewrite (it writes only `{mcp:{enabled}}`).

#### 1.9 Notification (`notifications.json`)
File: `{"notifications":[Notification,...]}`, written as `JSON.stringify(..., null, 2) + "\n"`.
```
{ "id": "n-<Date.now().toString(36)>-<Math.random().toString(36).slice(2,8)>",   // e.g. "n-mx1vqa6v-7mihxx" (8 base36 chars, '-', 6 base36 chars; a 5-char tail is theoretically possible)
  "message": "<trimmed text, 1..300 UTF-16 units>",
  "createdAt": "<ISO now>",
  "deliveredAt": null | "<ISO>" }                 // key order exactly: id, message, createdAt, deliveredAt
```
`parseNotifications`: JSON failure -> `[]`; `raw.notifications` non-array -> `[]`; keeps entries `n && typeof n.id === 'string' && typeof n.message === 'string'` **as the original object (unknown fields preserved verbatim, createdAt/deliveredAt not validated)**; others silently dropped. Top-level extra keys are dropped on rewrite.
`undelivered(list)` = entries with FALSY `deliveredAt` (`null`, missing, `""`, `0`); a non-empty string or any truthy value counts as delivered (`5` counts as delivered).
`appendNotification(list, message, now, id)` -> `{list: [...list, entry].slice(-50), entry}` (keeps the LAST 50, delivered or not).
`validateNotice(message)`: non-string -> `message must be a string`; `text = message.trim()`; empty -> `message must not be empty`; `text.length > 300` (**UTF-16 units**, so 151 emoji = 302 > 300 is rejected and `é`x151 is rejected, while 150 emoji / 300 CJK chars pass) -> `message must be at most 300 characters`; returns the trimmed text.
`noticeBody(entries)`: `text = entries.map(message).join("\n")`; if `text.length > 300` -> `text.slice(0, 299) + "…"` (length 300; slice is by UTF-16 units and CAN split a surrogate pair, leaving a lone surrogate before the ellipsis).
`markDelivered(list, ids, now)`: entries whose id is in `ids` AND are currently undelivered get `{...n, deliveredAt: now}`; others untouched.

#### 1.10 Description checklists (v0.2.0)
The MCP server only stores `description`; the shared core parses it for the app (progress counters, checkboxes, toggling). Verified in `40-core-probe` (about 40 inputs).
```
TASK_LINE  = ^(\s*)(?:[-*+]|\d{1,9}[.)])\s+\[([ xX])\](?=\s|$)       (no m flag; \s = JS whitespace incl. NBSP/BOM/U+2028; \d ASCII)
FENCE_LINE = ^\s*(`{3,}|~{3,})(.*)$                                   (`.` does NOT match \n \r U+2028 U+2029, and `$` is end-of-input only)
indentWidth(ws) = sum over characters of (TAB ? 4 : 1)
```
`descriptionLines(description)` = `description.split("\n")` mapped to `{kind:"text", line, text}` or `{kind:"task", line, indent, checked, text}` (key orders exactly so). `text` of a line has one trailing `\r` removed (CRLF), a lone `\r` is NOT a separator and U+2028/U+2029 are not separators. A non-string `description` throws a TypeError (`Cannot read properties of undefined (reading 'split')`).
- Fence tracking, evaluated before the task test: when no fence is open, a line matching FENCE_LINE opens one unless it is a backtick fence whose info string (`fence[2]`) contains a backtick (that is inline code, not a fence); the fence line itself is `text`. While open, every line is `text`; a line closes the fence only if it matches FENCE_LINE with the SAME character, a run at least as long as the opener's, and a blank info string (`` ```js `` does not close a ``` fence). An unclosed fence swallows the rest of the description. Fences may be indented by any amount (4+ spaces still open one). A fence line containing U+2028/U+2029 is not a fence at all (`.`).
- Task test: marker is `-`, `*`, `+`, or 1-9 digits followed by `.` or `)`; then one or more whitespace chars; then `[ ]`, `[x]` or `[X]` (exactly one char inside); then end of line or a whitespace char (so `- [x]y`, `-[ ] x`, `- [] x`, `[ ] x`, `> - [ ] x`, a 10-digit number are not tasks; `- [ ]` alone is a task with `text ""`). `checked = (char !== " ")`. `text` = the rest after `]` with ONE leading whitespace char removed (`/^\s/`; the remainder is kept, e.g. `"  three spaces"`). `indent` = `indentWidth` of the leading whitespace (no 4-space code-block rule: an 8-space indented line is still a task).
`checklistProgress(description)` = `{done: tasks with checked, total: task lines}` (fences excluded; `{done:0,total:0}` for no tasks).
`toggleChecklistItem(description, line)`: `item = descriptionLines(description)[line]`; if `item?.kind !== "task"` the SAME string is returned (out-of-range, negative, fractional, `NaN`, `undefined`, text lines and lines inside fences all no-op; the string `"1"` indexes like `1`); otherwise only that line changes: the character inside the brackets (at `TASK_LINE`-match length minus 2) flips `x`/`X` -> space, space -> `x`; all other bytes (including `\r` line endings and trailing text) are preserved and the lines are re-joined with `\n`.

### 2. MCP server: tools (verbatim)

serverInfo `{"name":"taskboard","version":"0.2.0"}` (v0.2.0). Capabilities `{"tools":{}}` (no listChanged, no resources/prompts/logging). No pagination (`tools/list` ignores params, no `nextCursor`).
`tools/list` result, key order inside each tool: `name, description, inputSchema, annotations?`. **Only `list_tasks` and `get_task` carry `annotations: {"readOnlyHint": true}`; `add_task`, `update_task`, `complete_task` (v0.2.0) and `notify` have NO annotations key at all.** Golden bytes: `01-initialize-and-protocol.out.jsonl` (id 20). Pretty-printed (v0.2.0; every description and schema below is verbatim, including the Japanese halves):

```json
{"tools":[
 {"name":"list_tasks",
  "description":"List tasks on the kanban board, optionally filtered. Filters combine with AND. Use source or source_prefix to find tasks already registered from an origin. ボードのタスク一覧(status/tag/query/source/期限で絞り込み)。",
  "inputSchema":{"type":"object","properties":{
    "status":{"type":"string","enum":["backlog","todo","in_progress","done"],"description":"Backlog / Todo / In Progress / Done"},
    "tag":{"type":"string","description":"Tag name (case-insensitive)"},
    "query":{"type":"string","description":"Substring match on id, title, description and tags"},
    "source":{"type":"string","description":"Exact match on the task source key, e.g. gcal:<event_id>"},
    "source_prefix":{"type":"string","description":"Case-sensitive prefix match on the task source key, e.g. \"gcal:\""},
    "overdue":{"type":"boolean","description":"true: only overdue tasks (due has passed and status is not done). false: leave overdue tasks out"},
    "due_by":{"type":"string","description":"Only tasks due at or before this moment, inclusive: YYYY-MM-DD (whole day) or YYYY-MM-DDTHH:MM, local time without a timezone. A bare date means the end of that day. Tasks without due never match."}},
   "additionalProperties":false},
  "annotations":{"readOnlyHint":true}},
 {"name":"get_task",
  "description":"Get one task with all fields including link metadata. タスク1件の詳細。",
  "inputSchema":{"type":"object","properties":{
    "id":{"type":"string","description":"Task id such as TB-12"}},
   "required":["id"],"additionalProperties":false},
  "annotations":{"readOnlyHint":true}},
 {"name":"add_task",
  "description":"Add a task to the board (default status: todo). Set source to a stable key of where the task came from (for example gcal:<event_id>), and call list_tasks with source or source_prefix first to avoid registering the same task twice. Set due when the task has a deadline. タスクを追加する。sourceには由来を表す安定したキー(例 gcal:<event_id>)を入れ、二重登録を避けるため追加前にlist_tasksのsource/source_prefixで確認する。",
  "inputSchema":{"type":"object","properties":{
    "title":{"type":"string"},
    "description":{"type":"string","description":"Markdown. Lines such as \"- [ ] item\" are shown as checkboxes in the app."},
    "status":{"type":"string","enum":["backlog","todo","in_progress","done"],"description":"Backlog / Todo / In Progress / Done"},
    "tags":{"type":"array","items":{"type":"string"},"description":"Tags"},
    "links":{"type":"array","items":{"type":"string"},"description":"http(s) URLs. GitHub, Notion and Slack links get titles resolved by the desktop app."},
    "due":{"type":"string","description":"Deadline: YYYY-MM-DD (whole day) or YYYY-MM-DDTHH:MM, local time without a timezone. Seconds are dropped."},
    "source":{"type":"string","description":"Provenance key, 1-200 characters, e.g. gcal:<event_id>. Not unique: tasks from the same origin share it."}},
   "required":["title"],"additionalProperties":false}},
 {"name":"update_task",
  "description":"Update a task. Changing status moves it between columns; to finish a task with a completion report, use complete_task instead. Set due or source to null (or an empty string) to clear it; leave them out to keep them. タスクを更新する(主な用途はstatus変更、due/sourceはnullか空文字で解除。完了報告つきで終えるときはcomplete_task)。",
  "inputSchema":{"type":"object","properties":{
    "id":{"type":"string","description":"Task id such as TB-12"},
    "title":{"type":"string"},
    "description":{"type":"string","description":"Markdown. Lines such as \"- [ ] item\" are shown as checkboxes in the app."},
    "status":{"type":"string","enum":["backlog","todo","in_progress","done"],"description":"Backlog / Todo / In Progress / Done"},
    "due":{"type":["string","null"],"description":"Deadline: YYYY-MM-DD (whole day) or YYYY-MM-DDTHH:MM, local time without a timezone. null or \"\" clears it."},
    "source":{"type":["string","null"],"description":"Provenance key, 1-200 characters, e.g. gcal:<event_id>. null or \"\" clears it."},
    "tags":{"type":"array","items":{"type":"string"},"description":"Replace all tags"},
    "add_tags":{"type":"array","items":{"type":"string"},"description":"Tags to add"},
    "remove_tags":{"type":"array","items":{"type":"string"},"description":"Tags to remove"},
    "add_links":{"type":"array","items":{"type":"string"},"description":"http(s) URLs to add"},
    "remove_links":{"type":"array","items":{"type":"string"},"description":"URLs to remove"}},
   "required":["id"],"additionalProperties":false}},
 {"name":"complete_task",
  "description":"Mark a task done and record the completion report (Markdown) on its timeline. Calling it again with the same report changes nothing. A task finished without a report (for example moved to Done in the app) gets the report attached. A task already completed with a different report is an error. タスクを完了にし、完了報告をタイムラインに残す。",
  "inputSchema":{"type":"object","properties":{
    "id":{"type":"string","description":"Task id such as TB-12"},
    "report":{"type":"string","description":"Completion report: what was done and the outcome. Markdown. Lines such as \"- [ ] item\" are shown as checkboxes in the app."}},
   "required":["id"],"additionalProperties":false}},
 {"name":"notify",
  "description":"Show a short notice to the user in the Gnome app (system notification when the app is in the background). Use it once per batch of work, for example after adding or updating several tasks (\"3件追加しました\"), not once per task. Reports whether the app showed it. ユーザーへ短い通知を出す(まとめて1回)。",
  "inputSchema":{"type":"object","properties":{
    "message":{"type":"string","minLength":1,"maxLength":300,"description":"Short notice text, 1-300 characters"}},
   "required":["message"],"additionalProperties":false}}
]}
```
Tool order is exactly: `list_tasks, get_task, add_task, update_task, complete_task, notify` (v0.2.0: `complete_task` is new, between `update_task` and `notify`). The `status` enum order is `backlog, todo, in_progress, done`. Changed since v0.1.0: the `list_tasks`/`add_task`/`update_task` descriptions, new properties `list_tasks.{source, source_prefix, overdue, due_by}`, `add_task.{due, source}`, `update_task.{due, source}` (`type: ["string","null"]`, the only array-typed `type` in the schema), `description` properties now carry the checklist hint. Schemas are **advisory only**: nothing is validated against them (`additionalProperties:false` is not enforced; unknown args such as `foo`, `runs`, `add_run`, `parent` are silently ignored; `minLength/maxLength` are not enforced by the schema, only by `validateNotice`, and the `1-200 characters` of `source` only by `parseSource`; `enum` is checked by `requireStatus`/`isStatus`, not by the schema).

#### 2.1 Result envelope (all tools)
`tools/call` -> JSON-RPC `result`:
- Success with an object/array value: `{"content":[{"type":"text","text":JSON.stringify(value,null,2)}],"structuredContent":value}` (same object; key order: content, structuredContent).
- Success with a string value (only `notify`): `{"content":[{"type":"text","text":"<string>"}]}` — no `structuredContent`.
- Any thrown error (validation, not found, lock timeout, MCP off, OS error): `{"content":[{"type":"text","text":"<message>"}],"isError":true}` — no structuredContent. **Errors are `result` objects, NOT JSON-RPC errors**, except the two -32602 cases in 2.2.
- `text` is pretty JSON with 2-space indent, non-ASCII raw, `/` unescaped; control chars as `\b \f \n \r \t` else `\u00XX` (lowercase hex); U+007F, U+2028, U+2029 raw; lone surrogates as `\ud83d` (lowercase) — verified in `33-unicode-roundtrip-in-results`.

#### 2.2 `callTool` order of checks (verified)
1. `params?.name` not a registered tool -> JSON-RPC error **-32602** `Unknown tool: ${params?.name}` (works for missing params/`null`/`{}`: `Unknown tool: undefined`; `name:5` -> `Unknown tool: 5`; names are case-sensitive).
2. `args = params.arguments ?? {}`; `typeof args !== 'object' || Array.isArray(args)` (string, number, array) -> JSON-RPC error **-32602** `arguments must be an object`. (`arguments: null` and absent => `{}`.)
3. Inside try/catch (everything below becomes `isError` text):
   a. read `config.json` per call; if `mcp.enabled` false -> `isError` text `Gnome の設定で MCP がオフになっています` (**checked on every call, before the tool's own validation**: `get_task` with `{}` returns the MCP-off text, not `id is required`; toggling the file takes effect on the next call without restart; `initialize`, `ping`, `tools/list` are never gated; steps 1-2 errors still win over the gate).
   b. `tool.run(args)`.

#### 2.3 `list_tasks`
Validation order (v0.2.0; ALL of it runs BEFORE the board is read): `status` type (`status must be a string` for non-string incl. `null`) -> status membership (`Invalid status "<v>". Use one of: backlog, todo, in_progress, done`; `""` is invalid) -> `due_by` type (`due_by must be a string`, `null` too) -> `tag` type (`tag must be a string`) -> `query` type (`query must be a string`) -> `source` type (`source must be a string`) -> `source_prefix` type (`source_prefix must be a string`) -> `overdue` (`overdue must be a boolean`; the strings `"true"`/`"false"`, `1` and `null` are errors) -> **`due_by` parse, only if truthy**: `core.parseDue` => `due must be YYYY-MM-DD or YYYY-MM-DDTHH:MM (local time): <raw, first 80 units>` (the message says `due`, not `due_by`). `due_by: ""` means NO filter (falsy) but `"   "` is parsed and fails. Consequences: `{status:'bogus', tag:5}` reports the status error; `{status:5, tag:5}` reports `status must be a string`; `{due_by:5, tag:5}` reports `due_by must be a string` (due_by is checked BEFORE tag); `{overdue:1, due_by:'bad'}` reports the overdue error. Verified `04-*`, `46-validation-order-v2-args`, `39-*`, `38-*`.
Filters combine with AND (1.3 `filterTasks`); `source`/`source_prefix` empty string = no filter; `overdue`/`due_by` use the LOCAL clock (1.7).
Result (structuredContent) key order:
```
{ "total": <filtered count>,
  "counts": {"backlog":n,"todo":n,"in_progress":n,"done":n},      // ALWAYS all 4 keys in this order; computed over the FILTERED set (a status filter zeroes the others)
  "tasks": [ summary... ] }                                          // sorted by updatedAt DESC
summary = {"id","title","status","tags","links":[{"url","title"}...],"due","source","description","updatedAt"}   // that key order (v0.2.0); link kind/state/error, createdAt, timeline and parent are OMITTED
```
**(v0.2.0) `runs` was REMOVED from the summary** (the v0.1.0 summary had `"runs":[full Run objects]` between `links` and `description`); `due` and `source` (each `null` when unset) were added after `links`. Runs/timeline/parent are only visible through `get_task`. Verified `45-list-tasks-summary-projection`, `45-list-tasks-summary-of-legacy-board`.
Sort: `b.updatedAt.localeCompare(a.updatedAt)`; JS sort is stable so ties keep board-file order (verified: TB-1, TB-3, TB-4 share a timestamp and stay in file order). For well-formed ISO strings plain code-unit comparison is equivalent.
Empty/missing board file => `{"total":0,"counts":{all 0},"tasks":[]}` and **nothing is created on disk**.

#### 2.4 `get_task`
`id` via `requireString`: `id is required` (undefined) / `id must be a string` (any non-string incl. `null`). Lookup exact, case-sensitive, no trim (`tb-1`, ` TB-1` -> not found). Not found -> `Task ${id} not found` (`id:""` -> `Task  not found`). Success: the FULL task as parsed (normalized view of the file; v0.2.0 key order `id, title, description, status, tags, links` (with `kind/state/error`), `timeline`, `due`, `source`, `parent`, `createdAt`, `updatedAt`). A legacy `runs` array is shown as `run` items of `timeline` (1.6); `parent` is already resolved (1.3).

#### 2.5 `add_task`
Argument type checks run FIRST in key order **title, description, status, tags, links, due, source** (`title` via requireString: `title is required` / `title must be a string`; `description`/`status` -> `<key> must be a string`; `tags`/`links` -> `<key> must be an array of strings`; (v0.2.0) `due` -> `due must be a string`, `source` -> `source must be a string`; `null` counts as wrong type for every key). Then, inside the locked mutation: title non-empty after trim (`title must not be empty`) -> status valid (`Invalid status "<v>". Use one of: backlog, todo, in_progress, done`) -> tags -> links (`Invalid link (only http/https URLs): ${raw.slice(0,80)}` — first bad link; slice by UTF-16 units; the raw, un-normalized string) -> (v0.2.0) `due` (`due must be YYYY-MM-DD or YYYY-MM-DDTHH:MM (local time): ${String(raw).slice(0, 80)}`; `""` = no due, blank `"   "` is an error) -> `source` (`source must be at most 200 characters`; `""`/blank = none). Verified combos: `{title:'', description:5}` -> description error; `{title:'', status:'bogus'}` -> `title must not be empty`; `{title:'x',status:'bogus',tags:5}` -> `tags must be an array of strings`; `{title:'x',status:'bogus',links:['ftp://x']}` -> status error; (v0.2.0) `{title:'x',due:5,tags:5}` -> tags error (tags precede due), `{title:'x',due:5,source:5}` -> `due must be a string`, `{title:'',due:'bad',source:5}` -> `source must be a string` (ALL type checks precede the title check), `{title:'x',links:['ftp://x'],due:'bad'}` -> link error, `{title:'x',due:'bad',source:'a'x201}` -> due error. Verified `05-*`, `36-due-add-task`, `37-source-add-task`, `46-*`.
Returns the new task (full). Duplicate links collapse; tags dedupe case-insensitively. `status:"done"` creates NO `completed` item (1.3). Even failing calls take the board lock and `mkdir -p` the directory but write nothing.

#### 2.6 `update_task`
Type checks in key order **id (requireString), title, description, status, due, source, tags, add_tags, remove_tags, add_links, remove_links** (v0.2.0: `due`/`source` sit between `status` and `tags`), then in the lock: `Task ${id} not found` (wins over a bad status/title/due), then the order in 1.3. Errors verbatim as in add_task, plus `add_tags/remove_tags/add_links/remove_links must be an array of strings` and (v0.2.0) `due must be a string or null` / `source must be a string or null` (optNullableString: `null` is allowed and means "clear"; numbers, booleans, arrays, objects are type errors). Semantics: `due`/`source` omitted = keep; `null` or `""` = clear; `source` also clears on blank text, but a blank `due` (`"  "`) is an ERROR; `due` is canonicalized (`"2026-04-01 18:45:30"` -> `"2026-04-01T18:45"`). A status change records timeline items (`done` entered => `completed` with `report ""`, `done` left => `reopened`; 1.3 `moveToStatus`); use `complete_task` to finish WITH a report. Returns the updated full task. `updatedAt` always bumps. Examples of the v0.2.0 order: `{due:5, source:5}` -> `due must be a string or null`; `{source:5, tags:5}` -> source error; `{due:'bad', source:'a'x201, title:''}` -> `title must not be empty`; `{status:'done', due:'bad'}` -> due error AND the status stays unchanged (atomic); `{id:'TB-99', due:'bad'}` -> not found, but `{id:'TB-99', due:5}` -> the type error. Fixtures: `09-update-task` (30 cases), `35-update-task-status-*`, `36-due-update-task`, `37-source-update-task`, `46-validation-order-v2-args`.

#### 2.7 `complete_task` (v0.2.0)
Arguments `id` (requireString: `id is required` / `id must be a string`) then `report` (optString: `report must be a string` for any non-string incl. `null`), both checked BEFORE the lock in that order (so `{id:'TB-99', report:5}` -> `report must be a string`, `{id:5, report:5}` -> `id must be a string`). Inside the lock: `core.completeTask(board, id, {report})` (algorithm in 1.3). Returns the FULL task, also when nothing changed. Gated by the MCP-off switch like every tool (`17-mcp-off-gate`). Summary of the observable matrix (`34-complete-task-matrix`, `34-complete-task-equal-timestamps`, `34-complete-task-validation`):

| task before | `report` (after trim) | effect |
|---|---|---|
| not done (backlog/todo/in_progress) | absent / blank / text | status `done`; a `completed{at:now, report}` item is appended (report `""` when absent/blank); `updatedAt = now` |
| done, LAST status item is `completed` with report `R` | absent, blank, or equal to `R` | no change (task returned as is, `updatedAt` untouched) |
| same | different text | error `${id} is already done with a different completion report` |
| done, last status item is `completed` with report `""` | blank | no change |
| same | text | the text is ATTACHED to that item (its `at` is kept); `updatedAt = now` |
| done, last status item is `reopened`, or there is no status item (hand-edited board, or created with `status:"done"`) | blank | no change |
| same | text | a NEW `completed{at:now, report}` item is appended; `updatedAt = now` |

"Last status item" = the last `completed`/`reopened` item in timeline ORDER (comments and runs after it are skipped). Reopen cycles therefore accumulate items (`completed`, `reopened`, `completed`, ...) and a repeated `complete_task` only looks at the newest status item. The report is trimmed Markdown; it is not length-limited. Not found: `Task ${id} not found`. A no-op call still rewrites `board.json` (1.2/4.4).

#### 2.8 `notify`
`message` via `requireString` (`message is required` / `message must be a string`) then `validateNotice` (strings in 1.9; trim first, so `" " + 300x"a" + " "` is accepted and stored trimmed).
Flow: (1) under `notifications.lock` append the entry (keep last 50) and write `notifications.json`; (2) poll loop: `sleep(200)` -> read `notifications.json` WITHOUT lock -> find the entry by id; if `entry.deliveredAt` truthy return `通知しました`; else if `Date.now() >= deadline` return `Gnome アプリが開いていないため、次に開いたときに表示します`; repeat. `deadline = Date.now() + NOTIFY_WAIT_MS` computed AFTER the append.
`NOTIFY_WAIT_MS = Number(process.env.TASKBOARD_NOTIFY_WAIT_MS) || 4000` (evaluated once at process start; `0`, `abc`, empty -> 4000; `-5` is truthy -> returns after the first 200 ms poll; `1e3`, `" 500 "`, `0x1F4` parse via `Number`). Both result strings are plain text, `isError` false. Timing (`31-notify-timing.txt`): minimum latency = one 200 ms poll (delivered at +34 ms -> response at +214 ms; observed with v0.1.0, `31` asserts ranges); undelivered return happens at the first poll tick >= wait (wait 500 -> ~614 ms; default -> ~4040 ms). If the entry disappears (trimmed by the keep-50 rule) it simply never matches and times out as "undelivered". Other requests are NOT blocked during the wait (`16-notify-does-not-block-other-requests`).

### 3. JSON-RPC handling (stdio)

- Transport: newline-delimited JSON on stdin/stdout via Node `readline`. One response per line, `JSON.stringify({jsonrpc:'2.0', ...message})` (compact; key order `jsonrpc`, `id`, `result|error`). stderr only for unexpected internal failures (`taskboard: <stack>`).
- **Line splitting is Node readline's**: separators are `\n`, `\r\n`, a lone `\r`, **and U+2028 / U+2029**. Verified: two messages joined by a lone CR are both answered; a request whose JSON contains a RAW U+2028/U+2029 (what `JSON.stringify` emits for those characters!) is split into two invalid lines -> two `-32700` replies and the request is never answered (`28-u2028-splits-lines`); the JSON escape form (backslash, `u2028`) works. This is a latent bug of the reference; a native port should split only on `\n` (and tolerate trailing `\r`), and should probably emit U+2028/2029 escaped.
- Blank / whitespace-only lines (`line.trim()` empty) are ignored. A BOM at the start of a line makes `JSON.parse` fail -> Parse error. Two objects on one line -> Parse error.
- Each line is handled by an independent async call without awaiting the previous one: **requests run concurrently and responses can arrive out of order** (synchronous error replies — e.g. Method not found — overtake awaited results; `notify` replies come after later requests). Clients must correlate by `id`. In-flight work is not cancellable; `notifications/cancelled` is ignored.
- `handleLine`:
  1. `JSON.parse` throws -> `{"id":null,"error":{"code":-32700,"message":"Parse error"}}`.
  2. If `!msg || typeof msg !== 'object' || typeof msg.method !== 'string'`: if `msg?.id === undefined` -> **no reply at all** (covers `null`, numbers, strings, arrays incl. batches `[{...}]`, `{}`, `{"method":5}`); else `{"id":msg.id,"error":{"code":-32600,"message":"Invalid Request"}}` (e.g. `{"id":1}`, `{"id":null}` -> id null, `{"id":2,"method":5}`).
  3. `isRequest = msg.id !== undefined && msg.id !== null`. `jsonrpc` is not validated (missing or `"1.0"` accepted).
  4. Unknown method: if request -> `-32601` `Method not found: ${method}`; notifications are ignored silently. Known methods: `initialize`, `ping`, `tools/list`, `tools/call` only. `notifications/initialized` with NO id is silently ignored; WITH an id it gets `-32601 Method not found: notifications/initialized`. `resources/list`, `prompts/list`, `logging/setLevel` etc. -> -32601. `tools/call` before `initialize` works (no session state).
  5. Handler throw -> if request `{"error":{"code": RpcError.code ?? -32603, "message": e.message}}`.
  6. Handler result is sent only if `isRequest` (`id:null` requests and id-less messages get NO reply even for `ping`).
- `id` echo goes through a JS JSON round-trip: string/number/boolean/array/object ids accepted; `1.0`->`1`, `1e2`->`100`, `-0`->`0`, `12345678901234567890`->`12345678901234567000`; `id:false` and `id:0` ARE requests; duplicate JSON keys: last wins.
- `METHODS` is a plain object, so Object.prototype names resolve: `constructor` -> result `{}`, `toString` -> result `"[object Undefined]"`, `hasOwnProperty` -> `-32603 "Cannot convert undefined or null to object"`, `__proto__` -> `-32603 "handler is not a function"` (quirks, not worth replicating, listed for the conformance author).
- `initialize` result: `{"protocolVersion": <echo params.protocolVersion if it is one of ["2025-06-18","2025-03-26","2024-11-05"], else "2025-06-18">, "capabilities":{"tools":{}}, "serverInfo":{"name":"taskboard","version":"0.2.0"}, "instructions":"Kanban board stored at ${boardFile}. Statuses: backlog, todo, in_progress, done. Use update_task to move a task between columns. To finish a task, call complete_task with a Markdown report of what was done: it moves the task to done and leaves the report on the task's timeline, which get_task returns. Tasks may have a due (local time, YYYY-MM-DD or YYYY-MM-DDTHH:MM) and a source (a provenance key such as gcal:<event_id>, shared by tasks from the same origin): before adding tasks from a known origin, call list_tasks with source or source_prefix so the same task is not registered twice. A description may hold Markdown checklist lines (- [ ] item), which the app shows as checkboxes."}` (v0.2.0: new version and a much longer `instructions` string, byte-exact in `01-initialize-and-protocol.out.jsonl`; the v0.1.0 string ended after "...between columns."). `params` may be missing/null/a string/a non-string version -> default `2025-06-18`. `boardFile` = `TASKBOARD_FILE` env value verbatim (if non-empty) else `os.homedir()/.taskboard/board.json` (absolute; `48-default-board-path-from-home` runs with `HOME` = a scratch dir). `capabilities`/`clientInfo` from the client are ignored.
- `ping` -> `{}`. Process exit: none on its own; when stdin reaches EOF the process exits after in-flight requests finish and their responses are flushed (verified `29-stdin-eof-inflight`).

### 4. File protocol (shared by app and server)

#### 4.1 Paths and env
- `TASKBOARD_FILE` (non-empty) = board file; `dir = dirname(TASKBOARD_FILE)`; default `~/.taskboard/board.json`.
- All sibling files live in `dir`: `board.json`, `board.lock/` (dir), `notifications.json`, `notifications.lock/` (dir), `config.json`, `favicons.json` (app only), `mcp-server.mjs`, `t3-bridge.mjs`.
- Env read by the server: `TASKBOARD_FILE`, `TASKBOARD_NOTIFY_WAIT_MS` only. By the bridge: `T3CODE_HOME`, `T3_BIN`, `PATH`, `HOME` (see section 6).
- The server never reads/writes config on startup; nothing happens before the first request.

#### 4.2 Lock (`acquireLock`)
Lock = a directory created with non-recursive `mkdir(<dir>/board.lock)` (atomic). Defaults: retry 50 ms (+ random jitter in [0, 25) ms => sleep 50-75 ms), timeout 3000 ms, stale 10000 ms. Algorithm per attempt: `mkdir` OK -> acquired. Error code other than `EEXIST` -> throw that error. On `EEXIST`: if `now >= deadline` -> throw `Board is locked by another process (<dir>/board.lock)` (observed 3012 ms; the foreign lock dir is left untouched); else if `now - stat(lock).mtimeMs > 10000` (stat failure => not stale) -> `rmdir(lock)` (errors ignored) and retry immediately (no sleep); else sleep and retry. There is no owner/pid info in the lock dir. Release = `rmdir(lock)` in `finally` (errors ignored); it happens whether the op succeeded or threw. Before locking: `mkdir -p <dir>`.
The same function guards `notifications.lock` with its own queue key. Readers (`list_tasks`, `get_task`, the app's polling, notify's poll) take NO lock; consistency relies on atomic rename.
Observed (v0.1.0 runs; the goldens now assert ranges only): stale (20 s old) lock recovered in 54 ms; a lock released mid-wait is picked up (426 ms); 3 processes x 12 `add_task` against one file => 36 unique sequential ids, no errors (`30-three-process-contention.txt`).

#### 4.3 Atomic write
`tmp = <file>.tmp-<Math.random().toString(36).slice(2,10)>` (up to 8 base36 chars, same directory), `writeFile(tmp, data, 'utf8')`, `rename(tmp, file)`. No fsync, no cleanup of the tmp file on failure, default file mode (0644 under typical umask). Used for board.json, notifications.json, config.json, favicons.json, and the installed `.mjs` files.
Formats: board / notifications = `JSON.stringify(x, null, 2) + "\n"`; config = `JSON.stringify(x) + "\n"` (compact); favicons = `JSON.stringify(obj)` (compact, **no trailing newline**, verified on the real file).

#### 4.4 `mutateFile` / `mutateNotifications`
In-process queue: `queues` Map keyed by LOCK PATH holds a promise chain; each op starts after the previous settles (failures don't poison the chain). Then: `mkdir -p dir` -> acquire lock -> `readBoard` (ENOENT -> emptyBoard; other errors throw) -> `op(board)` (may throw; then nothing is written) -> write `result.board` atomically (**always rewrites the file even if unchanged, bumping mtime**; the rewrite is the normalized form: version 1, unknown fields/invalid tasks dropped, repaired dates persisted; (v0.2.0) legacy `runs` become `timeline`, invalid `due`/`source` become null, parents are resolved; this also happens for a no-op `complete_task`) -> release. Concurrent requests in one process are serialized, but their ORDER follows completion of the per-call `readConfig`, not arrival: 15 simultaneous `add_task`s can get ids out of request order (observed with v0.1.0: title t3 got TB-2, t2 got TB-3) with no loss; the order is racy, so `27-in-process-concurrency` records only the invariants (ids TB-1..TB-15 all present, one per request).
Corrupt/empty/BOM/array board files are read as an EMPTY board, and the next mutation overwrites them (silent data loss by design; fixtures `23-board-unreadable-*`). `board.json` being a directory yields `EISDIR: illegal operation on a directory, read '<path>'` for reads and mutations alike.

#### 4.5 Notification handshake (`deliveredAt`)
1. MCP `notify` appends the entry (`deliveredAt:null`) under `notifications.lock`.
2. The app (see Flow) sees the file's mtime change on its 1500 ms poll, reads, takes `undelivered`, displays ONE combined notice (`noticeBody`, entries joined with `\n`, cut to 300 chars with `…`) — a macOS system notification if the window is inactive and notification permission is `granted`, else an in-app toast — then, under the lock, `markDelivered(list, shownIds)` and rewrites.
3. MCP's 200 ms poll sees `deliveredAt` and returns `通知しました`; after the wait it returns the "次に開いたときに表示します" string and leaves the entry undelivered, so the app shows it on next launch (the app runs `pollNotices()` once at startup).
The app only polls while connected to the file (state `file`); without full-access permission nothing is delivered.

### 5. App-side `core` functions not used by the MCP server, plus the v0.2.0 additions (behavior verified: `conformance/goldens/40-core-probe.txt`, v0.2.0 additions first)

- **(v0.2.0) New/changed core functions**: `completeTask`, `addComment`, `subIssues`, `deleteTask` (now detaches children), `moveToStatus` (internal), `parseDue`/`parseSource`/`SOURCE_MAX`, `localStamp`/`dueEnd`/`isOverdue`, `descriptionLines`/`checklistProgress`/`toggleChecklistItem` and the extended `filterTasks` are specified in 1.3, 1.7 and 1.10 (probes: `40-core-probe.txt`, `40-core-probe-localtime.txt`). The MCP server uses `completeTask`, `parseDue` and the due/source logic of `addTask`/`updateTask`/`filterTasks`; `addComment`, `subIssues`, `deleteTask`, the checklist functions, `isOverdue` (display) and `addTask(..., {parent})` are used by the app only (it calls `core.isOverdue(task)` with the default `now`, `core.checklistProgress(task.description)`, `core.descriptionLines(text)`, `core.toggleChecklistItem(description, Number(el.dataset.line))`, `core.subIssues(state.board.tasks, id)`, `core.addComment(board, id, body)`, `core.addTask(board, {title, status:'todo', parent})`, `core.deleteTask(board, id)`).
- **`ticketPrompt(task)`**: parts joined by `"\n\n"`: `# ${id} ${title}`; then `description.trim()` if non-empty; then `Tags: a, b c` (", " joined) if any tags; then `Links:\n- <title>: <url>` per link with a truthy title, else `- <url>` (lines joined by `\n`). Example: `# TB-12 Title\n\nline1\nline2\n\nTags: a, b c\n\nLinks:\n- X Title: https://x.test/\n- https://y.test/\n- https://z.test/`. No trailing newline. (v0.2.0: unchanged; `due`, `source`, `parent` and the timeline are NOT part of the prompt, `40-core-probe`.)
- **`reconcileRun(catalog, wanted)`** (catalog = `{projects:[{id,title,root}], providers:[{id,name,driver,models:[{id,label,options:[{id,values,default}]}]}]}`): `want` = wanted if object else `{}`; project = match by `want.projectId` else first project; provider = match `want.providerId` else first; `null` if either list is empty; model = match in that provider else first model (a provider with zero models throws TypeError — unreachable because the bridge filters providers with no models); `options` = for EVERY option of the model, in model order: the wanted value if `Object.hasOwn(given, o.id) && o.values.includes(given[o.id])` (strict `===`/SameValueZero; `"true"` != `true`) else `o.default`; unknown wanted option keys are dropped. Returns `{projectId, providerId, modelId, options}`. Called with the saved selection (localStorage `gnome-agent-run`) whenever the catalog loads or the user changes a field (`{...selection, ...patch}`).
- **`parseGithubTarget(url)`** (uses `new URL(url)` without try — throws on invalid): hostname lowercased with ONE leading `www.` stripped must equal `github.com` (so `gist.github.com`, `github.com.`, `www.www.github.com` -> null; port ignored: `github.com:443` ok). `pathname` must match `^/([\w.-]+)/([\w.-]+)(?:/(issues|pull)/(\d+)(?:/.*)?)?/?$`; owner/repo that are all dots (`.`, `..`) -> null. Returns `{owner,repo,kind:'repo'}` or `{owner,repo,kind:'issues'|'pull',number:"<digit string>"}` (kind is the literal path word `issues`/`pull`; number kept as string, leading zeros kept; `/issues` without number, `/pulls`, `/tree/main`, `/discussions/7`, owner only, percent-encoded or non-ASCII owner -> null; `/pull/7/files` and `/pull/7/commits/abc` -> pull 7; `b.git` is a valid repo name). `\w` is ASCII-only in JS.
- **`parseSlackTarget(url)`** (also `new URL` unguarded): host NOT checked; `pathname` must match `^/archives/([A-Z0-9]+)/p(\d{16})/?$` => `{channel, ts: first10 + "." + last6}` (e.g. `p1700000000123456` -> `1700000000.123456`); lowercase channel, 15/17 digits, extra path segment -> null; query/fragment ignored.
- **`shellQuote(s)`** = `'` + `String(s).replace(/'/g, "'\\''")` + `'` (e.g. `it's` -> `'it'\''s'`; `5` -> `'5'`; `undefined` -> `'undefined'`). Used for `open <url>` and the bridge path.
- **`hostPathLabel(url)`**: invalid URL -> the input string unchanged; else `path = pathname + search` with ONE trailing `/` removed; label = `hostname` (lowercase/punycode, ONE leading `www.` removed, no port/userinfo; IPv6 keeps brackets) + (`path.length > 28` ? `path.slice(0, 27) + "…"` : path). Length/slice are on the percent-ENCODED path in UTF-16 units (a CJK path truncates at 9 chars of `%E3%81...`). `https://example.com/?` -> `example.com`; `//` -> `example.com/`.
- **`linkLabel(link)`** = `link.title || hostPathLabel(link.url)`.
- **`notionTitleFromResult(result)`**: `p = result?.payload`; if `p` is an object with a string `title` that is non-blank after trim -> that trimmed title. Else `raw` = `p` if it is a string, else `(result?.content ?? []).map(b => b?.text ?? "").join("\n")` (non-string, non-object payloads such as `5` fall to content); find the FIRST match of `/"title"\s*:\s*"((?:[^"\\]|\\.)*)"/`; none -> null; decode with `JSON.parse('"'+m[1]+'"')` (failure -> null; handles `\n`, `é`, `\"`), trim, empty -> null.
- **`cleanSlackText(s)`** (internal), in order: `<@U..|name>` -> `@name` / `<@U..>` -> `@user`; `<#C..|chan>` -> `#chan`; `<!word|label>` -> `@label`, `<!here>` -> `@here` (only `\w+` keywords; `<!subteam^S1|@grp>` stays literal); `<https:..|text>` -> `text`; `<https:..>` -> the url; collapse `\s+` to one space; trim.
- **`slackTitleFromResult(result)`**: `p = result?.payload`; `list` = `p.messages` if array, else `p` if array, else null; text = `list[0].text` if it is a string, else `slackTextFromString(slackRawText(result))` where raw = `p` if string, else `p.messages` if string, else content blocks' `text` joined with `\n`. `slackTextFromString`: a line matching `/^THREAD:[ \t]*(.*)$/m` -> its text with one trailing `[...]` author tag removed (`/\s*\[[^[\]\n]*\]\s*$/`); else first line matching `/^>[ \t]?(.+)$/m`; else `firstSlackMessageLine`: a labeled `^\s*(?:message|text)\s*:\s*(.+)$` (case-insens., multiline) wins, else the first non-blank line not matching the metadata regex `SLACK_META_LINE` (markdown headers/`===`/`---`/`***`, or `thread|messages?|channel|participants?|reply[ _]count|replies|ts|timestamp|time|date|user|from|author|reactions?|permalink|parent|next[ _]cursor|cursor` followed by `:`/`=`, or `(N replies|messages)`), with a leading `[4-40 chars]` prefix stripped. Then `cleanSlackText`; empty -> `Slackメッセージ`; if more than 80 CODE POINTS (`Array.from`) -> first 80 code points + `…`.
- **`setLinkMeta`, `resetLinkMeta`, `addedTasks`, `markDelivered`, `noticeBody`, `undelivered`**: described in 1.3 / 1.9; edge probes in `40-core-probe.txt`.

### 6. T3 bridge (`t3-bridge.mjs`)

#### 6.1 How the app calls it (`runBridge`, app.js L1923-1935)
`await installs.get(BRIDGE_FILE)` (ensures the file is written), then runs through a shell:
`PATH=$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH node '<home>/.taskboard/t3-bridge.mjs' <command>` with `timeout` = **30000 ms for `catalog`, 90000 ms for `start`**, and for `start` `input = JSON.stringify({...selection, title: "<task.id> <task.title>", message: <textarea text trimmed>})` on stdin. Result handling: `code !== 0` -> `Error(stderr.trim().split('\n')[0] || (signal ? 'T3 Code の応答がありませんでした' : 'ブリッジが終了コード ${code} で終了しました'))`; else `JSON.parse(stdout)` (failure -> `ブリッジの出力を解釈できませんでした`). Other app-side strings: `ホームディレクトリを取得できませんでした` (no home), `T3 Code に使えるプロジェクトまたはプロバイダーがありません` (reconcileRun null), `指示を入力してください`, success toast `T3 Code でスレッドを開始しました`, record-failure toast `スレッドは開始しましたが、チケットに記録できませんでした: <msg>`. The "T3 Code で開く" button runs `open '<run.url>'` (error `T3 Code を開けませんでした`).
After `start` succeeds the app saves the selection in localStorage (`gnome-agent-run`), builds `run = {...selection, threadId: started.threadId, projectId: started.projectId, url: started.url ?? '', at: new Date().toISOString()}` and in ONE mutation calls `core.updateTask(board, id, {addRun: run, status: 'in_progress' only if current status is backlog or todo})`. The run passes through `parseRun`, so `url` is kept only if it begins with `t3code://` (a `null` url becomes `''`). (v0.2.0: the run is stored as a `run` item of `timeline`, key `at`; v0.1.0 stored it in `runs` with `startedAt`.)

#### 6.2 CLI
`node t3-bridge.mjs <catalog|start>`; no/unknown command -> stderr `使い方: t3-bridge.mjs catalog|start`, exit 1. Success: one JSON line on stdout + `\n`, exit 0. Failure: stderr = FIRST line of the error message only (`firstLine`), exit code 1, stdout empty. No internal timeouts (the app's exec timeout kills it).
Constants: `NOT_RUNNING = 'T3 Code が起動していません。アプリを開いてからやり直してください。'`. `t3Home = $T3CODE_HOME || ~/.t3`; files read: `<t3Home>/userdata/server-runtime.json` and `<t3Home>/userdata/environment-id` (trimmed; blank => null).
Finding `t3`: `$T3_BIN` if set (no existence check), else first executable `t3` in each `$PATH` entry, then `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`; none -> `t3 コマンドが見つかりません。`. Spawn failure -> `t3 を実行できません: <e.message>` (e.g. `spawn /x/t3 ENOENT`).
`t3` non-zero exit: if `stderr + "\n" + stdout` matches `/No running T3 Code server/i` -> NOT_RUNNING; else first non-empty line of stderr, else of stdout, else `t3 が終了コード ${code} で終了しました`.
The bridge reads the local MCP origin from `server-runtime.json` and the environment identifier from `environment-id`.

#### 6.3 `catalog` (stdin ignored)
1. `origin` from server-runtime.json.
2. `t3 auth session issue --subject mcp-client --scope orchestration:read --ttl 5m --label gnome-catalog --json` -> JSON `{token, sessionId, ...}` (both non-empty strings else `t3 auth session issue の出力を解釈できませんでした`).
3. HTTP MCP client against `new URL('/mcp', origin)`: POST JSON with headers `content-type: application/json`, `accept: application/json, text/event-stream`, `authorization: Bearer <token>`, plus `mcp-session-id` once returned. Sequence: `initialize` `{protocolVersion:'2025-06-18', capabilities:{}, clientInfo:{name:'gnome-bridge', version:'0'}}`; notification `notifications/initialized`; `tools/call t3_project_list {cursor:0, limit:100}` repeated with `cursor = page.nextCursor` until it is `null`/`undefined` (real server returns numeric offsets, e.g. `"nextCursor":3`); `tools/call orchestrator_capabilities {}`. Response parsing: body starting with `{` is JSON, else the LAST `data:` line of an SSE stream. Tool results use `structuredContent` or `JSON.parse(content[0].text)`. Errors: fetch failure -> NOT_RUNNING; non-2xx -> `T3 Code が HTTP ${status} を返しました`; unparsable body -> `T3 Code の応答を解釈できませんでした`; JSON-RPC error -> `T3 Code: ${message}`; `isError` tool result -> `T3 Code: ${content[0].text ?? name}`.
4. ALWAYS (finally) `t3 auth session revoke <sessionId>` (errors ignored).
5. stdout JSON: `{"environmentId": <string|null>, "projects":[{"id","title","root"}...], "providers":[{"id","name","driver","models":[{"id","label","options":[{"id","values","default"}]}]}]}`.
Normalization: project kept iff `isString(id) && !archivedAt && !deletedAt`; `title` = string title else id; `root` = string `workspaceRoot` else `""`. Provider kept iff string `providerInstanceId` AND `constraints` empty/absent AND at least one valid model (so `"Provider instance is disabled."` providers and providers with `models: []` are dropped); `id`=providerInstanceId, `name`=displayName else id, `driver`=driverKind else `""`; model kept iff string id, `label` = string label else id; option kept iff string `id`, non-empty `values` array whose elements are all string/boolean; `default` = `raw.default` if included in `values` else `values[0]` (so `{id:'ultracode', values:[false,true]}` with no default => `false`). `orchestrator_capabilities` returns the SHORT list (real response has `omittedModels: N`); the bridge sees only listed models.
Provider and model option IDs come from the catalog and may differ between installations.

#### 6.4 `start`
stdin JSON: `{projectId, providerId, modelId, message, options?, title?}`. Validation order: not JSON -> `start: 標準入力が JSON ではありません` (empty stdin too); then the `options` check FIRST (it runs before any `need()`; a stdin JSON of `null` throws the raw TypeError text `Cannot read properties of null (reading 'options')`; an array/number/string JSON document has `options` undefined and falls through to the `need()` errors): `options` (default `{}`; explicit `null` also means none) must be a plain object (not array) whose keys are non-empty and contain no `=`, and whose values are string or boolean, else `start: options は {id: 文字列または真偽値} の形で指定してください`; then `need()` in the order `projectId`, `providerId`, `modelId`, `message`: each must be a string with non-blank trim, else `start: <key> が必要です` (`message` is passed through UNTRIMMED). `title` = trimmed string if a string else `""`; extra fields ignored. (Order derived from the code; the probe fixture covers each error separately.)
Command: `t3 thread start --json --provider <providerId> --model <modelId> [--option <id>=<value> ...] [--title <title>] <projectId> -` with `message` written to stdin; option values stringified (`true`/`false`/text). Output parsing: tries the whole trimmed stdout, then each line starting with `{` from last to first, first one that has a non-empty string `threadId` wins; else `t3 の出力に threadId がありません: <first line of stdout>`.
After success: `environmentId` from file; `url = environmentId ? "t3code://threads/" + encodeURIComponent(environmentId) + "/" + encodeURIComponent(threadId) : null`; if url, `open <url>` is spawned and its failure ignored (this focuses the thread in the T3 Code desktop app). stdout: `{"threadId": <string>, "projectId": <out.projectId if string else request projectId>, "url": <string|null>}`. `t3 thread start --help` confirms `--option id=value`, `--title`, `<project> <message|->`.
Fixtures: `50-t3-bridge-probes.txt` (fake `t3`, fake `open`, fake HTTP MCP endpoint; the real `start` was never run).

### 7. Other app-side domain behavior that defines persisted data

#### 7.1 Persistence/polling loop (the app side of the protocol)
- `POLL_MS = 1500`: every tick `pollOnce()` (board) and `pollNotices()`.
- `pollOnce`: `stat(board.json).mtimeMs` (ENOENT -> 0); unchanged vs `lastMtime` -> nothing; skipped while a card is being dragged; else `readBoard`, set `lastMtime`, and if `JSON.stringify(next) !== JSON.stringify(state.board)`: compute `addedTasks(old,new)`, replace state, flash new cards (`ui.fresh`, 6000 ms highlight; if the window is active) or increment the dock badge counter (`setBadge(String(unseen))` when the window is inactive; cleared on focus).
- App mutations go through `core.mutateFile` (same lock + atomic write) and set `state.board = result.board` directly. Boot reads `lastMtime = statMtime()` then loads the board; if the file does not exist the board is empty and nothing is created until a first mutation.
- Without full-access permission the app does NOT silently use browser storage (`blocked`/`gate`/`denied` modes); a separate browser/"local" mode keeps the board in `localStorage['taskboard.board.v1']` with a seeded sample board and a banner.

#### 7.2 Favicons (`favicons.json`)
Flat object `host -> "data:image/png;base64,<...>"`. Load filter regex `^data:image/png;base64,[A-Za-z0-9+/=]{16,100000}$`; hosts must match `^[a-z0-9.-]+$`; fetched by `curl -sL --max-time 6 'https://www.google.com/s2/favicons?domain=<host>&sz=64' | base64` (pool of 2); written compact, atomic.

#### 7.3 Link resolution (writes `title/state/error`)
Pool of 2 concurrent resolutions; each (taskId, url) is attempted at most once per app session (`attempted` set) and links already `ok` are skipped, errors are retried on next launch or via Settings "リンク情報を再取得" (`resetLinkMeta` + clear `attempted`). Result applied with `setLinkMeta` (no `updatedAt` bump). Resolvers: `github` (repo URL -> `owner/repo` with no network; issue/pull -> `${SHELL_PATH} gh api repos/<o>/<r>/issues/<n> --jq .title` timeout 20 s -> `#<n> <title>`; unparsable GitHub URL falls back to `web`), `notion` (Claude connector `Notion`/`notion-fetch {id: url}` -> `notionTitleFromResult`), `slack` (connector `Slack`/`slack_read_thread {channel_id, message_ts, limit:1, response_format:'concise'}` -> `slackTitleFromResult`; non-archive URL -> `unsupported`), `web` (`curl -sL --compressed --max-time 8 -A 'Mozilla/5.0 Gnome' <shellQuote(url)> | head -c 300000`, title = `og:title` meta else `<title>`, whitespace collapsed, trimmed, first 200 chars; empty body -> `fetch_failed`, no title -> `no_title`). `SHELL_PATH = 'PATH=/opt/homebrew/bin:/usr/local/bin:$PATH'`.
Error codes stored in `link.error` (must match `^[a-z_]{2,40}$`, else `failed`) and UI help strings (verbatim): `no_childprocess` "このリンクの取得にはMacアプリ(フルアクセス)が必要です。" / `no_mcp` "Claudeのコネクタを利用できません。" / `server_not_connected` "コネクタが未接続です。claude.ai の設定 → コネクタで追加してください。" / `needs_reauth` "コネクタの認証が切れています。claude.ai の設定 → コネクタで再接続してください。" / `not_in_manifest` "このコネクタの利用が許可されていません。設定の連携で許可してください。" / `approval_required` "コネクタの利用に承認が必要です。設定の連携で「接続」を押してください。" / `gh_not_logged_in` "gh にログインしていません。gh auth login を実行してください。" / `gh_not_found` "GitHubで見つかりません。権限がない可能性があります。" / `gh_failed` "gh の実行に失敗しました。" / `no_title` "タイトルを取得できませんでした。" / `fetch_failed` "ページを取得できませんでした。" / `bad_url` "このURLは取得に対応していません。" / `unsupported` "このURLの形式には対応していません。" / `failed` "取得に失敗しました。". `ghFailureCode(stderr)`: `/gh auth login|not logged in|GH_TOKEN/i` -> `gh_not_logged_in`; `/404|Not Found/i` -> `gh_not_found`; else `gh_failed`.

#### 7.4 Browser prefs (localStorage keys)
`gnome-agent-run` (JSON of last run selection), `gnome-theme` (`dark|light`, else system), `gnome-icon` (`light`, else `dark`), `taskboard.board.v1` (browser-mode board).


#### 7.5 App-side use of the v0.2.0 fields (data-affecting parts only)
- The new-run flow (`startRun`, app.js L2147) writes the run with `at` (not `startedAt`) and, for a backlog/todo task, `status: 'in_progress'` in the same `updateTask` patch (6.1). A card dropped on another column (`moveTask`) and the panel status select (`p-status`) both call `core.updateTask(board, id, {status})`, so they record `completed` (report `""`) / `reopened` exactly like the MCP `update_task`. app.js never calls `core.completeTask`, so a completion report only ever arrives through the MCP `complete_task` (a task finished in the app gets its report attached later by the agent).
- Comments come from the app only (`core.addComment`, `comment must not be empty` guarded by the UI); sub-issues are created with `core.addTask(..., {parent})` and listed with `core.subIssues`; a card shows the checklist progress (`checklistProgress`) and, for tasks with `due`, a label plus the overdue state from `core.isOverdue(task)` (default `now` = local clock). The 1500 ms poll tick also calls `refreshDueMarks()`, which compares `dueMarks()` (id, label text and overdue flag of every task with a due) with the last render and redraws the board when it changed, because both depend on the clock. UI strings and layout are not covered here.

---

## Flow

**Agent -> board (MCP add/update/complete).** Agent spawns `node ~/.taskboard/mcp-server.mjs`; `initialize` -> `tools/list` -> `tools/call`. For a mutation: validate arg types -> read `config.json` (per call) -> `mutateFile` (in-process queue -> `mkdir -p` dir -> `mkdir board.lock` with retry -> read+parse board (v0.2.0: legacy runs migrated, parents resolved) -> op -> write `board.json.tmp-xxxxxxxx` + rename -> `rmdir board.lock`) -> reply with the full task. (v0.2.0) An agent that finishes a task calls `complete_task {id, report}` (idempotent for the same report); an agent that imports from a calendar first lists with `source`/`source_prefix` to avoid double registration, then `add_task {source, due}`. Typical agent follows with `notify` once per batch.

**App sees it.** Every 1500 ms the app `stat`s `board.json`; on mtime change it re-reads (lock-free), diffs `JSON.stringify`, highlights/badges tasks whose ids are new, re-renders, and enqueues link-title/favicon resolution for new links (`state != ok`). Link metadata is later written back via `setLinkMeta` under the same lock (no `updatedAt` change, file rewritten).

**Notify handshake.** `notify` -> append to `notifications.json` (keep 50) -> poll every 200 ms up to 4 s. App's `pollNotices` (also 1.5 s) -> undelivered entries -> one combined notice (system notification if inactive+permitted, else toast) -> `markDelivered` under `notifications.lock` -> MCP sees `deliveredAt` -> `通知しました`. If the app is closed, the MCP returns the "次に開いたときに表示します" text and the app shows it at next launch. Race: the app sets `noticeMtime` from a `stat` taken after its own `markDelivered` write; an entry appended between the app's read and its mark-write is included in that mtime and is not re-read until the file changes again (it stays undelivered; the MCP call times out with the "not shown" text).

**Run with agent (app -> T3).** Settings need `childProcess`. "エージェントで実行" opens the run dialog (`ticketPrompt` as default message) -> `runBridge('catalog')` (cached in memory; refreshed on every dialog open) -> `reconcileRun` keeps the selection valid -> "実行" -> `runBridge('start', {...selection, title, message})` -> bridge runs `t3 thread start ... -`, builds `t3code://threads/<env>/<thread>`, runs `open` on it (T3 Code focuses the thread) -> app appends the run (a `run` timeline item) to the task (and moves backlog/todo to in_progress) in one mutation -> toast.

**Settings toggle.** MCP switch writes `config.json` `{"mcp":{"enabled":bool}}`; all MCP tool calls consult it on every call, so it takes effect immediately for running agents.

## Files Read

- `conformance/reference/mcp-server.mjs` (all 1099 lines, v0.2.0); `diff`ed against the v0.1.0 server (374 diff lines, every hunk covered above) and against `~/.taskboard/mcp-server.mjs` (identical, sha256 `dc1e68ef...`) and against the embedded `#mcp-server-source` in `docs/spec/reference/artifact.html` (identical).
- `docs/spec/reference/app.js`: L1-789 (core, diffed against the server's core IIFE: byte-identical, 786 body lines) and the v0.2.0 app parts that call it (grep of every `core.*` call; `runBridge` L1923-1935 identical to v0.1.0; `startRun` L2147 builds the run with `at`). The rest of the app (UI, link resolution, favicons, polling, notices) was read for v0.1.0 and only skimmed for v0.2.0 (the post-core diff is UI: due label/overdue, checklist view, sub-issues, activity timeline, comment composer).
- `conformance/reference/t3-bridge.mjs` (all 258 lines; identical to v0.1.0, `~/.taskboard/t3-bridge.mjs` and `#t3-bridge-source`).
- Not read in depth (other explorers): `docs/spec/reference/style.css`, icon/SVG tables, CSS/UI rendering.

Verification artifacts: the pinned reference server runs unmodified from `conformance/reference/mcp-server.mjs` with `TASKBOARD_FILE` and `HOME` pointing into `conformance/.runs/` scratch dirs (git-ignored); deterministic goldens use `conformance/harness/freeze.cjs` (`new Date()` frozen at 2026-01-01T00:00:00.000Z +1 s per call by default, `FREEZE_BASE`/`FREEZE_STEP_MS` override, seeded LCG `Math.random`; `Date.now()` real) and an explicit `TZ` (`Asia/Tokyo`; `UTC` for the `tz-utc` goldens). Timing-sensitive goldens (`11`, `12`, `24`, `25`, `26`, `30`, `31`) record ASSERTED RANGES, not measured milliseconds. Inherently racy `27-in-process-concurrency` records only order-independent facts. Bridge probes use `T3CODE_HOME`/`HOME` in scratch, `T3_BIN` and a PATH-shadowing fake `open`, and a local fake HTTP endpoint. `~/.taskboard` was never touched.

## Boundaries

- **Hard compatibility surface** (a native app + server must match exactly): the file formats and key orders in 1.2-1.10 (v0.2.0: `timeline` items, `due`, `source`, `parent`); `board.lock`/`notifications.lock` mkdir-lock semantics (names, 50 ms retry, 3 s timeout, 10 s stale); atomic tmp+rename; `config.json` default-enabled semantics; `notifications.json` handshake via `deliveredAt`; the **6** tools' names, descriptions, schemas, annotations, error strings (v0.2.0: +`complete_task`); JSON-RPC behaviors in section 3; the local-time semantics of `overdue`/`due_by` (1.7).
- **Soft/decoration**: `instructions` wording (but keep it identical, agents see it), `version "0.2.0"`, `tmp-xxxx` suffix alphabet, notification id alphabet.
- **Outside the MCP server's scope**: link title/favicon resolution (needs `gh`, curl, Claude connectors — none exist natively; the server only creates `pending` links), T3 interaction (`t3`, `open`, the T3 MCP endpoint), notifications UI, config writes, comments/sub-issues/checklist UI.
- The bridge is already a standalone node script and a clean seam: the native app may keep running `node ~/.taskboard/t3-bridge.mjs catalog|start` unchanged, or reimplement the contract in 6.2-6.4.
- Old artifact app and new native app must not both be running against the same `~/.taskboard` without care: the old app rewrites `mcp-server.mjs`/`t3-bridge.mjs` on launch and both use the same lock protocol (which is safe) and polling.
- **Cross-version hazard (v0.2.0)**: a v0.1.0 server/app that rewrites a v0.2.0 board DROPS `timeline`, `due`, `source` and `parent` (it only knows `runs`; unknown fields vanish on its next write), so a stale `mcp-server.mjs` or an old app build must never run against a board that already holds v0.2.0 data. Conversely a v0.2.0 reader accepts v0.1.0 boards (legacy `runs` are migrated on read and persisted by the next write).
- Node is the runtime for the installed agents' config: `node <path>/mcp-server.mjs` with an absolute node path (`~/.local/bin/node`) in Claude's config. Replacing the server means either leaving a shim at that path or editing both agent configs.

## Non-Obvious Things

1. **App core == MCP core, byte for byte** (786 identical body lines in v0.2.0). Any behavior in `parseBoard`/`mutate*` is simultaneously the app's behavior; one Swift implementation can serve both.
2. **Reads repair but never persist; writes always normalize.** `list_tasks`/`get_task` show a repaired view (drop invalid tasks, dedupe, fix status, tags, links, timeline items, kinds, `due`, `source`, `parent`), while the next mutation rewrites the whole file in normalized form: unknown fields on tasks/links/timeline items/board are dropped, `version` forced to 1, legacy `runs` replaced by `timeline`. Invalid `createdAt` becomes "now" afresh on every read until persisted (unstable output). Even a no-op `complete_task` (nothing changes) rewrites the file.
3. **Corrupt or unreadable-as-JSON `board.json` (incl. empty file or a UTF-8 BOM) is treated as an empty board and the next `add_task` overwrites it** (silent data loss). A directory at that path or other I/O errors surface as `isError` text instead (`EISDIR: ...`).
4. **Validation order is observable** (v0.2.0 order): type checks of all args first (in key order: `add_task` title, description, status, tags, links, due, source; `update_task` id, title, description, status, due, source, tags, add_tags, remove_tags, add_links, remove_links; `complete_task` id, report; `list_tasks` status, due_by, tag, query, source, source_prefix, overdue, then the due_by PARSE), then core checks; for `update_task` "Task not found" precedes patch validation; for `list_tasks` the status membership error precedes tag/query type errors and `due_by` type precedes `tag` type. Failing mutations still take and release the lock but write nothing (atomic: one bad link or a bad `due` aborts the whole patch, including a status change).
5. **Tool errors are `result` + `isError:true`, not JSON-RPC errors**; only unknown tool and non-object `arguments` are -32602 errors, and both are evaluated BEFORE the MCP_OFF gate. The gate (`config.json` `mcp.enabled === false` only) is evaluated on every call (also `complete_task`, before argument validation); corrupt/odd config means ENABLED.
6. **Lengths are UTF-16 code units** (notify 300 limit, `Invalid link` 80-char slice, the `due` error's 80-char slice, `source` 200 limit measured AFTER trim, `noticeBody` cut at 299+`…`, `hostPathLabel` 28/27) except the Slack title (80 Unicode code points). `source_prefix` is a UTF-16 `startsWith` (a lone surrogate prefix matches an emoji; `e` matches `e`+U+0301). Swift `String.count` (grapheme clusters), `hasPrefix` (canonical equivalence) or `unicodeScalars.count` will diverge; use `utf16`. `noticeBody` may split a surrogate pair.
7. **URL handling needs a WHATWG parser** (Foundation `URL` differs on scheme/host case, default ports, bare-host slash, IDN percent rules, backslashes, tabs/newlines, IPv4 forms, `https:host`); `linkKind` and de-duplication depend on the normalized `href`. Also JS `trim` != Foundation trimming (BOM vs ZWSP/NEL; it matters for `due`, `source`, `report`, `body`, titles), JS `toLowerCase` final-sigma != Swift `lowercased()`, `JSON.stringify(...,2)` != `JSONSerialization.prettyPrinted` (which prints `"k" : v` and escapes `/` in JSONEncoder) — write a custom ordered serializer: 2-space indent, `"key": value`, `[]`/`{}` for empties, `/` unescaped, non-ASCII raw, lowercase `\u00xx`, trailing newline for board/notifications, compact for config/favicons.
8. **Readline quirk: U+2028/U+2029 and lone CR split lines.** Clients that `JSON.stringify` a title containing U+2028 get two parse errors and no answer; do not copy this (split only on `\n`), and consider escaping U+2028/2029 in output.
9. **Concurrent requests are processed concurrently; responses are out of order**, even synchronous errors can overtake earlier requests, and ids for simultaneous `add_task`s follow completion order of the per-call config read, not request order (racy: `27` records only the invariants). A native server must (a) not serialize responses, (b) still serialize writes via the file lock.
10. **`notify` is a blocking handshake with the UI** (200 ms poll, 4 s default via `TASKBOARD_NOTIFY_WAIT_MS`, always at least one 200 ms tick, returns at tick >= wait). Without the app the tool returns the "次に開いたときに表示します" string (not an error) and the message stays queued; keep-last-50 includes delivered ones. Foreign fields on notification entries are preserved verbatim.
11. **`list_tasks` summary omits link `kind/state/error`, `createdAt`, `timeline` and `parent` but includes `due`, `source` and the full `description`** (v0.2.0: `runs` is gone from the summary); `counts` always lists all four statuses and reflects the filtered set; sort is `updatedAt` desc with stable ties (file order); the `query` haystack joins fields with `\n` (cross-field matches) and excludes dates/URLs/source/due.
12. **`setLinkMeta` does not bump `updatedAt`; `update_task` always does (even for an empty patch); every mutation rewrites the file** (so even link-meta writes and no-op `complete_task` calls change mtime and trigger the 1.5 s poller in other processes).
13. **Locking has no owner info and a 10 s stale rule**: the stale check + `rmdir` + retry can race (two waiters can both delete a freshly re-created lock). Mkdir must be the plain POSIX non-recursive `mkdir`; `EEXIST` is the contention signal; `ENOENT` on the parent is prevented by a prior `mkdir -p`.
14. **Token/ID details**: `TB-<n>` allows leading zeros and uses a double for the number; `\d` and `\w` are ASCII-only in JS (and `$` does not match before a trailing `\n`); ids never reused; `nextNumber` repair uses `max(declared, floor)` where only integer `>= 1` declared values count (`5.0` counts, `"9"` does not).
15. **The embedded server source is installed by the app on every launch** (compared as text; atomic write) and is what agents run; existing agent configs point at `~/.taskboard/mcp-server.mjs` via node. The old app would overwrite a shim placed at that path.
16. **Bridge details**: `catalog` hits real `t3 auth session issue` each call (and always revokes); `orchestrator_capabilities` returns only the SHORT model list; `ultracode`/`fastMode` options have no `default` in T3's data so the bridge defaults them to `values[0]` (false); `start` passes the message via stdin (`-`), the URL is `t3code://threads/<enc env>/<enc thread>` and is opened with the macOS `open` command; the stored run `projectId` comes from the CLI's output, not the request.
17. **`reconcileRun` always yields a complete, valid selection** (falls back to the first project/provider/model/option default) and the saved selection survives catalog changes; a provider with zero models would throw (filtered upstream).
18. **`Date.parse` is load-bearing in v0.2.0 (needs real parsed values, not text)**: `byTime = Date.parse(a.at) - Date.parse(b.at)` orders the timeline by NUMERIC instants, so `2026-01-10T09:00:00+09:00` ties with `2026-01-10T00:00:00.000Z` and a sort that compares strings (or a port that only understands `Z`-suffixed ISO) orders items differently. Stored strings are kept verbatim when V8 can parse them (date-only, zone-less ISO, `Jan 1, 2026`, numbers like `0`). Zone-less strings use the LOCAL zone, date-only ISO uses UTC, so even the timeline order of hand-edited items depends on `TZ` (`43-*`). A Swift port needs an ISO-8601 parser with offsets and fractions plus an explicit decision about V8-only formats; `list_tasks` still sorts `updatedAt` as TEXT (`localeCompare`).
19. **Local time is baked into `overdue`/`due_by` semantics**: `localStamp()` is the current LOCAL wall clock truncated to the minute (`YYYY-MM-DDTHH:MM`), `due` values are zone-less wall-clock text, and the comparison is plain string order. The same board has different overdue sets under `Asia/Tokyo` and `UTC` (`39-*`). `overdue` is strict (`<`): a task due `T09:30` is not overdue during 09:30; a bare date turns overdue at 00:00 next day (`dueEnd` = `T23:59`); done tasks never are. `due_by` is inclusive and also matches done tasks; tasks without due never match. Use the system zone (`TimeZone.current`) and the Gregorian calendar; do not store or convert `due` to an instant.
20. **`moveToStatus` is the only writer of `completed`/`reopened`, and only on a status CHANGE**: `update_task {status:'done'}` records `completed` with `report ""`; `add_task {status:'done'}` records nothing; moves among backlog/todo/in_progress are silent; `done -> done` adds nothing. `complete_task` finds the LAST status item with `findLastIndex` (Node >= 18) over the sorted timeline and compares reports after trim: same report or no report => no-op, empty-report completion => the report is attached in place (original `at` kept), `reopened`-last or no status item => a new `completed` item. A different report on a completed task is an error, never an overwrite. A no-op returns the same task but still rewrites the file.
21. **New items are inserted by time, not appended**: `appendItem` re-sorts with the stable numeric sort, so a new `completed` lands BEFORE a hand-edited comment dated in the future and AFTER existing items that share its instant; with a frozen/equal clock all items tie and stay in recorded order (`34-complete-task-equal-timestamps`, `35-update-task-status-equal-timestamps`).
22. **`due`/`source` clearing is asymmetric**: `update_task due:""` and `due:null` clear, a blank `due:"  "` is an error; `source:""`, `"  "` and `null` all clear. `list_tasks due_by:""` is "no filter" while `"  "` is an error whose text says `due must be ...` (not `due_by`). Stored `source` longer than 200 after trim is DROPPED to null on read (not truncated); stored invalid `due` becomes null; `source` is not unique and `parent` cannot be set through MCP.
23. **Parents are validated on every read** (`resolveParents`): unknown/non-string/dropped-task parents and anything on or leading into a loop become null (valid chains of any depth survive); `deleteTask` detaches children without touching their `updatedAt`; `subIssues` is a plain `parent === id` filter (`null` yields the roots); `updateTask` cannot change `parent`.
24. **Legacy `runs` migration**: boards written by v0.1.0 are readable (runs become `run` items, `startedAt` -> `at`, kind forced, dedupe by threadId with `timeline` items first) and are converted on the next write of any task; `list_tasks` no longer reports runs at all, so an agent cannot see them except via `get_task`.
25. **JS regex facts the checklist code relies on**: `.` does not match U+2028/U+2029 (so a fence line containing one is not a fence), `\s` includes NBSP/BOM/U+2028, `\d` is ASCII, `$` is end-of-input only, a task needs whitespace or end of line after `]`; `String(report)` coercion for non-MCP callers (`5` => `"5"`, `[a,b]` => `"a,b"`, `{}` => `"[object Object]"`).

## Open Questions

1. **Drop-in mechanics**: replace `~/.taskboard/mcp-server.mjs` with a node shim that spawns the native binary (keeps `claude`/`codex` configs valid, but still requires node at that path), or rewrite `~/.claude.json` and `~/.codex/config.toml` to execute the native binary directly (breaks if the user has other machines/profiles)? Also decide what happens when the old artifact app is launched (it rewrites the file).
2. **Link title resolution without Claude connectors**: Notion and Slack titles come from `window.claude.use('mcp')` connectors (`Notion`/`notion-fetch`, `Slack`/`slack_read_thread`). A native app has no such capability; options are separate API tokens, shelling out to an authenticated CLI, or leaving those links `pending/error` (`no_mcp`). GitHub (`gh api`) and web (`curl`) resolution port directly.
3. **Notification delivery race** (see Flow) and whether a native app should fix it (track seen ids) — a divergent but strictly better behavior.
4. **Readline U+2028/2029 and CR splitting**: replicate the bug for byte-for-byte parity or fix it? (Recommendation: fix; no agent depends on it.)
5. **Legacy date acceptance (now more important)**: timeline order uses numeric `Date.parse` values, so a port must at least parse ISO-8601 with offsets/fractions/`Z` and zone-less local time. Implement a V8-compatible `Date.parse` (large: `Jan 1, 2026`, `2026/01/01`, bare numbers, RFC 2822) or ISO-8601 only? Real data is always `toISOString()`; only hand-edited files differ.
6. **Exact URL conformance level**: adopt a vetted WHATWG URL implementation (e.g. a Swift package) and pin its percent-encode sets against Node's output using `urls.mjs`/`49-url-normalization-matrix.txt`; the reference output depends on the Node/ada version (the installed node here is v26.8.1).
7. **Out-of-order response and concurrency parity** are not specified by MCP; confirm the conformance suite matches responses by `id` (the reference returns replies out of order).
8. Whether the native app should keep writing/reading `favicons.json` in the same format (compact, no trailing newline, PNG data URLs) or move favicon caching elsewhere (it is app-private; MCP does not use it).
9. Whether keeping `t3-bridge.mjs` (node) as the T3 integration is acceptable or the bridge must be reimplemented natively (contract is in section 6; `t3 auth session issue/revoke` + the HTTP MCP calls + `t3 thread start ... -` + `open`).
10. `TASKBOARD_NOTIFY_WAIT_MS` and `TASKBOARD_FILE` are the only env knobs; are there other agents (besides Claude Code / Codex) that set them? Not discoverable from the repo; the registrations can omit environment overrides. (v0.2.0: `TZ` is now an implicit third knob, it changes `overdue`/`due_by` results. Do the agent configs ever set it? They set `env: {}`, so the zone is the one the agent process inherits.)
11. **Local-zone source for `overdue`/`due_by`**: the reference reads the Node process zone. In a native server should it be `TimeZone.current` at each call (follows DST/zone changes while the process runs; Node caches TZ at start unless `process.env.TZ` is reassigned) or fixed at launch? The goldens only pin `Asia/Tokyo`, `UTC` (and probe `America/Los_Angeles`, `Asia/Kolkata` for `localStamp`).
12. **Should `add_task {status:"done"}` record a `completed` item?** The reference does not (only status CHANGES do), so such a task behaves like a hand-edited done task for `complete_task` (no-op without a report, new item with one). Port as is, or normalize?
13. **No-op `complete_task` rewrites the file** (mtime bump wakes other pollers) and persists whole-board normalization; keep for parity or skip the write when nothing changed? Same for `update_task` with an empty patch.
14. **`list_tasks` no longer exposes runs/timeline/parent**; an agent that wants a completion report or sub-issues must call `get_task` per task. Intended? (v0.1.0 exposed `runs` in the summary.) Also `parent` has no MCP write path.
15. **`due` year range and calendar**: the reference accepts `0000`-`9999` (proleptic Gregorian, year 0 is a leap year) and compares as text; is a narrower range (e.g. 1900-2999) acceptable for the port?
16. **Cross-version safety**: should the native server refuse to run against a board it cannot fully represent, or keep the reference behavior (silently drop unknown fields on write)?

---

## Fixture index (`conformance/goldens/`)

299 files: 78 stdio scenarios x 3 files (`.in.jsonl`, `.out.jsonl`, `.transcript.txt`), 58 `<name>.seed/<file>` files (the scratch dir BEFORE the run, flat bytes, one `.seed/` directory per seeded scenario; directories such as `board.lock/` are only named in the transcript header), 6 standalone probe files (`30`, `31`, `40` x2, `49`, `50`) and `MANIFEST.sha256`. Regenerate everything with `node conformance/harness/refresh.mjs` (twice in a row gives byte-identical files; `--check` diffs a fresh run against the committed files). Each stdio scenario has `<name>.transcript.txt` (readable: `>>>` stdin lines, `<<<` stdout lines in arrival order, scratch-dir file states afterward), `<name>.in.jsonl` (raw stdin) and `<name>.out.jsonl` (raw stdout); a seeded scenario also has `<name>.seed/<file>` = the scratch dir BEFORE the run (flat bytes; the transcript header line `# seed ...` names it and any seed directories), so the goldens can be replayed without the harness. The scratch path is replaced by `<DIR>` (it appears in `initialize.instructions` and lock errors), notification ids lose their time part (`n-<NOW36>-...`). The transcript header records the pinned `TZ` and clock. `{"marker":...}` lines in `11`/`12`/`24`/`25`/`26` (and the case labels in `36`/`37`) are harness annotations written as stdin lines the server ignores; timing markers record an ASSERTED RANGE (`elapsed_ms in [lo, hi]: yes`), never a measured number. Scenarios marked "(v0.2.0)" are new or changed.

| # | file prefix | covers |
|---|---|---|
| 01 | `01-initialize-and-protocol` | initialize negotiation (all 3 versions, unknown, non-string, missing/null/string params), **`serverInfo.version` 0.2.0 and the v0.2.0 `instructions` string in every initialize response** (v0.2.0), `notifications/initialized` with/without id, ping, id types, Method not found, Object.prototype quirks, full `tools/list` with the 6 tools (id 20) (v0.2.0) |
| 02 | `02-malformed-input` | -32700/-32600/no-reply matrix, blank lines, CR, spaces, BOM, two objects on a line |
| 03 | `03-tools-call-envelope-errors` | unknown tool, bad params/arguments (-32602), get_task type errors |
| 04 | `04-list-tasks-empty-and-validation` | empty board, status/tag/query validation order |
| 05 | `05-add-task-validation-order` | 27 add_task error/ordering cases (no file created) |
| 06 | `06-add-task-success-normalization` | defaults, tag dedupe, URL zoo, link kinds, board.json bytes (v0.2.0 task shape: `timeline`, `due`, `source`, `parent`); the U+2028/2029 title is sent JSON-escaped so it is answered |
| 07 | `07-list-tasks-filters-sort` | filters, counts, sort ties, cross-field query on the v0.1.0 board; summary without `runs` (v0.2.0) |
| 08 | `08-get-task` | full task incl. error link and the legacy run migrated into `timeline` (v0.2.0) |
| 09 | `09-update-task` | 30 update cases (order, atomicity, link/tag ops; `add_run` ignored) |
| 10 | `10-notify-validation` | notify validation, UTF-16 length semantics |
| 11 | `11-notify-undelivered` | not-shown string (asserted latency range) |
| 12 | `12-notify-delivered-by-app` | `通知しました` via simulated app |
| 13 | `13-notify-keep-50` | keep-last-50 |
| 14 | `14-notifications-file-repair` | foreign fields preserved, junk dropped |
| 15 | `15-notifications-corrupt-file` | corrupt file overwritten |
| 16 | `16-notify-does-not-block-other-requests` | out-of-order responses while notify waits (follow-ups awaited one by one so the content is deterministic) |
| 17 | `17-mcp-off-gate` | MCP_OFF per call, toggled live, ordering vs -32602; also `complete_task`, `update_task due:bad`, `list_tasks overdue:"yes"` hit the gate first (v0.2.0) |
| 18 | `18-config-variant-00..10-*` | config.json variants (only literal false disables; directory => EISDIR) |
| 19 | `19-board-repair-on-read` | parseBoard repair rules via read tools; legacy `runs` of TB-21 appear as `timeline` run items |
| 20 | `20-board-repair-persisted-by-add` | normalized rewrite on next mutation (v0.2.0 shape) |
| 22 | `22-next-number-*` | nextNumber floor/declared rules (10 cases) |
| 23 | `23-board-unreadable-*`, `23-board-is-directory` | corrupt/empty/array/BOM boards, EISDIR |
| 24 | `24-lock-timeout` | 3 s lock timeout message (asserted range) |
| 25 | `25-lock-stale-recovered` | stale lock removal |
| 26 | `26-lock-released-by-other-process-midwait` | waiting then success |
| 27 | `27-in-process-concurrency` | 15 parallel add_task (real clock); CANONICAL form only: ids TB-1..15 all present, no loss (which title got which id is racy) |
| 28 | `28-u2028-splits-lines` | readline U+2028/2029 split quirk |
| 29 | `29-stdin-eof-inflight` | EOF with in-flight notify |
| 30 | `30-three-process-contention.txt` | 3 processes x 12 adds on one file (asserted elapsed bound) |
| 31 | `31-notify-timing.txt` | `TASKBOARD_NOTIFY_WAIT_MS` parsing and poll latency (asserted ranges) |
| 32 | `32-framing-and-id-echo` | CR framing, id echo roundtrip, duplicate keys |
| 33 | `33-unicode-roundtrip-in-results` | JSON string escaping rules of output |
| 34 | `34-complete-task-matrix`, `34-complete-task-equal-timestamps`, `34-complete-task-validation` | (v0.2.0) `complete_task`: not done -> done with/without report, repeats, attach later, different-report error, reopened-then-completed, hand-edited states (done with no status item, last status item reopened, comment/run after the completed item), `add_task status:done` then complete; equal-timestamp clock (step 0); argument validation order |
| 35 | `35-update-task-status-timeline`, `35-update-task-status-equal-timestamps` | (v0.2.0) status changes via `update_task` => `completed("")`/`reopened` items, silent moves, same-status no-op, sort among future-dated items, atomic abort |
| 36 | `36-due-add-task`, `36-due-update-task` | (v0.2.0) `due`: T vs space, seconds dropped, trimming (incl. BOM/NBSP), leap years (2024/2000/0000 ok, 1900/2100/2026 not), calendar/time bounds, `""` => none, blank error, type errors, null clears, keep when omitted, atomicity, validation order |
| 37 | `37-source-add-task`, `37-source-update-task` | (v0.2.0) `source`: trim, 200 UTF-16 units after trim (ASCII, emoji, `e`+U+0301), `""`/blank/null clear, not unique, type errors, order vs due/links/tags, atomicity; ignored `parent` arg |
| 38 | `38-list-tasks-source-filters` | (v0.2.0) `source`/`source_prefix` exact/prefix, case, whitespace, empty = no filter, lone-surrogate and combining-mark prefixes, AND with status/tag/query, type errors |
| 39 | `39-list-tasks-overdue-due-by-tz-asia-tokyo`, `39-list-tasks-overdue-due-by-tz-utc` | (v0.2.0) `overdue`/`due_by` on an 11-task board with a frozen clock that never moves (2026-01-15T16:30:45Z); boundary minutes, bare dates, done tasks, due_by parsing/validation, combinations, effect of `complete_task`/`update_task due`; SAME board and requests under two TZ values |
| 40 | `40-core-probe.txt`, `40-core-probe-localtime.txt` | Date.parse matrix, tags, ticketPrompt, reconcileRun, github/slack targets, shellQuote, labels, notion/slack titles, setLinkMeta, notices, config; (v0.2.0) parseDue/parseSource matrices, localStamp/dueEnd/isOverdue, new filters with explicit `now`, updateTask status matrix (16 transitions), completeTask (~40 cases incl. non-string reports), addComment, subIssues, deleteTask, addTask parent/due/source order, descriptionLines/checklistProgress/toggleChecklistItem (fences, indent, CRLF, U+2028, numbered lists), resolveParents; the `localtime` file runs `localStamp`, default-`now` overdue and `Date.parse` of zone-less strings under Asia/Tokyo, UTC, America/Los_Angeles (DST gap/overlap), Asia/Kolkata |
| 41 | `41-legacy-runs-migration-on-read` | (v0.2.0) legacy `runs` (`startedAt`) merged into `timeline` on read: dedupe, ties, bogus kinds, `at` vs `startedAt`, non-array fields |
| 42 | `42-legacy-runs-migration-persisted-by-write`, `42-legacy-runs-migration-persisted-by-complete-task` | (v0.2.0) the next mutation rewrites the whole board in v0.2.0 form (`runs` gone) |
| 43 | `43-timeline-repair-on-read-tz-asia-tokyo`, `43-timeline-repair-on-read-tz-utc` | (v0.2.0) per-kind timeline repair, dedupe, same-instant spellings keep order, zone-less `at` ordering depends on TZ |
| 44 | `44-resolve-parents-on-read`, `44-resolve-parents-persisted-by-write` | (v0.2.0) `resolveParents`: missing/non-string/self/2-cycle/3-cycle/leads-into-cycle/deep valid chain/dup ids/dropped parent |
| 45 | `45-list-tasks-summary-projection`, `45-list-tasks-summary-of-legacy-board` | (v0.2.0) summary keys (no `runs`/`timeline`/`parent`, with `due`/`source`) vs `get_task` |
| 46 | `46-validation-order-v2-args` | (v0.2.0) order of argument checks for list_tasks / add_task / update_task / complete_task with the new arguments |
| 47 | `47-stored-v2-fields-repair-on-read` | (v0.2.0) stored `due` re-canonicalized or nulled, stored `source` trimmed/dropped (>200), unknown fields dropped, persisted by add |
| 48 | `48-default-board-path-from-home` | (v0.2.0) `TASKBOARD_FILE` unset: `<HOME>/.taskboard/board.json` (HOME = scratch) and the `instructions` path |
| 49 | `49-url-normalization-matrix.txt` | `normalizeUrl`/`linkKind` over 80 URLs (depends on Node's WHATWG implementation) |
| 50 | `50-t3-bridge-probes.txt` | bridge catalog/start success and every error path (fake T3); bridge unchanged since v0.1.0 |
| - | `MANIFEST.sha256` | sha256 of every other file in the directory (regenerated with the files) |
