# GnomeModel

All app state and policy, with NO UI framework: `Gnome` (the one state owner and every intent), `AppCommand` (the command
table), `BoardIndex` (derived once per snapshot), the presentation values and functions (`Presentation`, `L10n`),
`Attention`, `LocalClock`, `Preferences`, `RunSession`, `IntegrationsModel`, `ContextModel`, `AutomationsModel`, `AgentSkillsModel`. It is the only module that talks to the
store, the integrations and the installer, and it hides all of them. Root rules ([AGENTS.md](../../AGENTS.md), A-rules)
apply; these add to them.

- **M1** `Gnome` state is `public private(set)`, except `query`, which `.searchable` binds, and the state of the
  files that own a feature (`filterSelection`, `picker`, `expandedHiddenRows`, `listGroupOverrides`, `update`:
  `public internal(set)`, written only by `Filters.swift`, `Pickers.swift`, `Columns.swift`, `Update.swift`). A new piece
  of state names its single writer in its doc comment. **[build]** (`private(set)`) + **[prose]**
- **M2** Prefer derived over stored. Before adding a stored property that mirrors other state, write the derivation;
  store it only if a transition rule is needed (a selected label is dropped from the label facet when it vanishes,
  because label names recur and ids do not). **[prose]**
- **M3** Every intent is idempotent: same status writes nothing, a drag that began or ended twice changes nothing,
  connecting while connected re-authorizes, disconnecting while disconnected is a no-op. **[test]**
- **M4** User-visible errors are mapped through `L10n` (`L10n.taskboardError`, `L10n.bridgeError`, `L10n.connectError`,
  `L10n.updateFailure`) or an `L10n` string; never text composed at the call site. Frozen MCP wire errors stay untouched
  in `TaskboardError.message`. **[tool]** (`banned` `toast-text`: no literal in `attention.show(`)
- **M5** `Presentation` functions are pure and covered by vectors generated from the oracle (`dueMark`, `shortTime`,
  checklist indent, line-end caret). **[test]**
- **M6** Presentation boundary. The public API exposes only `Equatable`/`Sendable` presentation values (`StatusID`,
  `PriorityID`, `IssueID`, `CardFacts`, `ColumnFacts`, `SidebarRow`, `InspectorFacts`, `TimelineRow`, `DueValue`,
  `LocalMinute`, `LocalDay`, `FilterFacts`, `PickerFacts`, `HiddenPanelFacts`, `ListGroupFacts`, plain `String`). `JSString`, `BoardTask`, `TaskID`, `Status`, `Board` and every store, bridge and connector type stay
  internal: the core, store, integrations and install modules are `internal import`, never `public import` or
  `@_exported`. **[build]** (access control on imports) + **[tool]** (`banned` `presentation-boundary`)
- **M7** One command table. `AppCommand` (closed enum) + `CommandSpec` (title, system image, menu shortcut, router key,
  menu placement, surfaces) + `Gnome.isEnabled(_:on:)` and `Gnome.perform(_:on:)`. The intent methods on `Gnome` are the
  implementations behind `perform`; a new verb is a new `AppCommand` case, and the exhaustive switches force its spec,
  its enabled rule and its implementation. A `menuShortcut` carries command or control; a bare key is a `routerKey`.
  **[build]** (exhaustive switches) + **[test]** (every spec is complete; no bare menu shortcut)
- **M8** Async work is owned here: unstructured tasks are created only by `Gnome.spawn` (`Gnome.swift`). `index` is
  assigned only in `Gnome.receive(_:)`, and an intent never adopts `CommandResult.board`; the new snapshot arrives
  through `store.events()`. The sub-models (`Attention`, `IntegrationsModel`, `ContextModel`, `AutomationsModel`, `AgentSkillsModel`) never create tasks: `Gnome` hands them its
  `spawn` as a `Spawn` closure. **[tool]** (`banned` `model-owned-tasks`, `index-writer`) + **[build]** + **[test]**
- **M9** No `SwiftUI`, no `AppKit`: the model runs headless under `swift test` and the shell can change without it.
  **[tool]** (repo-checks `imports`, `layers`)
- **M10** Status names are derived (`Status.allCases`), never spelled: `StatusID` maps from the core's `Status`.
  **[tool]** (repo-checks `single-source`, R7)
- **M11** `Fixtures.swift` is the ONLY fixture path: `Gnome.preview(_:)` builds a model from hand-made presentation values
  (`PreviewBoard.seed`: the reference seed board plus the v0.2.0 features) for UI snapshot tests and the shell's
  inspect-only `GNOME_FIXTURE=1` mode. It touches no core, store or service; on it every write is a safe no-op except
  `setStatus` (moves the fixture card) and `setPriority` (re-marks it). `Gnome.live()` never builds one, and product code never branches on
  `preview` except to serve the fixture. **[prose]**
- **M12** Updates ([ADR 0003](../../docs/adr/0003-app-updates.md)): `Gnome.update` (`UpdateState`) is written only by the intents in
  `Update.swift` (and the fixture initializer); `checkForUpdates(userInitiated:)` and `installUpdate()` are idempotent (a no-op while a
  check or an install is out) and the install needs an eligible bundle (a Release build directly in an Applications folder). The
  periodic check (10 s after launch, then every 6 h, while `gnome-update-auto` is on) is a `Gnome.spawn` loop that sleeps on the
  injectable `Attention.Timing`; a build that cannot install never polls. Views read `UpdateFacts`, never a `GnomeInstall` type.
  **[test]** (fake `gh`, `ManualTime`) + **[build]** (internal imports)
- **M14** The Done age window ([UI map](../../docs/adr/0002-ui-map.md) rows 13-14): `Gnome.filter` sets `BoardFilter.completedSince`
  to `clock.recentCutoff` (the start of the local day six days back, assigned only when it changes, so a minute tick
  re-evaluates no column) unless `showsAllCompleted` is on or the trimmed query is non-empty; no facet of the Filter menu
  lifts it. `BoardIndex.column` applies it to `.done` only, against `CardFacts.completedAt` (the last `completed` timeline `at`,
  else `updatedAt`, parsed once per snapshot with the model's zone), and counts the rest in `ColumnFacts.hiddenCount`;
  `ColumnFacts.count` includes them. `showsAllCompleted` is transient (written only by `showAllCompleted()` /
  `showRecentCompleted()`); the hidden columns persist in `Preferences.hiddenColumns` (written only by `hideColumn` /
  `showColumn`). **[test]** (`CompletedWindowTests`, `HiddenColumnsTests`)
- **M15** 定期実行 ([docs/AUTOMATIONS.md](../../docs/AUTOMATIONS.md)): `AutomationsModel` reads through `AutomationReader` (read-only; a manifest
  or record that does not parse is a value, never a crash) at launch, on app activation, when Settings appears and when the 定期実行 tab is selected, with a generation
  counter. `Gnome.automationsFacts` is the tab's one value (chips resolve cards in the current index); the task id -> touches index
  built from the same read feeds `TimelineRow.automation` in `InspectorFacts`, merged by time with the stored rows. A chip selects its
  card through `Gnome.openFromAutomations` (`open` only: Settings is a window, not a sheet). `Gnome.settingsTab` (`SettingsTab`, six
  tabs) is transient, written only by `selectSettingsTab(_:)`; `showAutomations(scheduler:run:)` sets it and bumps `settingsRequest`. Prompt and log text load lazily (256 KB / 300 lines).
  **[test]** (`AutomationsModelTests`, `AutomationReaderTests`)
- **M16** The Filter menu (`Filters.swift`): four facets (statuses, priorities, labels, created date) in `Gnome.filterSelection`,
  transient like `query`; OR inside a facet, AND across facets and with the query (`BoardFilter.admits`, one set lookup or
  comparison per card on its presentation values; the query alone goes through the core `TaskFilter`). Every intent is a
  `set...(selected:)` / `clear...` that writes only a change. The Created facet is a preset (a rolling window ending at
  `clock.now`: `LocalClock.cutoff(for:)`, calendar arithmetic, so only a preset reads the minute) or a custom range of
  `LocalDay`s compared with `CardFacts.createdDay` (the day in the model's zone, both ends inclusive). `filterFacts` is the one
  value of the menu and the active-filter bar (chips). **[test]** (`FilterTests`)
- **M17** The palettes (`Pickers.swift`): `Gnome.picker` (`PickerRequest`: kind, target issues, search, highlight) opened by
  `AppCommand.changeStatus` / `.changePriority`; `pickerFacts` has the rows (statuses 1-7, priorities 0-4), filtered by the
  trimmed, lowercased search against the name in EITHER language. A pick calls `setStatus` / `setPriority` and closes it; Esc
  closes it before the inspector; a sheet or the delete confirmation opening, or its targets being deleted, closes it.
  **[test]** (`PickerTests`)
- **M18** Hidden columns, the hidden panel and the List (`Columns.swift`): `visibleStatuses`, `hiddenPanel` and `listGroups` are
  derived from `Preferences.hiddenColumns`, the status facet and `index.column(_:matching:)`; hiding a column changes no issue
  and no count. The panel's expansion (`expandedHiddenRows`) and the list's disclosure (`listGroupOverrides`) are transient;
  hiding or showing a column resets its own. **[test]** (`HiddenColumnsTests`)
- **M19** Required skills (`RequiredSkills.swift`, `AgentSkillsModel.swift`; Settings > エージェント, UI map row 49e): the skills a hand-off
  MUST use, per T3 Code project. `Preferences.requiredSkills(projectID:title:root:)` is the ONE resolver (the explicit choice in
  `gnome-required-skills`, an empty list included, else `RequiredSkillPolicy.defaultSkills`: a project titled `ranga` or rooted in a
  `ranga` folder requires `ranga-ship`); the run sheet (`RunForm.skills`, recomputed with the project) and the Settings pane both
  call it. The skills are applied through the MESSAGE: `RunSession.start()` sends `messageWithRequiredSkills(trimmed, skills:)`, a
  directive appended to the trimmed message (agent-facing wire text, so a constant and not an `L10n` entry); the editable message,
  the title, the run record and the bridge contract are unchanged. `Preferences.projectCache` (`gnome-t3-projects`: the project list
  and when) is written only by `Gnome.noteCatalog(_:)`, which every catalog fetch calls (the run sheet and the pane), so Settings
  lists projects without T3 Code running; the pane refreshes it through the model when it appears and the cache is missing or older
  than an hour, and the installed skills are read off the main actor (`discoverSkills`, never on the main actor). A toggle
  (`AgentSkillsModel.setSkill`) writes the explicit choice and is idempotent. **[test]** (`RequiredSkillsTests`,
  `AgentSkillsModelTests`, `RunDialogTests`)
