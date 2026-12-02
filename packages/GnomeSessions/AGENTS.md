# GnomeSessions

T3 Code sessions keep their Gnome ticket up to date ([ADR 0005](../../docs/adr/0005-session-tracking.md)): hook payload
normalization for Claude Code, Codex and Antigravity, the per-thread session record beside the board, the pure planner
(record + board + observation -> board commands + record update), the classifier / `gh` / git probes, the detached worker
spawn, the hook log and the automation report. Depends on `TaskboardStore`, `TaskboardCore`, `JSCompat`; linked by
`MCPCommand` (the `session-hook` verb, `apps/mcp/Sources/MCPCommand/SessionVerbs.swift`). The hook files of the agents are
written by `GnomeInstall` (`gnome-mcp hooks`), not here.
Root rules ([AGENTS.md](../../AGENTS.md)) apply; these add to them.

- **G1** The front (`SessionFront`, `session-hook <event>`) runs inside the agent's turn and never waits: it spools the event without a
  record or board lock; it runs no `gh`, no git and no model; its stdin deadline is 300 ms on a
  monotonic clock; it never traps (no `Int(someDouble)`, no `+=` on a counter that came from a file or a payload: use
  `Int(exactly:)` and `&+=`); it prints NOTHING and exits 0 on every path (a failure is a `hook.log` line); a tool call
  that mentions no pull request returns before any file is touched; `GNOME_SESSION_HOOK=off`, `"enabled": false` and a
  session outside T3 Code do nothing at all. A session is T3's by `T3CODE_THREAD_ID`, by `--t3` (the hook of a profile only
  T3 Code uses; key `<agent>:<session id>`) or by a `cwd` under `~/.t3/worktrees/`. Everything slow is the worker's.
  **[test]** (`FrontTests`, `SessionVerbTests`, `PayloadTests`)
- **G10** Locks are `FileLock` (`flock(2)` on `<key>.lock`, `<key>.worker.lock`, `sweep.lock`, `runs.lock`): never a mkdir
  lock, never a staleness guess. A worker that finds the worker lock held sets the record's dirty flag FIRST and tries the
  lock once more; the holder looks at the flag while it still holds the lock and once more after releasing it. What a
  worker has to do is persisted in the record as `WorkRequest` kinds with a `requestSeq` (an answer clears only what it
  answered). Pruning takes the record's lock and never removes a record with an open or draft pull request or one touched
  in the last 30 days. **[test]** (`RecordStoreTests`, `WorkerDiscoveryTests`)
- **G11** A pull request is found without the agent's next turn: URLs in tool payloads are candidates probed by URL,
  the record's repository and branch are probed with `gh pr list --repo <owner/repo> --head <branch> --state all` (never
  `gh pr view` without a URL), and the sweep probes linked records without a pull request active in the last 14 days. A
  merge re-probes the other open pull requests of its task before the planner decides; the planner completes only when
  every tracked pull request of the task is merged (or closed beside a merged one). **[test]** (`WorkerDiscoveryTests`,
  `PlannerTests`, `ProbeTests`)
- **G2** The board changes ONLY through `TaskboardStore.apply(BoardCommand)` (R1). This module writes nothing but
  `<board dir>/sessions/**` (records, locks, config, log, runs, stamp) and `<board dir>/automations/t3-sessions.json`; it is
  in repo-checks' `file-mutation` allow list for that reason and for no other. **[tool]** (`banned`) + **[test]**
- **G3** The planner (`Planner.swift`) is pure: no clock, no file, no process; `now`, the board snapshot, the classifier's
  answer and the pull requests `gh` reported are arguments. A new row of ADR 3 is a case of `PlannerTests` first.
  **[prose]** + **[test]**
- **G4** Status follows observed EDGES, never a level: a pull request state that differs from the one the record holds, a link
  that has not been applied yet. A closed task (`done`, `canceled`, `duplicate`) is never moved and gets no command at all.
  A merge completes the task only when no other tracked pull request of that task is open, in this record or any other.
  **[test]**
- **G5** A step's record update is made only after ALL of its commands succeeded; the worker never writes a whole record
  back (the front changes other fields meanwhile): it applies a `RecordUpdate` to the FRESH record under the record lock.
  A created ticket carries `source: t3-session:<thread id>` and is looked up by it before anything is created again.
  **[test]**
- **G6** Child processes (`git`, `gh`, the classifier) get an explicit argv and environment, an explicit PATH (`ToolLocator`:
  `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, then `$PATH`), a timeout, their own process group (killed whole on
  timeout) and no shell. The classifier runs with `GNOME_SESSION_HOOK=off`, WITHOUT `T3CODE_THREAD_ID`, and with hooks, MCP
  servers and tools disabled (`SessionConfig.defaultClassifier`, checked against `claude --help` 2.1.334); the worker starts
  detached (`POSIX_SPAWN_SETSID`, stdio on `/dev/null`). **[tool]** (`banned` bans shell paths) + **[test]**
- **G7** Board text is `JSString`; every Japanese word written to the board, the run records or the manifest is a constant of
  `SessionTexts.swift`. The session records, the config and the payloads are not part of the frozen `taskboard` contract
  (R4), so they use Foundation JSON. **[prose]**
- **G8** Tests never touch the real `~/.taskboard`, agent configs, `gh`, `claude` or the network: a temp board
  (`TASKBOARD_FILE`), a temp home, scripts for `gh` and the classifier found through `SessionHookContext.toolDirectories` (a
  developer's own `gh` in `/opt/homebrew/bin` would otherwise win), a recording `launcher` instead of the detached spawn. A
  test that waits on a real child process, a timeout or a clock carries `.tags(.timing)` (R10). **[test]**
- **G9** A new hook dialect or payload field is a change of `PayloadNormalizer` with a realistic JSON sample in
  `PayloadTests`. The session key is `t3:<thread id>` else `<agent>:<session id>`; the record file name is
  `SessionFiles.fileName(forKey:)` (never a raw key). **[test]**
