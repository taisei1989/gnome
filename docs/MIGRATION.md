# Migration: moving every agent from `node mcp-server.mjs` to `gnome-mcp`

Target binary: `~/.taskboard/bin/gnome-mcp` (a symlink to a content-addressed `versions/<sha12>/gnome-mcp`).
Wire contract: server `taskboard`, `serverInfo.version` `0.2.0` (the frozen reference).

**One command (human only):** `make migrate` (`scripts/migrate.sh`) runs Phases 1–3 below in order — release build,
`install`, `doctor --shadow` (stops on any difference), `register --agent all --dry-run`, a yes/no prompt, one global
`doctor`, then `register` + `doctor --agent <same>` per agent. The agents are whatever `gnome-mcp agents` prints (Codex, every `~/.claude_*` profile with a config, then the default Claude), never a fixed list. If a step
fails it names the agents already migrated and prints the rollback command. `make migrate WITH_APP=1` also installs the
latest released app into `~/Applications` (Phase 4, `make install-app`). `make install` is just Phase 1 (release build +
`install`).
Coding agents are denied both targets (rule R6); the phases below are what the script does, for doing it by hand or
debugging a step.

## Why this is low-risk

- **No data migration.** `gnome-mcp` reads and writes the same files, in the same bytes, under the same locks. A
  v0.2.0 board is read as is; legacy `runs` entries migrate to the `timeline` on read and are persisted by the next
  write, exactly as the v0.2.0 reference does.
- **Old and new v0.2.0 writers coexist.** The Node reference v0.2.0 and `gnome-mcp` can run at the same time on one
  board (lock interop runs in `make conformance`). Agents can move one at a time; sessions that are already running
  keep their old server until they restart.
- **A v0.1.0 writer is NOT safe on a board that has v0.2.0 data.** The v0.1.0 server knows neither `timeline`, `due`,
  `source` nor `parent`, and drops them on its next write. Before Phase 1, confirm which version the installed
  `mcp-server.mjs` is (the artifact app rewrites it from its embedded copy at every launch; its `initialize` reply
  shows `serverInfo.version`). If it is still v0.1.0, relaunch the republished artifact app once, or cut over every
  agent in one sitting. `install` and `register` take a byte backup of `board.json`, `notifications.json` and
  `config.json` too (see Phase 1), so a bad cutover is recoverable.
- **Nothing is deleted.** `~/.taskboard/mcp-server.mjs` and `t3-bridge.mjs` stay where they are, so every rollback is
  one re-registration away. The native app never rewrites them; the old artifact app may, harmlessly.
- **Every step is idempotent and verified.** Each step can be re-run, and `doctor` checks the exact command line each
  agent will spawn.

Current state (from the grounding, to be re-confirmed by `register --dry-run`): each registration is
`command <home>/.local/bin/node`, `args ["<home>/.taskboard/mcp-server.mjs"]`:

| Agent | Config | Entry |
|---|---|---|
| Claude Code (default profile) | the user-scope config in the home directory (`claude mcp` is the only writer) | `mcpServers.taskboard` (`type: stdio`, `env: {}`) |
| Claude Code (personal profile, `CLAUDE_CONFIG_DIR=~/.claude_personal`) | that profile's own config | same |
| Codex | `~/.codex/config.toml` | `[mcp_servers.taskboard]` |

Target for every agent: `command <home>/.taskboard/bin/gnome-mcp`, `args []`, `env {}`.

## Phase 0: gates (in the repo)

```sh
make check && make conformance      # build + tests + the Node oracle; the registry has no stale entry
make app                            # pending ADR 0002 (the Release app embeds Contents/Helpers/gnome-mcp)
```

## Phase 1: install the binary (agents unaffected)

```sh
swift build -c release --product gnome-mcp
.build/release/gnome-mcp install    # versions/<sha12>/gnome-mcp, then the symlink ~/.taskboard/bin/gnome-mcp
~/.taskboard/bin/gnome-mcp --version
```

`install` copies the binary, spawns the copy and runs `initialize` plus `tools/list` before flipping the symlink,
writes `~/.taskboard/bin/install-state.json`, and first copies `board.json`, `notifications.json`, `config.json` to
`~/.taskboard/bin/backups/<ISO>/` (mode 0600). It never modifies the board.

Every verb that writes `install-state.json`, flips the symlink or prunes versions (`install`, `register`,
`unregister --restore`, `rollback`, and the app's launch-time install) takes one lock, the directory
`~/.taskboard/bin/install.lock`. A second one waits up to 30 s, then fails naming the lock; a lock whose process is gone
(or that is older than five minutes) is broken. `prune` keeps the last five installs, `current`, `previous`, the version
the symlink points at, and anything installed in the last minute.

## Phase 2: shadow-verify against the live data (read-only)

```sh
~/.taskboard/bin/gnome-mcp doctor --shadow
```

This copies the live `board.json`, `notifications.json` and `config.json` into a temp directory and runs the
**reference** (`node ~/.taskboard/mcp-server.mjs`, with `TASKBOARD_FILE` pointing at the copy) and `gnome-mcp` against
the copy: `tools/list`, `list_tasks {}`, `get_task` for every id, `list_tasks` per status, tag, source and overdue,
then `add_task`, `update_task` on a task that was already there and on the new one, `complete_task`, `get_task` of the
new and of a missing id (the error path), and `notify` (both servers run with `TASKBOARD_NOTIFY_WAIT_MS=300`, and the
queued reply text is compared). It diffs the replies and the resulting files with the conformance comparator. Any
difference stops the migration: it is a bug or a missing registered divergence. This is where real, hand-edited data
meets the long tail (URL spellings, legacy dates, odd timelines).

A run that tests nothing fails: if the **reference** answers `list_tasks`, `add_task` or `notify` with an error, or
`add_task` returns no new id, the check says so even when both servers agree. If the live `config.json` has
`mcp.enabled: false` (every tool would answer "MCP is off"), the copies are forced to `true` and the report carries a
`shadow: config` line saying so; the live file is never written.

## Phase 3: cut over one agent at a time

Order (as `gnome-mcp agents` prints it, one key per line, read-only): **Codex, then each Claude profile (e.g. personal), then Claude default.** That goes from the separate tool, to the secondary
profile, to the primary. `register` does the following for each step:

1. Take the install lock, and copy the config bytes to `~/.taskboard/bin/backups/<ISO>/` with mode 0600 (these files
   hold other servers' secrets).
2. Record the previous entry in `install-state.json` (for Codex also the exact bytes of the table it replaces).
3. Change the entry:
   - **Claude Code** through its own CLI (`claude mcp`): Claude Code rewrites its config continuously, so a direct edit
     could be clobbered. `claude mcp add-json` refuses to overwrite an existing entry (checked with Claude Code
     2.1.332: `MCP server taskboard already exists in user config`), so `remove` comes first. If `remove` fails the
     entry is still there and nothing else runs. If `add-json` then fails the agent has no server, so the previous entry
     is added back at once, and when that fails too the error prints the exact `claude mcp add-json …` line to run by
     hand.
   - **Codex** by gnome-mcp itself, in place. The real `codex mcp add|remove` (probed with codex 0.172.0) re-serializes
     the whole `config.toml`: it drops comments, turns inline `env = { … }` and `http_headers` into sub-tables, writes
     `30` as `30.0` and loses keys it does not know, which would corrupt every other server. So only the byte range of
     `[mcp_servers.taskboard]` (and its `[mcp_servers.taskboard.*]` sub-tables) is replaced, written to a temp file and
     renamed over the config (its mode is kept, a symlinked config is edited through the link). If the table does not
     exist it is appended at the end after a blank line. A taskboard server written as dotted keys or an inline table
     is refused, with the file untouched.
4. Re-read and verify the result, including that every other server entry is unchanged (Codex: every other byte of the
   file is what it was).

`--dry-run` prints the commands (for Codex, `#` comment lines with the new table) and commentary on stderr.
Registration commands:

```sh
# Codex: edited in place (`codex mcp add|remove` would rewrite the whole config.toml)
~/.taskboard/bin/gnome-mcp register --agent codex --dry-run
~/.taskboard/bin/gnome-mcp register --agent codex
#   the dry run prints:
# codex: no `codex mcp` call (it rewrites the whole file); gnome-mcp replaces only the [mcp_servers.taskboard] table of <home>/.codex/config.toml in place with:
# [mcp_servers.taskboard]
# command = "<home>/.taskboard/bin/gnome-mcp"

# Claude Code, personal profile
~/.taskboard/bin/gnome-mcp register --agent claude:<home>/.claude_personal
#   = CLAUDE_CONFIG_DIR=<home>/.claude_personal claude mcp remove taskboard -s user
#     CLAUDE_CONFIG_DIR=<home>/.claude_personal claude mcp add-json -s user taskboard \
#       '{"type":"stdio","command":"<home>/.taskboard/bin/gnome-mcp","args":[],"env":{}}'

# Claude Code, default profile
~/.taskboard/bin/gnome-mcp register --agent claude
#   = claude mcp remove taskboard -s user
#     claude mcp add-json -s user taskboard '{"type":"stdio","command":"<home>/.taskboard/bin/gnome-mcp","args":[],"env":{}}'
```

Run one global `~/.taskboard/bin/gnome-mcp doctor` before cutting anything over (install layout, data directory, locks,
the legacy server), then after each step `~/.taskboard/bin/gnome-mcp doctor --agent <same>`. With `--agent` only that
agent's checks run, so a global problem cannot fail an agent that is fine. It re-parses the agent's config, spawns the
exact configured command line and checks `initialize` (`serverInfo {"name":"taskboard","version":"0.2.0"}`), the
SHA-256 of `tools/list` against the golden, and `list_tasks {}`. For Codex it also reports how the other TOML tables
compare with the newest backup; a difference there is information, not a failure (Codex itself rewrites its config for
trust levels and the model), because `register` already proved at write time that it changed nothing else. Then start a
new session in that agent and ask it to list the taskboard tasks (`claude mcp get taskboard` shows the new command and
`Connected`).

**Clobber check.** A long-running Claude Code session may rewrite its config from its in-memory copy. Re-run `doctor`
after the next session restart; if an entry reverted, `register` is idempotent, so run it again. The server is already
in place, and an agent that briefly runs the old v0.2.0 server is still correct.

## Phase 4: switch the human UI

1. Quit the claude.ai artifact app and keep it quit. Two apps would double-deliver notices and race on favicons.
   `doctor` warns if `mcp-server.mjs` gets rewritten, which means the old app launched again.
2. `make install-app` (or `make migrate WITH_APP=1`, which runs it): downloads the latest GitHub release with `gh`,
   checks its SHA-256, bundle identity, signature and embedded helper, replaces `~/Applications/Gnome.app` (the old bundle
   is moved aside and put back on any failure) and opens it. It writes only `~/Applications` (and the updater's log,
   `~/Library/Logs/Gnome/update.log`), never `~/.taskboard` or an agent config, so an agent may run it. It needs a release
   to exist: the owner cuts one with `make release VERSION=x.y.z` (docs/adr/0003-app-updates.md); until then
   `make app` builds the same bundle locally. After this first install the app updates itself (Settings > 一般 > アップデート,
   or Gnome > アップデートを確認…). On launch the Release app installs its embedded helper only when that helper's
   version is strictly newer than the installed one (the lockstep rule), and never after a `rollback`, which pins the
   installed build until an explicit `gnome-mcp install` of that version or a newer one clears the pin. The same version
   rebuilt does not replace the verified binary.
3. End-to-end check from any migrated agent:
   - `add_task {title:"migration check", due:"2026-12-31", source:"migration:1", links:["https://github.com/<o>/<r>/issues/1"]}`:
     the card appears, the link title resolves through `gh`, `list_tasks {source:"migration:1"}` finds it.
   - `complete_task {id, report:"- [x] verified"}`: the task is Done and the report is on its timeline.
   - `notify {message:"移行テスト"}` returns `通知しました` (toast while the window is active, a system notification
     when inactive). Close the app and call it again: `…次に開いたときに表示します`; reopen the app and the notice shows.
   - Toggle Settings > MCP off: the next call returns `Gnome の設定で MCP がオフになっています`. Toggle it back on.
   - Delete the test task in the app.

## Phase 5: soak

Keep the legacy files and the backups for at least two weeks. After that the human may delete `backups/`.
`mcp-server.mjs` can stay indefinitely, because it is the rollback path.

## Session hooks (optional, human only; ADR 0005)

Once `gnome-mcp` is installed (Phase 1), the owner can have T3 Code threads keep their Gnome ticket up to date (the hook
command is `~/.taskboard/bin/gnome-mcp session-hook <event> --agent <agent>`; see
[ADR 0005](adr/0005-session-tracking.md) for what it does). The hooks live in each agent's own hook file, so they are
installed per agent, exactly like `register`, and coding agents are denied it (rule R6):

```sh
~/.taskboard/bin/gnome-mcp hooks install --dry-run   # per file: what would change (+ added, - removed), nothing written
~/.taskboard/bin/gnome-mcp hooks install             # every discovered agent profile; --agent claude|claude:<dir>|codex|codex:<home>|antigravity|antigravity:<dir> for one
~/.taskboard/bin/gnome-mcp hooks status              # installed / partial / not installed / file unreadable, per target (exit 1 unless all installed)
~/.taskboard/bin/gnome-mcp hooks uninstall           # removes only our entries
```

For automatic merge detection while no sessions are active, run `scripts/session-tracking.sh install` from this
checkout after installing the binary. This installs the profile hooks and loads a per-user LaunchAgent that runs
`session-hook --sweep` at login and every 15 minutes. Use `scripts/session-tracking.sh uninstall` to remove both.

**Which profiles.** T3 Code does not necessarily run the agents from their default homes: a Codex instance of its own
may use `~/.codex-t3/personal-standalone`, a second Claude Code `~/.claude_personal`, and Antigravity keeps one private
profile per account under `~/.t3/userdata/providers/antigravity/<hash>/`. `hooks install` therefore reads T3's own
settings (`~/.t3/userdata/settings.json`, `providerInstances`: the ENABLED instances and their `homePath`; read-only) and
installs into those profiles as well as the default homes that exist (`~/.claude`, `~/.codex`, `~/.gemini`), each once.
A profile whose directory does not exist yet (the agent never ran there) is skipped by `all`. `hooks status` and
`hooks install --dry-run` list every target by name (`codex:<home>`, `antigravity:<profile>`, `claude:<dir>`, `claude`,
...), so check them first. The commands of a profile only T3 Code uses (`codex:<home>`, `antigravity:<dir>`) end in
`--t3`, which tells the hook that every session there is a T3 Code session.

| Agent | File | Hooks |
|---|---|---|
| Claude Code (each profile) | `<config dir>/settings.json`, e.g. `~/.claude/settings.json`, `~/.claude_personal/settings.json` | `SessionStart`, `UserPromptSubmit`, `PostToolUse` (matcher `Bash\|mcp__.*`), `Stop`, `SessionEnd`; `async`, timeout 5 |
| Codex (the default home and each T3 home) | `<CODEX_HOME>/hooks.json`, e.g. `~/.codex/hooks.json`, `~/.codex-t3/personal-standalone/hooks.json` (created if missing) | `SessionStart` (matcher `startup\|resume`), `UserPromptSubmit`, `PostToolUse` (matcher `^Bash$\|^mcp__`), `Stop`; `async`, timeout 5 |
| Antigravity (`agy`; the default profile and each T3 profile) | `<profile>/config/hooks.json`, e.g. `~/.gemini/config/hooks.json`, the definition `gnome-session-tracking` | `SessionStart`, `PreInvocation`, `PostToolUse` (matcher `run_command\|call_mcp_tool\|mcp_.*`), `Stop`; timeout 5 |

- **Codex runs hooks that its own configuration does not manage only after you trust them once, for each Codex home.**
  After `hooks install`, start Codex on the T3 home with `CODEX_HOME=~/.codex-t3/personal-standalone codex` and run
  `/hooks` (for the default home, plain `codex`); the trust is pinned to each hook's hash, so repeat it when a later
  `hooks install` changes the entries (for example after the binary path moves). Until then Codex silently skips them.
  `hooks install` prints the exact command for each home it changed.
- **Not verified:** whether T3 Code's private Antigravity profile loads `config/hooks.json` from its own directory. The
  file is written where `agy` looks for it; if the tickets of Antigravity threads do not follow, that is the first thing
  to check ([ADR 0005](adr/0005-session-tracking.md), Review).
- **Nothing else in those files is touched.** Our entries are the ones whose command has exactly the shape
  `<binary> session-hook <event> --agent <agent> [--t3]` (`<binary>` is `gnome-mcp` or a path ending in `/gnome-mcp`);
  `install` replaces them in place (so a moved binary or an older install is updated) and adds the missing ones, every
  other entry and key is verified unchanged after the write, and a second run says `unchanged` and writes nothing. Before
  a write the file is copied to `~/.taskboard/bin/backups/<ISO>/` (mode 0600), and if another program wrote the file in
  the meantime nothing is written (run the command again). The file is re-written as two-space JSON, so a hand-formatted
  file is reflowed (its contents are not). A file that is not valid JSON, or whose `hooks` is not an object, is refused
  and left alone; fix it and run the command again. An Antigravity definition named `gnome-session-tracking` that holds
  anything else is refused too; the first release's `gnome` definition is replaced by the new one only if it is
  entirely ours.
- **A hook never blocks the agent.** Claude Code and Codex run it `async`, and it exits 0 within milliseconds and does
  nothing outside a T3 Code session. To turn it off without uninstalling, set `GNOME_SESSION_HOOK=off` in the agent's
  environment.

## Rollback (any time, any granularity)

| Situation | Command | Effect |
|---|---|---|
| One agent misbehaves | `~/.taskboard/bin/gnome-mcp unregister --restore --agent codex` (or `claude`, `claude:<dir>`) | Puts back the recorded previous entry (node + `~/.taskboard/mcp-server.mjs`), then verifies. Claude: through its CLI. Codex: the exact original bytes of the `[mcp_servers.taskboard]` table are written back in place (comments, spacing and all), or the table is removed if there was none |
| All agents | `… unregister --restore --agent all` | Back to the pre-migration registrations. Data is untouched and compatible with the v0.2.0 reference |
| A new gnome-mcp build is bad | `~/.taskboard/bin/gnome-mcp rollback` | Flips the symlink to the previous `versions/<sha12>` and pins it (the app's launch-time install will not undo it). No config edits; new sessions pick it up. `rollback --to <sha12>` takes only an installed 12-digit lowercase hex version |
| gnome-mcp will not even start | `ln -sfn versions/<previous>/gnome-mcp ~/.taskboard/bin/gnome-mcp`, or the manual commands below | Same effect without the binary |

Manual fallback (no gnome-mcp needed):

```sh
claude mcp remove taskboard -s user
claude mcp add-json -s user taskboard '{"type":"stdio","command":"<home>/.local/bin/node","args":["<home>/.taskboard/mcp-server.mjs"],"env":{}}'
CLAUDE_CONFIG_DIR=<home>/.claude_personal claude mcp remove taskboard -s user
CLAUDE_CONFIG_DIR=<home>/.claude_personal claude mcp add-json -s user taskboard '{"type":"stdio","command":"<home>/.local/bin/node","args":["<home>/.taskboard/mcp-server.mjs"],"env":{}}'
```

For Codex there is no safe command (`codex mcp add|remove` rewrite the whole file): open `<home>/.codex/config.toml` with
Codex closed and make the table read

```toml
[mcp_servers.taskboard]
command = "<home>/.local/bin/node"
args = ["<home>/.taskboard/mcp-server.mjs"]
```

As a last resort, copy the backed-up config files from `~/.taskboard/bin/backups/<ISO>/` back into place, but only with
no agent session running. Board data is restored from the same backup directory only if a v0.1.0 writer damaged it.

## Failure matrix

| Symptom | Likely cause | Action |
|---|---|---|
| `doctor --shadow` shows a diff | Swift bug or an unregistered divergence | Stop. Add a scenario reproducing it, fix, re-run Phase 0 |
| `claude mcp get` shows the old command again | A session clobbered its config | Re-run `register` (idempotent) after the sessions restart |
| `register` says the previous entry "could NOT be put back" | `claude mcp remove` worked, `claude mcp add-json` failed twice | The agent has no `taskboard` server right now. Run the `claude mcp add-json …` line from the error (it is the previous entry); the config backup is named too |
| `register` refuses a Codex config | The `taskboard` server is written as dotted keys or an inline table, or the file is not UTF-8 | Nothing was changed. Rewrite it as a `[mcp_servers.taskboard]` table by hand (or remove it) and run `register` again |
| "another gnome-mcp install, register, … is running" | A second verb (or the app's launch-time install) holds `~/.taskboard/bin/install.lock` | Wait; if nothing is running remove the directory (a lock of a dead process is broken on its own) |
| The app did not install its newer helper | A `rollback` pinned the installed build | `gnome-mcp install` (explicit) once the build you want is the one to run |
| Tasks lost `due`, `source`, `parent` or their timeline | A v0.1.0 Node server wrote to a v0.2.0 board | Restore `board.json` from the Phase 1 backup, relaunch the republished app, re-run Phase 2 |
| `notify` always says the app is not open | The app is not running, or the old artifact app is still the one running | Phase 4 steps 1 and 2 |
| "Board is locked by another process" persists | A crashed writer left `board.lock` | Self-heals after 10 s (the stale rule). `doctor` reports the lock age |
