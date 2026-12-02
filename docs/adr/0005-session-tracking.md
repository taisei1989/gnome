# ADR 0005: T3 Code sessions keep their Gnome ticket up to date

Status: accepted (2026-12-02)

## Context

The owner starts most work as a T3 Code thread, run by Claude Code, Codex or Antigravity (`agy`). The board should
follow that work without anyone typing: a thread that starts a piece of work is tied to the ticket it belongs to (or
a new one), the ticket moves to In Progress, the pull request the thread opens is added to the ticket's links and moves
it to In Review, and the merge completes it.

Constraints:

- **The real work must never wait on the board.** A hook runs inside the agent's turn. It must return in milliseconds,
  print nothing that an agent reads as context, never exit non-zero, and never block on the board lock, `gh` or a model.
- **No context pollution.** The agent in the thread is not asked to do bookkeeping; it does not even know the hook exists.
- **Only T3 Code sessions.** The hook is installed user-wide (each agent's own hook file), so it runs in every
  session of that agent and must do nothing outside T3 Code.
- **Three agents, three hook dialects** (checked 2026-12-02 against Claude Code 2.1.334, Codex CLI 0.173.0, `agy` 1.5.21):

  | | Claude Code | Codex | Antigravity |
  |---|---|---|---|
  | File | `<config dir>/settings.json` (`~/.claude`, `$CLAUDE_CONFIG_DIR`, e.g. `~/.claude_personal`) | `<CODEX_HOME>/hooks.json` (`~/.codex`, or a T3 instance's own home, e.g. `~/.codex-t3/personal-standalone`) | `<profile>/config/hooks.json` (`~/.gemini`, or each private profile `~/.t3/userdata/providers/antigravity/<hash>`) |
  | Shape | `hooks.<Event>[] = {matcher?, hooks:[{type:"command", command, timeout, async?}]}` | same as Claude Code | `{"<definition name>": {"<Event>": [...]}}`; tool events `{matcher, hooks:[...]}`, the others take handlers directly; no `async` |
  | Session start | `SessionStart` | `SessionStart` | `SessionStart` |
  | Prompt | `UserPromptSubmit` (`prompt`) | `UserPromptSubmit` (`prompt`) | `PreInvocation` (fires per model call; `lastUserInput`, de-duplicated) |
  | After a tool | `PostToolUse` (`tool_name`, `tool_input`, `tool_response`) | `PostToolUse` (same; shell is `Bash`, MCP is `mcp__<server>__<tool>`) | `PostToolUse` (`toolCall {name,args}`, no result) |
  | Turn end | `Stop` | `Stop` (stdout must be JSON or empty) | `Stop` |
  | Session end | `SessionEnd` | none | none |
  | Payload keys | snake_case, `session_id`, `cwd` | snake_case, `session_id`, `cwd` | camelCase, `conversationId`, `cwd` |
  | Our handlers | `timeout` 5, `async: true` | `timeout` 5, `async: true` | `timeout` 5, no async |
  | Notes | | Non-managed hooks run only after the owner trusts them once in `/hooks` (hash-pinned), per `CODEX_HOME` | `settings.json` hooks are NOT loaded |

  Which profiles T3 Code actually runs is in its own settings (`~/.t3/userdata/settings.json`, `providerInstances`: each
  instance has a `driver`, `enabled` and an optional `config.homePath`), not in the agents' default homes: a Codex
  instance with `homePath: ~/.codex-t3/personal-standalone` never reads `~/.codex/hooks.json`. The installer therefore
  targets the ENABLED instances of those settings (plus the private Antigravity profile directories T3 keeps under
  `~/.t3/userdata/providers/antigravity/`) and, as before, whatever the agents' default homes hold.

## Decision

### 1. One verb, a fast front and a detached worker

Every agent runs the same command, `~/.taskboard/bin/gnome-mcp session-hook <event> --agent <claude|codex|antigravity>`
(`<event>`: `session-start`, `prompt`, `tool`, `stop`, `session-end`), with a trailing `--t3` in a profile only T3 Code
uses (below). The stable symlink keeps working across app updates (ADR 0003). The agent never waits for it: Claude Code
and Codex run it `async` (with a timeout of 5 s), and the front itself is bounded.

The front (`session-hook`) has a short synchronous path:

1. Exits 0 at once, printing nothing, when `GNOME_SESSION_HOOK=off`, when the session is not a T3 Code session, or on
   any error (logged). It never traps: payload numbers and counters are converted and incremented without overflow
   traps.
2. Reads at most 1 MiB with a 300 ms monotonic deadline, writes an event to the private spool and starts
   `session-hook --ingest` detached. The ingest normalizes the payload and merges it under the record lock.
3. The ingest starts the worker for a pending prompt or PR check. A sweep retries abandoned spool files.

A T3 Code session is, in order:

1. one with `T3CODE_THREAD_ID` in the environment (T3 Code sets it for its providers): the record key is
   `t3:<thread id>`. Keying by the T3 thread means a provider restart or resume (a new agent session id) continues the
   same record;
2. one run by a hook installed with `--t3`: the profile (a Codex home, an Antigravity profile) is one only T3 Code uses,
   so every session in it is T3's even without the environment variable or a worktree `cwd`. The key is
   `<agent>:<session id>` (Codex `session_id`, Antigravity `conversationId`). Without a session id there is no key and
   the hook does nothing;
3. as a fallback for a provider that passes neither, a `cwd` under `~/.t3/worktrees/`, keyed `<agent>:<session id>`.

The worker (`session-hook --worker <key>`) does everything slow, serialized per record, and writes the board only
through `TaskboardStore.apply(BoardCommand)` (R1). Every lock is `flock(2)` on a file beside the record
(`<key>.lock` for ingest and record updates, `<key>.worker.lock` for the worker, `sweep.lock`, `runs.lock`): the
kernel drops a dead holder's lock, so there is no staleness to guess at and a live holder's lock is never stolen.
A second worker for the same record sets the record's dirty flag FIRST, then tries the worker lock once more; the
running worker re-reads the flag while it still holds the lock, and once more after releasing it, so a hook that lands
between the last look and the release is never lost. What a worker has to do is not inferred from the hook that woke it
but persisted in the record as request kinds (`classify`, `probeBranch`, `recheckByURL`) with a sequence number: an
answer clears only the requests it actually answered, so a request made while a probe was in flight survives it.
Before the first classification of a thread that has a thread id, the (detached) worker waits once, 8 s, and reads the
board again: Gnome's Run dialog starts the thread and records the `run` on the board a moment later, and that run (rule 2
below) wins over a model call.

### 2. Deciding the ticket

In order, first match wins:

1. The record is already linked.
2. A task's timeline has a `run` with this `threadId` (the thread was started from Gnome's Run dialog).
3. A first-line `[Gnome TB-<n>]` marker identifies the ticket sent by the Run dialog, including when only the provider session ID is available. Otherwise the prompt or the branch name contains exactly one `TB-<n>` that names an open task.
4. A classifier: a one-shot model call (default `claude -p` with a small model, hooks disabled, no MCP servers, no
   tools, 90 s timeout) given the prompt (first 4000 characters), the repository and branch, and the open tasks (id,
   status, title, tags, the start of the description; newest first, at most 200). It answers one JSON object:
   `{"action":"link","id":"TB-n"}`, `{"action":"create","title":…,"description":…}` or
   `{"action":"skip","reason":…}`. A `link` to an unknown or closed task, or unparsable output, counts as a failure.
   The classifier argv is configurable (`<board dir>/sessions/config.json`), so `codex exec` or `agy -p` can replace it.

`skip` (a question, not a piece of work) and failures are retried on the next prompt, up to three prompts per record;
after that the record is left unlinked. Nothing is created on failure: no ticket is better than a noise ticket.
`gnome-mcp session-hook link TB-n` / `unlink` / `ignore`, run inside the thread (by the owner or the agent when asked),
override the decision; `gnome-mcp session-hook status` lists the records.

A created task gets `status: in_progress`, `source: t3-session:<thread id>` (so a retried worker never creates it
twice: it looks the source up first) and a description that quotes the prompt and names the repository and branch.

### 3. Status follows observed edges, never polls a level

The worker acts on CHANGES it observes, recorded in the session record, so an owner who moves a ticket by hand is not
fought on every turn:

| Observation (new since the last one recorded) | Board change |
|---|---|
| Linked to an existing task in `backlog` / `todo` | `in_progress`; one comment naming the agent, branch and prompt |
| Linked to a task in another open status | the comment only |
| A PR for the session appears (found as described below; on `stop`, throttled to once per 2 minutes, or at once after a tool call that mentions a pull request) | `addLinks [url]`; a non-draft PR moves `backlog`/`todo`/`in_progress` to `in_review` |
| The PR becomes ready (draft -> open) | `in_review` from `backlog`/`todo`/`in_progress` |
| The PR is merged, and every PR tracked for the same task (in this record or any other) is merged too | `completeTask` with a report (`PR #n merged: <url>` and its title) |
| The PR is closed unmerged, the task is `in_review`, and no other tracked PR is open | `in_progress` |

**Finding the pull request** does not wait for the agent's next turn. Three sources, all probed by the worker:

- a GitHub pull request URL in a tool call's input or output (`gh pr create` prints it) is kept in the record as a
  candidate and probed by URL (`gh pr view <url> --json …`); a tool call that lists many pull requests (more than three
  URLs) names none. A candidate is adopted only when it is in the record's repository, comes from the record's branch
  (both head repository and non-default branch must match) and, if it is already merged or closed, was opened during the session (a reused branch name or
  an unrelated URL in a tool's output does not adopt somebody else's pull request);
- the record keeps its repository (`gh repo view --json nameWithOwner` in `cwd`, or the git remote) and branch, and the
  branch is probed with `gh pr list --repo <owner/repo> --head <branch> --state all --json … --limit 5` (not `gh pr view`,
  which answers for whatever checkout `cwd` happens to be);
- the sweep also probes, by repository and branch, every linked record that has no pull request yet and was active in the
  last 14 days, so a pull request the agent opened in its last turn is found even when no hook fires again.

**Two pull requests of one task merging at the same time**: when a worker observes a merge and another pull request of
the same task is recorded open or draft (here or in another record), it re-probes those by URL first. The planner
completes the task when every tracked pull request is merged (or closed with at least one merged); a lost race on
`completeTask` (`alreadyCompleted`) is not an error.

A closed task (`done`, `canceled`, `duplicate`) is never moved. A merge that happens after the session is over is found
by the sweep: every `session-start` (and `stop`, at most every 10 minutes across all sessions) spawns
`session-hook --sweep`, which checks the open PRs of every record by URL. The login LaunchAgent installed by
`scripts/session-tracking.sh install` also runs this sweep every 15 minutes. Records are pruned after 30 days without
activity, under the record's lock, and never while a pull request of theirs is open or draft.

### 4. Where it lives

- `packages/GnomeSessions` (new; `TaskboardStore`, `TaskboardCore`, `JSCompat`; Foundation, Darwin): payload
  normalization, the session record store, the pure planner (record + board + observation -> `[BoardCommand]` + record
  update), the classifier and `gh` probes (explicit argv and environment, a timeout, no shell), the detached spawn,
  the log and the automation report.
- `MCPCommand`: the `session-hook` verb (front, `--worker`, `--sweep`, `link`, `unlink`, `ignore`, `status`).
- `GnomeInstall`: `gnome-mcp hooks install|uninstall|status [--agent …] [--dry-run]`, which writes the hook files.
  Our entries are recognized only by their exact command shape, `<binary> session-hook <event> --agent <agent> [--t3]`
  (`<binary>`: `gnome-mcp` or a path ending in `/gnome-mcp`, quoted or not); a command that merely mentions it is not
  ours. Every other entry is kept, a byte backup goes to `~/.taskboard/bin/backups/<ISO>/` first, the new bytes are
  staged, the file is read once more immediately before the rename (a write by another process in between aborts the
  install without writing), the file is re-read afterwards and every other entry is checked unchanged (N1), and a second
  run is `unchanged` (N2). `--agent`: `claude`, `claude:<dir>`, `codex`, `codex:<home>`, `antigravity`,
  `antigravity:<dir>`, `all` (every discovered one: the enabled provider instances of T3's settings, the private
  Antigravity profiles, and the default homes that exist; two names for one directory are one target; a T3 profile whose
  directory does not exist yet is left out). A `codex:` / `antigravity:` directory is a profile only T3 Code uses, so its
  commands end in `--t3`; the shared defaults (`~/.codex`, `~/.gemini`) and every Claude Code profile do not.
  Antigravity's definition is `gnome-session-tracking`, ours entirely: it is replaced as a unit and deleted by `uninstall`,
  one that holds anything that is not ours is refused untouched, and the first release's `gnome` definition is migrated
  (deleted) only while it is entirely ours. Like `register`, it is for the human (R6).

On disk, next to the board (the dev board when `TASKBOARD_FILE` is set):

```
<board dir>/sessions/<key>.json        one record per thread (atomic write; <key>.lock is its flock(2) lock)
<board dir>/sessions/config.json       optional: {"enabled": true, "classifier": ["claude", "-p", ...]}
<board dir>/sessions/hook.log          one line per decision or failure (rotated at 1 MiB)
<board dir>/sessions/runs-v1.jsonl     run records (docs/AUTOMATIONS.md), one per board change
<board dir>/automations/t3-sessions.json   the manifest that makes it visible in Settings > 定期実行
```

None of this is part of the frozen `taskboard` contract (R4): no MCP tool reads or writes it.

The board changes show up on each card as ordinary timeline rows (comments, links, completion report) and, through the
automation manifest, in the 定期実行 tab and as "T3 セッション連携" touch rows on the card. No app change is needed.

## Consequences

- One small model call per new T3 thread (none when the thread came from Gnome's Run dialog or names a `TB-n`).
- Codex runs the hooks only after the owner trusts them once in `/hooks`, separately for every `CODEX_HOME`
  (`CODEX_HOME=<T3 codex home> codex`, then `/hooks`), and again after the entries change.
- Antigravity has no prompt event; `PreInvocation` fires per model call, so the front de-duplicates on the prompt text.
- A provider that passes no `T3CODE_THREAD_ID`, is not run from a hook installed with `--t3` and does not run in a T3
  worktree is not tracked; `hook.log` says so.
- The recursion guard matters: the classifier runs with `GNOME_SESSION_HOOK=off`, without `T3CODE_THREAD_ID`, and
  with its own hooks disabled.

## Review (2026-12-02)

An external review of the first implementation found nine problems; all are fixed. In priority order:

1. The installer wrote only into the agents' default homes, which T3 Code does not necessarily use: it now reads T3's
   settings (enabled provider instances with a `homePath`, plus the private Antigravity profile directories) and installs
   there too (`codex:<home>`, `antigravity:<dir>`, `--agent all`). A missing or broken settings file means plain discovery.
2. A Codex home or Antigravity profile only T3 Code uses gets `--t3`: its sessions are T3's without the thread
   environment or a worktree `cwd` (key `<agent>:<session id>`).
3. The hooks never block the agent's turn: `async: true` on every Claude Code and Codex handler (the timeout stays),
   Codex `SessionEnd` omitted (it can run synchronously), the front's stdin deadline is 300 ms on a monotonic clock, and no payload number or
   counter can trap it.
4. Locks are `flock(2)` instead of mkdir locks with a guessed staleness; the dirty flag is set before the second lock
   attempt and looked at again while holding the lock and after the release; request kinds are persisted with a sequence
   number; pruning takes the record's lock and spares open pull requests and anything touched in the last 30 days.
5. The pull request is found without the next turn: URLs in tool payloads, repository + branch with `gh pr list --repo
   --head`, and the sweep's discovery for linked records without one.
6. Two pull requests of one task merging at the same time complete the task (sibling re-probe, planner rule).
7. The Run dialog race: one 8 s wait and a second look at the board before the classifier runs.
8. Our entries are recognized only by their exact command shape; the Antigravity definition is `gnome-session-tracking`
   (a same-named definition that is not entirely ours is refused untouched; the old `gnome` one is migrated only while
   entirely ours); the file is read again just before the rename and a changed file aborts the write.
9. `runs-v1.jsonl` is cut back to its last 2000 lines past 1 MiB; the worker builds the per-task pull request index once
   per pass or sweep instead of re-reading every record per lookup.

Not verified, and therefore left to the owner to check after `gnome-mcp hooks install`:

- Whether T3 Code's private Antigravity profile (`~/.t3/userdata/providers/antigravity/<hash>`) loads
  `config/hooks.json` from its own directory the way `~/.gemini/config/hooks.json` is loaded. The file is written where
  `agy` would look; whether T3's `agy` honours it was not observable without running it against the live profile.
- Whether the Codex instance really needs the one-time trust per home: it is documented for `~/.codex`; the notice
  `hooks install` prints names `CODEX_HOME=<home> codex` and `/hooks` for each T3 home.
- The `driver` and `config.homePath` spellings of T3's `providerInstances` are taken from the owner's own settings file;
  an instance that spells them differently is simply not found (plain discovery still applies), and `hooks status` shows
  every target that was found.
