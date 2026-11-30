# Divergences from the reference

`gnome-mcp` is a drop-in for the reference `mcp-server.mjs` (v0.2.0, `conformance/reference`). **Any observable
difference must be listed here**, with its reason and the test that pins it, and registered in the conformance
registry (`conformance/divergences.json`, read by `conformance/kit`) so the comparator knows the one item it may differ on. A registered
divergence that stops diverging FAILS conformance (stale registry), so this list stays true. Nothing outside this
list is allowed: if a golden disagrees with Swift, Swift is wrong.

Not divergences: values the comparator alpha-renames (clock timestamps produced by the frozen clock, notice id time
parts) and reply order for scenarios the reference itself replies out of order for. The time zone is a conformance
input, not a divergence: goldens run under fixed zones (Asia/Tokyo, UTC).

| ID | Divergence | Why | Pinned by |
|---|---|---|---|
| D1 | Stdin lines split on `\n` only (one trailing `\r` is stripped): a lone CR and U+2028 / U+2029 do not split | Reference bug: Node's `readline` also splits on a lone CR and on U+2028/U+2029, and `JSON.stringify` emits those two code points raw, so a title containing one is cut into two parse errors and the request is never answered. Swift answers it once (`LineSplitter`). A lone CR between two requests on one line is therefore one parse error instead of two answers. | goldens `28-u2028-splits-lines` and `32-framing-and-id-echo` (registered); `TaskboardMCPTests` framing |
| D2 | Method names that are `Object.prototype` members (`constructor`, `toString`, `hasOwnProperty`, `__proto__`) get `-32601 Method not found: <name>` | Reference quirk: its `METHODS[msg.method]` lookup finds inherited members and then answers `{}`, `"[object Undefined]"` or `-32603` with an internal message, and two of those replies overtake the rest of their chunk. A closed `Method` enum has no such names. | golden `01-initialize-and-protocol` (registered); `TaskboardMCPTests` classification |
| D3 | Concurrent `add_task` calls in one process get ids in arrival order | The reference's order under concurrency is not deterministic either (it depends on lock polling). Compared as a set. | golden `27-in-process-concurrency` (registered, `byID`) |
| D4 | `list_tasks` sorts by `updatedAt` in UTF-16 code-unit order, not ICU `localeCompare` | Identical for every ISO-8601 timestamp, which is everything Gnome writes. Differs only for hand-edited legacy spellings on one board. Note the timeline does NOT use this: it sorts by `Date.parse` value. | fuzz class `mixed-legacy-date-sort`; `TaskboardCoreTests` sort test |
| D5 | Residual legacy `Date.parse` mismatches that the differential fuzzer finds | `JSDate.parse` ports V8's legacy date parser; any input where it still differs is registered here individually. Target: zero entries. | fuzzer + date vectors (generated from `core-probe*.mjs`) |
| D6 | The tmp file of a failed write is unlinked | The reference leaves `board.json.tmp-xxxxxxxx` behind when `writeFile` or `rename` fails. Invisible to the protocol (nothing reads tmp files). | `TaskboardStoreTests` (failed-write cleanup) |
| D7 | The app's notice-delivery race is fixed | The reference app refreshes its change fingerprint from a post-write stat, so a notice appended between its read and its mark-delivered is stranded. Swift does not refresh the fingerprint from the post-write stat, so the entry is seen on the next check. The wire handshake is unchanged. | `TaskboardStoreTests` notice handshake; golden `12-notify-delivered-by-app` still holds |
| D8 | Settings > MCP shows the native command | The binary changed (`~/.taskboard/bin/gnome-mcp`, no Node). Display only. | ADR 0002 (app) |
| D9 | **Withdrawn.** | It said Notion and Slack titles would not resolve natively. The owner decided they must work: `GnomeIntegrations` resolves Notion titles through Notion's hosted MCP (`notion-fetch`, OAuth 2.1 public client with dynamic registration and PKCE) and Slack titles through `conversations.replies` with the user's token, both parsed by the reference's own title functions (ADR 0002). | `GnomeIntegrationsTests` (fake OAuth + MCP server, link vectors) |
| D10 | IDNA / Unicode table drift: WebURL implements Unicode 13, Node 26.8.1 Unicode 17, so some newer-Unicode hostnames are rejected by `gnome-mcp` | A link whose host needs a table newer than WebURL's is "Invalid link" here and a valid link in the reference. Real boards hold ASCII and long-standing IDN hosts. Pinned as expected-divergent vectors. | `JSCompatTests` URL vectors (expected-divergent) |
| D11 | `JSON.parse` rejects nesting deeper than 128 | V8's parser is iterative and accepts deeper input; a Swift worker thread overflows its stack on it. The server answers `-32700 Parse error` for such a line. No real tool argument nests past a handful. | `JSCompatTests` depth test, `TaskboardMCPTests` framing |
| D12 | `add_task` on a board whose next id number cannot advance is refused with `Task id TB-<n> is already in use: ...` | Only a hand-edited board gets there: at `nextNumber` >= 2^53 `Number + 1` stalls, so the reference appends a second task with the same id (the file holds both, the next read keeps only the first). `Board` holds unique ids, and overwriting the existing task would lose data, so the Swift core refuses and writes nothing. | `TaskboardCoreTests` (`aStalledNextNumberNeverOverwritesAnExistingTask`); fuzz knob `FUZZ_HUGE` |
| D13 | App only: a cached favicon is accepted only when the decoded body is a PNG | The reference stored any body that matched its `data:image/png;base64,` pattern, so an HTML error page base64-encoded as "PNG" could be cached and drawn as a broken image. `favicons.json` keeps the same format; only what goes in is stricter. | `GnomeIntegrationsTests` favicon tests |
| D14 | App only: web link titles honour the page's declared charset (`Content-Type` / `<meta charset>`) | The reference decoded every page as UTF-8, so Shift_JIS / EUC-JP pages produced mojibake titles. UTF-8 pages are unaffected. | `GnomeIntegrationsTests` web-title tests |
| D15 | App only: Google Docs/Drive link titles resolve through the Drive API when the user connects Google; the title is the file name, without the ` - Google ドキュメント` suffix the web page gives | The reference fetched the web page, which is a login error without a `<title>` for any private file. With the user's own OAuth client the app asks `files.get` for the name; a public file, or no connection, still takes the web page. `kind` stays `web` on disk (the link is routed by its url, inside the enricher). | `GnomeIntegrationsTests` (`GoogleFlowTests`, `GoogleDriveURLTests`, `LinkEnricherTests`) |

## Adding a divergence

1. Reproduce it as a golden scenario or a vector first (`conformance/harness`), or find it with the fuzzer.
2. Fix Swift if it is a Swift bug. Register only when matching the oracle is wrong or impossible.
3. Add the row here (next free `D<n>`), the registry entry, and the test that pins it, in one PR.
4. Never edit goldens or vectors to make a divergence disappear (rule R5).
