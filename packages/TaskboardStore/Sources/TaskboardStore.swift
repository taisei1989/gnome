// TaskboardStore: the ~/.taskboard protocol, owned in ONE place.
// Shared by the MCP server process and the app process; interoperates with any foreign writer that
// follows the reference protocol (the old artifact app, the old Node server, other agents).
//
// Public surface: one actor, twelve members. Hidden behind it: path derivation, the mkdir lock
// (50ms+jitter retry, 3s timeout, 10s stale), in-process FIFO serialization, read-apply-atomic
// tmp+rename write, ENOENT/EISDIR semantics with Node-formatted error text, the notify handshake
// (both halves), favicon cache format, and change detection.
// NOT exposed (and not importable as a separate module): locks, raw file writes, codecs.
// There is deliberately no `write(Board)`: the only way to change board.json is `apply`, and the only way to change
// context.json is `applyContext`.
//
// MARK: Usage
//
//   // gnome-mcp main
//   let store = TaskboardStore(location: .fromEnvironment(ProcessInfo.processInfo.environment))
//   // MCP add_task
//   let result = try await store.apply(.addTask(NewTask(title: title, tags: tags)))
//   // MCP list_tasks: the reference's filter reads the local clock (`localStamp()`), so the store owns it
//   let tasks = board.tasks(matching: filter, now: store.localNow())
//   // MCP notify (the 200ms poll / 4s wait handshake lives here, not in the tool)
//   switch try await store.postNotice(text, waitUpTo: env.notifyWait) { case .delivered: ...; case .queued: ... }
//   // App: one stream drives the whole UI sync (watcher + 1.5s floor + own writes)
//   for await event in store.events() { model.receive(event) }
//   // MCP list_tasks / app: the owner's context, read fresh on every call; set_context / app import change it
//   let file = try await store.context()
//   let context = try await store.applyContext(.set(key: "status", value: "shipping", by: .agent(name: "claude-code")))
//   // App: show pending agent notices, then mark them delivered under the lock
//   try await store.deliverPendingNotices { body in await presenter.show(body) }

internal import Darwin
internal import Dispatch
internal import Foundation
public import JSCompat
internal import Synchronization
public import TaskboardCore

/// Where everything lives. Derived exactly like the reference:
/// board = $TASKBOARD_FILE (non-empty) else $HOME/<dot>taskboard/board.json; dir = dirname(board);
/// board.lock = path.join(dir, "board.lock") (normalized); notifications.* / config.json /
/// favicons.json = "\(dir)/<name>" (string concatenation: matters only for odd TASKBOARD_FILE values,
/// but the lock path appears verbatim in the "Board is locked" error). context.json and context.lock are Gnome's own
/// (not in the reference), named like their siblings.
public struct StoreLocation: Sendable, Hashable {
  public let boardFile: String
  public let directory: String
  public let boardLock: String
  public let notificationsFile: String
  public let notificationsLock: String
  public let configFile: String
  public let faviconsFile: String
  public let contextFile: String
  public let contextLock: String

  /// The files that sit next to `boardFile` (`TASKBOARD_FILE` verbatim, any path).
  public init(boardFile: String) {
    self.boardFile = boardFile
    directory = PosixPath.dirname(boardFile)
    boardLock = PosixPath.join(directory, "board.lock")
    notificationsFile = directory + "/notifications.json"
    notificationsLock = directory + "/notifications.lock"
    configFile = directory + "/config.json"
    faviconsFile = directory + "/favicons.json"
    contextFile = directory + "/context.json"
    contextLock = directory + "/context.lock"
  }

  /// HOME env first (Node's os.homedir()), then getpwuid.
  public static func fromEnvironment(_ env: [String: String]) -> StoreLocation {
    if let file = env["TASKBOARD_FILE"], !file.isEmpty { return StoreLocation(boardFile: file) }
    return StoreLocation(boardFile: PosixPath.join(homeDirectory(env), dataDirectoryName, "board.json"))
  }

  /// The data directory below the home directory.
  static let dataDirectoryName = ".taskboard"

  /// `os.homedir()`: `$HOME` when it is set (even empty, like libuv), else the passwd entry.
  private static func homeDirectory(_ env: [String: String]) -> String {
    if let home = env["HOME"] { return home }
    if let entry = getpwuid(getuid()), let dir = entry.pointee.pw_dir { return String(cString: dir) }
    return "/"
  }
}

/// The value of `new Date()` used for PERSISTED timestamps (createdAt/updatedAt/deliveredAt) and
/// for `localNow()`. Injected so the conformance testhost can reproduce freeze.cjs. Deadlines,
/// lock staleness and notify polling read the `StoreTimer` instead (real in production and in the testhost,
/// as `Date.now()` stays real under freeze.cjs).
public protocol TimestampClock: Sendable { func epochMilliseconds() -> Double }

/// `Math.random()`; injected so the testhost can reproduce freeze.cjs's LCG.
public protocol RandomSource: Sendable { func next() -> Double }

public struct SystemClock: TimestampClock {
  public init() {}
  public func epochMilliseconds() -> Double { wallClockMilliseconds() }
}

public struct SystemRandom: RandomSource {
  public init() {}
  public func next() -> Double { Double.random(in: 0..<1) }
}

/// The host zone, backed by Foundation's `TimeZone` (JSCompat is Foundation-free, so the OS lookup
/// lives here). The reference's `TZ` is a conformance input: the harness injects fixed identifiers.
public struct SystemTimeZone: JSTimeZone {
  private let identifier: String?

  /// The process zone, like V8's default: the `TZ` environment variable when it is set and names a zone, else the
  /// system setting. Looked up on every use, so a zone change while the process runs is followed.
  public init() { identifier = nil }

  /// An IANA zone such as "Asia/Tokyo" or "UTC" (conformance scenarios pin TZ this way).
  public init(identifier: String) { self.identifier = identifier }

  public func localTZA(_ t: Double, isUTC: Bool) -> Double {
    let zone = resolvedZone()
    return JSUTCOffsetTimeZone { ms in
      Double(zone.secondsFromGMT(for: Date(timeIntervalSince1970: ms / 1000))) * 1000
    }.localTZA(t, isUTC: isUTC)
  }

  private func resolvedZone() -> TimeZone {
    if let identifier { return TimeZone(identifier: identifier) ?? .gmt }
    if var tz = ProcessInfo.processInfo.environment["TZ"], !tz.isEmpty {
      if tz.hasPrefix(":") { tz.removeFirst() }
      if let zone = TimeZone(identifier: tz) { return zone }
    }
    return .current
  }
}

/// Reference constants; frozen (changing them breaks interop with foreign writers).
public struct LockTiming: Sendable {
  /// Plus jitter in [0, retry/2).
  public var retry: Duration = .milliseconds(50)
  public var timeout: Duration = .milliseconds(3000)
  public var stale: Duration = .milliseconds(10_000)
  public static let reference = LockTiming()

  public init() {}

  /// Shorter timings for tests only (the reference constants are frozen for real use).
  public init(retry: Duration, timeout: Duration, stale: Duration) {
    self.retry = retry
    self.timeout = timeout
    self.stale = stale
  }
}

public enum NoticeDelivery: Sendable, Hashable {
  /// "通知しました"
  case delivered
  /// "Gnome アプリが開いていないため、次に開いたときに表示します"
  case queued
}

public enum StoreEvent: Sendable {
  /// A new board snapshot. `origin == .local` when it is our own write and nothing else: `.external` when it came from
  /// another process, or when our own write's locked re-read absorbed another writer's change this subscriber had not
  /// seen yet;
  /// `added` = tasks new relative to the last snapshot this subscriber saw. For `.local` that INCLUDES tasks
  /// that our own locked re-read absorbed from other writers, and excludes the one our own `addTask` created
  /// (reference gotcha 8). The first snapshot of a stream is `.external` with `added == []`.
  case board(Board, origin: Origin, added: [BoardTask])
  /// notifications.json changed (or the 1.5s floor elapsed with pending entries).
  case noticesMayHaveChanged

  public enum Origin: Sendable { case local, external }
}

public actor TaskboardStore {
  public nonisolated let location: StoreLocation
  private let clock: any TimestampClock
  private let zone: any JSTimeZone
  private let random: any RandomSource
  private let timing: LockTiming
  private let timer: any StoreTimer
  /// In-process FIFO per lock path. Needed because actor methods are re-entrant across `await`:
  /// without it two `apply` calls in one process would both poll the mkdir lock.
  private let boardGate = SerialGate()
  private let noticeGate = SerialGate()
  private let contextGate = SerialGate()
  /// One entry per live `events()` stream: its own baseline, so every subscriber sees every change exactly once.
  private var subscribers: [UUID: Subscriber] = [:]
  private var endedBeforeStart: Set<UUID> = []
  /// `deliverPendingNotices` is not re-entered while one is in flight (the app would present a notice twice).
  private var isDelivering = false

  /// What `apply` last put on disk: the exact bytes and the board they decode to. Set only after a successful write,
  /// never from a decode (a file with invalid dates decodes to a board that depends on the clock at that moment).
  /// Not a cache of the board: every read still goes to the file, and any other bytes are decoded as before.
  private struct WrittenBoard {
    let bytes: [UInt8]
    let board: Board
  }
  private var lastWritten: WrittenBoard?
  /// Reads of board.json, and how many of them had to parse it (tests assert that our own bytes are not parsed again).
  private(set) var boardReads = 0
  private(set) var boardParses = 0

  public init(
    location: StoreLocation, clock: any TimestampClock = SystemClock(), zone: any JSTimeZone = SystemTimeZone(),
    random: any RandomSource = SystemRandom(), timing: LockTiming = .reference, timer: any StoreTimer = SystemTimer()
  ) {
    self.location = location
    self.clock = clock
    self.zone = zone
    self.random = random
    self.timing = timing
    self.timer = timer
  }

  /// Lock-free read (`readBoard`): ENOENT -> .empty (nothing created on disk); other OS errors ->
  /// `.fileSystem("EISDIR: illegal operation on a directory, read '<path>'")`.
  public func readBoard() throws(TaskboardError) -> Board { try loadBoard() }

  /// THE mutation entry point (`mutateFile`). Idempotent w.r.t. crashes: board.json is always
  /// either the old or the new bytes; a crash while holding the lock leaves a lock dir that any
  /// writer reclaims after 10s. A no-op command (e.g. complete_task with the same report) still
  /// rewrites the file, like the reference.
  public func apply(_ command: BoardCommand) async throws(TaskboardError) -> CommandResult {
    await boardGate.acquire()
    defer { boardGate.release() }
    try makeDirectories(location.directory)
    let lock = DirLock(path: location.boardLock)
    try await lock.acquire(timing: timing, random: random, timer: timer)
    defer { lock.release() }
    let board = try loadBoard()  // fresh, under the lock
    let result = try board.applying(command, now: isoNow(), zone: zone)
    let bytes = result.board.encodedForDisk().utf8Bytes
    try atomicWrite(location.boardFile, bytes, random: random)
    lastWritten = Self.decodesToItself(result.board) ? WrittenBoard(bytes: bytes, board: result.board) : nil
    publishLocal(command, read: board, result)
    return result
  }

  /// `localStamp(new Date())`: "now" for the overdue / due_by filters, from the injected clock
  /// (frozen in the conformance testhost, like the reference under freeze.cjs) and the injected zone.
  public nonisolated func localNow() -> LocalStamp {
    LocalStamp(epochMilliseconds: clock.epochMilliseconds(), in: zone)
  }

  /// `readConfig`: read per call; ENOENT -> enabled; EISDIR etc. -> `.fileSystem`.
  public func config() throws(TaskboardError) -> BoardConfig {
    BoardConfig.decode(try readText(location.configFile))
  }

  /// App's MCP switch. Compact JSON, atomic, NO lock (reference behaviour; single app writer).
  public func setMCPEnabled(_ enabled: Bool) throws(TaskboardError) {
    try makeDirectories(location.directory)
    try atomicWrite(location.configFile, BoardConfig(mcpEnabled: enabled).encodedForDisk(), random: random)
  }

  /// context.json, read on every call (no cache) and without the lock: writers replace the file atomically, so a read
  /// sees the old or the new context, never a torn one. A missing file is `.missing`; a file that is not a valid context is
  /// `.corrupt` (never repaired, never thrown: the caller decides what to show). OS errors surface as `.fileSystem`.
  public func context() throws(TaskboardError) -> ContextFile {
    ContextFile.decode(try readContextText())
  }

  /// context.json's text. Never the board file (`TASKBOARD_FILE=/x/context.json` makes the two paths one, and a context
  /// write would replace the board) and never a FIFO or device (a blocking open would hang every `list_tasks`).
  private func readContextText() throws(TaskboardError) -> JSString? {
    guard location.contextFile != location.boardFile else { throw .contextUnavailable }
    var board = stat()
    var context = stat()
    if stat(location.boardFile, &board) == 0, stat(location.contextFile, &context) == 0,
      board.st_dev == context.st_dev, board.st_ino == context.st_ino
    {
      throw .contextUnavailable
    }
    return try readBytes(location.contextFile, regularOnly: true).map { JSString(utf8Decoding: $0) }
  }

  /// THE way to change context.json (`ContextChange` is closed, like `BoardCommand`). The app and `gnome-mcp` both
  /// write it, so: in-process FIFO, `mkdir -p`, context.lock, a FRESH read, the pure change, atomic tmp+rename, and
  /// the new context is returned. A corrupt file throws `.contextCorrupt` and is left untouched; a change that breaks a
  /// limit throws and writes nothing. A change that alters nothing still rewrites the file, like `apply`.
  /// context.lock is its own mkdir lock (same algorithm and constants as board.lock) so a context write never waits
  /// for a long board write, and a stuck board lock never blocks the context.
  @discardableResult
  public func applyContext(_ change: ContextChange) async throws(TaskboardError) -> UserContext {
    await contextGate.acquire()
    defer { contextGate.release() }
    _ = try readContextText()  // refuse before creating anything
    try makeDirectories(location.directory)
    let lock = DirLock(path: location.contextLock)
    try await lock.acquire(timing: timing, random: random, timer: timer)
    defer { lock.release() }
    let next = try ContextFile.decode(try readContextText()).applying(change, now: isoNow().raw)
    // Personal data: owner-only, unlike the board files.
    try atomicWrite(location.contextFile, next.encodedForDisk().utf8Bytes, mode: 0o600, random: random)
    return next
  }

  /// MCP half of the handshake: validate, append under notifications.lock (keep last 50), then
  /// poll every 200ms WITHOUT lock for this entry's truthy deliveredAt, until `waitUpTo` elapsed
  /// (deadline computed after the append; always at least one 200ms tick).
  public func postNotice(_ message: JSString, waitUpTo: Duration) async throws(TaskboardError) -> NoticeDelivery {
    let entry = try await mutateNotices { (list, store) throws(TaskboardError) in
      // `appendNotification(list, message)`: the default parameters run in order (now, then the id), then the
      // entry validates the message.
      let now = store.isoNow()
      let id =
        "n-" + JSNumber.toString(store.timer.epochMilliseconds(), radix: 36) + "-"
        + JSNumber.toString(store.random.next(), radix: 36).slice(2, 8)
      let text = try NoticeList.validate(message)
      let appended = list.appending(message: text, id: id, now: now)
      return (appended.list, appended.entry)
    }
    let deadline = timer.epochMilliseconds() + waitUpTo.milliseconds
    while true {
      await timer.sleep(for: .milliseconds(200))
      let list = try readNotices()
      if list.entries.contains(where: { $0.id == entry.id && $0.isDelivered }) { return .delivered }
      if timer.epochMilliseconds() >= deadline { return .queued }
    }
  }

  /// App half: read undelivered (lock-free), `present` ONE combined body (NoticeList.body), then
  /// markDelivered(ids) under the lock. Unlike the reference (D7) the change fingerprint is NOT
  /// refreshed from a post-write stat, so an entry appended between read and mark is seen on the
  /// next check instead of being stranded.
  @discardableResult
  public func deliverPendingNotices(_ present: @Sendable (JSString) async -> Void) async throws(TaskboardError) -> Int {
    guard !isDelivering else { return 0 }
    isDelivering = true
    defer { isDelivering = false }
    let pending = try readNotices().undelivered
    guard !pending.isEmpty else { return 0 }
    await present(NoticeList.body(pending))
    let ids = Set(pending.map(\.id))
    try await mutateNotices { list, store in (list.markingDelivered(ids, now: store.isoNow()), ()) }
    return pending.count
  }

  /// favicons.json: compact `{host: "data:image/png;base64,..."}`, NO trailing newline, no lock;
  /// entries failing `^data:image/png;base64,[A-Za-z0-9+/=]{16,100000}$` are dropped on load.
  public func favicons() -> [JSString: JSString] {
    guard let text = try? readText(location.faviconsFile), let parsed = try? JSON.parse(text),
      case .object(let object) = parsed
    else { return [:] }
    var out: [JSString: JSString] = [:]
    for (host, value) in object.entries {
      if let data = value.stringValue, Self.isHost(host), Self.isPNGDataURL(data) { out[host] = data }
    }
    return out
  }

  public func saveFavicons(_ map: [JSString: JSString]) throws(TaskboardError) {
    var object = JSObject()
    for host in map.keys.sorted() { object[host] = .string(map[host] ?? "") }
    try makeDirectories(location.directory)
    try atomicWrite(location.faviconsFile, JSON.stringify(.object(object)), random: random)
  }

  /// `^[a-z0-9.-]+$`
  private static func isHost(_ host: JSString) -> Bool {
    !host.isEmpty
      && host.units.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || JSRegexClass.isDigit($0) || $0 == 0x2E || $0 == 0x2D }
  }

  /// `^data:image/png;base64,[A-Za-z0-9+/=]{16,100000}$`
  private static func isPNGDataURL(_ text: JSString) -> Bool {
    let prefix: JSString = "data:image/png;base64,"
    guard text.startsWith(prefix) else { return false }
    let payload = text.units[prefix.length...]
    return payload.count >= 16 && payload.count <= 100_000
      && payload.allSatisfy {
        JSRegexClass.isDigit($0) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x2B
          || $0 == 0x2F || $0 == 0x3D
      }
  }

  /// App-only change feed. Starts a kqueue watch on the DIRECTORY (atomic rename = dir write) plus
  /// a 1.5s timer floor; each trigger runs one synchronous fingerprint check (mtime_ns, size, inode),
  /// then reads, compares with the subscriber's last snapshot and emits. Triggers are idempotent, so duplicates
  /// are harmless. The first event of every stream is the current board (`.external`, `added == []`).
  public nonisolated func events() -> AsyncStream<StoreEvent> {
    let (stream, continuation) = AsyncStream.makeStream(of: StoreEvent.self)
    let id = UUID()
    continuation.onTermination = { [self] _ in Task { await self.unsubscribe(id) } }
    Task { await self.subscribe(id, continuation) }
    return stream
  }

  // MARK: - Internals

  private func isoNow() -> Timestamp { Timestamp(epochMilliseconds: clock.epochMilliseconds()) }

  /// Read + repair, no lock. The file is ALWAYS read; its bytes are only parsed again when they are not the bytes this
  /// store wrote last (`lastWritten`), because decoding is a pure function of the bytes and we know what they decode to.
  private func loadBoard() throws(TaskboardError) -> Board {
    guard let bytes = try readBytes(location.boardFile) else { return .empty }
    boardReads += 1
    if let lastWritten, bytesEqual(lastWritten.bytes, bytes) { return tickingLikeADecode(lastWritten.board) }
    boardParses += 1
    let clock = clock
    return Board.decode(
      JSString(utf8Decoding: bytes), now: { Timestamp(epochMilliseconds: clock.epochMilliseconds()) }, zone: zone)
  }

  /// Whether `Board.decode` of this board's bytes gives this board back, in any time zone. Three ways it would not:
  /// `addTask` mints `TB-1e+21` once `nextNumber` reaches 1e21 and decode drops that task (`TaskID(minting:)`); a
  /// `nextNumber` that is not a finite integer >= 1 (a 309-digit id overflows it to Infinity, written as `null`) is
  /// not what decode recomputes; and a zone-less timestamp (only a hand-edited file has one) is read as local time, so
  /// a zone change can reorder the timeline of the very same bytes. Those bytes must be parsed, not remembered.
  private static func decodesToItself(_ board: Board) -> Bool {
    guard JSNumber.isInteger(board.nextNumber), board.nextNumber >= 1 else { return false }
    return board.tasks.allSatisfy { task in
      TaskID(validating: task.id.raw) != nil && JSDate.isCanonicalISOString(task.createdAt.raw)
        && JSDate.isCanonicalISOString(task.updatedAt.raw)
        && task.timeline.allSatisfy { JSDate.isCanonicalISOString($0.at.raw) }
    }
  }

  /// A decode reads the clock once per task (see `Board.decode`) and the frozen conformance clock advances on every
  /// read, so a skipped decode must tick it as often or every later persisted timestamp would shift.
  private func tickingLikeADecode(_ board: Board) -> Board {
    for _ in board.tasks { _ = clock.epochMilliseconds() }
    return board
  }

  private func readNotices() throws(TaskboardError) -> NoticeList {
    guard let text = try readText(location.notificationsFile) else { return .empty }
    return NoticeList.decode(text)
  }

  /// `mutateNotifications`: in-process FIFO, `mkdir -p`, notifications.lock, fresh read, op, atomic write.
  @discardableResult
  private func mutateNotices<T: Sendable>(
    _ op: (NoticeList, isolated TaskboardStore) throws(TaskboardError) -> (NoticeList, T)
  ) async throws(TaskboardError) -> T {
    await noticeGate.acquire()
    defer { noticeGate.release() }
    try makeDirectories(location.directory)
    let lock = DirLock(path: location.notificationsLock)
    try await lock.acquire(timing: timing, random: random, timer: timer)
    defer { lock.release() }
    let (list, value) = try op(try readNotices(), self)
    try atomicWrite(location.notificationsFile, list.encodedForDisk(), random: random)
    return value
  }

  // MARK: events

  private struct Subscriber {
    let continuation: AsyncStream<StoreEvent>.Continuation
    let watcher: DirectoryWatcher
    /// The board this subscriber last received (nil until the first snapshot).
    var lastBoard: Board?
    var boardSeen = false
    var boardFingerprint: FileFingerprint?
    var noticesSeen = false
    var noticesFingerprint: FileFingerprint?
    var noticesPending = false
  }

  private func subscribe(_ id: UUID, _ continuation: AsyncStream<StoreEvent>.Continuation) {
    if endedBeforeStart.remove(id) != nil { return }
    let watcher = DirectoryWatcher(directory: location.directory, floor: .milliseconds(1500)) { [self] trigger in
      Task { await self.check(id, trigger) }
    }
    subscribers[id] = Subscriber(continuation: continuation, watcher: watcher)
  }

  private func unsubscribe(_ id: UUID) {
    guard let subscriber = subscribers.removeValue(forKey: id) else {
      endedBeforeStart.insert(id)
      return
    }
    subscriber.watcher.cancel()
  }

  /// One trigger: fingerprint both files, re-read what changed, emit what is new.
  private func check(_ id: UUID, _ trigger: WatchTrigger) {
    guard var subscriber = subscribers[id] else { return }
    let boardFingerprint = FileFingerprint.of(location.boardFile)
    if !subscriber.boardSeen || boardFingerprint != subscriber.boardFingerprint, let board = try? loadBoard() {
      subscriber.boardSeen = true
      subscriber.boardFingerprint = boardFingerprint
      if board != subscriber.lastBoard {
        let added = subscriber.lastBoard.map { board.added(since: $0) } ?? []
        subscriber.lastBoard = board
        subscriber.continuation.yield(.board(board, origin: .external, added: added))
      }
    }
    let noticesFingerprint = FileFingerprint.of(location.notificationsFile)
    let changed = !subscriber.noticesSeen || noticesFingerprint != subscriber.noticesFingerprint
    var emit = false
    if changed {
      let pending = (try? readNotices())?.undelivered.isEmpty == false
      emit = subscriber.noticesSeen || pending  // the first look only matters when something is waiting
      subscriber.noticesSeen = true
      subscriber.noticesFingerprint = noticesFingerprint
      subscriber.noticesPending = pending
    } else if trigger == .floor && subscriber.noticesPending {
      emit = true  // the floor: entries are still waiting, ask the app again
    }
    if emit { subscriber.continuation.yield(.noticesMayHaveChanged) }
    subscribers[id] = subscriber
  }

  /// The snapshot after our own write. `added` is relative to what THIS subscriber last saw: it includes tasks our
  /// locked re-read absorbed from other writers, and excludes the task our own `addTask` created. The origin is
  /// `.local` only when the board our write started from (`read`, under the lock) is the one this subscriber last
  /// saw: otherwise the snapshot also carries another writer's change that the subscriber has not been shown (or it
  /// is the subscriber's first snapshot), so it is `.external`.
  private func publishLocal(_ command: BoardCommand, read: Board, _ result: CommandResult) {
    var created: TaskID?
    if case .addTask = command { created = result.task?.id }
    for (id, var subscriber) in subscribers {
      let added = subscriber.lastBoard.map { result.board.added(since: $0).filter { $0.id != created } } ?? []
      let origin: StoreEvent.Origin = subscriber.lastBoard == read ? .local : .external
      subscriber.lastBoard = result.board
      subscriber.continuation.yield(.board(result.board, origin: origin, added: added))
      subscribers[id] = subscriber
    }
  }
}

/// Async FIFO mutex (one in-flight body at a time, arrival order).
final class SerialGate: Sendable {
  private struct State {
    var locked = false
    var waiters: [CheckedContinuation<Void, Never>] = []
  }
  private let state = Mutex<State>(State())

  /// How many callers are queued behind the owner (tests use it to know that a caller has taken its place in line).
  var waiterCount: Int { state.withLock { $0.waiters.count } }

  /// Returns when the caller owns the gate; pair every call with `release()`.
  func acquire() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let mustWait = state.withLock { state -> Bool in
        if state.locked {
          state.waiters.append(continuation)
          return true
        }
        state.locked = true
        return false
      }
      if !mustWait { continuation.resume() }
    }
  }

  /// Hands the gate to the next waiter, or opens it.
  func release() {
    let next = state.withLock { state -> CheckedContinuation<Void, Never>? in
      if state.waiters.isEmpty {
        state.locked = false
        return nil
      }
      return state.waiters.removeFirst()
    }
    next?.resume()
  }

  func run<T: Sendable>(_ body: @Sendable () async throws(TaskboardError) -> T) async throws(TaskboardError) -> T {
    await acquire()
    defer { release() }
    return try await body()
  }
}
