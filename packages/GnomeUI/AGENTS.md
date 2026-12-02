# GnomeUI

Scenes, commands and views: `GnomeScenes` (the whole app as a `Scene`), `GnomeCommands`/`CommandButton` (menus, context
menus and toolbar items derived from `AppCommand`), `MainWindow`, `Sidebar`, `Board` (toolbar, columns, cards), `Filters`
(the Filter menu and the active-filter bar), `HiddenColumns` (the panel), `ListLayout` (the List), `Pickers` (the status
and priority palette), `Inspector`, the sheets, Settings, `KeyboardRouter`. It depends on `GnomeModel` and `GnomeDesign` ONLY and reads `Equatable` presentation values. Views
render and forward; they decide nothing. Root rules ([AGENTS.md](../../AGENTS.md), A-rules) apply; these add to them.

- **U1** The inspector's scroll CONTENT, which holds everything that can hold a draft, is keyed `.id(issue.id)`. Drafts
  are view `@State` and are discarded by that identity, never cleared by hand; no draft lives in the model. The scroll
  view and the header and footer bars hold no state and are NOT keyed (they update in place: rebuilding them on every
  switch cost a fifth of it; the scroll position is reset explicitly), so a view with `@State` never goes there.
  **[prose]** + **[test]** (switching issues discards the composer draft and starts at the top)
- **U2** The toolbar and `.searchable` attach to the board (detail) content in `Board.swift`, never to the split view or
  the inspector, so they stay above the board under Liquid Glass. **[tool]** (`banned` `ui-toolbar-on-board`)
- **U3** Each of `.sheet`, `.confirmationDialog` and `.popover` is bound to model state, or to view-local `@State` that
  holds no domain data. The delete confirmation is ONE root `.confirmationDialog` in `MainWindow.swift`, driven by
  `gnome.deleteRequest`. **[tool]** (`banned` `ui-one-confirmation-dialog`) + **[prose]**
- **U4** A custom view provides the accessibility the system control would have given: a combined label from
  `Presentation`, actions for any drag-only operation, hidden decorative glyphs. **[prose]** + **[test]** (audit)
- **U5** Menu-bar items, context-menu items, toolbar items and keyboard shortcuts are DERIVED from `AppCommand` and
  `CommandSpec` through `CommandButton` and `GnomeCommands` (`Commands.swift`). Never hand-write
  `Button { gnome.x() }` plus `.keyboardShortcut` for a command that is in the table; add the case to the table.
  **[tool]** (`banned` `ui-table-shortcuts`: no literal shortcut key) + **[prose]**
- **U6** The module boundary is the rule: this target imports `GnomeModel` and `GnomeDesign` and nothing of ours, so no
  `JSString`, `BoardTask`, `TaskID` or store type can appear in a view (none is public API of `GnomeModel`). New data a
  view needs is a new presentation value in `GnomeModel`, not an import. The import itself is **[tool]** (repo-checks
  `imports`, `layers`: SwiftPM permits transitive imports, so the compiler alone does not stop it); the missing public
  types are **[build]**.
- **U7** Views never `await` and never create a task; a draft whose fate depends on a write uses the intent's `then:`
  completion. The one `await` is the `BrowserAuthorizer` closure in `IntegrationsPane.swift`. **[tool]** (A2)
- **U8** Strings come from `L10n`; user content is `Text(verbatim:)`. Keys have one owner each (UI map §4). **[tool]**
  (A6, A8)
- **U9** Updates ([ADR 0003](../../docs/adr/0003-app-updates.md)): the Gnome-menu item and the Settings / sheet buttons are the table's
  `.checkForUpdates` and `.installUpdate` through `CommandButton`; the sidebar offer row calls `gnome.presentUpdatePrompt()` and
  exists only while `gnome.updateFacts.offer` does; the release notes are plain text in `ReleaseNotesBox`. **[test]** (snapshots,
  the command-surface tests) + **[prose]**
- **U10** 定期実行: the fifth Settings tab (エージェント is the sixth, U13). `AutomationsPane` (`Automations.swift`, one column at the Settings width) reads
  `gnome.automationsFacts` and forwards verbs to `gnome.automations` / `gnome.openFromAutomations`; a chip also calls
  `openWindow(id: WindowID.main)`, and Settings stays open. File text (prompts, logs, summaries) is `Text(verbatim:)`, never
  Markdown. Settings opens on it only through `gnome.showAutomations(scheduler:run:)` (`AppCommand.showAutomations`, View menu
  only, or the card timeline row); `MainWindow` observes `settingsRequest` and calls `openSettings()`. `SettingsWindow` binds
  `TabView(selection:)` to `gnome.settingsTab`. **[test]** (snapshots, the command-surface tests)
- **U11** The palette (`Pickers.swift`) is the ONE `.onKeyPress` owner besides the inspector's description read view (A8): its
  arrows, digits and Return act on the focused search field of its own sheet, which the router cannot own (it ignores a window
  with an attached sheet and a focused text view). The handlers are on that field only and call `Gnome` intents
  (`movePickerHighlight`, `pickByDigit`, `pickHighlighted`); the sheet is bound to `gnome.picker` through `PaletteSheet`.
  **[tool]** (`banned` `ui-onkeypress` allowlist) + **[test]** (`PaletteKeys`, `PaletteInTheWindow`)
- **U12** The toolbar's Board | List switch is derived from the table's `.setLayout` rows (`LayoutSwitch`), the Filter menu and the
  active-filter bar from `Gnome.filterFacts` (`FilterMenuButton`, `FacetItems`, `FilterBar`); a menu item sets "selected", it
  never toggles blind. A custom-range or other popover holds only drafts in view `@State` (U3). Every issue drawn anywhere (a
  card, a list row, a hidden-panel row) gets its VoiceOver element from `issueAccessibility(card:gnome:)`, so the label and the
  move-to actions cannot differ between surfaces (U4). **[prose]** + **[test]** (snapshots, the command-surface tests)
- **U13** エージェント: the sixth Settings tab. `AgentSkillsPane` (`AgentSkillsPane.swift`, one column at the Settings width) reads
  `gnome.agentSkillsFacts` and forwards verbs to `gnome.agentSkills` (`appeared()` from `onAppear`, `reload()`, `setSkill`); it asks T3
  Code for nothing and reads no file itself (A1, A2). Titles, roots and skill names are `Text(verbatim:)`, the skills are `Chip`s in a
  `FlowLayout`, the change menu is a `Menu` of `Toggle`s. The run sheet's `RunSkillsRow` shows `RunForm.skills` directly under the
  message editor and is read-only. **[test]** (`AgentSkillsSnapshots`, `SheetSnapshots`)
