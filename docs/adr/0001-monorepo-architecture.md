# ADR 0001: Monorepo architecture — Swift everywhere, JavaScript as the oracle

- Status: accepted (2026-11-30)
- Scope: the whole repo shape (languages, module graph, data/write path, MCP server, conformance,
  install/migration). The app layer (UI architecture, design system under native chrome,
  integrations) is refined by [ADR 0002](0002-native-app-layer.md).
- Reference snapshot: v0.2.0 (`conformance/reference/SNAPSHOT.sha256`). This ADR was first drafted
  against v0.1.0; see "Amendments" at the end.

## Problem

Rebuild the Gnome task board as a native macOS app plus an MCP server that is a byte-level drop-in
for `~/.taskboard/mcp-server.mjs`, then move three agent registrations to it. What makes the shape
non-obvious:

- **The app and the server run the same rules.** The reference app and server share a byte-identical
  586-line `core`, and both write `board.json` / `notifications.json` concurrently under a mkdir-lock
  protocol. Two implementations of these rules would be two writers that drift apart.
- **The contract is JavaScript semantics.** This means WHATWG `href`, V8 `Date.parse` validity,
  `String.prototype.trim` and `toLowerCase` (Final_Sigma), UTF-16 lengths, lone surrogates that
  round-trip (`"\ud83d"`, fixture 33), `JSON.stringify` formatting, JS number formatting in id echo,
  and JS own-property key order. Foundation gets each of these subtly wrong (verified in the grounding).
- **Constraints I verified on this machine.** JavaScriptCore has no `URL`, no timers, and a different
  `Date.parse` validity rule than V8 (`2026-02-30` is NaN in JSC and valid in V8). SwiftPM's resource
  accessor resolves bundles at the `.app` root, and `swift build` leaves `.xcassets` uncompiled.
  `--explicit-target-dependency-import-check` rejects imports of non-dependencies but allows
  transitive ones. `NSImage` renders SVG natively.
- Agents must work while the app is closed. There is no daemon. 166 golden transcripts exist from the
  real server.

## Usage (caller's view)

**Operator (README quickstart):**
```sh
make bootstrap && make check            # Xcode 26 / Swift 6.3; Node 26 only for `make conformance`
make conformance                        # goldens + interop + fuzz vs the frozen node oracle
make install                            # Gnome.app → ~/Applications, gnome-mcp → ~/.taskboard/bin (lockstep)
~/.taskboard/bin/gnome-mcp register --agent all --dry-run   # shows the 3 config edits
~/.taskboard/bin/gnome-mcp register --agent all && ~/.taskboard/bin/gnome-mcp doctor
~/.taskboard/bin/gnome-mcp unregister --restore --agent all # rollback: node + mcp-server.mjs again
```

**Call site 1, the MCP tool (`TaskboardMCP/Tools.swift`).** Wire args become a domain command, and
the store does the rest:
```swift
case .updateTask:
  let id = try args.requireString("id")
  let patch = TaskPatch(title: try args.optString("title"), status: try args.optString("status"), /* … key order */)
  return .value(try await store.apply(.updateTask(id, patch)).task!.jsonValue)
```

**Call site 2, an app intent (`GnomeApp/BoardModel.swift`).** The same command and the same
interpreter. The UI receives the result through the event stream, never by assigning it:
```swift
public func move(_ id: JSString, to status: Status) async {
  guard board.task(id: id)?.status != status else { return }
  do { _ = try await services.store.apply(.updateTask(id, .status(status))) }
  catch { showToast(error.message.string) }          // verbatim "Board is locked by another process (…)"
}
```

**Call site 3, a view.** It reads derived state and design tokens and contains no rules:
```swift
ForEach(model.columns) { column in
  ColumnView(column).dropDestination(for: TaskRef.self) { refs, _ in Task { await model.move(refs[0].id, to: column.status) }; return true }
}
Text(task.id.raw.string).gText(.meta).foregroundStyle(.g(.tertiary))
```

**Call site 4, a future CLI (`apps/cli`, not built now).** It is the same two lines and needs no
restructuring: `let store = TaskboardStore(location: .fromEnvironment(env)); try await store.apply(.addTask(NewTask(title: t)))`.

## Shape

**Languages and runtimes.** Everything that ships is Swift 6.3. That covers the app (SwiftUI with
AppKit bridges), the server (`gnome-mcp`, one static binary), and the T3 bridge (ported). Node 26.8.1
exists only under `conformance/` as the frozen oracle. The data model and every rule live in one
Swift package that both processes link (per single-source-of-truth).

**Data structures first.**
- `JSString` is UTF-16 code units, and it is the only text type in the core. Its methods are the JS
  operations (`trimmed`, `lowercased`, `length`, `slice`, `includes`). Using a Foundation string op on
  wire text is therefore a type error, not a conformance bug (per encode-lessons-in-structure).
  `JSONValue` and `JSObject` model `JSON.parse` output: doubles, lone surrogates, last-wins duplicate
  keys, and array-index keys ordered first. `JSURL`, `JSDate.isParsable` and `JSNumber` complete
  `JSCompat`. That module is Foundation-free, as is `TaskboardCore`, which keeps a Swift→Wasm web
  client possible.
- In `Board`, `byID` is an `OrderedDictionary<rawID, Task>`. File order (append, stable-sort ties,
  `addedTasks`) and O(1) lookup come from one structure, and duplicate ids cannot be represented. The
  same idea applies throughout. `KeyedList` makes links unique by `HTTPURL` and runs unique by
  threadId, with first-wins insert. `TagList` is unique by its JS-lowercase key and keeps the first
  spelling. `LinkState.error(code:)` makes "error exists only when state is error" a type fact.
  `HTTPURL` can only be constructed through `normalizeUrl`, and `kind` is computed from it, never
  stored (derive, don't sync). `Title` is trimmed and non-empty. `Timestamp` holds a V8-valid string
  verbatim. `nextNumber` is a `Double`, so precision loss on huge ids matches the reference.
- Dominant access patterns traced through these structures: get/update/delete by id (O(1));
  list_tasks and the board (filter → stable sort, one `TaskFilter` shared by MCP and the app's search);
  the label facet's counts (derived); a poll diff (`added(since:)` via key lookup). Nothing needs an index
  added later.

**One mutation path.** `TaskboardStore` is one actor and the deepest module. Its 9 methods
(`readBoard`, `apply`, `config`, `setMCPEnabled`, `postNotice`, `deliverPendingNotices`,
`favicons`/`saveFavicons`, `events`) hide path derivation, the mkdir lock (50 ms + jitter, 3 s timeout,
10 s stale), an in-process FIFO (`SerialGate`, because actor methods are re-entrant across `await`),
fresh-read-under-lock, the pure `Board.applying(_:now:)`, tmp+rename writes, Node-formatted errno text
(`EISDIR: illegal operation on a directory, read '…'`), both halves of the notify handshake, and change
detection. There is deliberately no `write(Board)`. `BoardCommand` is a closed enum (`addTask`,
`updateTask`, `deleteTask`, `recordRun`, `setLinkMeta`, `resetLinkMeta`). The closure-style
`mutate { board in … }` would let app code skip a rule the MCP path enforces. The enum also surfaced a
rule the reference hid in app code: `recordRun` advances backlog/todo to in_progress in the same write
(per boundary-discipline: validate at the edge, then pure logic).

**How the app and MCP share `~/.taskboard`.** Both are ordinary participants in the reference
protocol, so they also interoperate with the old Node server and the old artifact app during
migration. Every write re-reads under the lock, so concurrent writers serialize and nothing is lost.
That is the honest answer to "two writers, what happens?". The file format is fixed, so per-actor
files aren't available, and the lock-plus-re-read is the merge. The app's in-memory board has exactly
one writer, `BoardModel.receive(StoreEvent)`. The store emits `.local` after its own writes and
`.external` (with `added`) from a directory kqueue watch plus a 1.5 s floor. Each trigger is an
idempotent fingerprint check (mtime_ns, size, inode). While a card is dragged, external snapshots
are deferred. The notify handshake is unchanged on the wire, and the app delivers within about 100 ms
instead of up to 1.5 s, which matters against the server's 4 s wait. The app's stranded-entry race is
fixed (D7). `config.json` is read on every call, written only by the app. `favicons.json` is
app-only and keeps the same format.

**Parity is proven, not hoped for (`conformance/`).** There are five layers. (1) The 54 scenarios
replay against `taskboard-testhost`, which is the production server with `freeze.cjs`-identical
clock and LCG. (2) Unit vectors generated from the oracle (URL zoo, Date matrix, trim/lower/number)
run inside `swift test`. (3) A seeded differential fuzzer runs 300 cases per PR and 50k nightly.
(4) Mixed Node+Swift lock contention. (5) The production binary runs on the clock-free scenarios.
The comparator normalizes only frozen-clock values (α-renamed by first appearance, so equality and
order structure are still checked), notification ids, and reply order where the reference itself
is concurrent. Every other difference must be a registered divergence. A registered divergence that
stops diverging fails CI. Goldens and vectors are regenerated from the sha-pinned oracle, so
hand-editing them fails CI, and a Claude Code deny rule blocks agents from editing them at all.

**Named divergences (complete list for v1).**

| ID | Divergence | Why |
|---|---|---|
| D1 | U+2028/2029 don't split stdin lines | Reference bug: requests go unanswered |
| D2 | `constructor` / `toString` / `__proto__` → -32601 | Reference quirk |
| D3 | In-process concurrent adds get ids in arrival order | Not deterministic in the reference either |
| D4 | updatedAt sort uses code-unit order, not ICU `localeCompare` | Identical for any ISO timestamp |
| D5 | Residual legacy-`Date.parse` mismatches the fuzzer finds | Target: zero |
| D6 | tmp file unlinked on a failed write | Invisible to the protocol |
| D7 | App notice-delivery race fixed | Entries were stranded |
| D8 | Settings > MCP shows the native command | The binary changed |
| D9 | Notion/Slack titles not resolved; links stay `pending` | No claude.ai connectors natively |

**Host APIs (constraint 4).**

| Status | APIs and their native form |
|---|---|
| Kept as is | Board/config/notices/favicons file I/O (`TaskboardStore`, POSIX) |
| Replaced | `childProcess.exec` → `ProcessRunner` with explicit argv and PATH. curl → URLSession. `open` → NSWorkspace. `window.setOptions` → `WindowChrome` (hidden title bar, fullSizeContentView, 1280×800, min 720×480, `WindowDragGesture` regions). Menu → SwiftUI `.commands` (Edit + Gnome › 設定… ⌘,). Dock badge/icon → NSDockTile / `AppIconRenderer`. `notification.show` → UNUserNotificationCenter (body only). Notification permission → UN authorization + System Settings URL. localStorage → UserDefaults (same key names). Clipboard → NSPasteboard. DOMParser → tolerant title scanner + WHATWG entity table. canvas → CoreGraphics. Focus/visibility → NSApp active + occlusion. HTML5 DnD → `draggable`/`dropDestination`. t3-bridge.mjs → Swift `T3Bridge`, with the same CLI contract, probed by `bridge-probe.mjs` |
| Dropped | Full-access gate and denied screens (non-sandboxed app; only "ファイルにアクセスできません" + 再試行 remains for I/O failure). Browser/local mode and the install banner. Notion/Slack connectors and their permission rows: rows show 利用できません and links stay pending. A `LinkResolver` seam is reserved for API-token resolvers in v2 |

**Build and boundaries.** One root `Package.swift` is the whole module graph, with code under
`packages/*` and `apps/*` via `path:`. The app is a thin Xcode project: a hand-authored pbxproj with
synchronized folders, plus `Gnome` and `gnome-mcp` targets that both link package products. Both
`main.swift` files are one line, so the Xcode-embedded helper and the SwiftPM binary cannot diverge.
Enforcement comes in layers:
- SwiftPM target dependencies.
- Swift 6 `InternalImportsByDefault` and `MemberImportVisibility`.
- `swift build --explicit-target-dependency-import-check error`.
- `repo-checks`, which allows only direct-dependency imports and enforces the layer table, the
  banned-API list (no `trimmingCharacters` / `lowercased()` / `JSONSerialization` / `URL(string:)` in
  wire modules, no literal colours/fonts in views), the pbxproj guard, and version sync.

**Design system.** `GnomeDesign` is domain-free. Each token family is one table (`GColor` with
light/dark pairs, `GTextStyle` with the CSS line-box model, `GMetric`, `GRadius`), and a test parses
the frozen `style.css` to check parity. Components encapsulate their own state tables. Text editing
uses an NSTextView-backed `GTextArea` (IME-safe Enter, commit on blur). Modals are in-window
overlays, not sheets, matching the reference's scrim and placement. Icons are the reference SVGs,
rendered by NSImage. One CoreGraphics renderer draws the app icon for the Dock, the Settings tiles
and the AppIcon set.

**Distribution and lockstep.** Agents run `~/.taskboard/bin/gnome-mcp`, which is a symlink to a
content-addressed `versions/<sha12>/`. The Release app embeds the helper and installs it on launch
only if newer, reproducing the reference's install-on-launch so the app and the agents' server never
disagree on the format. Registration goes through each agent's own CLI (`claude mcp add-json -s user`
with `CLAUDE_CONFIG_DIR` for the second profile), after a byte backup. *(Amended: Codex is edited in
place — gnome-mcp swaps only the byte range of `[mcp_servers.taskboard]` — because the real
`codex mcp add|remove` rewrites every other `[mcp_servers.*]` table, dropping comments and unknown
keys; found by the pre-migration safety review, see `packages/GnomeInstall/AGENTS.md` N1.)* The legacy
`mcp-server.mjs` is left untouched, so rollback is a single re-registration.

**What this does not do.** No database. No daemon. No WebView. No schema change. No `add_run` over
MCP. No new MCP tools.

## Synthesis decision

Produced by `/pstack:architect` with a three-runner arena (Opus: Swift-native core; Sonnet:
TypeScript engine; Opus: unconstrained). The cross-judge step was skipped: the configured pool has
no model outside the parent's family. Scored on compatibility fidelity, single source of truth,
interface depth, native-app fit, operability and growth.

- **Base: the unconstrained candidate (this document).** It converged independently with the
  Swift-native candidate on the load-bearing decisions (one Swift core shared by app and server,
  a `JSString` UTF-16 text type, one locked mutation path, a hand-rolled JSON-RPC layer instead of the
  official Swift MCP SDK, install to `~/.taskboard/bin`, registration through each agent's own CLI).
  That convergence is the strongest signal of the round. It won the base over the Swift-native
  candidate on three points: a closed `BoardCommand` enum behind one `apply` (one entry point
  instead of six methods); `TaskboardStore.events()` as the only writer of the app's in-memory board
  (the other candidate also adopted mutation results, i.e. two update paths); and a single root
  `Package.swift` with a Foundation-free `JSCompat`/`TaskboardCore` (Wasm stays possible).
- **Grafted from the Swift-native candidate:**
  1. In-process golden replay inside `swift test` (no Node needed for the default test run); the
     Node oracle stays for `make conformance` (differential, fuzz, lock interop).
  2. The measured WebURL 0.4.2 deltas against Node 26.8.1 as the initial `JSURL` patch table
     (130/135 probe URLs identical; the 5 misses are `^` in paths → `%5E`, and ASCII `xn--` labels
     that Node keeps verbatim).
  3. `.claude/settings.json` deny rules for live data, agent configs, goldens and the pbxproj, in
     addition to this candidate's PreToolUse guard hook.
- **Grafted from the TypeScript-engine candidate:**
  1. The MCP layer may construct only agent-facing commands (`addTask`, `updateTask`,
     `completeTask`); `repo-checks` fails the build if `TaskboardMCP` references any other
     `BoardCommand` case. The reference exposes no delete over MCP, and an agent copying the nearest
     example must not be able to add one by accident.
  2. Measured facts used as constraints: a directory watch sees tmp+rename in ~18 ms on this
     machine (so watch + the 1.5 s floor keeps `notify` far inside its 4 s budget), and live Claude
     Code sessions rewrite `~/.claude.json` continuously (so configs are edited only through the
     agents' CLIs).
- **Rejected:** the TypeScript engine as a whole — a 144 MB Node SEA helper needing JIT
  entitlements, async IPC on every UI read, generated Swift models, and no path to iOS, in exchange
  for JS semantics that the oracle-driven conformance suite gives the Swift core anyway. The
  Swift-native candidate's "clock-call parity" (calling `now()` exactly where V8 did, so goldens
  compare byte-exact) — it constrains how core code is written for a test convenience; α-normalized
  timestamps check the same structure. Its two-manifest layout (`packages/GnomeKit` + `apps/mcp`).
- **Naming rule (added in synthesis):** `Taskboard*` modules own the frozen `taskboard` contract
  (wire name, `~/.taskboard` files); `Gnome*` modules are the product. A contributor can tell from the
  module name whether a change is a compatibility change.

## Tradeoffs accepted

- We accept a custom string type in the core, with `.string` at the UI boundary, in exchange for
  exact lone-surrogate round-trips and compile-time protection against Foundation semantics.
- We accept porting about 15 JS primitives, including a V8 legacy date-validity port and a
  WebURL patch layer, in exchange for no runtime JS anywhere. The oracle fuzzer is what makes that
  port safe.
- We accept a hand-written JSON-RPC layer of about 200 lines instead of the official Swift MCP SDK,
  because the SDK cannot echo arbitrary-typed ids or reproduce the no-reply, -32600 and isError rules.
- We accept a closed command enum, so a new kind of edit means touching Core, in exchange for one
  rule path shared by MCP, app and CLI.
- We accept two build definitions for the `gnome-mcp` binary (a SwiftPM executable and an Xcode tool
  target for embedding) in exchange for codesign-correct embedding. Both compile the same one-line
  `main.swift`, and CI builds both and runs `--version` on the embedded copy.
- We accept one hand-authored pbxproj in exchange for a correct `.app` (resources, assets, signing)
  without tuist or xcodegen.
- We accept that the Release app writes `~/.taskboard/bin` on launch, which looks surprising, in
  exchange for lockstep versions of the two writers. The reference did the same with `mcp-server.mjs`.
- We accept α-normalizing clock values in conformance in exchange for not forcing the core to
  reproduce the reference's clock-read count per parsed task.
- We accept dropping Notion/Slack title resolution for v1, because there are no native connectors.

## Alternatives considered

- **TypeScript engine as the single source** (Node for MCP, JSC or a Node child for the app). Its
  parity is free only inside Node. JSC lacks `URL` and timers and differs from V8 on `Date.parse`
  validity, so the app would host a second runtime with its own divergences behind a JSON boundary,
  with mirrored or generated Swift types. Alternatively it would bundle Node (~100 MB) into a
  "native" app. Its interface is shallow for Swift callers: every view-level rule (filter, labels,
  tag colour) is either a VM call or a duplicate.
- **Keep the Node server and port the core to Swift for the app only.** That gives two
  implementations of one rule set writing one file (split ownership), with drift caught only by luck,
  and agents keep depending on Node.
- **Rust core with UniFFI and Wasm.** It has the best generic multi-client story, but it adds a third
  toolchain and an FFI boundary for about 600 lines of rules. It still needs the same JS-semantics
  shims, and the user asked for Swift.
- **App as sole writer, with the MCP binary as a relay over XPC or a socket.** This violates "MCP
  works when the app is closed" and turns a file protocol into a service.
- **SwiftPM-only `.app` with no Xcode project.** Rejected after probing: resource bundles land at
  the `.app` root, which breaks codesigning, and asset catalogs aren't compiled.

## Open questions and risks

- Is the `JSString`-everywhere ergonomics cost acceptable, or would you trade lone-surrogate
  exactness (fixture 33) for plain `String` plus a named divergence?
- Should non-ISO legacy dates get the full V8 legacy-parser port, or ISO plus the probed forms, with
  the rest registered as D5?
- Is it OK that Notion/Slack links stay `pending` in v1? If not, is a Notion/Slack API token in the
  Keychain acceptable for v2?
- Will the old artifact app be quit for good at cutover? Two apps double-deliver notices.
  `doctor` detects it, but cannot stop it.
- **Biggest risk: long-tail JS-semantics mismatches.** The WebURL 0.4.2 spec lag (`^` in paths) and
  V8 legacy dates are the likeliest sources, found late on real hand-edited data. Mitigations are the
  vectors, 50k nightly fuzz, and `doctor --shadow` on a copy of the live board before cutover.
- **Second risk: SwiftUI fidelity.** Drag lifecycle (no reliable `dragend`) and IME-aware Enter may
  need AppKit (`NSDraggingSource`, NSTextView). The sketch already isolates both behind GnomeDesign.

## Next implementation step

Vendor the oracle and harness into `conformance/`, make `drive.mjs` select its server with
`SERVER=reference|swift`, and generate `vectors/*.json`. Then implement `JSCompat` until those
vectors pass, because every later layer depends on it.

## Amendments (2026-11-30, after the arena)

1. **The reference moved to v0.2.0** during design (MCP `serverInfo.version` 0.2.0; the artifact
   was republished). New domain: `timeline` (run / completed / reopened / comment, replacing
   `runs`, with legacy migration), `due` (local date or datetime), `source`, `parent` (sub-issues),
   Markdown checklists, and the `complete_task` tool. The shape above absorbs this unchanged: new
   `BoardCommand` cases (`completeTask`, `addComment`, …), new `TaskboardCore` types, and regenerated
   goldens. Two new parity requirements land in `JSCompat`: real `Date.parse` *values* (the timeline
   sorts by them, so validity alone is not enough) and local-time formatting (`localStamp`, used by
   `overdue` / `due_by`), which makes the time zone a conformance input.
2. **The reference keeps moving.** `conformance/reference/` is a pinned snapshot with a sha256
   manifest; refreshing it is an explicit, reviewed operation (`node conformance/harness/refresh.mjs`
   regenerates every golden), never a side effect.
3. **Owner decisions:** the T3 bridge is ported to Swift (as sketched). Notion and Slack link titles
   must work natively (divergence D9 is withdrawn): see ADR 0002 for the OAuth/MCP-client design.
   The UI keeps the design language and Linear's information architecture but prefers native macOS
   components and behavior; ADR 0002 replaces this document's "in-window overlays matching the
   scrim" stance.
