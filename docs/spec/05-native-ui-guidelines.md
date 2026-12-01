# 05 - Native macOS UI guidelines (SwiftUI + AppKit, Liquid Glass)

Audience: implementers of the native Gnome app. Scope: how to keep the reference's visual language (`02-design-system.md`, `reference/style.css`) and Linear's information architecture while using native macOS components, behaviors and motion. Where this document and `02`/`03` disagree about *how a widget is built*, this document wins; where they disagree about *what a value is* (colors, sizes, strings, behavior rules), `02`/`03` win. Behavior details for the newer features (sub-issues, timeline, composer, due, checklists) were read directly from `reference/app.js` and `reference/style.css`, because `02`/`03` predate them.

Owner direction (2026-11, verbatim intent): keep design language and Linear IA, but never bend native components, behaviors or animations to reproduce web widgets. Every deviation from the reference is therefore listed in section 3 ("Intentional change") so it can be reviewed.

Evidence tags: **[SDK]** = symbol and `@available` read from `MacOSX26.5.sdk` swiftinterfaces (`SwiftUI.framework`, `SwiftUICore.framework`, AppKit headers) on this machine. **[WWDC]** = Apple WWDC25 session transcript. **[Linear]** = Linear docs/changelog. **[?]** = plausible but unverified, must be proven in a spike (section 7).

---

## 0. Decisions at a glance

1. Deployment target **macOS 26.0**, Xcode 26.6 / Swift 6.3 language mode, SwiftUI-first with a small set of AppKit-backed controls (section 1.2).
2. One `Window` scene (not `WindowGroup`) + `NavigationSplitView` (sidebar / board) + `.inspector` for the issue detail; native `Settings` scene (⌘,) replaces the settings modal; `.sheet` replaces New-issue and Run dialogs.
3. Two-layer rule: **chrome** (sidebar, toolbar, search, buttons, menus, sheets, Settings) is system-drawn Liquid Glass; **content** (board, cards, chips, inspector body, timeline) is custom-drawn with the reference tokens. No glass on content, no custom backgrounds on chrome.
4. Palette and metrics from the reference are preserved as asset-catalog colors (light/dark/high-contrast) and fixed point sizes; font becomes **SF Pro** (system) with automatic Hiragino fallback instead of Inter.
5. Accent `#5e6ad2` is set as `AccentColor` and forced with `.tint` at the root.
6. Board: `LazyVStack` per column inside one horizontal `ScrollView`, custom card view, `.draggable` + `.dropDestination`, plus `onDragSessionUpdated` (macOS 26) to detect drag end and to hold off file-poll refreshes during a drag.
7. All multi-line text surfaces (title, description editor, comment composer, new-issue fields, run message) use one shared `NSTextView`-backed `GrowingTextView`; single-line fields use SwiftUI `TextField`. This is the IME/Return/placeholder/auto-grow answer.
8. Status select and provider picker become native `Menu`/`Picker` (menus can show icons, so the web-only custom picker is dropped); due date uses native `DatePicker`; delete uses `.confirmationDialog`.
9. Toast stays (it is the only non-blocking feedback the reference has) as a glass capsule HUD; system notification + `NSDockTile.badgeLabel` for out-of-window events.
10. Do not add Linear features the reference lacks (command menu, peek, display options, bulk select, priority, assignee). Section 2.3 lists them for an owner decision.

---

## 1. Platform baseline

### 1.1 What macOS 26 "Tahoe" changes for app chrome

Rebuilding with the Xcode 26 SDK gives standard components the Liquid Glass look with no code: floating glass sidebars, a glass toolbar whose items are auto-grouped, glass sheets/menus/popovers, taller and rounder controls, concentric window corners, and a **scroll edge effect** (soft fade/blur) where scrolling content meets a toolbar or accessory. Custom backgrounds behind toolbars/sheets/sidebars interfere with it and should be removed [WWDC 323, 310]. Glass is for the navigation/control layer that floats above content, never for content; never stack glass on glass; tint only the primary action [WWDC 219]. Reduce Transparency, Increase Contrast and Reduce Motion are applied by the system to glass automatically [WWDC 219].

| Capability | API | Min OS | Evidence | Use in Gnome |
|---|---|---|---|---|
| Split layout | `NavigationSplitView`, `.navigationSplitViewColumnWidth(min:ideal:max:)`, `SidebarCommands` | 13 / 11 | [SDK] | Sidebar 232 ideal (200-300), board detail |
| Detail pane | `.inspector(isPresented:)`, `.inspectorColumnWidth(min:ideal:max:)` | 14 | [SDK] | Issue detail (replaces the 520pt overlay) |
| Window | `Window` scene, `.defaultSize`, `.windowResizability`, `.windowToolbarFullScreenVisibility(.visible)`, `.windowToolbarStyle` | 13 / 15 | [SDK] | Single-instance main window |
| Window bg | `.containerBackground(_:for: .window)`; `.windowBackground` shape style | 15 / 14 | [SDK] | Content color `--bg` behind the board without a ZStack |
| Window drag | `WindowDragGesture`, `.windowBackgroundDragBehavior` | 15 | [SDK] | Only for any custom (non-toolbar) header; native title/toolbar already drags |
| Toolbar | `.toolbar`, `ToolbarSpacer`, `.sharedBackgroundVisibility`, `DefaultToolbarItem(kind: .search/.sidebarToggle/.title)`, `.toolbar(removing: .title)` | 26 / 15 / 14 | [SDK] | Filter chip, search, New issue |
| Search | `.searchable(text:placement:prompt:)`, `.searchFocused`, `.searchToolbarBehavior` | 11 / 15 / 26 | [SDK] | Toolbar search; `/` focuses it |
| Glass | `.glassEffect(_:in:)`, `GlassEffectContainer`, `.buttonStyle(.glass / .glassProminent)`, `.buttonSizing`, `ConcentricRectangle` | 26 | [SDK] | Toast HUD; prominent toolbar button |
| Edge/safe area | `.scrollEdgeEffectStyle(_:for:)`, `.backgroundExtensionEffect()`, `.safeAreaBar(edge:)` | 26 | [SDK] | Inspector footer bar; hard edge only if needed |
| Settings | `Settings` scene, `SettingsLink`, `openSettings` | 11 / 14 | [SDK] | General / Integrations / MCP |
| Menus | `.commands`, `CommandGroup(replacing: .newItem)`, `InspectorCommands`, `TextEditingCommands`, `@FocusedValue` / `.focusedSceneValue` | 11 / 14 | [SDK] | Menu bar actions enabled by selection |
| Context menu | `.contextMenu` | 11 | [SDK] | Card right-click |
| Drag & drop | `.draggable`, `.dropDestination(for:isTargeted:)` | 13 | [SDK] | Card to column |
| Drag session | `.onDragSessionUpdated`, `DragSession.Phase` (`.ended`, `.dataTransferCompleted`), `.dragContainer`, `.dragConfiguration`, `.onDropSessionUpdated`, `.dropConfiguration` | **26** | [SDK] | Drag end detection, pause polling |
| Text | `TextEditor` (String), `TextSelection` (15), `TextEditor(AttributedString)` (26), `.textEditorStyle`, `.scrollContentBackground` | 11 / 15 / 26 | [SDK] | See limits below |
| Keys | `.onKeyPress`, `.focusable`, `.focusEffectDisabled`, `.keyboardShortcut`, `.onExitCommand`, `.onDeleteCommand`, `.onMoveCommand`, `.defaultFocus` | 14 / 10.15 | [SDK] | Card activation, `c`, Esc, delete |
| Dialogs | `.confirmationDialog`, `.presentationSizing`, `.sheet`, `ContentUnavailableView`, `.pointerStyle` | 12 / 15 / 14 / 15 | [SDK] | Delete confirm, sheets |
| Typography | `.lineHeight(_ : AttributedString.LineHeight?)` | 26 | [SDK] | 1.45 line height (verify case names in Xcode) |
| AppKit | `NSTextView`, `NSDockTile.badgeLabel`, `NSApp.applicationIconImage`, `UNUserNotificationCenter`, `NSGlassEffectView` (26, not needed), `prefersCompactControlSizeMetrics` (26) | - | [SDK] | Text engine, badge, notices |
| Not used | `MenuBarExtra`, `Table`, `TabView` as app navigation | - | - | Board is not tabular; no menu-bar presence |

`TextEditor` limits (all macOS): plain `String` only (until the macOS 26 attributed overload), no placeholder, no intrinsic/auto-grow height, no hook to intercept Return or Cmd+Return, background must be hidden with `.scrollContentBackground(.hidden)`, no control over spellcheck/autocorrect smartness, and IME marked-text can be disturbed if the bound string is rewritten while composing [?]. These are exactly the reference's needs (auto-grow `autosize`, Enter-blur title, Cmd+Enter send, `isComposing` guards), hence `GrowingTextView` below.

### 1.2 Shared AppKit-backed control (the only custom representable)

`GrowingTextView: NSViewRepresentable` wrapping `NSTextView` in a non-scrolling container: binds `String`, publishes content height (auto-grow with min/max, e.g. composer max 240), placeholder drawn when empty, font/color tokens, `isRichText = false`, quote/dash substitution off, undo on, per-use `spellcheck` flag (off for the run message), and a `keyBehavior` enum that maps *after IME resolution* (`doCommand(by:)` / `insertNewline`, gated by `hasMarkedText()`): `.returnCommits` (panel title), `.returnNewline_cmdReturnSubmits` (composer, description, run message), `.returnMovesFocus` (new-issue title). Commit semantics stay as in the reference: write to the model on blur / explicit submit, never while `hasMarkedText()`, and never overwrite the text while the view is first responder (reference `setFieldValue` rule).

### 1.3 Deployment target: macOS 26.0

| Reason | Detail |
|---|---|
| Features that exist only on 26 and matter here | `onDragSessionUpdated`/`DragSession.Phase` (fixes drag-end detection, section 6), `DefaultToolbarItem`/`ToolbarSpacer`/`searchToolbarBehavior` (toolbar layout control), `glassEffect`/`GlassEffectContainer` (toast), `scrollEdgeEffectStyle`, `safeAreaBar`, `lineHeight`, attributed `TextEditor` [SDK] |
| One look to QA | Targeting 15 means two visual matrices (Sequoia materials + Tahoe glass) and `#available` forks in toolbar, sheets, buttons. An app built with the 26 SDK on 15 still gets the old look |
| No compatibility cost | The deployment target is macOS 26; install location is `~/Applications` |
| Opt-out is not a plan | `UIDesignRequiresCompatibility` is documented for iOS and, per Apple Developer Forums, being retired; do not rely on it for macOS [forum-sourced, low confidence] |
| If Sequoia is ever needed | Gate only: `onDragSessionUpdated`, `glassEffect`, `searchToolbarBehavior`, `ToolbarSpacer`, `scrollEdgeEffectStyle`, `safeAreaBar`, `lineHeight`; everything else in this document is macOS 14/15 API |

Set `MACOSX_DEPLOYMENT_TARGET = 26.0`, `SWIFT_VERSION = 6`, model types `@MainActor @Observable`, file IO and the 1.5 s poll off the main actor with snapshot publication.

---

## 2. Linear's information architecture, and what Gnome mirrors

### 2.1 Verified Linear facts (sources in section 8)

| Area | Linear behavior | Source |
|---|---|---|
| Sidebar IA | Inbox, My Issues, Workspace (projects/views), per-team (Issues, Cycles, Projects), Favorites; sidebar collapsible with `[`; translucent sidebar on macOS since 2022; March 2026 refresh dims the sidebar slightly so content stands out | enablement guide, 2022-03-15, 2026-03-12, collapsible-sidebar changelog (search snippet, page marked unpublished) |
| Search / navigation | `/` searches; also accepts an issue id (`LIN-123`); `Cmd+K` command menu runs any action; `?` lists shortcuts | enablement guide, 2019-12-18 |
| Create | `C` opens the create modal; modal holds title, description and property pickers; "Create more" toggle re-opens a fresh draft; drafts autosave | docs/creating-issues, 2021-02-25 |
| Statuses | Default workflow Backlog, Todo, In Progress, Done (+ Canceled); statuses are board columns, ordered first to last | docs/issue-property, docs/board-layout |
| Board | Columns group by status; `+` in a column header creates in that status; cards omit the description; display options choose which properties appear on a card; Space previews a hovered card; mouse drop places the card where dropped, `S`/command-menu status change puts it at the top of the new column; manual order is the board default | docs/board-layout, docs/display-options |
| Due date | `Shift+D`; icon red when due today or overdue, orange within a week, gray otherwise | docs/issue-property |
| Issue view | Description, then "+ Add sub-issues" under it, then activity (status changes and comments in one chronological feed, consecutive events grouped); composer "Leave a comment..." at the bottom, sent with the button or `Ctrl/Cmd+Enter` (a 2026 preference lets plain Enter send) | docs/parent-and-sub-issues, docs/comment-on-issues, 2025-04-03, 2026-03-12 |
| Sub-issues | Created from the issue view, command menu, or by converting a checklist; can be shown/hidden in lists via Display options; optional parent/sub auto-close | docs/parent-and-sub-issues, 2022-06-30, 2024-09-06 |
| Context menu | Right-click on an issue changes its properties | 2020-08-26 |
| Peek | Space on a list/board row opens a preview; Space again closes | docs/peek (search result) |

### 2.2 What Gnome mirrors at the IA level (all already in the reference)

| IA element | Gnome treatment (keep) |
|---|---|
| Single workspace, one team, ids `TB-n` | Workspace row + "Issues" nav with total count (Linear: team Issues) |
| Four statuses as ordered board columns with per-column `+` and count | Keep exactly; status-change moves card to the top (`updatedAt` desc), same as Linear's `S` behavior. *Superseded 2026-12-01 ([UI map](../adr/0002-ui-map.md) rows 12-14b): seven statuses, columns can be hidden into a "Hidden columns" panel, plus a List layout.* |
| Cards: id, title, labels (tags), due, no description | Keep; card meta (checklist progress, due) mirrors Linear display properties |
| Labels as a facet list with counts | Keep as sidebar tag list; single-select filter with toolbar crumb. *Superseded 2026-12-01 ([UI map](../adr/0002-ui-map.md) rows 6, 9a-9c): the sidebar has no label list; the toolbar's Filter menu (Status, Priority, Labels, Created) and the active-filter bar replace it, and the UI says "labels", not "tags".* |
| Issue view order: title, description, properties, sub-issues, activity, composer | Keep order in the inspector |
| Activity = one chronological feed of system events and comments | Keep (created / run / completed / reopened / comment) |
| `c` create, `/` search | Keep verbatim (both verified Linear keys) |
| Description saves automatically; comments need explicit send | Keep (commit on blur vs Cmd+Enter) |

### 2.3 Linear features the reference does NOT have (new features: owner decides; default = do not build)

Command menu (`Cmd+K`) and its contextual actions; Peek (Space) as a separate preview from open; Display options (grouping, ordering, per-card properties, show/hide sub-issues); bulk selection (`X`) and bulk actions; per-property single-key shortcuts (`S` status, `L` labels, `Shift+D` due, `Shift+V` display); `Cmd+Shift+O` sub-issue editor and checklist-to-sub-issue conversion; priority, assignee, estimate, cycles, projects; "Create more" toggle and cross-device drafts; manual drag ordering inside a column; due-date "orange within a week" tier; Enter-to-send comment preference; parent/sub-issue auto-close; swimlanes; reactions/threads/inline comments; right-click menu *beyond* existing actions. Recommendation: the macOS menu bar plus a context menu that only re-exposes existing actions (rows 20 and 47 below) deliver Linear-grade discoverability without new product scope; `Cmd+K` is the first candidate if the owner wants one.

---

## 3. Reference element to native implementation

Legend for the last column: **keep** = token/metric preserved; **CHANGE** = intentional deviation from the reference, to the macOS idiom.

### 3.1 Window and chrome

| # | Reference element | Native implementation (decisive) | Tokens preserved | Behavior change / note |
|---|---|---|---|---|
| 1 | Window `hiddenInset`, 1280x800, min 720x480 | `Window("Gnome", id: "main")` scene, `.defaultSize(1280x800)`, `.windowResizability(.contentMinSize)` with `minWidth 900, minHeight 560`, `.windowToolbarFullScreenVisibility(.visible)`; `.toolbar(removing: .title)` for the title-less look | default size | CHANGE min size 720 to 900: sidebar 232 + inspector min 380 + at least ~1.5 board columns. Alt: keep 720 and auto-hide sidebar when inspector opens |
| 2 | Drag strips (`app-region: drag`, 44pt) | None. Native title bar + toolbar are draggable; traffic lights are system-placed | - | CHANGE: no custom strips. `WindowDragGesture` only for a custom header |
| 3 | Sidebar 232pt, `--sidebar` opaque | `NavigationSplitView` sidebar `List(selection:)` `.listStyle(.sidebar)`, `.navigationSplitViewColumnWidth(min: 200, ideal: 232, max: 300)` | 232 ideal, 8pt insets, row font 13 | CHANGE: glass/translucent system sidebar replaces `--sidebar` (Linear itself uses a translucent macOS sidebar). Remove any manual background |
| 4 | Workspace row (mark + "Gnome", 600) | First `List` row, `.selectionDisabled()`, `Label { Text("Gnome").fontWeight(.semibold) } icon: { WorkspaceMark() }` (3 rounded rects, custom `Shape`) | mark geometry, 13/600 | none |
| 5 | Nav item "Issues" + total count | `Label("Issues", icon: NavIssuesGlyph)` row, `.badge(total)`, tag `.all` | glyph geometry (lines 10/10/6), count in secondary | CHANGE: selected look is the system selection capsule, not `--raised` + inset ring |
| 6 | Tag filter list (dot + label + count, toggle, single-select) | `Section { ForEach(tags) { Label { Text(tag) } icon: { TagDot(color) }.badge(count).tag(SidebarItem.tag(tag)) } }`; selection is `SidebarItem?` (`.all` or `.tag`) | tag palette, order (count desc, `localizedCompare`), counts over all tasks | CHANGE: re-click no longer toggles off (selection semantics); clearing = pick "Issues" or the toolbar chip x. Pressed accent ring dropped |
| 7 | Sidebar footer "設定" | `SettingsLink { Label("設定", gear) }` row pinned with `.safeAreaInset(edge: .bottom)` | gear glyph (SF `gearshape` ok) | Kept for IA/discoverability; `Cmd+,` is the primary path. HIG sidebars text could not be machine-read; if design review rejects a bottom bar, delete these 4 lines |
| 8 | Topbar (44pt, hairline) | Window toolbar: `ToolbarItem(.navigation)` filter chip (conditional), `DefaultToolbarItem(kind: .search)`, `ToolbarSpacer`, `ToolbarItem(.primaryAction)` New issue | - | CHANGE: system toolbar replaces `.topbar`; no bottom hairline (scroll edge effect instead) |
| 9 | Crumb: tag chip with x | `ToolbarItem(.navigation)`, `.sharedBackgroundVisibility(.hidden)`, custom chip (dot + label + xmark `Button`, aria "タグの絞り込みを解除"), shown only when filtered | chip metrics (22pt, 6 radius, 11.5pt) | none |
| 10 | Search 240pt, "Search issues", live filter, Esc clears | `.searchable(text: $query, placement: .toolbar, prompt: "Search issues")` on the split view; `@FocusState`+`.searchFocused` for `/`; no debounce (filter precomputed, section 6) | placeholder string, match rule | CHANGE: native field styling and Esc handling; `Cmd+F` also focuses |
| 11 | "New issue" primary button, status `todo` | `Button { Label("New issue", systemImage: "plus") }`, `.buttonStyle(.borderedProminent).tint(.gnomeAccent)`, `.keyboardShortcut("n")` | accent `#5e6ad2`, label | CHANGE: glass-prominent toolbar capsule; hover/pressed handled by system (the dark-mode lighter `accent-hover` is dropped for native buttons) |

### 3.2 Board

| # | Reference element | Native implementation | Tokens preserved | Behavior change / note |
|---|---|---|---|---|
| 12 | Board: 4 columns, gap 10, pad `12 16 16`, min col 232, horizontal scroll | `ScrollView(.horizontal)` + custom `BoardLayout: Layout` (equal widths, clamped to >= 232, gap 10); `.containerBackground(Color.gnomeBg, for: .window)` | gap, padding, min width, `--bg` | none |
| 13 | Column header 36pt: status icon, name 500, count 12, `+` | `HStack`: `StatusIcon`, `Text(name)`, `Text(count)`, `Spacer`, `Button(systemImage: "plus")` `.buttonStyle(.plain)` 28pt hit area, `.help(...)`, accessibility label "{Status}にissueを追加" | 36pt, 13/500, 12 secondary | none (SF `plus` replaces `ui-plus.svg`) |
| 14 | Column body: scroll, gap 8, pad `2 4 8`, sorted `updatedAt` desc | `ScrollView { LazyVStack(spacing: 8) { ForEach(column.cards) { CardView } } }`, stable `id` | gap, padding | no empty-state text (unchanged) |
| 15 | Card: padding `10 12`, border, radius 6, hover, selected, is-new halo, dragging 0.4 | `Button(action: select) { CardContent }.buttonStyle(CardStyle())`; `CardStyle` draws bg `--card`, 1pt `--border`, radius 6; hover via `.onHover` to `--card-hover`/`--border-strong`; selected = accent border; `is-new` = 2pt accent halo fading out over the last 0.4 s of the 6 s window | all card tokens, 13.5/500/1.4 title, 12 id | CHANGE: system focus ring replaces the 2pt `--ring`; Button gives Space/Return activation and VoiceOver for free |
| 16 | Card meta row (checklist progress, due) | Trailing `HStack` of two 12pt glyph+text items, tabular digits; due text per `dueLabel` (今日/明日/M/d/yyyy/M/d + time), overdue `--danger`; `accessibilityLabel` keeps "期限切れ ..." / "チェックリスト n/m" | `meta-*` colors, 12pt glyphs | calendar = SF `calendar`; checklist square glyphs stay custom (SF has no 3pt-radius square at that weight) |
| 17 | Tag and link chips | Custom `Chip` view (22pt, radius 6, border, 11.5pt) in a wrapping `Layout`; favicon 14pt image or letter tile; tooltip `.help("label\nurl")` | chip tokens, tag palette, fav-tile | none; the card is the only click target (unchanged) |
| 18 | Agent marker on card | `Image(sparkleGlyph)` 14pt secondary with `.help("エージェント実行 N件")` | glyph geometry (custom, SF `sparkle` is not identical) | none |
| 19 | Drag and drop (HTML5, drop on whole column, `.over` highlight, polling paused) | `CardView.draggable(TaskRef)` (custom `Transferable`, exported UTType); `ColumnView.dropDestination(for: TaskRef.self, isTargeted:)` on the whole column incl. header and empty area (`.contentShape(Rectangle())`); `.onDragSessionUpdated` toggles `model.isDragging` (pauses applying poll results) and clears state on `.ended`/`.dataTransferCompleted`; source card at 0.4 opacity via a `draggedID` | `--card-hover` + `--border-strong` target highlight, 0.4 dim | CHANGE: system drag preview and spring-back on cancel. Optional: card lands at top of target with a short `snappy` transition |
| 20 | Context menu on card (none in reference) | `.contextMenu`: 開く, "Move to" submenu (4 statuses with icons), エージェントで実行…, Delete… | - | NEW but zero new capability: re-exposes existing actions (see 2.3). Owner may drop |
| 21 | Empty states | None, as in the reference. 0-result filter shows four empty columns | - | Optional owner decision: `ContentUnavailableView.search` only when a filter yields 0 total |

### 3.3 Detail (inspector)

| # | Reference element | Native implementation | Tokens preserved | Behavior change / note |
|---|---|---|---|---|
| 22 | Panel: fixed 520pt overlay, no reflow, no animation, Esc closes, click blank board closes | `.inspector(isPresented:)` bound to `selection != nil` (set to nil on dismiss), `.inspectorColumnWidth(min: 380, ideal: 520, max: 720)`, applied to the detail column root; `.onExitCommand` closes; blank-board click clears selection via a background tap gesture | `--bg`, 520 ideal, paddings `20 24 24` | CHANGE (reasons: native resize/persist width, system reveal animation, glass layering, toolbar and search stay reachable instead of being covered). Board reflows, so narrow windows scroll the board horizontally. Alt: `HStack`/`overlay` trailing pane (exact reference, but custom animation, no resize, manual a11y) |
| 23 | Panel head: id, parent crumb, close x | First row of inspector content: id `Text` (12 secondary), parent `Button` "TB-3 title ›" (select parent), `xmark` close at trailing | 12pt secondary, separator `›` | none; header sits below the toolbar safe area, so the 44pt alignment trick is unnecessary |
| 24 | Title textarea 20/600 | `GrowingTextView(.returnCommits)`, placeholder "Issue title", no ring | 20/600, no border | drop `-0.3px` tracking (SF Pro Display tightens itself) |
| 25 | Description: view mode (checkbox rows) / edit mode | View: `VStack` of rows, plain `Text(verbatim:)` lines plus `Toggle(.checkbox)` rows (indent `min(indent,12)*7`, checked text secondary); tap on a row enters edit with caret at that row's end (`TextSelection`/`GrowingTextView` selection); edit = `GrowingTextView(.returnNewline)`; blur commits; toggling a box calls `toggleChecklistItem` directly | 13/1.55, `--muted`, accent checkbox (via `.tint`) | CHANGE: native checkbox look instead of the 14pt custom box; click-to-caret mapping (`descCaret`) is replaced by line-end caret. No Markdown rendering exists in the reference and none is added |
| 26 | Status select (icon + select) | `Menu { Picker("", selection: $status) { ForEach(Status.allCases) { Label($0.name, image: $0.menuImage) } }.pickerStyle(.inline) } label: { StatusChip }`, `.menuStyle(.button).buttonStyle(.borderless)` chip (the SDK's own deprecation text recommends this pair) | status icon art/colors, 13/500, chip 28pt | CHANGE: native menu with checkmark. Menu items need pre-rendered `NSImage`s (pitfall 11) |
| 27 | Due: date input + time input + clear | Row: `calendar` glyph + (nil: "期限を追加" button that sets today) or `DatePicker(.compact, [.date])` + optional "時刻を追加" revealing `[.hourAndMinute]` + `xmark` "期限を外す"; `.environment(\.locale, ja_JP)`; overdue = `--danger` | overdue color, date-only vs date+time semantics | CHANGE: native pickers; `DatePicker` cannot be nil so absence is a separate state |
| 28 | Tag editor (chips + inline input; Enter or `,`; split on `,、`) | Wrapping `Layout` of removable `Chip`s + `TextField("タグを追加")`; `.onSubmit` and `onChange` for `,`; split `[,、]` at commit | chips, 28pt row, tag icon | none; do not treat `、` as a trigger while composing |
| 29 | Link rows + URL input | Row: favicon 16, title (`Button` opening https via `NSWorkspace`, plain text for http), `取得失敗` badge (warn, `.help(reason)`), `xmark`; `TextField("URLを追加")` + `.onSubmit` (clear only on success) | `link-row` 36pt, radius 6 | none |
| 30 | Sub-issues: header + `d/t` + `+`; rows (icon, title, id); inline add | `Section`-like block: `Text("サブイシュー")`, count, `Button(systemImage:"plus")`; rows are `Button`s that set `selection` (parent/child navigation = selection change); add row = `TextField("タイトル")`, Enter adds (status `todo`, parent set), Esc/empty blur cancels | 32pt rows, 13/12, `sec` spacing 24 | none |
| 31 | Timeline (`作成`, run, `完了` + report card, `再開`, comment cards) | Custom `LazyVStack` of 24pt rows (icon 16, label, time `M/d HH:mm` ja_JP fixed) and 8-radius cards (`--card`, border); run row has "T3 Code で開く" borderless accent button; comment checklists read-only (disabled boxes at 60% accent mix) | all `tl-*` tokens | none; no event grouping needed (few kinds) |
| 32 | Composer: rounded box, textarea max 240, round send button | `GrowingTextView(.returnNewline_cmdReturnSubmits)` max 240 in an 8-radius `--card` container with accent focus border; send = `Button(systemImage:"arrow.up")` `.buttonBorderShape(.circle)`, disabled when empty; `Cmd+Return` sends; refocus after send | 8 radius, 28pt send, accent | CHANGE: border/ring on focus uses the system ring + accent border |
| 33 | Footer: エージェントで実行 / Delete | `.safeAreaBar(edge: .bottom)` content: `Button(sparkle) "エージェントで実行"` (accent glyph), `Spacer`, `Button("Delete", role: .destructive)` | 10/24 padding, labels verbatim | CHANGE: bar gets the system scroll-edge treatment |
| 34 | Delete confirmation (inline `削除しますか?` + キャンセル/削除する) | `.confirmationDialog("削除しますか?", isPresented:, titleVisibility: .visible) { Button("削除する", role: .destructive) { ... } }` (Cancel is automatic, label "キャンセル" via localization) | strings verbatim | CHANGE: system dialog; also reachable as menu item `Cmd+Delete` |

### 3.4 Dialogs, settings, system integration

| # | Reference element | Native implementation | Tokens preserved | Behavior change / note |
|---|---|---|---|---|
| 35 | New issue modal (scrim, 640pt) | `.sheet(item: $newIssue)` with `.presentationSizing(.fitted)`, width 640; fields = two `GrowingTextView`s (17/600 title, desc min 72); footer: status `Menu`, `Spacer`, キャンセル (`.cancelAction`), Create issue (`Cmd+Return`, `.borderedProminent`); title Return moves focus to description; after create, sheet closes and the new issue is selected (inspector opens) | 640, 17/600, labels verbatim | CHANGE: attached sheet with system glass and system dimming replaces `--scrim`/`--raised` modal; remove `presentationBackground` |
| 36 | Run-with-agent dialog (680pt, phases) | `.sheet` 680: loading = `ProgressView` + "T3 Code に接続しています…"; ready = `Grid` 2 columns (message `GrowingTextView` height 120-260 resizable; プロジェクト (span, mono path hint), プロバイダー, モデル, per-model options); error box (danger border, 12.5pt, selectable); footer キャンセル + 実行 / 開始中… (`.disabled`, `Cmd+Return`) | field labels (12 secondary), mono hint, danger box | none beyond sheet |
| 37 | Provider picker (custom listbox with logos) | `Picker(selection:)` `.pickerStyle(.menu)` with `Label(name, image: logoNSImage)`; native type-ahead and arrow keys | logos (template for mono ones, original for claudeAgent/kiro/muse/antigravity), monogram fallback tile | CHANGE: the reference only built a custom picker because HTML `select` cannot show icons; native menus can. Other selects (project, model) are the same `Picker`; boolean model options become `Toggle` (CHANGE from オン/オフ select) |
| 38 | Settings modal (880x620, left tabs) | `Settings { TabView { Tab("一般", systemImage:) ; Tab("連携", ...) ; Tab("MCP", ...) } }`, each pane `Form { }.formStyle(.grouped)`, fixed width ~560, `Cmd+,` automatic | section names verbatim | CHANGE: native Settings window (toolbar-style tabs) instead of an in-window modal; section persistence is the system's |
| 39 | Segmented control (テーマ システム/ダーク/ライト) | `Picker("テーマ", selection:) { ... }.pickerStyle(.segmented)` driving `.preferredColorScheme(nil/.dark/.light)` / `NSApp.appearance` | labels verbatim | none |
| 40 | App-icon tiles (ダーク/ライト) | Small custom radio-tile control (`Button`s in a `HStack`, 40pt `NSImage` + label, selected = accent border) setting `NSApp.applicationIconImage` | tile metrics, `drawIcon` art | Keep for parity but it only changes the Dock icon; Finder/Launchpad use the bundle icon. Owner decision: drop in favor of the system's icon appearance (section 4.6) |
| 41 | Switch (MCP on/off) | `Toggle("MCP", isOn:).toggleStyle(.switch)` | - | CHANGE: system switch (accent from `.tint`), system animation replaces 0.12s knob |
| 42 | Integration rows (name, status dot + text, action, detail) | `LabeledContent("GitHub") { HStack { StatusDot(tone); Text(label); Button(...) } }`; details in a caption row; `err-list` as caption `Text` | tone colors `ok/warn/danger`, 12pt secondary detail | none |
| 43 | Copy-command boxes | monospaced `Text` (`.system(size: 12, design: .monospaced)`, `.textSelection(.enabled)`) in an 6-radius `--bg` box with border + `Button("コピー")` min width 104 writing `NSPasteboard`; label swaps to コピーしました / コピーできません for 1.5 s (`.contentTransition(.opacity)`) | box tokens, strings verbatim | none |
| 44 | Toast (bottom-center, 3.6 s, single instance, `role=status`) | Overlay at the window bottom: `Text` in `.glassEffect(.regular, in: .capsule)`, `.transition(.move(edge: .bottom).combined(with: .opacity))`, auto-dismiss 3.6 s, replace-and-restart on new text; post `AccessibilityNotification.Announcement` (symbol present in `SwiftUI.tbd`; its declaration is not in the swiftinterface text, confirm spelling in Xcode) | 13/400, 3.6 s, single instance | CHANGE: glass capsule instead of bordered `--raised` box (floating control-layer element, so glass is appropriate). Validation errors stay toasts, strings verbatim |
| 45 | Dock badge (external adds while inactive) | `NSApp.dockTile.badgeLabel = "n"` / `nil` on activate | count rule | uses `NSDockTile`, which needs no notification permission |
| 46 | System notification for `notify` (inactive, granted) | `UNUserNotificationCenter` request, `content.body` only; app active -> toast (no banner) ; permission row uses `getNotificationSettings`/`requestAuthorization`, 権限を管理 opens `x-apple.systempreferences:com.apple.Notifications-Settings.extension` | body-only, 300-char cap | none |
| 47 | App menu (editMenu + Gnome > 設定…) | `.commands`: `CommandGroup(replacing: .newItem)` { New Issue `Cmd+N` }, `SidebarCommands()`, `InspectorCommands()`, `TextEditingCommands()`, Issue menu (Open, Run with Agent, Delete...) enabled through `.focusedSceneValue(\.selectedIssue, ...)`; `設定…` comes from the `Settings` scene | strings verbatim | CHANGE: full standard menu bar. Add `ja` + `en` to `CFBundleLocalizations` so system menu items are Japanese [?] |
| 48 | Browser banner, full-access gate, narrow (<720) layout, coarse-pointer sizes | Not implemented | - | N/A natively (as already stated in `02`/`03`) |

---

## 4. Design-token strategy under Liquid Glass

### 4.1 Two layers

| Layer | Drawn by | Rule |
|---|---|---|
| Chrome: sidebar, toolbar, search field, toolbar buttons, menus, sheets, alerts, Settings window, toast | System (Liquid Glass, system controls, `.primary/.secondary` vibrant styles) | No custom backgrounds, borders or shadows. Do not recreate `--sidebar`, `--scrim`, `--ring`, `.nav-item.active` ring, picker shadow |
| Content: board, columns, cards, chips, dots, status icons, inspector body, timeline, link rows, code boxes | Custom SwiftUI shapes with reference tokens | Opaque or near-opaque fills; no glass; 1pt hairlines as in the reference |

### 4.2 Color tokens

All 12 theme-dependent tokens from `02` section A.1 become asset-catalog color sets (Any/Dark, plus a High Contrast variant where noted), exposed as `Color(.gnomeBg)` etc. (`ColorResource`). Constants (`accent`, `on-accent`, `ok`, `warn`, tag palette, provider/brand colors, Done circle) are single-value.

| Token | Native handling |
|---|---|
| `--bg`, `--card`, `--card-hover`, `--raised`, `--border`, `--border-strong` | Keep values; used only in the content layer. `--raised` is now only for inspector cards/timeline cards, since modals become sheets |
| `--text`, `--muted`, `--secondary`, `--tertiary` | Content layer only. Chrome uses `.primary/.secondary`. Contrast note (computed): `--tertiary` is about 2.6:1 on light `--bg` and 3.3:1 on dark; keep it for placeholders/ids as designed but add a High Contrast variant |
| `--sidebar`, `--scrim`, `--ring` | Retired (system glass, system sheet dimming, system focus ring) |
| `--accent` `#5e6ad2` | `AccentColor` asset + `.tint(.gnomeAccent)` on the root. If the user picks a non-Multicolor system accent, selection/focus ring may follow the system accent [?]; our own controls stay on brand because of the explicit tint |
| `--accent-hover` | Used only by custom buttons (`CardStyle`, `btn-link`, timeline action); native buttons use system hover/pressed |
| `--danger`, `--ok`, `--warn` | Keep exact values for dots/text/overdue; destructive buttons use `role: .destructive` (system red) |
| Tag palette (8 hex), Done `#5e6ad2`, In Progress `#f2c94c` | Fixed, not theme-dependent, as in `02` A.8/A.12 |

Appearance setting (システム/ダーク/ライト): `.preferredColorScheme` at the root of both the `Window` and the `Settings` scenes; asset-catalog variants switch automatically.

### 4.3 Typography

| Decision | Detail |
|---|---|
| Family | **SF Pro** via `Font.system(size:weight:)`; Hiragino Sans is the automatic Japanese cascade. Inter is not bundled: SF Pro has near-identical proportions, gets optical sizes/tracking free, and matches chrome |
| Sizes/weights | Keep `02` A.2 exactly as fixed points: 13/400 body, 13/500 buttons+column names, 12 meta, 11.5 chips, 13.5/500 card title, 15/600 sheet title, 17/600 new-issue title, 20/600 panel title. macOS body style is already 13pt |
| Line height | Keep 1.45 (1.55 for description/composer/timeline) with `.lineHeight(.multiple(factor:))` on macOS 26 (spelling to confirm) in place of CSS |
| Tracking | Drop the `-0.3px` on 20pt titles (SF Pro Display already tightens); numbers use `.monospacedDigit()` where the reference used `tabular-nums` |
| Mono | `.system(size: 12, design: .monospaced)` (SF Mono) |
| Text size setting | macOS has no Dynamic Type for third-party apps as far as the SDK shows; fixed sizes, as `02` A.11 already requires [?] |

### 4.4 Density and metrics

Keep control heights 28 (buttons, selects, chips-with-input rows), nav rows about 30, column header 36, card padding `10 12`, gaps 6/8/10. System controls (toolbar, search, `Picker`, `DatePicker`, `Toggle`) take macOS 26 metrics, which are slightly taller than before and round (mini-medium rounded rectangle, large+ capsule) [WWDC 310, 323]; do not force `28`, use `.controlSize(.regular)` or `.small` (decide visually; `prefersCompactControlSizeMetrics` exists for AppKit only if needed). Content-layer radii stay 6 (cards, chips, inputs, link rows), 8 (columns, timeline cards, composer, integration list); system sheets use system corners (not 10).

### 4.5 Where custom drawing is justified

Status icons (4), workspace mark, nav-issues glyph, checklist/checklist-done glyphs, agent star, tag dot, favicon tile, provider logos, card and chip chrome, column drop highlight, toast shape (glass), the optional app-icon tiles. Everything else (plus, xmark, magnifyingglass, tag, link, calendar, gearshape, checkmark, arrow.up) uses SF Symbols at matching weight; the stroke geometry differs by under 0.3pt from `02` A.12, which is within the "iconography preserved" intent. Custom glyphs ship as asset-catalog vectors (template for `secondary/tertiary`, original for `warn`/accent ones) or as `Shape`s; menu items need rasterized `NSImage`s.

### 4.6 App icon

macOS 26 expects an Icon Composer `.icon` (layers over a background with automatic default/dark/clear/tinted looks); non-conforming legacy icons are shrunk into a gray squircle container ("icon jail", forum/press-reported, no official doc found). The `drawIcon` tile (224 of 256, radius 54) is not on Apple's grid. Recommendation: rebuild the three-bar mark in Icon Composer (accent bar + two neutral bars on `#0f1011`/`#f7f8f8` backgrounds) and treat the in-app dark/light Dock override as optional (row 40).

---

## 5. Motion, interaction, accessibility

### 5.1 Motion

The reference has one transition (switch knob, 0.12s). Native additions are deliberately small and all gated by `@Environment(\.accessibilityReduceMotion)`.

| Interaction | Native motion |
|---|---|
| Status change / card lands at top of target column | `withAnimation(.snappy(duration: 0.25))` + `.transition(.opacity.combined(with: .scale(0.98)))` on card insert/remove. No `matchedGeometryEffect` across the four separate lazy stacks (flicker/lazy-realization risk); revisit only if the owner wants a flying card |
| Drag | System drag preview (card snapshot); source dimmed to 0.4; target column background `animation(.easeOut(0.12))` |
| Hover (card, chips, rows) | `onHover` color change with `.animation(.easeOut(duration: 0.1), value: hovering)` scoped to the card, not the parent stack |
| Inspector open/close/resize | System |
| Toast | `.spring(duration: 0.3, bounce: 0)` in, `.easeIn(0.2)` out |
| `is-new` halo | Hold 6 s, fade 0.4 s |
| Sheets, menus, switch | System |
| Reduce Motion | Replace transitions with `.opacity` only |

### 5.2 Keyboard map

| Shortcut | Action | Origin | Implementation |
|---|---|---|---|
| `c` | New issue (Todo) | ref + Linear | `.onKeyPress("c")` on the board container, ignored while typing or when a sheet is up; verify against text fields [?] |
| `/` | Focus search | ref + Linear | `.onKeyPress("/")` setting the `searchFocused` binding |
| `Cmd+N` | New issue | native | `CommandGroup(replacing: .newItem)`, also the toolbar button |
| `Cmd+F` | Focus search | native | free with `.searchable` |
| `Cmd+,` | Settings | ref | `Settings` scene |
| `Cmd+W` | Close window | native | system; app keeps polling and badging while closed (do not quit on last window close) |
| `Esc` | Close sheet / clear search / close inspector | ref (priority chain) | sheets: `.cancelAction`; search: system; inspector: `.onExitCommand` |
| `Return` / `Space` on a focused card | Open issue | ref | `Button` activation |
| `Cmd+Return` | Create issue, start run, send comment | ref | `.keyboardShortcut(.return, modifiers: .command)` on the default button, mirrored in `GrowingTextView` |
| `Delete` on selected card; `Cmd+Delete` anywhere with a selection | Delete issue... (confirmation) | native (ref only had a button) | `.onDeleteCommand` + Issue menu item enabled by `focusedSceneValue` |
| `Ctrl+Cmd+S` | Show/hide sidebar | native | `SidebarCommands` |
| Inspector toggle | Show/hide inspector | native | `InspectorCommands` (system key) |
| `Alt+Cmd+R` | Run with agent... | NEW (menu-bar exposure of an existing button) | Issue menu; owner may drop |
| Arrow keys between cards | Move focus | NEW, optional | `.focusSection()` + `.onMoveCommand`; not in reference |
| Title `Return` blur; description view `Return` edit; tag `Return`/`,`; link `Return`; sub-issue `Return` add | Field rules | ref | per-field handlers; all go through the IME gate in 1.2 |

Linear's `S`, `L`, `Shift+D`, `Cmd+K`, Space-peek are intentionally absent (2.3).

### 5.3 Accessibility

| Area | Rule |
|---|---|
| Labels | Reuse the reference aria strings verbatim: card = combined element "title, TB-n, status, 期限/期限切れ date, チェックリスト n/m"; sub-row "title, id, status"; `{tag} を外す`; `リンクを削除`; `閉じる (Esc)`; `{Status}にissueを追加`; `タグの絞り込みを解除` |
| Drag alternative | Drag is not VoiceOver-operable: add `.accessibilityAction(named:)` per status on each card ("Todoに移動" etc.) in addition to the inspector status menu and the context menu |
| Status icons | `.accessibilityHidden(true)`; status is spoken as text |
| Toast | `AccessibilityNotification.Announcement` with the toast text (reference: `role=status aria-live=polite`) |
| Focus | Full Keyboard Access: cards are `Button`s in DOM order (column left to right, top to bottom); opening a card must not steal focus into a text field (reference blurs on open); sheets focus their first field (new issue title, run message) |
| System settings | Increase Contrast: High Contrast color variants for `--border`, `--border-strong`, `--tertiary`; Reduce Transparency/Motion: glass and system transitions adapt automatically [WWDC 219]; custom surfaces are already opaque |
| Text | Fixed sizes (4.3); no Dynamic Type; ensure cards grow with wrapped titles (no line clamp, as in the reference) |

---

## 6. Pitfalls (SwiftUI on macOS at this scale) and mitigations

| # | Pitfall | Why it bites Gnome | Mitigation |
|---|---|---|---|
| 1 | Whole-board invalidation | The 1.5 s poll replaces the board; a naive `@Published board` re-renders every card and can reset scroll/hover/focus | `@Observable` store holding `[TaskID: TaskVM]` + per-column `[TaskID]`; apply a poll result only if content changed (mtime then value compare), diff by id and `updatedAt`; keep scroll positions in `@State`/`ScrollPosition`; never rebuild the `ForEach` identity |
| 2 | Work in `body` | Tag counts, search haystacks, checklist progress, `descriptionLines` parse for hundreds of tasks per keystroke | Precompute lowercase haystack, checklist progress and `dueLabel` in the model on change; filter columns in the model, not in views; `Equatable` card views (`.equatable()`) |
| 3 | `List` for cards | Selection, hover, custom chrome and drag preview fight `List` row styling | `ScrollView` + `LazyVStack`; `List` only for the sidebar and Settings `Form` |
| 4 | `TextEditor` limits and IME | See 1.1: no placeholder/auto-grow/Return hook; writing back to the binding during composition corrupts marked text | `GrowingTextView` (1.2); commit on blur/submit, gate on `hasMarkedText()`; spike with Japanese IME (7) |
| 5 | `.onKeyPress` and IME | Return/Space handlers can fire while a field is composing [?] | Use key handlers only on non-text containers (board, cards); text surfaces use `onSubmit` or the `NSTextView` command path |
| 6 | Bare-letter shortcuts | `c` and `/` must not fire while typing; menu key equivalents without modifiers can pre-empt text fields [?] | Implement as `.onKeyPress` on the focused board, not as `.keyboardShortcut`; `Cmd+N` is the guaranteed menu path |
| 7 | Drag end detection | Before macOS 26 SwiftUI exposes no end/cancel callback, so "polling paused during drag" can stick on cancel | `.onDragSessionUpdated` (`.ended`, `.dataTransferCompleted`) resets `isDragging`; add a 10 s safety timeout |
| 8 | Drop target gaps | Empty columns and the header do not receive drops without a hit shape | `.contentShape(Rectangle())` on the full column incl. header; `isTargeted` on the column, not the card; test nested hover flicker |
| 9 | Transferable registration | A custom `Transferable` needs an exported UTType or drags silently do nothing / leak as data | Declare `UTExportedTypeDeclarations`; payload = task id only; use `DragConfiguration` to keep drags in-app |
| 10 | Horizontal auto-scroll during drag | Nested `ScrollView`s do not always auto-scroll while dragging near edges | Four columns fit at >= 1000pt width; test narrow widths; fallback: edge hover timer calling `ScrollViewReader.scrollTo` |
| 11 | Menu images | `Menu`/`Picker` items render `Text`/`Image` only; custom SwiftUI icon views are dropped | Pre-render status/provider glyphs to `NSImage` (template for secondary, non-template for warn/accent) via `ImageRenderer` or asset catalog |
| 12 | Inspector width and narrow windows | Inspector min + sidebar can exceed the window; stored width can reset; toolbar items in the inspector column attach to the window toolbar | Window min 900; apply `.inspector` to the detail root; set `min/ideal/max`; offer sidebar collapse; spike (7) |
| 13 | Toolbar density | Search + chip + prominent button + system toggles can overflow into a chevron | At most 3 custom items; use `ToolbarSpacer`; chip hides its own shared glass; test at min width |
| 14 | Focus management | `.focusable()` + `.onKeyPress` need focus; `@FocusState` fights `NSTextView` first responder; menu enablement needs focused values | `focusedSceneValue(\.selectedIssue)` for commands; first-responder bridge via `NSApp.keyWindow?.makeFirstResponder(nil)` on card open; never overwrite a focused field's text from a poll (reference rule) |
| 15 | `Text(String)` and Markdown | `Text("literal")` parses Markdown; user content must not | `Text(verbatim:)` for titles, descriptions, comments, tags |
| 16 | Dates and locale | Reference formats are fixed (`M/d HH:mm`, 24h, ja_JP, local zone) | One `DateFormatter` with `dateFormat = "M/d HH:mm"`, `locale = ja_JP`; `DatePicker` with `.environment(\.locale, ja_JP)`; due-label logic ported from `dueLabel` |
| 17 | Single instance | `WindowGroup` + `Cmd+N` would open second windows polling the same file | `Window` scene + `CommandGroup(replacing: .newItem)` |
| 18 | Settings scene | Pane height changes (integration status loading) animate the window; opening Settings programmatically needs `openSettings` | Fixed width, `minHeight`; reserve rows while `確認中…`; use `SettingsLink`/`@Environment(\.openSettings)` |
| 19 | Glass misuse | Glass on cards, glass over glass, custom toolbar/sheet backgrounds break the scroll edge effect and legibility | Only toast and prominent toolbar button use glass; delete any `.background` on bars; `.scrollEdgeEffectStyle(.hard, for: .top)` only if dense content looks muddy |
| 20 | Notifications and signing | `UNUserNotificationCenter` needs a bundle id and a signed (ad hoc ok) app; badge via `NSDockTile` avoids a permission prompt | Test from the installed app, not `swift run`; handle `denied` row with 権限を管理 |
| 21 | Swift 6 concurrency | `@Observable` models touched from the poll task | `@MainActor` models, IO actor returns immutable snapshots, no `@unchecked Sendable` shortcuts |

---

## 7. Spikes to run before building each area (cheap, prove the `[?]` items)

1. **IME matrix**: Japanese IME (Kotoeri/Google) in `TextField(axis: .vertical)`, `TextEditor`, `onKeyPress`, and `GrowingTextView`: Return during composition, marked-text loss on rebinding, Cmd+Return, Esc. Decides how much of 1.2 is needed.
2. **Inspector**: min window width, drag-resize persistence, toolbar items, `.safeAreaBar` footer, `.confirmationDialog` presentation from inside the inspector.
3. **Drag**: `DragSession` end events on cancel and drop, drop on empty column, edge auto-scroll, source dimming.
4. **Bare keys**: `c` and `/` while a text field, the search field, and a sheet are focused.
5. **Accent**: `.tint` plus `AccentColor` with a non-Multicolor system accent; sidebar selection color.
6. **Menu images**: status and provider icons in `Menu`/`Picker` in light/dark.
7. **Toolbar**: chip + search + prominent button at 900pt, with and without inspector.

---

## 8. Sources

Apple (local SDK, authoritative for availability): `/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX26.5.sdk/System/Library/Frameworks/SwiftUI.framework/Modules/SwiftUI.swiftmodule/arm64e-apple-macos.swiftinterface`, `.../SwiftUICore.framework/Modules/SwiftUICore.swiftmodule/arm64e-apple-macos.swiftinterface`, `.../AppKit.framework/Headers/{NSGlassEffectView,NSDockTile,NSView}.h`, `.../UserNotifications.framework/Headers/UNUserNotificationCenter.h`.

Apple (web):
- WWDC25 323, Build a SwiftUI app with the new design: https://developer.apple.com/videos/play/wwdc2025/323/
- WWDC25 310, Build an AppKit app with the new design: https://developer.apple.com/videos/play/wwdc2025/310/
- WWDC25 219, Meet Liquid Glass: https://developer.apple.com/videos/play/wwdc2025/219/
- Adopting Liquid Glass (page text not retrievable by the fetch tool; title only): https://developer.apple.com/documentation/TechnologyOverviews/adopting-liquid-glass
- Applying Liquid Glass to custom views (same limitation): https://developer.apple.com/documentation/swiftui/applying-liquid-glass-to-custom-views
- HIG Sidebars and Toolbars (not machine-readable; guidance above is from the WWDC transcripts, not from these pages): https://developer.apple.com/design/human-interface-guidelines/sidebars , https://developer.apple.com/design/human-interface-guidelines/toolbars
- `UIDesignRequiresCompatibility` (forum, unofficial): https://developer.apple.com/forums/thread/832543
- Tahoe icon handling (forum/press, unofficial): https://developer.apple.com/forums/thread/794485 , https://heise.de/-11075561 , https://weblog.rogueamoeba.com/2026/06/26/free-the-icons/

Linear:
- Board layout: https://linear.app/docs/board-layout
- Display options: https://linear.app/docs/display-options
- Sub-issues: https://linear.app/docs/parent-and-sub-issues
- Comments and activity: https://linear.app/docs/comment-on-issues
- Creating issues: https://linear.app/docs/creating-issues
- Issue properties (status, due date colors, shortcuts): https://linear.app/docs/issue-property
- Conceptual model: https://linear.app/docs/conceptual-model
- Peek (Space preview; docs page returned 404 on direct fetch, confirmed via search result): https://linear.app/docs/peek , https://linear.app/changelog/2019-09-23-improved-peek
- Assigning issues (`A`): https://linear.app/docs/assigning-issues
- Navigating Linear (sidebar IA, `Cmd+K`, `/`): https://linear.app/enablement/guides/navigating-linear
- Changelog: https://linear.app/changelog/unpublished-collapsible-sidebar , https://linear.app/changelog/2019-12-18-new-command-menu , https://linear.app/changelog/2020-05-26-setting-an-issue-s-status , https://linear.app/changelog/2020-08-26-better-menus-and-view-options , https://linear.app/changelog/2021-02-25-new-issue-creation-ui , https://linear.app/changelog/2022-03-15-new-desktop-app , https://linear.app/changelog/2022-06-30-sub-issues-improvements , https://linear.app/changelog/2024-03-20-new-linear-ui , https://linear.app/changelog/2024-09-06-auto-close-parent-and-sub-issues , https://linear.app/changelog/2025-04-03-collapsed-issue-history , https://linear.app/changelog/2026-03-12-ui-refresh

Not confirmed from fetched Linear docs (treat as unverified): Linear's right-hand properties side panel in the full issue view, `Cmd+Return` as the create-issue submit key, and the current status-change shortcut set.
