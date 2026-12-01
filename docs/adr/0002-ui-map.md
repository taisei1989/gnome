# UI map — candidate A (SwiftUI scene-first)

Every container in the shell is a SwiftUI scene or container. AppKit appears at exactly three seams:
`GrowingTextView` (text editing), `KeyboardRouter` (bare keys), and the app delegate (NSApp mirrors:
appearance, Dock icon, Dock badge, lifecycle). Code: `sketch/packages/GnomeUI/Sources/*`,
`sketch/apps/macos/Gnome/GnomeMain.swift`.

## 1. Scenes and window structure

```
App (GnomeMain, 15 lines)                       AppLifecycle (NSApplicationDelegate) owns `Gnome` for the APP's lifetime
├─ Window("Gnome", id: "main")                  single instance; ⌘W closes it, the app keeps polling/badging
│   .defaultSize(1280×800) .windowResizability(.contentMinSize) .windowToolbarStyle(.unified(showsTitle: false))
│   └─ MainWindow  (min 900×560)
│      NavigationSplitView
│      ├─ sidebar: Sidebar          List(.sidebar): workspace row · Issues (badge total) · tag facet · 設定 footer
│      └─ detail:  HSplitView
│          ├─ BoardScreen           board | ContentUnavailableView(ファイルにアクセスできません + 再試行)
│          │  .searchable(.toolbar) + .toolbar { tag chip (navigation) · spacer · search · New issue (glassProminent) }
│          └─ InspectorHost         while the selected issue exists, width 380 / 520 / 720 as space allows
│      .sheet(item: gnome.sheet)        NewIssueSheetView (640) | RunSheetView (680)
│      .confirmationDialog              the ONE delete confirmation (inspector, context menu, Issue menu)
│      .overlay(bottom) ToastHost       hidden while a sheet is up; each sheet hosts its own
│      .background KeyboardRouter       `c`, `/`, not-editing Esc
│      .focusedSceneValue(\.boardWindow) enables board commands only while this window is key
├─ Settings { TabView: 一般 · 連携 · コンテキスト · MCP · 定期実行 } Form(.grouped), width 560, ⌘, automatic
└─ .commands                                    File ▸ New issue ⌘N · Edit ▸ Search issues ⌘F · View ▸ sidebar ·
                                                Edit ▸ text editing · Issue ▸ Status ▸ / エージェントに任せる… / Delete…
```

Chrome vs content (05 §4.1): sidebar, toolbar, search field, sheets, menus, popovers, Settings, alerts and
the toast are system Liquid Glass with no custom backgrounds. Board, cards, chips, inspector body, timeline
and composer are drawn with `GnomeDesign` tokens on `--bg`.

## 2. Navigation and information architecture (Linear-informed)

| Linear concept | Gnome surface | State it maps to |
|---|---|---|
| Workspace → team Issues | Sidebar workspace row + "Issues" (total count) | `SidebarItem.issues` |
| Labels facet | Sidebar tag rows (dot, label, count; count desc, `localizedCompare`) | `SidebarItem.tag(TagKey)` = `gnome.tagFilter` |
| Active filter crumb | Toolbar chip (dot + label + ×) | derived from `tagFilter` |
| `/` search | Toolbar search field (`.searchable`, live, no debounce) | `gnome.query` |
| Board grouped by status | 4 columns, `+` per column, filtered count | `index.column(status, matching: filter)` |
| Issue view (side panel) | Trailing inspector, order: header, title, description, properties, sub-issues, activity, composer, footer | `gnome.selection` → `selectedTask` (derived) |
| Parent / sub-issues | Parent crumb in the header; sub-issue rows; inline add row | selection change; `addSubIssue` |
| Activity feed | `作成` + timeline items in time order, comment cards, composer at the bottom | `gnome.activity(for:)` |
| `C` create | `c` (router), ⌘N, toolbar button, column `+` (preset status) | `gnome.sheet = .newIssue(status)` |
| Right-click an issue | Card context menu (Status ▸, エージェントに任せる…, Delete…) — re-exposes existing actions only | same intents |

Selection semantics: one selected issue (`selection: TaskID?`). The inspector is shown iff that id resolves
in the current board, so a deleted or not-yet-arrived issue simply has no inspector; ids are never reused.
Opening a card clears its external-add halo. The inspector stays open when its issue is filtered out of the
board (reference). Clicking blank board space closes it. Draft state in the inspector (description edit
mode, sub-issue add row, comment draft, tag/link input) survives board updates of the same issue and is
discarded on switch or close, because the inspector content is keyed `.id(task.id)` (reference rule).

## 3. Reference element → native

Legend: **keep** = tokens/metrics/behaviour preserved; **CHANGE** = intentional deviation (reviewable).

### 3.1 Window, chrome, sidebar, toolbar

| # | Reference element | Native component / API | Tokens preserved | Behaviour |
|---|---|---|---|---|
| 1 | Window hiddenInset 1280×800, min 720×480 | `Window` scene, `.defaultSize`, `.windowResizability(.contentMinSize)`, `.frame(minWidth: 900, minHeight: 560)`, unified toolbar without title | default size | **CHANGE** min 900×560 (sidebar 200 + inspector 380 + one 232 column + padding) |
| 2 | Drag strips (44 pt `app-region: drag`) | none: system title bar/toolbar drag | – | **CHANGE** no custom strips |
| 3 | Sidebar 232, `--sidebar` | `NavigationSplitView` sidebar, `List(selection:)` `.listStyle(.sidebar)`, width 200/232/300 | 232 ideal | **CHANGE** system glass sidebar, collapsible (⌃⌘S via `SidebarCommands`) |
| 4 | Workspace row (mark + "Gnome" 600) | first row, `.selectionDisabled()`, `GnomeGlyph.workspaceMark` (reference SVG) | glyph, 13/600 | keep |
| 5 | "Issues" nav + total count | `Label` + `.badge(total)`, tag `.issues`; `simultaneousGesture` reports re-clicks | glyph, count | keep: click clears tag AND query (re-click too, [spike]); **CHANGE** system selection capsule |
| 6 | Tag list (dot, label, count, single-select toggle) | `Section` of `Label` rows, `.badge(count)`, tag `.tag(TagKey)` | palette, order, counts over all tasks | **CHANGE** re-clicking the active tag no longer clears it (list selection semantics); clear = "Issues" or the toolbar chip × |
| 7 | Sidebar footer 設定 | `SettingsLink` in `.safeAreaInset(edge: .bottom)` | gear (SF `gearshape`) | keep; ⌘, primary |
| 8 | Topbar 44 + hairline | window toolbar on the DETAIL column | – | **CHANGE** system toolbar, scroll-edge effect instead of the hairline |
| 9 | Crumb chip with × | `ToolbarItem(.navigation)` + `.sharedBackgroundVisibility(.hidden)`, `Chip` | 22 pt, r6, 11.5 pt, dot | keep (aria "タグの絞り込みを解除") |
| 10 | Search 240, "Search issues", Esc clears | `.searchable(placement: .toolbar)` on the detail column, `DefaultToolbarItem(kind: .search)`, `.searchFocused` (`/` and ⌘F) | placeholder, match rule | **CHANGE** native field; Esc in the field clears it even while the inspector is open (reference closed the panel first) |
| 11 | New issue primary button | `Button` + `Label("New issue", "plus")`, `.buttonStyle(.glassProminent)` | accent, label | **CHANGE** glass prominent capsule, system hover/pressed |

### 3.2 Board

| # | Reference element | Native component / API | Tokens preserved | Behaviour |
|---|---|---|---|---|
| 12 | Board: 4 columns, gap 10, pad 12/16/16, min col 232, h-scroll | `ScrollView(.horizontal)` + `HStack`, each column `.containerRelativeFrame` = `Metric.expandedColumnWidth` = max(232, (w − strips × 40 − 3 gaps) / open columns), which is the reference max(232, (w−30)/4) with nothing folded; a folded column is a 40 pt strip (`Metric.columnCollapsedWidth`) in the same view, so folding keeps its scroll position; `.contentMargins(16)`; folding animates with `Motion.columnFold` (Reduce Motion: none) | gap, padding, min width, `--bg` | keep; **NEW** any column folds (row 13); the window minimum is unchanged, and below about 990 pt the board scrolls as before |
| 13 | Column header 36: icon, name 500, count, `+` | `HStack`; the fold chevron and `+` are `CommandButton`s (`.collapseColumn(status)` `chevron.down`, `.addIssue(in:)`) `.buttonStyle(.icon)`, `.help`; the count is every issue that matches the filter, the Done cards the window hides included (`ColumnFacts.count`) | 36 pt, 13/500, 12 secondary | keep (aria "{Status}にissueを追加"); **NEW** chevron before the `+` ("{Status}を折りたたむ", the `.columnHeader` surface). A folded column is a strip: `.expandColumn` chevron (`chevron.right`), status glyph, total count and the name turned a quarter turn (`QuarterTurn`), VoiceOver "{Status}、{n}件、折りたたみ中"; a click anywhere on the strip opens it, and it stays a drop target, so a card dropped on a folded Done still completes. The folded set is `Preferences.collapsedColumns` (`gnome-collapsed-columns`, status ids such as `in_progress`; unknown values are ignored; none folded by default) |
| 14 | Column body: scroll, gap 8, pad 2/4/8, `updatedAt` desc | `ScrollView` + `LazyVStack(spacing: 8)`, ids pre-sorted in `BoardIndex`; Done lists only what was completed in the last 7 local days (`LocalClock.recentDays`: today and the 6 days before, from the start of that day, `LocalClock.recentCutoff`, which moves once a day), by the `at` of the LAST `completed` timeline item, else `updatedAt` (`CardFacts.completedAt`, built once per snapshot). `ColumnFooterRow` closes the Done body while something is hidden ("7日より前に完了した{n}件を非表示" + `.showAllCompleted` "すべて表示") or everything is shown (`.showRecentCompleted` "最近7日間のみ表示", the `.columnFooter` surface; `Gnome.footer(of:)`). `Gnome.showsAllCompleted` is not persisted: a launch starts tidy. A non-blank search lifts the window (searching must find old issues); the tag filter does not | gap, padding | keep; card moves animate `.snappy(0.25)` (Reduce Motion → none); **NEW** the age window and its footer, after Linear's completed-issues display window |
| 15 | Card: pad 10/12, border, r6, hover, selected, is-new halo, dragging 0.4 | `Button` + `CardButtonStyle(selected:fresh:lifted:)` | all card tokens, 13.5/500/1.4 title, 12 id | **CHANGE** system focus ring instead of the 2 pt `--ring`; Return/Space activation and VoiceOver from `Button`; halo fades over its last 0.4 s |
| 16 | Card meta: checklist `d/t`, due label, overdue red | `CardMeta`: glyph + text, `.monospacedDigit` via `.meta`; due from `Presentation.dueMark(due, status, clock.now)` | meta colours, 12 pt glyphs | keep; repaint driven by a minute-aligned `LocalClock` (+ wake / zone / clock-change) instead of a 1.5 s poll |
| 17 | Tag chips; card links (favicon or letter tile) | tags: `Chip` in `FlowLayout(spacing: 6)`; links: `CardLinkRow`, one unboxed line per link at the card's width, 2 pt apart, under the tags; `FaviconTile`; `.help("label\nurl")` | chip tokens, palette | changed (links: Gnome only) |
| 18 | Agent marker + "エージェント実行 N件" | `GnomeGlyph.agent` + `.help` | glyph | keep |
| 18a | (no card button) | Backlog and Todo cards (`StatusID.isUnstarted`) show a small `.borderedProminent` `CommandButton(.runWithAgent)` at the card's bottom-leading corner, an `.overlay` of the card `Button` over a hidden placeholder row that reserves its space, so a click on it never opens the card; plus a VoiceOver action | – | **NEW** surface, owner-requested; same intent as the menus and the inspector footer |
| 19 | HTML5 DnD, whole-column target, `.over`, polling paused | source `dragContainer(for: CardDragItem.self)` + card `.draggable(containerItemID:)`; `.onDragSessionUpdated` on the BOARD container → `dragBegan`/`dragEnded`; target `dropDestination(for:action:isTargeted:)` on the whole column (`contentShape`; a folded strip is the same view, so it is a target too); `DragConfiguration` in-app move only; exported UTType `dev.gnome.task-reference` | `--card-hover` + `--border-strong` target, 0.4 dim | **CHANGE** system drag preview and cancel spring-back. Snapshots held while dragging, merged (`added` unioned) and applied on end; 10 s watchdog |
| 20 | (no context menu) | `.contextMenu`: Status picker (icons), エージェントに任せる…, Delete… | – | **NEW** surface, zero new capability (owner may drop) |
| 21 | Empty states | none (empty columns), as in the reference | – | keep |
| 22 | (VoiceOver) drag | `.accessibilityActions`: "{Status}に移動" for every other status | – | **NEW** a11y-only |

### 3.3 Inspector (issue detail)

| # | Reference element | Native component / API | Tokens preserved | Behaviour |
|---|---|---|---|---|
| 23 | Panel 520 overlay, no reflow, instant, Esc / blank click closes | Resizable trailing pane of the detail column’s `HSplitView` (380 / 520 / 720), shown while the selected issue exists | `--bg`, 520 ideal, paddings 20/24/24 | **CHANGE** a real column: board reflows, divider adjusts the width when space permits, toolbar + search stay visible |
| 24 | Head: parent crumb › id, × | `.safeAreaBar(edge: .top)`: borderless parent `Button` (aria "親イシュー …"), `›`, id, × `.buttonStyle(.icon)` | 12 pt secondary, `›` | keep; head is a bar with scroll-edge effect, not a 44 pt hairline row |
| 25 | Title textarea 20/600, Enter blurs, commit on blur | `GrowingTextView(.committed, returnKey: .commit)` `.textRole(.panelTitle)` | 24/600/1.3 | **CHANGE** 24 pt instead of 20 so the title still leads the 16 pt description (owner request 2026-12-01); −0.3 tracking dropped (SF Display tightens) |
| 26 | Description read view with checkbox rows / edit textarea | read: `VStack` of `Text(verbatim:)` rows + `Toggle(.checkbox)` rows (indent min(n,12)×7); tap a row → edit with caret at that line's end; Return on the focused view → edit at end; edit: `GrowingTextView(.committed, .newline, escape: .endEditing)` min 88 | `.textRole(.description)`: 16/400/1.8 (28.8 pt line box), `--muted`, accent via `.tint` | **CHANGE** native checkbox (not the 14 pt custom box); line-end caret instead of exact click-to-caret; text in the read view is not drag-selectable; **CHANGE** (owner request 2026-12-01) 16 pt at 1.8 instead of 13/1.55, plus a fixed 8 pt gap after every line break (`TextRole.paragraphSpacing`: the read view's `VStack` spacing and the editor's `NSParagraphStyle`), 12 pt above the description and `Metric.sectionSpacing` above the properties |
| 27 | Checklist toggle saves immediately | `gnome.toggleChecklistItem(id, line:, text:)` → core `.toggleChecklistItem` applied to the FRESH description under the lock, guarded by item text; optimistic row state until the snapshot arrives | – | **CHANGE (invisible)**: no lost update when an agent edited the description meanwhile |
| 28 | Status select + icon | `Picker(.menu)` with `Label { name } icon: { menuImage }` | status art, 13/500 | **CHANGE** native pop-up with checkmark |
| 29 | Due: date input, time input appears, clear | row: calendar glyph + chip button (`Y/M/D[ HH:MM]`, danger when overdue, "期限を追加" when empty) → `.popover` with `DatePicker(.graphical)` + "時刻を指定" `Toggle` + `DatePicker(.hourAndMinute)` + 期限を外す; × clear in the row; `ja_JP` locale | overdue `--danger`, date-only vs date+time semantics | **CHANGE** one chip + popover editor (Linear-style property editor) instead of two inline web inputs. Same values: date-only, date+time, clear; a time is written only once chosen |
| 30 | Tag editor: chips + input, Enter or `,`, split `[,、]` | `FlowLayout` of removable `Chip`s + plain `TextField`; `.onSubmit`, `onChange` ending in ASCII "," | chips, tag glyph | keep; "、" splits only at commit (IME-safe by construction) |
| 31 | Link rows: favicon, title (https clickable), 取得失敗, × | `LinkRow`: `FaviconTile`, `SwiftUI.Link` for https / `Text` for http, warn badge `.help(errorHelp)`, × | 28 pt row (the × button), no box, 2 pt between rows; Gnome-only (style.css `.link-row` is 36 pt, r6, boxed) | **CHANGE** unboxed, tighter rows; the title stays one line |
| 32 | URL input, clear only on success | `TextField` + `.onSubmit` → `addLink(…) { ok in if ok { clear } }` | – | keep |
| 33 | Sub-issues: header `d/t` + `+`, rows, inline add (Enter keeps open, Esc/blank blur closes) | header `HStack`; rows `Button` `.buttonStyle(.row)` → `open(sub.id)`; `SubIssueAddRow`: `TextField` + `.onSubmit` + `.onExitCommand` + focus-loss rule | 32 pt rows, 13/12, spacing 24 | keep (aria strings verbatim) |
| 34 | Timeline: 作成, run (+ T3 Code で開く), 完了 (+ report card), 再開, comment cards | `ActivityRow` per `ActivityEntry`; cards `.contentBox(radius: 8)`; `T3 Code で開く` = `.inlineLink` → `openURL` (toast on failure) | all `tl-*` tokens, `M/d HH:mm` ja_JP | keep |
| 35 | Read-only checklists in timeline cards (60 % accent mix) | `Toggle(.checkbox).disabled(true)` | – | **CHANGE** system disabled look; the `color-mix` token is retired |
| 36 | Composer: grows to 240, round send, ⌘Enter sends, Esc blurs non-blank | `GrowingTextView(.draft, .newline, escape: .blurIfNotBlank, max 240)` + `Button(.send)` with `.keyboardShortcut(focused && !composing ? ⌘↩ : nil)`; field clears first, restored on failure if still empty | r8 box, 28 pt send, accent focus border | **CHANGE** focus shown by accent border only (no 2 pt ring) |
| 37 | Footer: エージェントに任せる / Delete | `.safeAreaBar(edge: .bottom)` | padding 10/24, labels verbatim | keep (run is always available natively) |
| 38 | Inline delete confirm (削除しますか? / キャンセル / 削除する) | root `.confirmationDialog` driven by `gnome.deleteRequest` | strings verbatim | **CHANGE** system dialog; reachable from inspector, context menu and Issue menu |

### 3.4 Sheets, Settings (5 tabs: 一般, 連携, コンテキスト, MCP, 定期実行), system

| # | Reference element | Native component / API | Tokens preserved | Behaviour |
|---|---|---|---|---|
| 39 | New issue modal (scrim, 640, top 12vh) | `.sheet(item:)` 640, `.presentationSizing(.fitted)`; title `GrowingTextView(.focusNext)` 17/600 focused on open; description min 72; `StatusPicker`; キャンセル `.cancelAction`; Create issue `.glassProminent` + ⌘↩ (disabled while composing) | 640, 17/600, labels | **CHANGE** attached sheet with system dimming; success closes and selects the new issue |
| 40 | Run dialog (680, phases) | `.sheet` 680; `RunSession.Phase` = loading / ready(form) / starting(form) / failed(msg, form?); message editor 120–260, spellcheck off; `Grid` 2 columns | labels, mono hint, danger box | keep; closing while starting keeps the run going (model-owned) |
| 41 | Provider custom listbox with logos | `Picker(.menu)` with `ProviderLogo.menuImage` | logos, monogram fallback | **CHANGE** native menu, type-ahead, arrows |
| 42 | Option selects; boolean オン/オフ | `Picker` per multi-value option; `Toggle` for booleans | Effort label rule | **CHANGE** boolean → Toggle |
| 43 | Settings modal 880×620, left tabs | `Settings` scene, `TabView` with `Tab`s, `Form(.grouped)`, width 560, min height 420 | section names | **CHANGE** native Settings window |
| 44 | Theme segmented システム/ダーク/ライト | `Picker(.segmented)` → `Preferences.theme` → shell sets `NSApp.appearance` | labels | keep |
| 45 | App-icon tiles ダーク/ライト | `AppIconTiles` (40 pt `AppIconArtwork`), selected accent border → Dock override | tile art | keep for parity; owner may drop (bundle icon is the Icon Composer one) |
| 46 | Notification row 許可済み/未許可+許可/拒否済み+権限を管理 | `LabeledContent` + `UNUserNotificationCenter` state; 権限を管理 opens the Notifications settings URL | tone colours | keep |
| 47 | 連携: GitHub (gh status, copy command) | row: status + `CopyBox("gh auth login" / "brew install gh")` | tone dots | keep |
| 48 | 連携: Notion (claude.ai connector status) | row: 未接続 + 接続 → OAuth 2.1 (DCR + PKCE) in the system web-auth sheet (`\.webAuthenticationSession`); 接続済み (workspace) + 切断; 再接続が必要です + 再接続 | tone dots | **CHANGE** native one-click connection replaces claude.ai connector rows |
| 49 | 連携: Slack | row: 未接続 + `SecureField("User OAuth Token")` + 保存 + "Slack アプリを作成" (manifest deep link); 接続済み (team) + 切断 | tone dots | **CHANGE** token paste replaces the connector (Slack MCP has no DCR) |
| 49a | 連携: Google | with a client built into a local build: row 未接続 / 再接続が必要です + one `Google でログイン` button (system web-auth sheet, PKCE, loopback redirect), no fields, and 再接続が必要です also shows 切断; 接続済み (email) + 切断. Without one: 未接続 + `TextField("クライアント ID")` + `SecureField("クライアントシークレット")` + 接続 + "Google Cloud で OAuth クライアントを作成"; 接続済み (email) + 切断; 再接続が必要です + the row's 再接続 (stored client reused) and the same client ID / secret fields with 接続 (a new client) + 切断 + "Google Cloud で OAuth クライアントを作成" | tone dots | **CHANGE** new: Google has no DCR, so the user brings their own OAuth client: pasted once, or built into a local build (one click); a published release carries none ([GOOGLE.md](../GOOGLE.md)) |
| 49c | コンテキスト tab | `ContextPane` (GnomeUI), a `Form(.grouped)` over `Gnome.context` (`ContextModel`): step 1 the discovery prompt in a scrolling `CopyBox`; step 2 a `GrowingTextView` paste box + 取り込む (`importPasted`) and the result line; the saved entries (key, author · time, value edited in place by a committed `GrowingTextView`, a delete button, an add row); step 3 the planning prompt in a `CopyBox` and a line saying agents receive the context from `list_tasks`. A corrupt `context.json` shows a warning with its path and turns writes off | tone colours, `Metric.context*` | **CHANGE** new: the owner's context for agents (`context.json`, [ARCHITECTURE](../ARCHITECTURE.md)); refreshed when Settings opens and when the app becomes active |
| 49d | 定期実行 (NEW, no reference element: the owner's schedulers, [docs/AUTOMATIONS.md](../AUTOMATIONS.md)) | The fifth Settings tab (`SettingsTab.automations`, `AutomationsPane` in GnomeUI), one column at `Metric.settingsWidth` with its own minimum height `Metric.settingsAutomationsMinHeight`: a menu `Picker` of the schedulers (status, name, last activity), the description, the launchd line, 最後の確認 and the schedule text, the segmented 実行履歴 / プロンプト / ログ, then the content (the prompt files grouped by role with パスをコピー and Finder で表示 above the selected file's read-only monospaced text) over `Gnome.automationsFacts` (`AutomationsModel`; `GnomeIntegrations.AutomationReader` reads, never writes). Opened by `AppCommand.showAutomations` (View > 定期実行 ⌘⌥A; the only surface) and by a card's read-only `TimelineRow.automation`: both call `Gnome.showAutomations(scheduler:run:)`, which sets `Gnome.settingsTab` and bumps `settingsRequest`; the main window answers with `openSettings()` | `Text(verbatim:)` for every file text; `Chip` for badges and task chips; status dots from `GnomeColor` | **NEW** read on launch, on app activation, when Settings appears and when the tab is selected; a run's chip selects the card through `Gnome.open` and brings the main window forward while Settings stays open; no run, pause or edit control |
| 50 | リンク情報を再取得 + error summary | `Button` → `refetchLinkTitles()`; summary rows from `index.linkErrorCounts` | `{code} ×{n} {help}` | **CHANGE** summary is live |
| 51 | MCP switch, paths, copy commands | `Toggle(.switch)` (hidden when config.json unreadable), mono paths, `CopyBox` (コピー → コピーしました / コピーできません 1.5 s) | box tokens | commands show the native `gnome-mcp` (round-1 D8) |
| 52 | Toast bottom-centre 3.6 s single | `ToastCapsule` (`.glassEffect(.regular, in: .capsule)`) via `ToastHost`; accessibility announcement | 13/400, 3.6 s | **CHANGE** glass capsule |
| 53 | Dock badge (unseen external adds) | `attention.badge` → `NSApp.dockTile.badgeLabel` (shell mirror) | count rule | keep |
| 54 | System notification for `notify` (inactive + granted) | `UNUserNotificationCenter`, body only | 300-char body | keep |
| 55 | App menu: Edit + Gnome ▸ 設定… | `.commands` as in §1; 設定… from the `Settings` scene | strings | **CHANGE** full standard menu bar + Issue menu (re-exposed actions, no new shortcuts) |
| 56 | Dock icon drawn in code | Icon Composer `AppIcon.icon` generated from `AppIconArtwork` + runtime override | geometry | keep |
| 57 | Gate / denied / browser banner / narrow layout / coarse pointer | not implemented; only `ファイルにアクセスできません: …` + 再試行 (ContentUnavailableView) | – | N/A natively |
| 58 | Focus ring 2 pt `--ring` | system focus ring everywhere; composer/sub-add show accent border | – | **CHANGE** |
| 59 | Inter 400/500/600 | SF Pro via `TextRole` (sizes, weights, line boxes, tabular digits preserved); SF Mono | full type scale | **CHANGE** family only (RATIONALE "Typography") |

## 4. Keyboard map (owner of each key)

| Key | Action | Owner |
|---|---|---|
| `c` | New issue (Todo) | KeyboardRouter (not when a text view is first responder or a sheet is up) |
| `/` | Focus search | KeyboardRouter → `searchFocused` |
| ⌘N | New issue | `.commands` (File) |
| ⌘F | Focus search | `.commands` (Edit) |
| ⌘, | Settings | `Settings` scene |
| ⌘W | Close window (app keeps running) | system |
| ⌃⌘S | Toggle sidebar | `SidebarCommands` |
| Esc | sheet → cancel; search field → clear; description edit → commit + leave edit; composer non-blank → blur; sub-issue add row → close; delete dialog → cancel; inspector → close | system `.cancelAction` / search field / `GrowingTextView` / `.onExitCommand` (add row, inspector) / system dialog / KeyboardRouter when no text view has focus |
| Return / Space on a focused card | Open | `Button` |
| ⌘↩ | Create issue / start run / send comment | the default `Button` of each surface; `nil` shortcut while composing (and, for the composer, unless it is focused) |
| Return in title / new-issue title / description view / tag / URL / sub-issue fields | blur-commit / next field / enter edit / add | `GrowingTextView` returnKey, `.onKeyPress(.return)`, `.onSubmit` |

Not bound (no new product shortcuts): ⌘⌫ delete (it is "delete to line start" in text views), ⌥⌘R run,
arrow-key card navigation, Linear's `S`/`L`/⇧D/⌘K/Space peek.

## 5. New strings (all others are verbatim from 02 §A.13)

`期限を追加` (empty due chip), `時刻を指定` (due popover toggle), `{Status}に移動` (VoiceOver action /
context), `ステータス` (Issue menu, context submenu), `Issue` (menu title), `切断`, `User OAuth Token`,
`{Status}を折りたたむ` / `{Status}を展開` (the column fold chevrons), `{Status}、{n}件、折りたたみ中` (a folded strip, VoiceOver), `7日より前に完了した{n}件を非表示` / `すべて表示` / `最近7日間のみ表示` (the Done footer), `保存`, `エージェントに任せる` (owner-requested rename of the reference's `エージェントで実行`; also the Issue-menu and context-menu `エージェントに任せる…`, the run sheet title, the inspector footer and the card button), `Slack アプリを作成`, `クライアント ID`, `クライアントシークレット`, `Google Cloud で OAuth クライアントを作成`, `Google でログイン`, help texts for
`notion_not_connected`, `slack_not_connected`, `slack_not_found`, `google_not_connected`, `google_not_found`, and `needs_reauth` reworded without "claude.ai".

## 6. Info.plist / project facts the shell needs

`LSMinimumSystemVersion 26.0`; `CFBundleLocalizations` = ja, en (system menu items in Japanese [spike]);
`UTExportedTypeDeclarations` for `dev.gnome.task-reference` (conforms to `public.data`); no URL scheme
registration (ASWebAuthenticationSession intercepts `dev.gnome.app:` itself); App Sandbox off, Hardened
Runtime on (round 1).
