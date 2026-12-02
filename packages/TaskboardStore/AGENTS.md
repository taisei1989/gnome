# TaskboardStore

The `~/.taskboard` protocol, owned in one place: paths, mkdir lock, in-process FIFO, atomic tmp+rename writes, Node
formatted errno text, the notify handshake (both halves), favicons, change events. Shared by the MCP process and the
app; interoperates with any foreign writer that follows the reference protocol.
Root rules ([AGENTS.md](../../AGENTS.md)) apply; these add to them.

- **S1** Lock names, the 50 ms / 3000 ms / 10000 ms constants, the tmp naming and the file formats are frozen. Foreign
  writers (the old Node server, the old artifact app) depend on them. **[tool]** (lock interop in `make conformance`)
- **S2** Every mutation re-reads the board under the lock. Never apply a command to a cached board. There is
  deliberately no `write(Board)`. **[tool]** (interop test: concurrent Node writers lose nothing)
  The FILE is always read; only parsing is skipped, and only for bytes identical to what this store wrote last
  (`lastWritten`, set after a successful write, never from a decode, and only for a board that decodes to itself:
  `decodesToItself`, because `addTask` can mint an id that decode drops). Such a skip still ticks the injected clock
  once per task, exactly like the decode it replaces (`tickingLikeADecode`). **[test]** (`WrittenBoardTests`; the
  golden replay does not catch a wrong tick count, its normalizer renames the clock's instants by first appearance;
  the `TB-1e+21` case there pins `decodesToItself`)
- **S3** Actor methods are re-entrant across `await`. Anything that holds a lock goes through `SerialGate`. **[prose]**
- **S4** OS errors surface as Node-formatted text (`EISDIR: illegal operation on a directory, read '<path>'`). Extend
  the errno table, never improvise strings. **[tool]** (goldens 18-10, 23)
- **S5** Deadlines, lock staleness, lock retry sleeps and notify polling go through the injected `StoreTimer`
  (`SystemTimer`, the real clock, in production and in the testhost). Only persisted timestamps and `localNow()` read
  the injected `TimestampClock` (frozen in the testhost, as `Date.now()` stays real under `freeze.cjs`). Never call
  `Task.sleep` or read the clock directly in the lock or notify code. **[tool]** (conformance)
- **S6** Only this module (and `GnomeInstall` for its own layout, `GnomeSessions` for `<board dir>/sessions`) creates, renames
  or removes files; board.json only ever changes through `apply`. **[tool]** (repo-checks `banned`)
- **S7** Tests use a temp directory per test. Never the live `~/.taskboard`. **[tool]** (Claude Code guard hook)
- **S8** A test that depends on elapsed time injects a manual `StoreTimer` and asserts the protocol (retries, poll
  ticks, staleness), never a wall-clock bound. A test that must stay in real time (cross-process, golden replay) lives
  in a `.serialized` suite tagged `.timing`, asserts lower bounds strictly and upper bounds generously. **[prose]**
- **S9** `context.json` is changed only by `applyContext`: its own in-process gate and `context.lock` (the same `DirLock`
  and constants as `board.lock`), a FRESH read under the lock, the pure `ContextChange`, atomic write. `context()` reads the
  file on every call, lock-free. The context is not part of `events()` or its fingerprint: the app re-reads on demand.
  **[test]** (`ContextStoreTests`)
