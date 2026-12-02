# Architecture

Gnome is a native macOS kanban board (`Gnome.app`, [ADR 0002](adr/0002-native-app-layer.md), UI map
[0002-ui-map](adr/0002-ui-map.md)) plus an MCP server
(`gnome-mcp`) that is a byte-level drop-in for the reference `mcp-server.mjs` v0.2.0, plus one Gnome-only tool,
`set_context` (D18; it writes only `context.json`) and two extensions of the board data that leave a board which
does not use them unchanged on disk and in results: seven statuses (D19) and an optional task priority (D20). Both run the **same Swift
domain rules** and write the **same files** under `~/.taskboard`, so there is one implementation of every rule and
two ordinary participants in one file protocol. The app and protocol replay tests are written in Swift. Full reasoning: [ADR 0001](adr/0001-monorepo-architecture.md).

## Modules

One root `Package.swift`; code lives in `packages/<Module>` (+ `Tests`), `apps/*`, `conformance/{kit,testhost}`.
The Xcode project `apps/macos/Gnome.xcodeproj` is a thin shell that references this package.

```
 WebURL          OrderedCollections            third party, each wrapped by exactly one module
   |                    |
 JSCompat <------- TaskboardCore               JS/WHATWG semantics | domain rules, commands, codec, queries
   (Foundation-free)  ^  (Foundation-free)
                 TaskboardStore                ~/.taskboard protocol: lock, atomic write, notify, events
                  ^           ^
         TaskboardMCP    GnomeIntegrations     MCP wire + tools    | T3 bridge, gh, web titles, favicons
              ^
 GnomeInstall --> MCPCommand --> gnome-mcp     install/register/doctor | the process agents spawn
 (JSCompat, TaskboardParity) (library)  (1-line main)
 GnomeSessions --> MCPCommand                    T3 session tracking: hook payloads, session records, planner,
 (Store, Core, JSCompat)                         classifier, gh/git probes, detached worker (ADR 0005)
 TaskboardParity (Foundation only, ships)       the comparator: clock/notice-id normalization + diff, shared by
                                                `doctor --shadow` and conformance/kit; never uses the code under test

 dev only:  conformance/kit (frozen clock, replay; uses TaskboardParity) <- taskboard-testhost, TaskboardMCPTests
            tools/repo-checks (rules the compiler cannot express)

 app layer (ADR 0002):
 GnomeModel --> Core, Store, Integrations, Install, JSCompat    state, intents, AppCommand, presentation values (no UI framework)
      ^
 GnomeUI ----> GnomeModel, GnomeDesign                          scenes, menus, views (cannot import the core or the store)
      ^                 GnomeDesign (domain-free)               tokens, type scale, styles, glyphs, GrowingTextView
 apps/macos: Gnome.app = @main + AppLifecycle over GnomeUI; Contents/Helpers/gnome-mcp = the `gnome-mcp` Xcode tool
             target (the same one-line main.swift as the SwiftPM executable), linked with MCPCommand
```

`Taskboard*` modules own the frozen `taskboard` contract; `Gnome*` modules are the product. The allowed edges are a
table in `tools/repo-checks/Layers.swift`: changing the graph is a reviewed change of that table.

## Where does X live

| X | Where |
|---|---|
| A rule about tasks, timeline, due, source, parent, checklists, filters | `TaskboardCore` |
| A new kind of board change | a new `BoardCommand` case in `TaskboardCore` (`Commands.swift`) + tests |
| What the file on disk looks like, and how a bad file is repaired | `TaskboardCore/Codec.swift` |
| Error text shown to an agent or user | `TaskboardCore/TaskboardError.swift` |
| Locking, atomic writes, errno text, notify handshake, file watching | `TaskboardStore` |
| A tool name, description, schema, argument check | `TaskboardMCP` (`ToolSpecs.swift` for the strings) |
| `trim`, `toLowerCase`, `Date.parse`, URL normalization, number formatting | `JSCompat` |
| Run a task in T3 Code, resolve a link title (GitHub, web, Notion, Slack, Google), fetch a favicon, Keychain secrets | `GnomeIntegrations` |
| Put `gnome-mcp` on disk, register it with an agent, diagnose | `GnomeInstall` |
| Keep a T3 Code thread's ticket up to date (`gnome-mcp session-hook`: payloads, session records, the planner, `gh`/git probes, the classifier) | `GnomeSessions` (ADR 0005) |
| Find, download, verify and swap in a newer Gnome.app (`AppUpdater`; `gnome-mcp app-update`) | `GnomeInstall` (ADR 0003) |
| Colours, type scale, metrics, button styles, glyphs, the text editor (content layer only) | `GnomeDesign` |
| App state, a user verb, the command table, what a card or inspector row shows, every UI string | `GnomeModel` |
| A scene, a menu, a view, a bare-key shortcut | `GnomeUI` |
| `@main`, NSApp mirrors (Dock badge, appearance), Info.plist, entitlements, signing, the embedded helper | `apps/macos` |
| Prove parity with the oracle | `conformance/` (recorded transcripts) and `conformance/kit` (replay) |
| Normalize and diff two transcripts (also at runtime: `doctor --shadow`) | `TaskboardParity` |

## Data flow: app, store, MCP

```
 agent --stdio--> gnome-mcp: MCPServer -- BoardCommand --+
                                                          v
 app: Gnome (intent) -- BoardCommand -------------> TaskboardStore.apply
        ^                                    lock (mkdir) -> fresh read -> Board.applying (pure)
        |                                    -> atomic tmp+rename -> .local event
        +-- StoreEvent <-- events(): directory watch + 1.5 s floor, fingerprint check -> .external
```

In the app the loop is one-way: `store.events()` -> `Gnome.receive` -> `BoardIndex` (derived once per snapshot) ->
presentation values (`CardFacts`, `InspectorFacts`, ...) -> views -> `AppCommand` / intents -> `store.apply`. Menus,
context menus, toolbar items and shortcuts are all derived from the one `AppCommand` table, and a view cannot reach
the store or the core: `GnomeUI` imports only `GnomeModel` and `GnomeDesign`.

- **One mutation path.** Callers build a `BoardCommand`; `apply` re-reads the board under the lock, so concurrent
  writers (this app, `gnome-mcp`, the old Node server) serialize and nothing is lost. There is no `write(Board)`.
- **The app never assigns the board.** It sends commands and renders what `events()` delivers.
- **Notices.** `notify` appends to `notifications.json` and polls (200 ms, up to 4 s); the app presents and marks
  delivered. `config.json` (MCP on/off) is written by the app and read by the server on every call.
- **User context.** `context.json` (facts about the owner, one value per key) has two writers, so it changes only through
  `TaskboardStore.applyContext(ContextChange)`: `context.lock` -> fresh read -> `UserContext.applying` (pure, limits checked
  on the result) -> atomic write. A file that is not a valid context is reported as `.corrupt` and never overwritten.
  The MCP server reads it on every unfiltered `list_tasks` (key `context`, an array in the owner's order; absent when the
  file is missing, empty, corrupt or unreadable, D17) and writes it only through `set_context` (D18), attributed to
  `agent:<clientInfo.name>`. `set_context` is the one tool outside the reference and never touches `board.json`. The app
  edits it in Settings > コンテキスト (`ContextModel`; `ContextText` parses and renders the `## key` text a pasted AI
  answer uses).
- **Automations (定期実行).** The owner's schedulers describe themselves with a manifest in `<board dir>/automations/*.json`
  and report runs in a JSONL file; Gnome only reads them ([AUTOMATIONS.md](AUTOMATIONS.md): the data contract, outside the
  frozen `taskboard` contract). `GnomeIntegrations.AutomationReader` reads manifests, run records, `launchctl print`
  output (through `ProcessRunner`), heartbeats, log tails and prompt files; `AutomationsModel` turns them into the 定期実行 settings tab's
  facts and into a task id -> touches index that the inspector merges into a card's timeline. It writes nothing.
- **Required skills (エージェント).** A hand-off ("エージェントに任せる") can require skills per T3 Code project. `t3 thread start`
  has no skill flag and the bridge contract is frozen, so `RunSession.start()` appends a directive to the message instead
  (`messageWithRequiredSkills`); the sheet shows the skills directly under the message editor. The owner chooses them in
  Settings > エージェント (`AgentSkillsModel`): `Preferences` keeps the project list of the last catalog fetch
  (`gnome-t3-projects`, with when) so the tab lists projects while T3 Code is not running, and the explicit choices
  (`gnome-required-skills`, `{projectId: [skill]}`); a project without a choice falls back to `RequiredSkillPolicy` (ranga
  requires `ranga-ship`). `GnomeIntegrations.discoverSkills` finds the installed skills (a directory with a `SKILL.md` under
  `~/.agents/skills`, `~/.claude/skills` and the project's own `.claude/skills` / `.agents/skills`), read-only.
- **Time.** `now` and the time zone are injected (`TimestampClock`, `JSTimeZone`): the zone is a conformance input
  (due, overdue, timeline order of zone-less dates). Waiting (lock retries, lock timeout and staleness, notify
  polling) goes through an injected `StoreTimer`, real in production, manual in unit tests.

## Updates and releases (ADR 0003)

One product version (`MARKETING_VERSION` == `MCPVersion.current`). `make release VERSION=x.y.z` bumps both, checks, commits,
tags `vx.y.z` and pushes; the tag starts `.github/workflows/release.yml`, the ONLY publisher, which builds Gnome.app (Release,
embedded `gnome-mcp`), zips it as `Gnome-x.y.z.zip`, writes `SHA256SUMS` and creates the GitHub Release.

```
 app (GnomeModel.Gnome: update state, intents, 10 s + 6 h check) -- AppUpdater (GnomeInstall) --> gh api / gh release download
   |                                                                       |   SHA-256, ditto -x -k, codesign, helper --version
   |  .readyToRelaunch: the shell quits                                    v
   +--> staged <Gnome.app>/Contents/Helpers/gnome-mcp app-update apply --staged .. --target .. --wait-pid <app> --relaunch
        (detached): wait for exit, move the old bundle aside, move the new one in, open it, roll back on any failure
```

`gh` is the transport (no token is stored). The app and `gnome-mcp app-update check|fetch|apply`
share `GnomeInstall.AppUpdater`; `scripts/install-app.sh` (`make install-app`) is the first install and uses the same
`apply`. After an update the new app installs its embedded `gnome-mcp` on launch (the lockstep rule of ADR 0001).

## Proof of parity

`conformance/goldens` contains pinned transcripts recorded from taskboard v0.2.0.
`swift test` replays every golden in process (frozen clock, seeded LCG); `make conformance` checks the release binary over stdio.
Every difference is a registered divergence: [DIVERGENCES.md](DIVERGENCES.md). Product behaviour:
[docs/spec](spec/00-overview.md). Moving the three agents over: [MIGRATION.md](MIGRATION.md).
