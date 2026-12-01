# GnomeModel

All app state and policy, with NO UI framework: `Gnome` (the one state owner and every intent), `AppCommand` (the command
table), `BoardIndex` (derived once per snapshot), the presentation values and functions (`Presentation`, `L10n`),
`Attention`, `LocalClock`, `Preferences`, `RunSession`, `IntegrationsModel`, `ContextModel`, `AutomationsModel`. It is the only module that talks to the
store, the integrations and the installer, and it hides all of them. Root rules ([AGENTS.md](../../AGENTS.md), A-rules)
apply; these add to them.

- **M1** `Gnome` state is `public private(set)`, except `query`, which `.searchable` binds. A new piece of state names
  its single writer in its doc comment. **[build]** (`private(set)`) + **[prose]**
- **M2** Prefer derived over stored. Before adding a stored property that mirrors other state, write the derivation;
  store it only if a transition rule is needed (`tagFilter` is cleared when the tag vanishes, because tag names recur and
  ids do not). **[prose]**
- **M3** Every intent is idempotent: same status writes nothing, a drag that began or ended twice changes nothing,
  connecting while connected re-authorizes, disconnecting while disconnected is a no-op. **[test]**
- **M4** User-visible errors are mapped through `L10n` (`L10n.taskboardError`, `L10n.bridgeError`, `L10n.connectError`,
  `L10n.updateFailure`) or an `L10n` string; never text composed at the call site. Frozen MCP wire errors stay untouched
  in `TaskboardError.message`. **[tool]** (`banned` `toast-text`: no literal in `attention.show(`)
- **M5** `Presentation` functions are pure and covered by vectors generated from the oracle (`dueMark`, `shortTime`,
  checklist indent, line-end caret). **[test]**
- **M6** Presentation boundary. The public API exposes only `Equatable`/`Sendable` presentation values (`StatusID`,
  `IssueID`, `CardFacts`, `ColumnFacts`, `SidebarRow`, `InspectorFacts`, `TimelineRow`, `DueValue`, `LocalMinute`, plain
  `String`). `JSString`, `BoardTask`, `TaskID`, `Status`, `Board` and every store, bridge and connector type stay
  internal: the core, store, integrations and install modules are `internal import`, never `public import` or
  `@_exported`. **[build]** (access control on imports) + **[tool]** (`banned` `presentation-boundary`)
- **M7** One command table. `AppCommand` (closed enum) + `CommandSpec` (title, system image, menu shortcut, router key,
  menu placement, surfaces) + `Gnome.isEnabled(_:on:)` and `Gnome.perform(_:on:)`. The intent methods on `Gnome` are the
  implementations behind `perform`; a new verb is a new `AppCommand` case, and the exhaustive switches force its spec,
  its enabled rule and its implementation. A `menuShortcut` carries command or control; a bare key is a `routerKey`.
  **[build]** (exhaustive switches) + **[test]** (every spec is complete; no bare menu shortcut)
- **M8** Async work is owned here: unstructured tasks are created only by `Gnome.spawn` (`Gnome.swift`). `index` is
  assigned only in `Gnome.receive(_:)`, and an intent never adopts `CommandResult.board`; the new snapshot arrives
  through `store.events()`. The sub-models (`Attention`, `IntegrationsModel`, `ContextModel`, `AutomationsModel`) never create tasks: `Gnome` hands them its
  `spawn` as a `Spawn` closure. **[tool]** (`banned` `model-owned-tasks`, `index-writer`) + **[build]** + **[test]**
- **M9** No `SwiftUI`, no `AppKit`: the model runs headless under `swift test` and the shell can change without it.
  **[tool]** (repo-checks `imports`, `layers`)
- **M10** Status names are derived (`Status.allCases`), never spelled: `StatusID` maps from the core's `Status`.
  **[tool]** (repo-checks `single-source`, R7)
- **M11** `Fixtures.swift` is the ONLY fixture path: `Gnome.preview(_:)` builds a model from hand-made presentation values
  (`PreviewBoard.seed`: the reference seed board plus the v0.2.0 features) for UI snapshot tests and the shell's
  inspect-only `GNOME_FIXTURE=1` mode. It touches no core, store or service; on it every write is a safe no-op except
  `setStatus`, which moves the fixture card. `Gnome.live()` never builds one, and product code never branches on
  `preview` except to serve the fixture. **[prose]**
- **M12** Updates ([ADR 0003](../../docs/adr/0003-app-updates.md)): `Gnome.update` (`UpdateState`) is written only by the intents in
  `Update.swift` (and the fixture initializer); `checkForUpdates(userInitiated:)` and `installUpdate()` are idempotent (a no-op while a
  check or an install is out) and the install needs an eligible bundle (a Release build directly in an Applications folder). The
  periodic check (10 s after launch, then every 6 h, while `gnome-update-auto` is on) is a `Gnome.spawn` loop that sleeps on the
  injectable `Attention.Timing`; a build that cannot install never polls. Views read `UpdateFacts`, never a `GnomeInstall` type.
  **[test]** (fake `gh`, `ManualTime`) + **[build]** (internal imports)
- **M14** The Done age window ([UI map](../../docs/adr/0002-ui-map.md) rows 13-14): `Gnome.filter` sets `BoardFilter.completedSince`
  to `clock.recentCutoff` (the start of the local day six days back, assigned only when it changes, so a minute tick
  re-evaluates no column) unless `showsAllCompleted` is on or the trimmed query is non-empty; the tag filter never lifts
  it. `BoardIndex.column` applies it to `.done` only, against `CardFacts.completedAt` (the last `completed` timeline `at`,
  else `updatedAt`, parsed once per snapshot with the model's zone), and counts the rest in `ColumnFacts.hiddenCount`;
  `ColumnFacts.count` includes them. `showsAllCompleted` is transient (written only by `showAllCompleted()` /
  `showRecentCompleted()`); the folded columns persist in `Preferences.collapsedColumns` (written only by
  `collapseColumn` / `expandColumn`). **[test]** (`CompletedWindowTests`, `CollapsedColumnsTests`)
- **M15** 定期実行 ([docs/AUTOMATIONS.md](../../docs/AUTOMATIONS.md)): `AutomationsModel` reads through `AutomationReader` (read-only; a manifest
  or record that does not parse is a value, never a crash) at launch, on app activation, when Settings appears and when the 定期実行 tab is selected, with a generation
  counter. `Gnome.automationsFacts` is the tab's one value (chips resolve cards in the current index); the task id -> touches index
  built from the same read feeds `TimelineRow.automation` in `InspectorFacts`, merged by time with the stored rows. A chip selects its
  card through `Gnome.openFromAutomations` (`open` only: Settings is a window, not a sheet). `Gnome.settingsTab` (`SettingsTab`, five
  tabs) is transient, written only by `selectSettingsTab(_:)`; `showAutomations(scheduler:run:)` sets it and bumps `settingsRequest`. Prompt and log text load lazily (256 KB / 300 lines).
  **[test]** (`AutomationsModelTests`, `AutomationReaderTests`)
