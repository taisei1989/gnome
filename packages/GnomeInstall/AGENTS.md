# GnomeInstall

Put `gnome-mcp` at a stable path and point the agents at it. Idempotent and reversible: install layout
(`~/.taskboard/bin`), versions, registration through each agent's own CLI, `doctor`, rollback.
Root rules ([AGENTS.md](../../AGENTS.md)) apply; these add to them.

- **N1** Agent configs are written after a byte backup and verified by a re-read that also proves every other entry is
  unchanged. Claude Code only through its own CLI (`claude mcp add-json -s user`, `CLAUDE_CONFIG_DIR=<dir> claude mcp
  ...`): live sessions rewrite `~/.claude.json` continuously and a direct edit would be clobbered. Codex NEVER through
  `codex mcp add|remove`: the real CLI re-serializes the whole `config.toml` (comments, inline tables, `30` -> `30.0`,
  unknown keys), so gnome-mcp replaces only the byte range of `[mcp_servers.taskboard]` (and its sub-tables) itself,
  atomically (tmp + rename, mode kept, a symlinked config followed), and checks that every other byte is identical.
  A taskboard server it cannot swap table-wise (dotted keys, an inline table) is refused, file untouched. The fake
  `codex` in the tests rewrites the whole file like the real one, so any call to it fails the test. **[prose + tests
  with fake CLIs]**
- **N2** Every verb is idempotent: a second run is a no-op that reports `unchanged`. **[tool]** (tests)
- **N3** Tests and development use a temp home and a fake agent CLI. Never the live `~/.taskboard` or the real agent
  configs; `register`, `install`, `rollback` and `hooks install|uninstall` are for the human. **[tool]** (Claude Code deny rules and guard hook)
- **N4** `MCPVersion` is the product version, not the wire `serverInfo.version` (that is the frozen reference
  `0.2.0`, `TaskboardMCP.ServerText.wireVersion`). **[tool]** (repo-checks `version-sync`)
- **N5** `status()` and `doctor` are read-only: they parse the config files and ask a server `initialize`, `tools/list`
  and `list_tasks {}`, nothing else. `doctor --shadow` reads the live `board.json`, `notifications.json` and
  `config.json` once and runs both servers on COPIES in a scratch directory. **[test]** (a read-only live directory,
  byte snapshots before and after)
- **N6** Child processes are spawned with explicit argv and an explicit environment through `ChildProcess` (no shell),
  with a timeout. A child that inherits `CLAUDE_CONFIG_DIR` from the caller's shell is a bug: each target sets or clears
  it. `HOME` is pinned to the registry's home, so a fake CLI in a temp home never sees the real one. **[test]**
- **N7** Comparing two servers uses `TaskboardParity` (never a local copy of the normalization): the clock is a window
  of real time, older seeded data is compared verbatim. **[test]**
- **N8** `register` records the previous entry once (`install-state.json`, `registrations[agent]`; for Codex also the
  exact original bytes of the table, `tomlRecords[agent]`), so `unregister --restore` goes back to the ORIGINAL entry
  however often `register` ran. A failed `remove` of an entry that exists stops before `add`; a failed `add` after a
  successful `remove` puts the previous entry back at once and, when that fails, prints the exact manual
  `claude mcp add-json ...` line (`claude mcp add-json` refuses to overwrite, so `remove` stays). Verification compares
  `mcpServers` entries by deep equality (key order is free) and Codex tables byte for byte (trailing blank lines are
  free). **[test]**
- **N9** `TOMLLite` reads only what registration needs: the `[mcp_servers.taskboard]` table, and byte slices of every
  other table; it edits only by swapping the taskboard table(s) and keeping every other slice. A table it cannot parse
  elsewhere never fails `status`. **[test]**
- **N10** One lock for the install state: `install`, `rollback`, `register` and `unregister --restore` (and the app's
  launch-time install) run under the mkdir lock `bin/install.lock` (waits, then fails naming the lock; a dead holder or a
  stale lock is broken). `prune` never deletes the version the symlink points at nor one installed in the last minute.
  **[test]**
- **N11** `install --if-newer` (the app on launch) replaces only with a STRICTLY newer version and never while
  `install-state.json` records a rollback pin (`rollback` sets it; an explicit `install` of that version or a newer one
  clears it). `rollback --to` takes only `^[0-9a-f]{12}$` that is installed. **[test]**
- **N12** `doctor --agent X` runs only X's checks; the machine-wide checks run without `--agent`. `doctor --shadow` fails
  when the reference itself errors on `list_tasks`/`add_task`/`notify` or returns no new id, forces `mcp.enabled` on its
  copy of `config.json` (and says so), and compares `update_task`, `complete_task`, a missing-id error and `notify`.
  **[test]**
- **N13** App updates ([ADR 0003](../../docs/adr/0003-app-updates.md)): `AppUpdater` is the only code that downloads or replaces
  the app. `gh` runs through this module's `Spawner` (explicit argv, an explicit PATH of `~/.local/bin`, `/opt/homebrew/bin`,
  `/usr/local/bin` then `$PATH`, a timeout, no shell, no stored token): `GnomeIntegrations.ProcessRunner` is the same idea but
  `gnome-mcp` links this module and must not link that one. The release JSON is an internal wire type; only `UpdateOffer`
  leaves. A bundle is staged only after SHA-256 (against `SHA256SUMS`), identity `dev.gnome.app`, version, `codesign --verify
  --deep --strict` and the embedded helper's `--version` all pass. `apply` never touches anything until the app's pid is gone,
  never replaces a bundle that is not Gnome, moves the old bundle aside before the new one in, and on ANY failure puts it back
  (and reopens it). **[test]** (fake `gh`, fake signed bundles, injected `ApplyHooks` that fail a rename or an `open`)
- **N14** `UpdateErrorCode` raw values are a contract: printed by `gnome-mcp app-update --json`, kept in `Gnome.update`, mapped to
  text by the exhaustive `L10n.updateFailure`. A new code needs its text there. Every step is a line in
  `~/Library/Logs/Gnome/update.log` (the detached `apply` has no other voice). **[build]** (exhaustive switch) + **[test]**
- **N15** Session hooks ([ADR 0005](../../docs/adr/0005-session-tracking.md)): `HookRegistry` (+ `HookDocument`) is the only code
  that writes the agents' hook files, through `gnome-mcp hooks install|uninstall|status` (human only, R6): Claude Code
  `<config dir>/settings.json` (the default profile's is `~/.claude/settings.json`, NOT `~/.claude.json`), Codex
  `<CODEX_HOME>/hooks.json` (`~/.codex`, or the `homePath` of a T3 instance), Antigravity `<profile>/config/hooks.json`
  (`~/.gemini`, or a private profile of T3). Where T3 Code's own agents live is `T3Profiles` (`<home>/.t3/userdata/
  settings.json`, `providerInstances`: ENABLED instances only, `~` expanded, a missing or broken file is no instances; the
  private Antigravity profiles are `<home>/.t3/userdata/providers/antigravity/*/`): `--agent all` is those plus the
  default homes that exist, de-duplicated by real path, a T3 profile whose directory does not exist left out; the specs
  are `claude`, `claude:<dir>`, `codex`, `codex:<home>`, `antigravity`, `antigravity:<dir>`, `all`. The command written is
  `<stable binary> session-hook <event> --agent <agent>`, plus `--t3` when the Codex home or Antigravity profile is one
  only T3 Code uses (every `codex:` / `antigravity:` target that is not the shared default). Our handlers are
  `"async": true` in Claude Code and Codex (the timeout stays; Codex omits synchronous `SessionEnd`); Antigravity has no
  async. Our entries are recognized ONLY by that exact shape (`isOurs`: `gnome-mcp` or a path ending `/gnome-mcp`, bare or
  quoted, `session-hook`, one of the five events, `--agent`, one of the three agents, optional `--t3`, nothing else): a
  command that merely mentions `gnome-mcp session-hook` is the owner's. `install` replaces ours in place (a moved binary or
  an older install is updated, a second run is `unchanged` and writes nothing, no backup either) and adds the missing
  ones; `uninstall` removes only ours and the groups and events it emptied. Every other entry and key stays: the file is
  parsed as strict JSON (numbers pass through IEEE doubles, as in every JavaScript reader of these files), a byte backup
  goes to `backups/<ISO>/` first, the write is atomic (mode kept, a symlinked file followed) under the install lock and
  re-reads the file after the new bytes are staged and immediately before the rename (changed since the backup: abort,
  nothing written), and the re-read after the write must show our entries as intended and everything else deep-equal to
  before (else the original is put back). A file that is not a JSON object, whose `hooks` is not an object, or whose
  managed event is not an array is REFUSED untouched. Antigravity's `gnome-session-tracking` definition is ours entirely
  (replaced and deleted as a unit; one that holds anything that is not ours, or is not an object, is refused untouched);
  the first release's `gnome` definition is migrated (deleted) only while entirely ours and otherwise left alone. Codex
  runs non-managed hooks only after the owner trusts them in `/hooks`, per `CODEX_HOME`. Tests use a temp home with a fake
  `.t3/userdata/settings.json` and fake profile directories, never a real `~/.claude`, `~/.codex`, `~/.codex-t3`,
  `~/.gemini` or `~/.t3/userdata`. **[test]**
