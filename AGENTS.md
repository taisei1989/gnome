# Gnome

A kanban board for humans (a native macOS 26 SwiftUI app, `Gnome.app`, [ADR 0002](docs/adr/0002-native-app-layer.md))
and agents (MCP server `taskboard`, binary `gnome-mcp`, embedded in the app bundle). Swift 6.3 / Xcode 26, macOS 26.
Protocol recordings from taskboard v0.2.0 are kept under `conformance/goldens/`.

Read [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) before adding a module,
[docs/adr/0001-monorepo-architecture.md](docs/adr/0001-monorepo-architecture.md) before changing a boundary, and
[docs/adr/0002-native-app-layer.md](docs/adr/0002-native-app-layer.md) (its "Synthesis decision" wins) with the
[UI map](docs/adr/0002-ui-map.md) before touching `GnomeDesign`, `GnomeModel`, `GnomeUI` or `apps/macos`.

## Commands

```sh
make bootstrap    # toolchain check, package resolve, git hooks, .gnome-dev/
make check        # fmt-lint, repo-checks (+ self-test), build (zero warnings), test: run before every commit
make conformance  # replay protocol transcripts against the release binary
make doctor       # read-only diagnosis of this checkout
make app          # Release Gnome.app with the embedded gnome-mcp helper (xcodebuild, ad-hoc signed)
make app-test     # Xcode tests of the built bundle (helper embedded, Info.plist keys)
make run-dev      # Debug app opened on the DEV board (TASKBOARD_FILE=.gnome-dev/board.json), never the live one
make install-app  # latest GitHub release, verified, into ~/Applications/Gnome.app (writes only ~/Applications; agents may run it)
make release VERSION=x.y.z   # HUMAN ONLY: bump both versions, check, commit, tag, push (the tag starts the release workflow)
```

`make install` is not a stub: it builds the release `gnome-mcp` and installs it to `~/.taskboard/bin` (agent configs
untouched); `make migrate` runs `scripts/migrate.sh` (install, `doctor --shadow`, register the agents; see
[MIGRATION.md](docs/MIGRATION.md)). Both write live data: a human runs them, never an agent (Claude Code `deny` rules and
the guard hook), as does `~/.taskboard/bin/gnome-mcp hooks install` (session hooks in the agents' hook files). `make release` publishes (through a tag and the release workflow): human only too. `make install-app` writes
only `~/Applications` and the updater's own log, so an agent may run it. `make check` covers the packages; `make app` and `make app-test` cover the Xcode shell (CI job `app`).

## Where things live

| Question | Module (`packages/<M>`) |
|---|---|
| A domain rule (parse, repair, mutation, filter, notices, config, errors) | `TaskboardCore` |
| Anything on disk under `~/.taskboard` (paths, lock, atomic write, notify handshake, events) | `TaskboardStore` |
| MCP wire (framing, JSON-RPC, tool specs and handlers) | `TaskboardMCP` |
| JavaScript / WHATWG semantics (`JSString`, JSON, `Date.parse`, URL, number formatting) | `JSCompat` |
| T3 bridge, `gh`, web titles, favicons, child processes, the schedulers' manifests and run records ([docs/AUTOMATIONS.md](docs/AUTOMATIONS.md)), the installed agent skills (`discoverSkills`) | `GnomeIntegrations` |
| Install layout, agent registration, session-hook files (`gnome-mcp hooks`), `doctor` | `GnomeInstall` |
| App updates: check, download, verify, swap, rollback (`AppUpdater`, `gnome-mcp app-update`) | `GnomeInstall` |
| T3 Code sessions keep their ticket up to date: hook payloads, session records, the planner, the classifier, `gh`/git probes, the detached worker ([ADR 0005](docs/adr/0005-session-tracking.md)) | `GnomeSessions` |
| The `gnome-mcp` process (`apps/mcp`; its verbs, `session-hook` included) | `MCPCommand` (+ a one-line `main.swift`) |
| Design tokens, type scale, component styles, glyphs, the multi-line text editor, toast, app icon art | `GnomeDesign` |
| App state, intents, the command table (`AppCommand`), presentation values (`CardFacts`, ...), `L10n` strings | `GnomeModel` |
| Scenes, menus, toolbar, views, the bare-key router | `GnomeUI` |
| `@main`, `AppLifecycle` (NSApp mirrors), Info.plist, entitlements, build settings, the embedded helper | `apps/macos` (Xcode shell) |
| The comparator: clock and notice-id normalization, reply and file diff (ships: `doctor --shadow` uses it) | `TaskboardParity` |
| Oracle replay, frozen clock (dev only) | `conformance/kit`, `conformance/testhost` |

## Naming (R14)

`Taskboard*` modules own the frozen `taskboard` contract (wire names, `~/.taskboard` files, reference v0.2.0).
`Gnome*` modules are the product. The prefix tells a reviewer whether a change is a compatibility change.
The domain's task is `BoardTask`, never `Task`: a type named `Task` shadows `_Concurrency.Task` in every importer.

## Rules

Each rule says what enforces it. **[tool]** means the build, CI or a hook fails; **[prose]** means review only.
A rule an agent can break by copying the nearest file should be [tool].

- **R1** Change the board ONLY via `TaskboardStore.apply(BoardCommand)`. A new kind of change is a new `BoardCommand`
  case in `TaskboardCore` plus its tests. Never add a raw write API. `TaskboardMCP` may reference only the
  agent-facing cases `addTask`, `updateTask`, `completeTask`: the reference exposes no delete, comment or run over
  MCP (repo-checks `mcp-commands`). **[tool]**
- **R2** Imports: only DIRECT dependencies declared in `Package.swift`; the layer table in
  `tools/repo-checks/Layers.swift` decides which module may depend on which. No Foundation, SwiftUI or AppKit in
  `JSCompat` or `TaskboardCore`. `WebURL` only in `JSCompat`. **[tool]** (`--explicit-target-dependency-import-check`
  plus repo-checks `imports`, `layers`)
- **R3** Wire and persisted text is `JSString`. Never use Foundation string/JSON/URL/date APIs on it
  (`trimmingCharacters`, `lowercased`, `components`, `JSONSerialization`, `JSONEncoder`, `URL(string:)`,
  `ISO8601DateFormatter`); use the JS-named API (`trim()`, `toLowerCase()`, `slice`, ...). Every `JSCompat`
  function cites the spec operation it reproduces. **[tool]** (repo-checks `banned`)
- **R4** The MCP contract is frozen at the reference version in `conformance/wire-version.txt` (v0.2.0): names, descriptions,
  schemas, result shapes, error strings, JSON-RPC behaviour, file formats, lock constants. Every verbatim string lives
  in `TaskboardMCP/ToolSpecs.swift` and `TaskboardError`. Any difference from the oracle must be a registered
  divergence: `docs/DIVERGENCES.md` plus the registry in `conformance/`. **[tool]** (goldens, repo-checks `version-sync`)
- **R5** Never edit `conformance/goldens/**` or test vectors by hand. They are generated
  from the oracle. If a golden "is wrong", the Swift side is wrong. **[tool]** (repo-checks `oracle-pins`, a Claude Code
  `deny` rule)
- **R6** Never read or write the live `~/.taskboard` or the agents' configs (`~/.claude.json`, `~/.claude_personal`,
  `~/.codex`, `~/.gemini`) or T3 Code's own agent profiles (`~/.codex-t3`, `~/.t3/userdata/providers`) while developing.
  Use `TASKBOARD_FILE=.gnome-dev/board.json` (the `taskboard-dev` server in `.mcp.json`, `scripts/dev-mcp.sh`). Tests use
  a temp directory (a temp home with a fake `.t3/userdata/settings.json` where T3's settings matter). `make install`,
  `gnome-mcp register|install` and `gnome-mcp hooks install|uninstall` (which write the agents' hook files, in those
  profiles too, [ADR 0005](docs/adr/0005-session-tracking.md)) are for the human. **[tool]** (`.claude/settings.json` deny
  rules, `scripts/hooks/guard-live-data.sh`)
- **R7** Single source of truth: statuses = `Status.allCases`, tools = `ToolName.allCases`, error text =
  `TaskboardError.message`, verbatim tool strings = `ToolSpecs.swift`. Derive; never re-list. **[tool]** (repo-checks
  `single-source` for status ids)
- **R8** Swift 6 language mode, strict concurrency, warnings are errors. No `@unchecked Sendable`,
  `nonisolated(unsafe)`, `try!`, `as!` or force unwrap outside tests without a `// SAFETY:` comment saying why.
  **[tool]** (`Package.swift`, repo-checks `unsafe`)
- **R9** Domain errors use typed throws (`throws(TaskboardError)`); wire errors come from `TaskboardError.message`,
  and native app user-visible text comes from `L10n`, never from string literals at call sites. **[prose]**
- **R10** Tests use Swift Testing (`import Testing`). A bug fix starts with a failing test; an MCP bug fix starts with
  a failing conformance scenario or vector. A test that waits for an implementation is `.disabled("pending: ...")`,
  never deleted. A test whose outcome depends on real elapsed time or scheduling latency (a deadline, a budget, an
  elapsed bound, a fixed wait followed by a positive check) carries `.tags(.timing)`: `make test` runs those alone and
  serially after the parallel pass (`scripts/test.sh`). **[prose]**
- **R11** Do not edit `apps/macos/Gnome.xcodeproj/project.pbxproj` by hand; build settings live in
  `apps/macos/Config/*.xcconfig` and code in `packages/`. Adding a target is the only reason to change the project, and
  needs the `xcodeproj` PR label. **[tool]** (repo-checks `pbxproj`, a Claude Code `deny` rule)
- **R12** Format with the toolchain's `swift format` and `.swift-format`; the Claude Code hook formats on edit, CI runs
  `swift format lint --strict`. **[tool]**
- **R13** MCP tool descriptions are verbatim from the reference (`ToolSpecs.swift`); native app UI strings live in
  `L10n` (`GnomeModel`) with both Japanese and English entries — never add or hardcode strings outside the table. **[prose]**
- **R15** Changes to the published compatibility fixtures require explicit review. **[tool]** (`oracle-pins`, `version-sync`)
- **R16** Documentation language: code, comments, ADRs and `docs/` are English. MCP tool descriptions are verbatim
  reference text; native app UI strings are bilingual (Japanese / English) in `L10n`. Japanese reports, PR bodies and
  documents for the owner follow the owner's own agent instructions. **[prose]**
- **R17** App updates ([ADR 0003](docs/adr/0003-app-updates.md)). The app is found, downloaded, verified and replaced only
  through `GnomeInstall.AppUpdater` (`gh` through its `Spawner`, no stored token; SHA-256, bundle identity, `codesign` and
  the embedded helper checked before anything moves; the swap done by the STAGED bundle's own helper after the app exits,
  with rollback). `.github/workflows/release.yml` is the only publisher (a `v*` tag push): nothing else runs `gh release
  create` or pushes a release tag, and `make release` (the one version-bump path, human only) is denied to agents. A test of
  any of this uses a fake `gh`, fake bundles and temp targets, never `~/Applications/Gnome.app` or a real release. **[tool]**
  (Claude Code `deny` rules for `make release` and `scripts/release.sh`, `version-sync`, the tests of the updater) +
  **[prose]**

Per-package rules are in `packages/<M>/AGENTS.md` (and `apps/macos/AGENTS.md`).

## App layer (packages/GnomeDesign, GnomeModel, GnomeUI; apps/macos)

The native app, [ADR 0002](docs/adr/0002-native-app-layer.md): SwiftUI scene-first, design tokens for content, system
chrome. Data flows one way: `store.events()` -> `Gnome.receive` -> `BoardIndex` -> presentation values -> views ->
`AppCommand` / intents -> `store.apply`. Rules **A1-A21** (the per-package rules `D*`, `M*`, `U*`, `I*` refine them).
Enforcement tags as above; "banned" means a group of repo-checks `banned` (`tools/repo-checks/RuleBannedAppLayer.swift`).

- **A1** Views never touch the store, the core, the integrations, the installer or the file system. `GnomeUI` declares
  `GnomeModel` and `GnomeDesign` only. SwiftPM still lets a target import a TRANSITIVE module (checked: a planted
  `import TaskboardStore` in `GnomeUI` compiles), so the import itself is caught by repo-checks `imports`/`layers`;
  `private(set)` state and the internal-only core types in `GnomeModel`'s API are the build-level barrier. **[tool]**
  **[build]** (partial)
- **A2** Async work is model-owned. In `GnomeUI`: no `Task {`, `Task.detached`, `.task {`, `DispatchQueue`, and no `await`
  except the one `BrowserAuthorizer` closure in `IntegrationsPane.swift` that the model awaits; a draft that depends on a
  write's outcome uses the intent's `then:` completion. In `GnomeModel`, unstructured tasks are created only by
  `Gnome.spawn` (`Gnome.swift`). **[tool]** (banned: `ui-no-unstructured-tasks`, `ui-no-await`, `model-owned-tasks`)
- **A3** `Gnome.index` is assigned only in `Gnome.receive(_:)`. An intent never adopts `CommandResult.board`; a new
  snapshot always arrives through `store.events()`. **[build]** (`private(set)`) **[tool]** (banned: `index-writer`)
  **[test]**
- **A4** Chrome is system-drawn: no `.presentationBackground`, `.toolbarBackground`, `.scrollContentBackground` or
  `NSVisualEffectView` in `GnomeUI`. `.glassEffect` and `GlassEffectContainer` exist only in
  `GnomeDesign/Toast_AppIcon.swift`. A background applied directly to a `List`, toolbar item or sheet root is
  **[prose]**. **[tool]** (banned: `ui-system-chrome`, `glass-only-on-floating-controls`)
- **A5** Content-layer values come only from `GnomeDesign` tokens. No `Color(red:`, `Color(.sRGB`, `Color("`,
  `#colorLiteral`, `NSColor(`, `.font(.system(size:`, `Font.custom(` or numeric `cornerRadius:` in `GnomeUI`. A new
  value is a new named token that cites its `style.css` rule; a parity test checks the table against the frozen
  `style.css`. **[tool]** (banned: `ui-literal-tokens`) **[test]**
- **A6** Every user-visible string comes from `L10n` (`GnomeModel`), supporting both Japanese and English. No string
  literal as the first argument of `Text(`, `Button(`, `Label(`, `Toggle(`, `Picker(`, `TextField(`, `Section(`, ... or
  of `.help(`, `.accessibilityLabel(`, ...; user content is `Text(verbatim:)` or a `String` variable, never a literal
  (a literal is parsed as Markdown). **[tool]** (banned: `ui-literal-strings`; sees a literal one line break after the
  parenthesis)
- **A7** One intent per user verb: every surface (inspector, context menu, Issue menu, drag, VoiceOver action, keyboard)
  calls the same `Gnome` method. A menu or context item without an existing intent is a new feature and needs owner
  sign-off. **[prose]** (A19 enforces it for commands)
- **A8** Keys have one owner each (UI map section 4). A menu shortcut needs command or control (no `modifiers: []`, no
  command-delete: it means "delete to line start" in text); bare keys live only in `KeyboardRouter.swift`
  (`addLocalMonitorForEvents` nowhere else); `.onKeyPress` only in `Inspector.swift`, for the description read view, and
  in `Pickers.swift`, for the status / priority palette's search field (arrows and digits inside its sheet: the router
  ignores a window with an attached sheet and never acts while a text view has focus, so it cannot own them; the file's
  header says so). **[tool]** (banned: `ui-bare-key-shortcuts`, `ui-onkeypress`, `event-monitors`)
- **A9** Multi-line text input is `GrowingTextView` and only that: no `TextEditor(`, no `axis: .vertical`. Its
  invariants (no write during IME composition, no clobbering while focused, Return/Escape after IME resolution) are UI
  tests that type Japanese. **[tool]** (banned: `text-input`) **[test]**
- **A10** Command-return belongs to the surface's submit button, never to the editor:
  `.keyboardShortcut(activity.isComposing ? nil : command-return)`. `GrowingTextView` has no submit callback.
  **[build]**
- **A11** Glass is only for floating controls (the toast and system controls), never on cards, columns, the inspector
  or the timeline. **[tool]** (banned: `glass-only-on-floating-controls`, with A4)
- **A12** Secrets live only in the Keychain, through `SecretStore`. `SecItem*` only in
  `GnomeIntegrations/Keychain.swift`; no `UserDefaults` or `@AppStorage` key containing token, secret, credential or
  password; integrations never write the board files (R1). **[tool]** (banned: `secitem-only-in-keychain`,
  `secrets-in-keychain-only`, `file-mutation`)
- **A13** Wire types (OAuth metadata, tokens, MCP results, Slack envelopes) are `internal` to `GnomeIntegrations`;
  connectors expose only domain verbs and `LinkErrorCode`s. **[build]** **[test]** (API-surface test)
- **A14** Never pass a method reference where SwiftUI expects a closure (`Binding(get:set:)`, `isTargeted:`); write
  `{ f($0) }`. Swift 6.3.3 crashes in IRGen on the `@isolated(any)` thunk. **[tool]** (banned: `binding-closure`; an
  `onChange` method reference is **[prose]**)
- **A15** Single instance: one `Window` scene. No `WindowGroup`, `DocumentGroup` or `openWindow(value:)`. **[tool]**
  (banned: `ui-single-window`)
- **A16** The model has no UI framework: `GnomeModel` imports neither `SwiftUI` nor `AppKit`, and its tests run
  headless. **[tool]** (`imports`, `layers`)
- **A17** Every content component has light, dark and Increase-Contrast snapshots at 1x, and the main window at 900 and
  1280 pt wide. **[test]**
- **A18** Motion goes through `Motion.*`, which honours Reduce Motion: no literal `.animation(.easeOut ...)` or
  `withAnimation(.spring)`, no `matchedGeometryEffect` across board columns. **[tool]** (banned: `ui-motion`)
- **A19** One command table. `AppCommand` (closed enum, `GnomeModel`) + `CommandSpec` + `Gnome.isEnabled(_:on:)` and
  `Gnome.perform(_:on:)`. The menu bar (`GnomeCommands`), context menus, toolbar items, column "+" buttons and keyboard
  shortcuts in `GnomeUI` are DERIVED from it through `CommandButton`; `Gnome`'s intent methods stay the implementations.
  A new verb is a new case, never a hand-written button plus shortcut. **[build]** (exhaustive switches) **[tool]**
  (banned: `ui-table-shortcuts`) **[test]**
- **A20** Presentation boundary. `GnomeUI` depends only on `GnomeModel` and `GnomeDesign`; views read `Equatable`
  presentation values produced once per snapshot by `BoardIndex` (`CardFacts`, `ColumnFacts`, `SidebarRow`,
  `InspectorFacts`, `TimelineRow`, `StatusID`, plain `String`). `JSString`, `BoardTask` and `TaskID` stop in
  `GnomeModel`, whose core, store and integration imports are `internal`. **[build]** **[tool]** (`imports`, `layers`,
  banned: `presentation-boundary`)
- **A21** Window metrics are derived, not typed. `GnomeDesign.Metric` derives the minimum window size from sidebar
  minimum + board minimum + inspector minimum (about 928x560) and applies the inspector's ideal width (520)
  explicitly; no view states a window or column size. **[tool]** (banned: `ui-window-metrics`) **[test]**
