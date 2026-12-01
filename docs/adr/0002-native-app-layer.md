# ADR 0002: Native app layer — SwiftUI scene-first, tokens for content, system chrome

- Status: accepted (2026-11-30)
- Refines [ADR 0001](0001-monorepo-architecture.md) for the app layer (GnomeDesign, GnomeModel, GnomeUI,
  apps/macos) and the native integrations (Notion, Slack, T3 bridge port). Element-by-element mapping:
  [0002-ui-map.md](0002-ui-map.md). Native research: [docs/spec/05](../spec/05-native-ui-guidelines.md).
- Where this document and the "Synthesis decision" below differ, the synthesis decision wins.
- Amended 2026-12-01 (the Linear-style board, owner request): see "Amendment: the Linear-style board" at the end.

## Problem

Round 1 fixed everything below the app: `TaskboardStore.apply(BoardCommand)` is the only write path and
`events()` the only feed. What remains is the native app on top of it, and two things changed. First, the
owner wants the reference's visual language and Linear's IA kept, but never at the price of bending native
components, behaviours or motion. Round 1's app layer (in-window scrim modals, custom selects, an overlay
panel) is therefore out. Second, the reference moved to v0.2.0. It adds a timeline, due dates, sub-issues,
checklists rendered in the description, a comment composer and `complete_task`. On top of that, Notion and
Slack link titles now have to work natively.

Several constraints make the shape non-obvious.

- The app must keep working with its window closed: polling, the Dock badge, notices within the 4 s notify
  window, and link resolution.
- Several surfaces edit the same issue: the inspector, the context menu, the menu bar, drag, and VoiceOver
  actions.
- IME-safe Return, Esc and ⌘↩ handling is needed in six text surfaces.
- Drag end must be reliable, because the board is frozen while a drag is in progress.
- Bare-key shortcuts (`c`, `/`) must coexist with text fields.
- Secrets may only live in the Keychain.

Toolchain facts I verified: Xcode 26.6, Swift 6.3.3 and the macOS 26.5 SDK. The sketch in `sketch/`
builds all 11 targets with zero warnings, including the `@main` shell.

## Usage (caller's view)

**Implementer's quickstart.** Run `open apps/macos/Gnome.xcodeproj` and use the GnomeDebug scheme
(`TASKBOARD_FILE=.gnome-dev/board.json`). Then follow these steps.

1. A new user action is one method on `Gnome` (GnomeModel). That method builds one `BoardCommand`.
2. A view calls that method. Views never `await`, never create a `Task`, and never import the store. The
   last of these is enforced by the build, because GnomeUI does not depend on it.
3. A value a view needs is either on `gnome.index` (`BoardIndex`, derived once per snapshot) or is a
   `Presentation` / `L10n` function.
4. Colours, type, metrics and component styles come only from GnomeDesign.

```swift
// 1. The Xcode app target, in full (apps/macos/Gnome/GnomeMain.swift)
@main struct GnomeMain: App {
  @NSApplicationDelegateAdaptor(AppLifecycle.self) private var lifecycle   // owns Gnome for the APP's lifetime
  var body: some Scene { GnomeScenes(gnome: lifecycle.gnome) }            // Window + Settings + commands
}

// 2. A view: read derived state, call intents. Here, a column with drop target
let cards = gnome.index.column(status, matching: gnome.filter)
VStack { ColumnHeader(status: status, count: cards.count); ScrollView { LazyVStack { ForEach(cards) { CardView(card: $0) } } } }
  .columnSurface(isDropTarget: isDropTarget)
  .dropDestination(for: CardDragItem.self) { items, _ in gnome.drop(items.map(\.id), on: status) } isTargeted: { isDropTarget = $0 }

// 3. A draft whose fate depends on the write: completion, still no Task in the view
TextField(L10n.addURL, text: $draft).onSubmit { gnome.addLink(task.id, typed: draft) { ok in if ok { draft = "" } } }

// 4. A text surface with IME-safe submit: the editor reports, the button owns ⌘↩
GrowingTextView(.draft($comment), placeholder: L10n.commentPlaceholder, returnKey: .newline,
                escapeKey: .blurIfNotBlank, maxHeight: Metric.composerMaxTextHeight).activity($editor).textRole(.prose)
Button(L10n.sendComment, systemImage: "arrow.up", action: send).buttonStyle(.send)
  .keyboardShortcut(editor.isFocused && !editor.isComposing ? KeyboardShortcut(.return, modifiers: .command) : nil)

// 5. Settings: connect Notion in one click. The UI lends the browser, the model does OAuth
gnome.integrations.connectNotion { url, scheme in
  try await webAuth.authenticate(using: url, callback: .customScheme(scheme), preferredBrowserSession: .shared, additionalHeaderFields: [:])
}

// 6. A model test, headless: GnomeModel imports neither SwiftUI nor AppKit
let gnome = Gnome(services: .fake(board: fixture), clock: LocalClock(fixed: m("2026-11-30T09:00")), preferences: .inMemory)
gnome.receive(.board(next, origin: .external, added: [t7]))
#expect(gnome.attention.badge == "1" && gnome.index.column(.todo, matching: .init()).first?.id == t7.id)
```

## Shape

### Module map

| Module | Imports | Owns | Public surface |
|---|---|---|---|
| **GnomeDesign** | SwiftUI, AppKit (domain-free) | Content-layer design language: 16 colour tokens as dynamic `NSColor`, type scale (`TextRole`), metrics, radii, motion, 5 button styles, `Chip`/`TagDot`/`FlowLayout`, glyphs (reference SVGs to `NSImage`), `GrowingTextView`, `ToastCapsule`, `AppIconArtwork` | value types and views; nothing for chrome except `GnomeColor.accent` |
| **GnomeModel** | Observation, Foundation, UserNotifications; Core, Store, Integrations, Install. **No SwiftUI, no AppKit** | All app state and policy: `Gnome` (state owner and intents), `BoardIndex`, `Attention`, `LocalClock`, `Preferences`, `RunSession`, `IntegrationsModel`, `Presentation`, `L10n` | domain-typed intents and read-only state; no store, bridge, connector or wire type is reachable |
| **GnomeUI** | SwiftUI, AppKit (router only), AuthenticationServices; GnomeModel, GnomeDesign, Core, JSCompat. **Not Store / Integrations / Install** | Scenes, commands, views, `KeyboardRouter` | `GnomeScenes: Scene` |
| **GnomeShell** (the Xcode app target) | GnomeUI, GnomeModel, GnomeDesign | `@main`, `AppLifecycle`: keep-alive, NSApp mirrors (appearance, Dock icon, badge), notification delegate | – |
| **GnomeIntegrations** (extended) | – | + `SecretStore`/`KeychainSecretStore`, `NotionConnector`, `SlackConnector`, internal OAuth/PKCE/DCR, `MCPHTTPSession` (shared with `T3Bridge`), `LinkEnricher.retry(kind:)`, new `LinkErrorCode`s | four verbs per connector |

```
GnomeShell ─► GnomeUI ─► GnomeModel ─► TaskboardStore ─► TaskboardCore ─► JSCompat
                 │            └─────► GnomeIntegrations, GnomeInstall
                 └─► GnomeDesign (domain-free)            ✗ GnomeUI ─► Store/Integrations (no dependency → build error)
```

Splitting the model from the views is the structural decision that makes the round-1 rules hold by
construction rather than by lint. A view cannot assign `private(set)` state on a class in another module,
and it cannot import a module its target does not declare.

### Data structures first

- **`Gnome`** (`@MainActor @Observable`, one instance, owned by the app delegate). It has one writer per
  piece of state:

  | State | Sole writer |
  |---|---|
  | `index: BoardIndex` | `receive(StoreEvent)`. The initial `readBoard()` result is fed through `receive` too. |
  | `favicons` | the enricher's stream |
  | `mcpEnabled` | `refreshConfig()` |
  | `selection`, `tagFilter`, `query`, `sheet`, `deleteRequest`, `draggedIDs` | navigation intents. `receive` also reconciles `tagFilter` and `deleteRequest`. |

  Some state is derived and never stored. `selectedTask = selection` resolved in `index`, and the inspector
  is presented iff that value is non-nil. `filter = (tagFilter, query)`. `sidebarSelection` is derived from
  `tagFilter`.

- **`BoardIndex`** (pure, `Sendable`, built once per snapshot in O(n log n)). It holds ids pre-sorted per
  status (`updatedAt` desc, stable), a `CardFacts` per task, the children of each parent, the sidebar tags,
  a tag-key set, and live link-error counts. The dominant access patterns run against it:

  | Access | How it is served |
  |---|---|
  | Keystroke search | one `includes` per task on a precomputed JS-lowercased haystack, through the core `TaskFilter` shared with MCP `list_tasks` |
  | Board render | no sort, no lowercasing, no checklist parse |
  | Inspector | O(1) task and parent lookup; sub-issues from the children map |
  | Tag reconcile | O(1) |

  Due labels depend on the clock, so cards compute them from `card.due` and `clock.now`. Only cards with a
  due read the clock, which means a minute tick re-renders only those.

- **`Sheet`** is `.newIssue(NewIssueSheet) | .run(RunSession)`. It has an identity, so "close only if still
  open" is an identity comparison. **`RunSession.Phase`** is `loading | ready(RunForm) | starting(RunForm) |
  failed(message, RunForm?)`. A form exists iff a catalog does. **`RunForm`** is the display projection, so
  the "Effort" label rule, booleans shown as Toggles and hidden single-value options live in the model.

- **`GrowingTextView.Content`** is `.committed(value, onCommit)` (title, description: value in, commit out)
  or `.draft(Binding)` (composer, sheets). **`Activity`** carries `{isFocused, isComposing}` and is reported
  upward.

- **Core extension for v0.2.0.** The core types only gain cases and fields; they are not reshaped.
  - `Due` is `.date(LocalDate) | .dateTime(LocalDate, LocalTime)`, so "a time without a date" cannot be
    represented. `LocalMinute` is produced by the app clock; the core still reads no clock.
  - `TimelineItem` and `Timeline` are sorted, and runs are unique by thread id.
  - `DescriptionLine` and `ChecklistProgress` are added.
  - `Task` gains `timeline`, `due`, `source` and `parent`.
  - `BoardCommand` gains `.addComment`, `.completeTask` and `.toggleChecklistItem(id, line, expectedText)`.
  - `NewTask` and `TaskPatch` gain `due`, `source` and `parent`.
  - `TaskboardError` gains five messages, verbatim.

### Data flow (one direction)

```
store.events() ─► Gnome.receive ─► index (+ reconcile tag filter / delete request, attention.noteAdded, enricher.consider)
       ▲                                │ derived: selectedTask, filter, columns, sidebar, activity
       │                                ▼
store.apply(cmd) ◄─ Gnome.perform ◄─ intent ◄─ view / menu / context menu / drag / VoiceOver action
```

`perform` never adopts `CommandResult.board`. The new board arrives through `receive` like every other
change, and that is why creating an issue and then selecting it is race-free in either event order: the
inspector appears when the snapshot containing the new id arrives.

### Load-bearing decisions

1. **One model-owned state root with derived presentation, and the model is a separate module from the
   views** (per single-source-of-truth and boundary-discipline).
   - `Gnome` lives as long as the app, not the window. ⌘W keeps notices and the badge working, and a
     `Window`-only SwiftUI app would otherwise quit.
   - Inspector visibility, filter, columns and sidebar selection are computed, not synced.
   - All async work goes through `Gnome.spawn`, the only place the app creates tasks. That is also the
     answer to the domain `Task` shadowing Swift's `Task`.
   - Views only render and forward.

2. **Native containers for every reference surface, with the reference tokens confined to the content
   layer.**
   - The window: `Window`, then `NavigationSplitView`, then `.inspector`.
   - `.searchable` and the toolbar sit on the detail column. `Settings` is its own scene, the two dialogs
     are `.sheet`s, and one root `.confirmationDialog` handles deletes.
   - `.commands` are gated by a `FocusedValue`, so menu items act on the key window.
   - Colour tokens are dynamic `NSColor`s, so one table colours SwiftUI and the AppKit text engine, follows
     `NSApp.appearance`, and picks high-contrast variants.
   - The type scale keeps every size, weight and line box, rendered as exact CSS points through
     `lineHeight(.exact)`.

3. **AppKit only at three seams, each with one job and a written rule set.**
   - `GrowingTextView` handles IME-safe editing. It never writes state while marked text exists, never
     clobbers text while focused, and reports focus and composition. It never submits; the surface's
     button owns ⌘↩ through `.keyboardShortcut(composing ? nil : ⌘↩)`.
   - `KeyboardRouter` is a window-scoped local monitor for `c`, `/` and Esc when no text view has focus.
   - `AppLifecycle` mirrors NSApp state.
   - Drag end is handled without AppKit: the board container is the drag source (`dragContainer` plus
     `draggable(containerItemID:)`), and `onDragSessionUpdated` on that container sees `.ended` even after
     the source card's view is gone.

### Hard parts, owned

- **Inspector at narrow widths.** The inspector is a real column with width 380 / 520 / 720,
  user-resizable and remembered by the system. The window minimum is 900×560. Below about 990 pt of board
  width, columns stop at 232 and the board scrolls horizontally, exactly as the reference board does.
  There is no auto-collapse policy, because the reference panel already covered all but 200 pt at its
  minimum and the user can collapse the sidebar (⌃⌘S). Closing has one intent (`closeInspector`) behind
  ×, Esc, a click on the blank board, and the binding's `set(false)`.

- **Toolbar and search under Liquid Glass.** `.searchable(placement: .toolbar)` and the toolbar items are
  attached to the board view, inside the inspector's main content, not to the split view. The search
  field, the crumb chip and New issue therefore stay in the board's toolbar section and are never covered
  by the inspector or moved over it; the reference panel covered them. Layout is controlled with
  `DefaultToolbarItem(kind: .search)`, `ToolbarSpacer` and a hidden shared background for the chip. There
  are at most three custom items (05 pitfall 13).

- **Drag-and-drop end detection.**
  - The source is the container (above).
  - `dragBegan` is called on every `.active` update, so it mutates only on a real change. Otherwise every
    card observing `draggedIDs` would re-render on every mouse move; I found this while sketching.
  - Snapshots that arrive during a drag are held. The latest board is kept, the `added` lists are unioned
    (so a newer snapshot cannot swallow an older one's external additions), and the result is applied on
    drag end.
  - A 10 s watchdog is the last resort.
  - The drop target is the whole column, via `contentShape`.
  - The payload is an exported UTType, in-app move only.

- **Keyboard shortcuts versus text focus.** Each key has exactly one owner (UI_MAP §4).
  - Menu equivalents use modifiers only; a bare-key menu shortcut would steal typing.
  - Bare keys go to `KeyboardRouter`, which skips them whenever an `NSText` is first responder. That keeps
    IME composition and the search field safe.
  - Text-layer Return and Esc belong to `GrowingTextView`.
  - Esc for the panel layer goes to `.onExitCommand` on the inspector when focus is inside it, and to the
    router otherwise. Both call the same intent.
  - ⌘⌫ is deliberately not bound, because it means "delete to line start" in text.

- **Typography: SF Pro, not Inter.**
  - In a scene-first shell, the system draws much of the Latin text on screen: the toolbar search, New
    issue, badges, menus, Picker, DatePicker and Toggle labels, sheet buttons and Settings forms.
  - Inter in the content layer would put two sans-serif families next to each other at 13 pt (an Inter
    title beside a system status Picker). That would read as a web view in a native frame, which is what
    the owner asked us not to build.
  - Japanese renders in Hiragino under either choice, so the family swap changes only Latin text and
    digits.
  - Every size, weight, line box and tabular-digit rule is kept, and those carry the density and rhythm.
  - Reversal is one constant (`TextRole.family`) plus bundling the font.

### Integrations (round 2)

- **Notion**: the hosted MCP with an OAuth 2.1 public client. The flow is discovery (RFC 9728, then RFC
  8414), dynamic client registration with `token_endpoint_auth_method: none`, PKCE S256, `state`, and
  `resource`. The redirect is a private-use scheme, `dev.gnome.app:/oauth/notion` (RFC 8252). The UI lends
  `\.webAuthenticationSession` as a `WebAuthorizer`, so GnomeIntegrations stays UI-free. `notion-fetch`
  goes through `MCPHTTPSession`, the same Streamable-HTTP client the T3 bridge port uses. On a 401, the
  token is refreshed once (a single-flight refresh) and the call retried; if that fails, the status becomes
  `needs_reauth`.
- **Slack**: a User OAuth Token, pasted once and validated with `auth.test`. Slack's MCP has neither DCR
  nor a public client, so OAuth would still require the user to create an app and copy two secrets. Token
  paste is strictly fewer steps. A deep link creates the app from a manifest with the four `*:history`
  scopes. Titles come from `conversations.replies`, then `slackTitleFromResult` (ported).
- **Keychain** is the only secret store: generic password, this device only, idempotent upsert and delete.
  After a successful connect, `LinkEnricher.retry(kind:)` forgets this session's attempts for that kind,
  so pending and error links resolve immediately without a board write.

### Invariants, validation, what it does not do

- **Invariants carried by types:**
  - Run phases.
  - `Due` cases.
  - `LinkState.error`.
  - `Sheet` identity.
  - `TagKey` equality is case-insensitive.
  - `Completion` is a main-actor callback.
- **Invariants enforced by the build:**
  - Views cannot reach the store, integrations or wire types.
  - `private(set)` state is unassignable from a view.
  - No `TextEditor`.
  - No custom chrome backgrounds.
- **Validation** stays where round 1 put it: under the lock, in the core. The app pre-checks only what the
  reference pre-checked: blank sub-issue or comment titles, empty URLs, and the tag split.
- **What it does not do:**
  - No new product features: no ⌘K, peek, display options, bulk select, priorities, or reordering within a
    column.
  - No drafts in the model.
  - No glass on content.
  - No `.task {}` for domain work.
  - No WKWebView.

### Interface depth

- **GnomeModel** exposes about 30 verbs (the product's action list) and read-only state. Behind that
  surface it hides:
  - The store protocol and event semantics.
  - JS-string conversion and command construction.
  - Toast policy and outcome handling.
  - Drag freezing and the held-snapshot merge.
  - The timing of halos, badges and notices.
  - Catalog caching and reconciliation.
  - OAuth, Keychain and link resolution.

  There are no pass-throughs. Each verb adds a rule: same status is a no-op, tags split on `,` and `、`,
  close-if-still-open, and so on.
- **GnomeDesign** hides the CSS line-box model, appearance resolution and IME handling behind roles,
  tokens and one editor.
- **Each connector** has 4 verbs in front of RFC-level flows.
- **The widest surface is `Gnome`.** It is wide because the product has that many verbs, not because
  callers must coordinate calls: every user action is exactly one call.

## Synthesis decision

Second arena round (Opus: SwiftUI scene-first; Sonnet: AppKit window shell hosting SwiftUI content),
run after the owner's direction (keep the design language and Linear's IA, prefer native components and
behavior) and the reference's move to v0.2.0. Cross-judge skipped (no model outside the parent's family).

- **Base: SwiftUI scene-first (this document).** One UI framework for the next contributor, Apple's
  current default for new Mac apps, and its key structural move — a view-free `GnomeModel` module plus a
  `GnomeUI` module that does not depend on the store — turns round 1's app rules into checked boundaries.
  (SwiftPM still allows *transitive* imports, so the "GnomeUI never imports the store/core" half is
  enforced by `repo-checks imports`, not by the compiler; `private(set)` state across the module
  boundary is a true compile error.)
- **Grafted from the AppKit-shell candidate:**
  1. **One command table.** A closed `AppCommand` enum (the product's verb list as data) with one
     `isEnabled(_:)` and one `perform(_:)` on `Gnome`; the menu bar (`.commands`), context menus, the
     toolbar and keyboard shortcuts are all *derived* from that table. `Gnome`'s intent methods stay as
     the implementation. Removes the hand-synced lists a FocusedValue-per-command design accumulates.
  2. **A presentation boundary.** `GnomeUI` depends only on `GnomeModel` and `GnomeDesign` — not on
     `TaskboardCore` or `JSCompat`. Views read `Equatable` presentation values (`CardFacts`,
     inspector rows, `StatusID`, plain `String`s) produced once per snapshot by `BoardIndex`; `JSString`
     and `BoardTask` stop in the model. Equatable cards also give per-card diffing on every poll tick.
  3. **Measured window metrics.** The inspector opens at 380 pt by default, so the ideal 520 pt is applied
     explicitly; a window narrower than sidebar min + board min + inspector min grows when the inspector
     opens, so the minimum window size is derived from those three metrics (≈ 928×560) in
     `GnomeDesign.Metric`, not hard-coded.
     On macOS 27.0.1, presenting a system `.inspector` at 930 pt repeatedly invalidated window
     constraints until AppKit terminated the app. The detail column now hosts the board and inspector in
     an `HSplitView` whose width comes from the space left by the sidebar. The divider resizes the pane.
     The close button, Escape and blank-board click dismiss it.
  4. **Responder-chain evidence for bare keys** (bare keys reach the window from a focused SwiftUI view
     but not from a focused `NSTextView`) backs `KeyboardRouter`'s "skip while an `NSText` is first
     responder" rule.
- **Converged in both candidates (taken as settled):** SF Pro at the reference's exact sizes, weights and
  line boxes instead of bundling Inter (reversible in one place, `TextRole.family`); system Liquid Glass
  chrome with reference tokens only on content; one `NSTextView`-backed editor for every multi-line
  surface with IME-safe Return/Esc and ⌘↩ owned by the submit button; drag freeze with
  `onDragSessionUpdated` plus a watchdog; own writes that absorb external additions still report them
  (fixes reference gotcha 8); Notion via OAuth 2.1 public client (discovery, DCR, PKCE S256) against
  Notion's hosted MCP calling `notion-fetch`; Slack via a pasted user token validated by `auth.test`
  and `conversations.replies`; secrets only in the Keychain; the T3 bridge ported to Swift over a shared
  MCP Streamable-HTTP client.
- **Rejected:** the AppKit window shell as a whole — two UI frameworks and a responder-chain vocabulary
  for every feature, in exchange for control the macOS 26 SDK now mostly provides; its inline delete
  confirmation (native `.confirmationDialog` instead).
- **Owner-facing defaults (changeable):** SF Pro instead of Inter; minimum window ≈ 928×560 instead of
  720×480; the context menu and an "Issue" menu re-expose existing actions only (IA additions, no new
  capability); Dock icon variants kept for parity; Linear features the reference lacks (⌘K, peek, bulk
  select, priorities) are not built.

## Tradeoffs accepted

- We accept SF Pro instead of Inter in exchange for one typeface family across system chrome and content.
  The scale, weights and line boxes are unchanged.
- We accept a real inspector column, so the board reflows when it opens, in exchange for a native resize
  handle, a remembered width, system animation, and a toolbar and search that stay visible.
- We accept a minimum window of 900×560 (the reference allowed 720×480) in exchange for never squeezing the
  inspector below 380.
- We accept native checkboxes, menus, pickers, sheets, a Settings window and a confirmation dialog in place
  of the reference's custom drawings. Each one is listed as a CHANGE in UI_MAP.
- We accept a line-end caret when entering description edit mode, instead of the exact click position, in
  exchange for plain `Text` rows and no text-layout mapping.
- We accept a single due chip with a popover editor, instead of inline date and time inputs, in exchange for
  a native graphical date picker with the same three values: date-only, date and time, and cleared.
- We accept that re-clicking the active tag in the sidebar does not clear it (native list selection) in
  exchange for system sidebar behaviour. Clearing is "Issues" or the chip ×.
- We accept one small AppKit monitor for `c`, `/` and Esc in exchange for bare keys that never fire while
  typing, with or without Full Keyboard Access.
- We accept `Gnome` as a wide class with about 30 methods in exchange for one place per rule, plus a
  separate module boundary that makes its state unassignable from views.
- We accept a new core command, `.toggleChecklistItem(line, expectedText)`, in exchange for checkbox
  toggles that cannot overwrite an agent's concurrent description edit. The reference had that lost
  update.
- We accept Slack token paste instead of OAuth in exchange for fewer setup steps; Slack's MCP makes a
  one-click public client impossible.

## Alternatives considered

- **An AppKit shell hosting SwiftUI content** (`NSSplitViewController` with an inspector item, `NSToolbar`
  with `NSSearchToolbarItem`, an `NSDraggingSource` card, keys in the responder chain). It gives exact
  control over collapse and toolbar placement. But it exposes two state models to every feature (delegates
  plus `@Observable`) and re-implements what the 26 SDK now provides (drag sessions, toolbar search
  placement, `Settings`, `commands`). Its two real advantages, drag end and key routing, are already
  solved here at two small seams. It is deeper in AppKit and shallower for the agent who writes the next
  feature.
- **A three-column `NavigationSplitView`** (sidebar | board | issue). The board becomes the "content"
  column with a width cap, and a missing selection leaves an empty third column. Semantically the issue is
  an inspector of the board's selection, not a navigation destination.
- **An issue window per issue** (`WindowGroup(for: TaskID.self)`, Linear's "open in new window"). This is a
  new feature, and it multiplies surfaces that need the same live data. Single instance is a requirement
  (05 pitfall 17).
- **The round-1 C app layer** (in-window overlays, custom selects, Inter). This was rejected by the owner's
  direction.
- **Drafts in the model** (per-issue draft store). That is more state and more invalidation rules. `.id(task.id)` on the
  inspector gives the reference's exact draft lifetime for free.

## Open questions and risks

- **Biggest risk.** The shell is pure SwiftUI containers, so a container behaviour that doesn't match the
  IA has no local AppKit escape hatch. Examples: the toolbar search moving over the inspector at some
  widths, `.inspector` forcing window growth, the list selection swallowing the "Issues" re-click,
  `.keyboardShortcut` versus a first-responder `NSTextView`, and Esc during IME composition inside a
  sheet. Mitigation: seven one-day spikes first (below). Each has a fallback that doesn't touch
  GnomeModel, because the model speaks only domain types and intents (for example, a card can become an
  `NSDraggingSource` representable without a model change).
- **Store contract.** Is it acceptable that `StoreEvent.board(.local, added:)` must carry tasks absorbed by
  our own locked re-read, excluding the one our command created? This fixes reference Gotcha 8, and no
  API change is needed, but the store implementation must honour it.
- **Notion redirect.** Will Notion's DCR accept a private-use scheme as a `redirect_uri`? If not, a
  loopback redirect (RFC 8252 §7.3) is the fallback, inside `NotionConnector` only.
- **Slack deep link.** Does Slack's "create app from manifest" deep link accept `manifest_json`? If not,
  the fallback is a "copy manifest" button.
- **App-icon tiles.** Should they stay? With an Icon Composer bundle icon, a Dock override loses the tinted
  and clear looks.
- **Context menu and Issue menu.** Are they acceptable as IA additions (no new capability), or should they
  be dropped?
- **Spikes (in order):**
  1. IME matrix: GrowingTextView, TextField `onSubmit`, Esc and ⌘↩ while composing, in a sheet and in the
     inspector.
  2. Inspector width at 900 pt, plus toolbar and search placement with the inspector open and closed.
  3. Drag: `dragContainer` with classic `dropDestination`, an end event after the source view disappears,
     cancel, an empty column, edge auto-scroll.
  4. Bare keys with Full Keyboard Access on and off.
  5. The "Issues" re-click gesture inside a `List` selection.
  6. Menu images (status and provider) in light and dark.
  7. Dock reopen after ⌘W for a `Window` scene.
- **Compiler finding.** Swift 6.3.3 crashes in IRGen when a method reference is passed as a SwiftUI
  `Binding` setter (an `@isolated(any)` parameter in the 26 SDK). I hit this in the sketch, and it is now
  rule A14.

## Next implementation step

Build `BoardIndex.init` and `Gnome.receive` against a fake store with tests for the cases below, then
render `MainWindow` with real cards on the `.gnome-dev` board:

- Snapshot ordering.
- Tag-filter reconcile.
- Held snapshots during a drag.
- Halo and badge accounting.
- Create-then-select in both event orders.

## Amendment: the Linear-style board (2026-12-01)

The owner asked for Linear's board vocabulary, and three decisions above no longer hold as written; the element-level
detail is in the [UI map](0002-ui-map.md) (rows 6, 8, 9a-9c, 12-15, 18a, 20, 28a-28b, 39 and section 4).

- **State.** `tagFilter` (and `SidebarItem.tag`, the sidebar's tag list, the toolbar crumb, `.clearTagFilter`) is gone. The
  board is filtered by `Gnome.filterSelection` (four facets: statuses, priorities, labels, a created-date preset or range;
  OR inside a facet, AND across facets and with `query`), transient like `query`; `receive` reconciles a selected label that
  left the board. `filter` is `(filterSelection, query)` plus the Done age window.
- **Columns.** Folding a column to a strip is replaced by hiding it into a "Hidden columns" panel
  (`Preferences.hiddenColumns`, Canceled and Duplicate by default). There are seven statuses (D19) and an optional priority
  (D20), and a Board | List layout (`Preferences.layout`). The palettes (`Gnome.picker`) are a sheet bound to model state.
- **Keys.** `s` and `p` are bare router keys; the palette's arrows, digits and Return are the second `.onKeyPress` exception
  (A8), because its own sheet and focused search field are exactly what the router steps aside for.
- **Words.** The UI says label (ラベル); the wire and the files keep `tags` (frozen contract, R4).
