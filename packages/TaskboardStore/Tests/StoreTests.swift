import Foundation
import JSCompat
import Synchronization
import TaskboardCore
import Testing

@testable import TaskboardStore

// The store's contract is pinned twice: here (unit level, a temp directory per test, NEVER the live
// ~/.taskboard) and by conformance/ (goldens 17-31, lock interop with Node writers).

/// A fresh scratch directory per test; removed when the value goes away.
final class Scratch: Sendable {
  let directory: String
  var board: String { directory + "/board.json" }

  init() {
    directory = NSTemporaryDirectory() + "gnome-store-test-" + UUID().uuidString
    try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
  }

  deinit { try? FileManager.default.removeItem(atPath: directory) }

  var location: StoreLocation { StoreLocation(boardFile: board) }

  func store(
    clock: any TimestampClock = SystemClock(), random: any RandomSource = SystemRandom(),
    timing: LockTiming = .reference, zone: any JSTimeZone = SystemTimeZone(identifier: "UTC"),
    timer: any StoreTimer = SystemTimer()
  ) -> TaskboardStore {
    TaskboardStore(location: location, clock: clock, zone: zone, random: random, timing: timing, timer: timer)
  }

  /// A `board.lock` directory made by "another process", last modified `ageMilliseconds` before `timer`'s now.
  @discardableResult
  func foreignLock(ageMilliseconds: Double = 0, timer: ManualTimer) throws -> String {
    let lock = directory + "/board.lock"
    try FileManager.default.createDirectory(atPath: lock, withIntermediateDirectories: false)
    let mtime = Date(timeIntervalSince1970: (timer.epochMilliseconds() - ageMilliseconds) / 1000)
    try FileManager.default.setAttributes([.modificationDate: mtime], ofItemAtPath: lock)
    return lock
  }

  func read(_ name: String) -> String? { try? String(contentsOfFile: directory + "/" + name, encoding: .utf8) }
  func write(_ name: String, _ text: String) {
    try? text.write(toFile: directory + "/" + name, atomically: false, encoding: .utf8)
  }

  /// What another writer does: tmp + rename, so a directory watcher sees one atomic change.
  func writeAtomically(_ name: String, _ text: String) {
    let tmp = directory + "/" + name + ".tmp-ext"
    try? text.write(toFile: tmp, atomically: false, encoding: .utf8)
    rename(tmp, directory + "/" + name)
  }

  func names() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []).sorted() }
}

struct FixedClock: TimestampClock {
  var ms: Double = 1_767_225_600_000
  func epochMilliseconds() -> Double { ms }
}

/// Always the same `Math.random()`: 0.5 is "0.i" in base 36, so tmp names are predictable.
struct FixedRandom: RandomSource {
  var value = 0.5
  func next() -> Double { value }
}

/// Polls `condition` until it holds or `seconds` pass. The limit only turns a lost event into a failure instead of a
/// hang, so it is far above what a loaded machine needs.
func eventually(_ seconds: Double = 30, _ condition: () async -> Bool) async -> Bool {
  let deadline = Date().addingTimeInterval(seconds)
  while Date() < deadline {
    if await condition() { return true }
    try? await Task.sleep(for: .milliseconds(10))
  }
  return await condition()
}

@Suite("Reference constants")
struct ConstantTests {
  @Test func lockTimingIsFrozen() {
    let t = LockTiming.reference
    #expect(t.retry == .milliseconds(50))
    #expect(t.timeout == .milliseconds(3000))
    #expect(t.stale == .milliseconds(10_000))
  }
}

@Suite("StoreLocation and paths")
struct LocationTests {
  @Test func locationDerivesFromTaskboardFileOrHome() {
    let custom = StoreLocation.fromEnvironment(["TASKBOARD_FILE": "/tmp/x/board.json", "HOME": "/h"])
    #expect(custom.directory == "/tmp/x" && custom.boardLock == "/tmp/x/board.lock")
    #expect(
      custom.notificationsFile == "/tmp/x/notifications.json" && custom.notificationsLock == "/tmp/x/notifications.lock"
    )
    #expect(custom.configFile == "/tmp/x/config.json" && custom.faviconsFile == "/tmp/x/favicons.json")
    let home = StoreLocation.fromEnvironment(["HOME": "/h"])
    #expect(home.boardFile == "/h/.taskboard/board.json")
    let empty = StoreLocation.fromEnvironment(["TASKBOARD_FILE": "", "HOME": "/h"])
    #expect(empty.boardFile == "/h/.taskboard/board.json")  // empty means unset, like `||` in the reference
  }

  @Test func pathsFollowNodePathSemanticsForOddValues() {
    #expect(PosixPath.dirname("board.json") == "." && PosixPath.dirname("/board.json") == "/")
    #expect(PosixPath.dirname("/a/b/") == "/a" && PosixPath.dirname("a/b") == "a" && PosixPath.dirname("") == ".")
    #expect(PosixPath.join("/a//b/", "c/../board.lock") == "/a/b/board.lock")
    #expect(PosixPath.join(".", "board.lock") == "board.lock")
    let relative = StoreLocation.fromEnvironment(["TASKBOARD_FILE": "board.json"])
    #expect(relative.directory == "." && relative.boardLock == "board.lock" && relative.configFile == "./config.json")
  }
}

@Suite("Errors, atomic writes, reads")
struct FileProtocolTests {
  @Test func nodeFormattedErrorText() {
    #expect(
      nodeErrorText(errno: EISDIR, syscall: "read", path: "/x/board.json")
        == "EISDIR: illegal operation on a directory, read '/x/board.json'")
    #expect(
      nodeErrorText(errno: EACCES, syscall: "mkdir", path: "/x/board.lock")
        == "EACCES: permission denied, mkdir '/x/board.lock'")
    #expect(nodeErrorText(errno: ENOTDIR, syscall: "open", path: "/f/x") == "ENOTDIR: not a directory, open '/f/x'")
    #expect(
      nodeErrorText(errno: EISDIR, syscall: "rename", path: "/a.tmp", destination: "/a")
        == "EISDIR: illegal operation on a directory, rename '/a.tmp' -> '/a'")
    #expect(nodeErrorText(errno: EEXIST, syscall: "mkdir", path: "/x") == "EEXIST: file already exists, mkdir '/x'")
  }

  @Test func readingADirectoryIsEISDIRAndAMissingFileIsNotAnError() async throws {
    let s = Scratch()
    let store = s.store()
    #expect(try await store.readBoard() == .empty)  // ENOENT: an empty board, nothing created
    #expect(s.names().isEmpty)
    try FileManager.default.createDirectory(atPath: s.board, withIntermediateDirectories: false)
    await #expect(
      throws: TaskboardError.fileSystem(JSString("EISDIR: illegal operation on a directory, read '\(s.board)'"))
    ) {
      try await store.readBoard()
    }
    // a mutation fails the same way, and the lock is released
    await #expect(
      throws: TaskboardError.fileSystem(JSString("EISDIR: illegal operation on a directory, read '\(s.board)'"))
    ) {
      try await store.apply(.addTask(NewTask(title: "x")))
    }
    #expect(!s.names().contains("board.lock"))
    try FileManager.default.createDirectory(atPath: s.directory + "/config.json", withIntermediateDirectories: false)
    await #expect(
      throws: TaskboardError.fileSystem(
        JSString("EISDIR: illegal operation on a directory, read '\(s.directory)/config.json'"))
    ) {
      try await store.config()
    }
  }

  @Test func aParentThatIsAFileSurfacesAsENOTDIR() async {
    let s = Scratch()
    s.write("blocker", "x")
    let store = TaskboardStore(location: StoreLocation(boardFile: s.directory + "/blocker/sub/board.json"))
    await #expect(
      throws: TaskboardError.fileSystem(JSString("ENOTDIR: not a directory, mkdir '\(s.directory)/blocker/sub'"))
    ) {
      try await store.apply(.addTask(NewTask(title: "x")))
    }
  }

  @Test func atomicWriteUsesTheReferenceTmpNameAndRenames() throws {
    let s = Scratch()
    let random = FixedRandom(value: 0.5)  // (0.5).toString(36) === "0.i"
    try atomicWrite(s.board, "hello\n", random: random)
    #expect(s.read("board.json") == "hello\n")
    #expect(s.names() == ["board.json"])  // the tmp file was renamed away
    // the tmp name is `<file>.tmp-<Math.random().toString(36).slice(2, 10)>`: here "i"
    var failing = ""
    let destination = s.directory + "/dest"
    try FileManager.default.createDirectory(atPath: destination + "/inside", withIntermediateDirectories: true)
    do { try atomicWrite(destination, "x", random: random) } catch { failing = error.message.string }
    #expect(failing == "EISDIR: illegal operation on a directory, rename '\(destination).tmp-i' -> '\(destination)'")
    #expect(!s.names().contains("dest.tmp-i"))  // divergence D6: a failed write unlinks its tmp file
  }

  @Test func randomSuffixIsEightBase36CharactersAtMost() throws {
    let s = Scratch()
    let random = FixedRandom(value: 0.123456789012345)
    var tmpName = ""
    let destination = s.directory + "/dest"
    try FileManager.default.createDirectory(atPath: destination + "/inside", withIntermediateDirectories: true)
    do { try atomicWrite(destination, "x", random: random) } catch { tmpName = error.message.string }
    let expected = JSNumber.toString(0.123456789012345, radix: 36).slice(2, 10)
    #expect(expected.length == 8)
    #expect(tmpName.contains("dest.tmp-\(expected.string)'"))
  }

  @Test func makeDirectoriesIsRecursiveAndRefusesAFile() throws {
    let s = Scratch()
    try makeDirectories(s.directory + "/a/b/c")
    try makeDirectories(s.directory + "/a/b/c")  // existing directory: fine
    s.write("f", "x")
    #expect(throws: TaskboardError.fileSystem(JSString("EEXIST: file already exists, mkdir '\(s.directory)/f'"))) {
      try makeDirectories(s.directory + "/f")
    }
  }

  @Test func readTextDecodesUTF8LikeNodeAndKeepsABOM() throws {
    let s = Scratch()
    try Data([0xEF, 0xBB, 0xBF, 0x61, 0xFF, 0x62]).write(to: URL(fileURLWithPath: s.board))
    #expect(try readText(s.board) == JSString(units: [0xFEFF, 0x61, 0xFFFD, 0x62]))
    #expect(try readText(s.directory + "/missing") == nil)
  }
}

@Suite("mkdir lock")
struct LockTests {
  @Test func concurrentAppliesLoseNothing() async throws {
    let s = Scratch()
    let timer = ManualTimer()
    let store = s.store(timer: timer)
    // 3 "callers" x 12 adds in one process: ids must be 36 unique contiguous numbers (fixture 30, in-process half)
    let all = try await timer.run {
      try await withThrowingTaskGroup(of: [String].self) { group in
        for caller in 0..<3 {
          group.addTask {
            var ids: [String] = []
            for i in 0..<12 {
              let result = try await store.apply(.addTask(NewTask(title: JSString("c\(caller)-\(i)"))))
              ids.append(result.requireTask().id.raw.string)
            }
            return ids
          }
        }
        var all: [String] = []
        for try await ids in group { all += ids }
        return all
      }
    }
    #expect(Set(all).count == 36)
    #expect(Set(all) == Set((1...36).map { "TB-\($0)" }))
    #expect(timer.sleptMilliseconds.isEmpty)  // the in-process gate serializes the callers: nobody polls the lock
    let board = try await store.readBoard()
    #expect(board.tasks.count == 36 && board.nextNumber == 37)
    #expect(!s.names().contains("board.lock") && !s.names().contains { $0.contains(".tmp-") })
  }

  @Test func staleLockIsReclaimedAfterTenSeconds() async throws {
    let s = Scratch()
    let timer = ManualTimer()
    try s.foreignLock(ageMilliseconds: 11_000, timer: timer)
    let store = s.store(timer: timer)
    _ = try await timer.run { try await store.apply(.addTask(NewTask(title: "after stale"))) }
    #expect(timer.sleptMilliseconds.isEmpty)  // recovered at once, no polling
    #expect(!s.names().contains("board.lock"))
  }

  @Test func aLockJustUnderTenSecondsOldIsNotStale() async throws {
    let s = Scratch()
    let timer = ManualTimer()
    let lock = try s.foreignLock(ageMilliseconds: 8000, timer: timer)
    let store = s.store(
      random: FixedRandom(value: 0),
      timing: LockTiming(retry: .milliseconds(10), timeout: .milliseconds(300), stale: .milliseconds(10_000)),
      timer: timer)
    await #expect(throws: TaskboardError.boardLocked(lockPath: JSString(lock))) {
      try await timer.run { try await store.apply(.addTask(NewTask(title: "x"))) }
    }
    #expect(timer.sleptMilliseconds == Array(repeating: 10, count: 30))  // polled until the 300 ms timeout
    #expect(timer.elapsedMilliseconds == 300)
    #expect(s.names().contains("board.lock"))  // the foreign lock is left untouched
  }

  @Test func aLockBecomesStaleOnceItsAgePassesTenSeconds() async throws {
    let s = Scratch()
    let timer = ManualTimer()
    try s.foreignLock(ageMilliseconds: 8000, timer: timer)
    let store = s.store(random: FixedRandom(value: 0), timer: timer)
    _ = try await timer.run { try await store.apply(.addTask(NewTask(title: "after waiting out the age"))) }
    // 50 ms polls: the lock is 8 s old at the start, so it is reclaimed by the first poll past 10 s of age, which is
    // before the 3 s timeout (age 8000 + 2050 ms at the 41st tick; the 40th tick is exactly 10 s, and not > 10 s)
    #expect((2000...2050).contains(timer.elapsedMilliseconds), "\(timer.elapsedMilliseconds)")
    #expect(timer.sleptMilliseconds.allSatisfy { $0 == 50 })
    #expect(!s.names().contains("board.lock"))
    #expect(try await store.readBoard().tasks.count == 1)
  }

  @Test func aFreshForeignLockTimesOutAfterThreeSecondsWithTheReferenceConstants() async throws {
    let s = Scratch()
    let timer = ManualTimer()
    let lock = try s.foreignLock(timer: timer)
    let store = s.store(random: FixedRandom(value: 0), timer: timer)  // reference timing: retry 50, timeout 3000
    do {
      _ = try await timer.run { try await store.apply(.addTask(NewTask(title: "x"))) }
      Issue.record("expected a lock timeout")
    } catch {
      #expect((error as? TaskboardError)?.message.string == "Board is locked by another process (\(lock))")
    }
    // sleep(50 + 0 * 25) until `Date.now() >= start + 3000`: exactly 60 retries
    #expect(timer.sleptMilliseconds == Array(repeating: 50, count: 60))
    #expect(timer.elapsedMilliseconds == 3000)
    #expect(try await store.readBoard() == .empty)  // reads are not blocked by the lock, and nothing was written
  }

  /// The release happens at `releaseAt` ms of virtual time; the poller picks it up at its first retry at or after that.
  @Test(arguments: [(300.0, 6), (320.0, 7), (0.0, 1)])
  func theLockIsPickedUpWhenAnotherProcessReleasesItMidWait(releaseAt: Double, retries: Int) async throws {
    let s = Scratch()
    let timer = ManualTimer()
    let lock = try s.foreignLock(timer: timer)
    timer.at(milliseconds: releaseAt) { rmdir(lock) }
    let store = s.store(random: FixedRandom(value: 0), timer: timer)
    _ = try await timer.run { try await store.apply(.addTask(NewTask(title: "waits"))) }
    #expect(timer.sleptMilliseconds == Array(repeating: 50, count: retries))
    #expect(timer.elapsedMilliseconds == Double(retries) * 50)
    #expect(try await store.readBoard().tasks.count == 1)
  }

  @Test func retryJitterComesFromTheInjectedRandomSource() async throws {
    let s = Scratch()
    let timer = ManualTimer()
    let lock = try s.foreignLock(timer: timer)
    // every contended attempt draws one Math.random() for its sleep: retry 50 + jitter in [0, 25)
    let random = CountingRandom()
    let store = s.store(
      random: random, timing: LockTiming(retry: .milliseconds(50), timeout: .milliseconds(160), stale: .seconds(10)),
      timer: timer)
    await #expect(throws: TaskboardError.boardLocked(lockPath: JSString(lock))) {
      try await timer.run { try await store.apply(.addTask(NewTask(title: "x"))) }
    }
    // t = 0, 50, 100, 150 are all before the 160 ms deadline (a sleep each); t = 200 is past it
    #expect(random.draws == 4)  // one draw per poll, and a failed apply writes (draws) nothing else
    #expect(timer.sleptMilliseconds == Array(repeating: 50, count: 4))
  }

  @Test func theJitterIsRetryTimesRandomOverTwo() async throws {
    let s = Scratch()
    let timer = ManualTimer()
    let lock = try s.foreignLock(timer: timer)
    let store = s.store(
      random: FixedRandom(value: 0.5),
      timing: LockTiming(retry: .milliseconds(50), timeout: .milliseconds(160), stale: .seconds(10)), timer: timer)
    await #expect(throws: TaskboardError.boardLocked(lockPath: JSString(lock))) {
      try await timer.run { try await store.apply(.addTask(NewTask(title: "x"))) }
    }
    // sleep(50 + 0.5 * 50 / 2) = 62.5 ms: t = 0, 62.5, 125 are before 160, t = 187.5 is past it
    #expect(timer.sleptMilliseconds == [62.5, 62.5, 62.5])
  }

  @Test func serialGateIsFIFO() async {
    let gate = SerialGate()
    let order = Order()
    await gate.acquire()
    var tasks: [Task<Void, Never>] = []
    for i in 0..<5 {
      tasks.append(
        Task {
          await gate.acquire()
          await order.append(i)
          gate.release()
        })
      // arrival order is the spawn order: wait until this task is queued behind the owner before spawning the next
      #expect(await eventually { gate.waiterCount == i + 1 })
    }
    gate.release()
    for task in tasks { await task.value }
    #expect(await order.values == [0, 1, 2, 3, 4])
  }
}

actor Order {
  var values: [Int] = []
  func append(_ v: Int) { values.append(v) }
}

@Suite("apply semantics")
struct ApplyTests {
  @Test func everyMutationRereadsTheBoardUnderTheLock() async throws {
    let s = Scratch()
    let store = s.store()
    _ = try await store.apply(.addTask(NewTask(title: "mine")))
    // another writer appends a task behind our back; our next command must see it (never a cached board)
    s.writeAtomically(
      "board.json",
      #"{"version":1,"nextNumber":2,"tasks":[{"id":"TB-1","title":"mine","createdAt":"2026-01-01T00:00:00.000Z"},{"id":"TB-2","title":"theirs","createdAt":"2026-01-01T00:00:00.000Z"}]}"#
    )
    let result = try await store.apply(.addTask(NewTask(title: "next")))
    #expect(result.requireTask().id.raw == "TB-3")
    #expect(result.board.tasks.map { $0.title.value.string } == ["mine", "theirs", "next"])
  }

  @Test func theFileIsRewrittenEvenWhenNothingChanged() async throws {
    let s = Scratch()
    let store = s.store()
    _ = try await store.apply(.addTask(NewTask(title: "a")))
    _ = try await store.apply(.completeTask("TB-1", report: "done"))
    let before = try FileManager.default.attributesOfItem(atPath: s.board)[.modificationDate] as? Date
    let bytes = s.read("board.json")
    try await Task.sleep(for: .milliseconds(30))
    let again = try await store.apply(.completeTask("TB-1", report: "done"))  // a no-op for the task
    let after = try FileManager.default.attributesOfItem(atPath: s.board)[.modificationDate] as? Date
    #expect(s.read("board.json") == bytes)
    #expect(try #require(after) > #require(before))  // but the file was rewritten (mtime bumped)
    #expect(again.requireTask().status == .done)
  }

  @Test func aFailingCommandWritesNothingButStillMakesTheDirectory() async throws {
    let s = Scratch()
    let nested = StoreLocation(boardFile: s.directory + "/new/dir/board.json")
    let store = TaskboardStore(location: nested)
    await #expect(throws: TaskboardError.titleEmpty) { try await store.apply(.addTask(NewTask(title: "  "))) }
    #expect(FileManager.default.fileExists(atPath: s.directory + "/new/dir"))
    #expect(!FileManager.default.fileExists(atPath: nested.boardFile))
    #expect(!FileManager.default.fileExists(atPath: nested.boardLock))
  }

  @Test func clockAndRandomAreReadOncePerMutation() async throws {
    let s = Scratch()
    let counter = CountingClock()
    let store = s.store(clock: counter)
    _ = try await store.apply(.addTask(NewTask(title: "a")))
    #expect(counter.reads == 1)  // no task needed a repaired date
    _ = store.localNow()
    #expect(counter.reads == 2)
    let stamp = LocalStamp(epochMilliseconds: 1_767_225_600_000, in: SystemTimeZone(identifier: "Asia/Tokyo"))
    #expect(stamp.raw == "2026-01-01T09:00")
  }

  @Test func config() async throws {
    let s = Scratch()
    let store = s.store()
    #expect(try await store.config().mcpEnabled)  // no file: enabled
    try await store.setMCPEnabled(false)
    #expect(s.read("config.json") == "{\"mcp\":{\"enabled\":false}}\n")  // compact
    #expect(try await !store.config().mcpEnabled)
    s.write("config.json", #"{"mcp":{"enabled":true}}"#)  // read on EVERY call: an external toggle applies at once
    #expect(try await store.config().mcpEnabled)
    s.write("config.json", "{nope")
    #expect(try await store.config().mcpEnabled)
  }

  @Test func faviconsKeepOnlyWellFormedEntriesAndAreWrittenCompactWithoutNewline() async throws {
    let s = Scratch()
    let store = s.store()
    let good = JSString("data:image/png;base64," + String(repeating: "A", count: 16))
    s.write(
      "favicons.json",
      #"{"github.com":"\#(good.string)","Bad.COM":"\#(good.string)","x.org":"data:image/png;base64,short","y.org":"text","z.org":5}"#
    )
    #expect(await store.favicons() == ["github.com": good])
    try await store.saveFavicons(["b.com": good, "a.com": good])
    #expect(s.read("favicons.json") == #"{"a.com":"\#(good.string)","b.com":"\#(good.string)"}"#)
    #expect(await Scratch().store().favicons().isEmpty)
  }

  @Test func systemTimeZonePinsTheConformanceZone() {
    let tokyo = SystemTimeZone(identifier: "Asia/Tokyo")
    #expect(tokyo.localTZA(0, isUTC: true) == 9 * 3_600_000)
    #expect(SystemTimeZone(identifier: "UTC").localTZA(0, isUTC: true) == 0)
    let newYork = SystemTimeZone(identifier: "America/New_York")
    let june = JSDate.parse("2026-06-15T12:00:00Z", in: newYork) ?? .nan
    let january = JSDate.parse("2026-01-15T12:00:00Z", in: newYork) ?? .nan
    #expect(newYork.localTZA(june, isUTC: true) == -4 * 3_600_000)  // DST
    #expect(newYork.localTZA(january, isUTC: true) == -5 * 3_600_000)
    // a zone-less time is LOCAL: noon in Tokyo is 03:00Z
    #expect(JSDate.parse("2026-01-01T12:00:00", in: tokyo) == JSDate.parse("2026-01-01T03:00:00Z", in: tokyo))
    // the fall-back overlap resolves to the first occurrence (daylight time), the spring-forward gap resolves forward
    #expect(JSDate.parse("2026-11-01T01:30:00", in: newYork) == JSDate.parse("2026-11-01T05:30:00Z", in: newYork))
    #expect(JSDate.parse("2026-03-08T02:30:00", in: newYork) == JSDate.parse("2026-03-08T07:30:00Z", in: newYork))
  }

  @Test func theProcessZoneHonoursTZFirst() {
    setenv("TZ", "Asia/Tokyo", 1)
    defer { unsetenv("TZ") }
    #expect(SystemTimeZone().localTZA(0, isUTC: true) == 9 * 3_600_000)
  }
}

/// `Math.random()` that counts its draws (always 0, so the poll interval is exactly the retry interval).
final class CountingRandom: RandomSource {
  private let count = Mutex(0)
  var draws: Int { count.withLock { $0 } }
  func next() -> Double {
    count.withLock { $0 += 1 }
    return 0
  }
}

final class CountingClock: TimestampClock {
  private let count = Mutex(0)
  var reads: Int { count.withLock { $0 } }
  func epochMilliseconds() -> Double {
    count.withLock { $0 += 1 }
    return 1_767_225_600_000
  }
}

@Suite("Notify handshake")
struct NoticeTests {
  @Test func bothHalvesOfTheHandshake() async throws {
    let s = Scratch()
    let timer = ManualTimer()
    let mcp = s.store(timer: timer)
    let app = s.store()
    let shown = Shown()
    let marked = Tally()
    // The app shows the notice and marks it delivered between the poller's first tick (200 ms) and its second.
    timer.at(milliseconds: 250) {
      await marked.add((try? await app.deliverPendingNotices { await shown.add($0.string) }) ?? -1)
    }
    let delivery = try await timer.run { try await mcp.postNotice("hello  ", waitUpTo: .seconds(4)) }
    #expect(delivery == .delivered)
    #expect(await marked.total == 1)
    #expect(await shown.values == ["hello"])  // the trimmed message
    // the first poll tick (200 ms) sees nothing; the one after the mark (400 ms) answers
    #expect(timer.sleptMilliseconds == [200, 200])
    #expect(s.read("notifications.json")?.contains("\"deliveredAt\": \"") == true)
    #expect(try await app.deliverPendingNotices { await shown.add($0.string) } == 0)  // nothing pending any more
  }

  /// Returns at the first 200 ms tick that is at or past the wait: `ticks` x 200 ms.
  @Test(arguments: [(500.0, 3), (400.0, 2), (401.0, 3), (4000.0, 20), (1.0, 1)])
  func withoutAnAppTheNoticeStaysQueuedAtTheFirstTickPastTheWait(waitMilliseconds: Double, ticks: Int) async throws {
    let s = Scratch()
    let timer = ManualTimer()
    let store = s.store(timer: timer)
    let result = try await timer.run { try await store.postNotice("queued", waitUpTo: .milliseconds(waitMilliseconds)) }
    #expect(result == .queued)
    #expect(timer.sleptMilliseconds == Array(repeating: 200, count: ticks))
    #expect(timer.elapsedMilliseconds == Double(ticks) * 200)
    #expect(s.read("notifications.json")?.contains("\"deliveredAt\": null") == true)
  }

  @Test(arguments: [-5.0, 0.0])
  func theFirstPollTickIsAlwaysTaken(waitMilliseconds: Double) async throws {
    let s = Scratch()
    let timer = ManualTimer()
    let store = s.store(timer: timer)
    let result = try await timer.run {
      try await store.postNotice("no wait", waitUpTo: .milliseconds(waitMilliseconds))
    }
    #expect(result == .queued)
    #expect(timer.sleptMilliseconds == [200])  // exactly one 200 ms poll
  }

  @Test func theNoticeIdHasTheReferenceShape() async throws {
    let s = Scratch()
    let timer = ManualTimer()
    let store = s.store(random: FixedRandom(value: 0.5), timer: timer)
    _ = try await timer.run { try await store.postNotice("x", waitUpTo: .milliseconds(1)) }
    let text = try #require(s.read("notifications.json"))
    // `n-<Date.now().toString(36)>-<Math.random().toString(36).slice(2, 8)>`: (0.5).toString(36) === "0.i"
    let now = JSNumber.toString(timer.origin, radix: 36)
    #expect(now.length == 8)
    #expect(text.contains("\"id\": \"n-\(now.string)-i\""), "\(text)")
  }

  @Test func theNotificationsFileKeepsTheLast50() async throws {
    let s = Scratch()
    let store = s.store()
    try await withThrowingTaskGroup(of: Void.self) { group in
      for i in 0..<55 {
        group.addTask { _ = try await store.postNotice(JSString("m\(i)"), waitUpTo: .milliseconds(1)) }
      }
      try await group.waitForAll()
    }
    let list = NoticeList.decode(JSString(try #require(s.read("notifications.json"))))
    #expect(list.entries.count == 50)
  }

  @Test func validationErrorsAreTheReferencesAndWriteNothing() async {
    let s = Scratch()
    await #expect(throws: TaskboardError.noticeEmpty) {
      try await s.store().postNotice("   ", waitUpTo: .milliseconds(1))
    }
    await #expect(throws: TaskboardError.noticeTooLong) {
      try await s.store().postNotice(JSString(String(repeating: "a", count: 301)), waitUpTo: .milliseconds(1))
    }
    #expect(s.read("notifications.json") == nil)
  }

  @Test func anEntryAppendedBetweenReadAndMarkIsNotStranded() async throws {
    let s = Scratch()
    let timer = ManualTimer()
    let app = s.store()
    let agent = s.store(timer: timer)
    let other = s.store()  // a second agent, on the real timer: it is not the flow `run` drives
    let shown = Shown()
    let marked = Tally()
    // While the app presents "first", another notice lands (the reference app's stranded-entry race, divergence D7).
    timer.at(milliseconds: 100) {
      let count = try? await app.deliverPendingNotices { body in
        await shown.add(body.string)
        _ = try? await other.postNotice("second", waitUpTo: .milliseconds(1))
      }
      await marked.add(count ?? -1)
    }
    let first = try await timer.run { try await agent.postNotice("first", waitUpTo: .seconds(3)) }
    #expect(first == .delivered)
    #expect(await marked.total == 1)
    #expect(try await app.deliverPendingNotices { await shown.add($0.string) } == 1)  // still pending, delivered now
    #expect(await shown.values == ["first", "second"])
  }
}

actor Tally {
  private(set) var total = 0
  func add(_ n: Int) { total += n }
}

actor Shown {
  var values: [String] = []
  func add(_ s: String) { values.append(s) }
}

/// Consumes a store's event stream in the background so a test can wait for (or rule out) events with a timeout.
final class EventLog: Sendable {
  private final class Box: Sendable { let storage = Mutex<[StoreEvent]>([]) }
  private let box = Box()
  private let consumer: Task<Void, Never>

  init(_ stream: AsyncStream<StoreEvent>) {
    let box = box
    consumer = Task {
      for await event in stream { box.storage.withLock { $0.append(event) } }
    }
  }

  deinit { consumer.cancel() }

  var events: [StoreEvent] { box.storage.withLock { $0 } }

  /// Boards in arrival order: (origin, board, added task titles).
  var boards: [(origin: StoreEvent.Origin, board: Board, added: [String])] {
    events.compactMap { event in
      if case .board(let board, let origin, let added) = event {
        (origin, board, added.map { $0.title.value.string })
      } else {
        nil
      }
    }
  }

  var noticeEvents: Int { events.filter { if case .noticesMayHaveChanged = $0 { true } else { false } }.count }
}

/// The change feed is kqueue + a 1.5 s dispatch timer: real time by nature. The suite is serialized and tagged
/// `.timing`; waits poll for a condition with a ceiling far above any loaded machine, and the one elapsed-time claim
/// (an external write shows up within the 1.5 s floor) has a generous bound.
@Suite("events()", .serialized, .tags(.timing))
struct EventTests {
  @Test func firstEventIsTheCurrentBoardAndOwnWritesAreLocalAndNotAdded() async throws {
    let s = Scratch()
    let store = s.store()
    _ = try await store.apply(.addTask(NewTask(title: "existing")))
    let log = EventLog(store.events())
    #expect(await eventually { log.boards.count >= 1 })
    let initial = try #require(log.boards.first)
    #expect(initial.origin == .external && initial.board.tasks.count == 1 && initial.added.isEmpty)
    _ = try await store.apply(.addTask(NewTask(title: "mine")))
    #expect(await eventually { log.boards.contains { $0.origin == .local } })
    let local = try #require(log.boards.first { $0.origin == .local })
    #expect(local.board.tasks.count == 2)
    #expect(local.added.isEmpty)  // the task our own command created never counts as added
  }

  @Test func anExternalWriteIsReportedOnceWithItsAddedTasks() async throws {
    let s = Scratch()
    let store = s.store()
    let log = EventLog(store.events())
    #expect(await eventually { log.boards.count >= 1 })  // the initial (empty) snapshot
    let other = s.store()
    let started = ContinuousClock.now
    _ = try await other.apply(.addTask(NewTask(title: "from outside")))
    #expect(await eventually { log.boards.contains { $0.origin == .external && !$0.added.isEmpty } })
    // the directory watch fires within milliseconds and the floor is at most 1.5 s; the bound is 3 x 1.5 s + 0.5 s
    #expect(ContinuousClock.now - started < .seconds(5))
    let external = try #require(log.boards.first { !$0.added.isEmpty })
    #expect(external.board.tasks.count == 1 && external.added == ["from outside"])
    // the very same state is not reported again: an unrelated file in the directory is a trigger, not a change
    let before = log.boards.count
    s.write("unrelated.txt", "x")
    try await Task.sleep(for: .milliseconds(700))
    #expect(log.boards.count == before)
  }

  @Test func tasksAbsorbedByOurOwnLockedReReadAreReportedAsAdded() async throws {
    let s = Scratch()
    let store = s.store()
    let log = EventLog(store.events())
    #expect(await eventually { log.boards.count >= 1 })
    // an agent adds TB-1 and, before the watcher fires, we write: our locked re-read absorbs TB-1
    s.writeAtomically(
      "board.json",
      #"{"version":1,"nextNumber":2,"tasks":[{"id":"TB-1","title":"agent","createdAt":"2026-01-01T00:00:00.000Z"}]}"#)
    _ = try await store.apply(.addTask(NewTask(title: "mine")))
    try await Task.sleep(for: .milliseconds(800))
    let absorbed = log.boards.flatMap(\.added)
    #expect(absorbed == ["agent"])  // reported exactly once (by the .local or the .external event), never "mine"
  }

  @Test func noticeChangesAndPendingEntriesProduceNoticeEvents() async throws {
    let s = Scratch()
    let store = s.store()
    let log = EventLog(store.events())
    #expect(await eventually { log.boards.count >= 1 })
    let agent = s.store()
    let posting = Task { try await agent.postNotice("ping", waitUpTo: .milliseconds(1)) }
    #expect(await eventually { log.noticeEvents >= 1 })
    // entries that stay undelivered are announced again by the 1.5 s floor
    let first = log.noticeEvents
    #expect(await eventually { log.noticeEvents > first })
    _ = try await posting.value
  }

  @Test func noticesQueuedBeforeTheStreamStartedAreAnnouncedOnce() async throws {
    let s = Scratch()
    s.write(
      "notifications.json",
      #"{"notifications":[{"id":"n-1","message":"old","createdAt":"2026-01-01T00:00:00.000Z","deliveredAt":null}]}"#)
    let log = EventLog(s.store().events())
    #expect(await eventually { log.noticeEvents >= 1 })
  }

  @Test func eachSubscriberHasItsOwnBaseline() async throws {
    let s = Scratch()
    let store = s.store()
    let first = EventLog(store.events())
    #expect(await eventually { first.boards.count >= 1 })
    _ = try await store.apply(.addTask(NewTask(title: "a")))
    let second = EventLog(store.events())
    #expect(await eventually { second.boards.count >= 1 })
    let initial = try #require(second.boards.first)
    // starts from the current board
    #expect(initial.origin == .external && initial.board.tasks.count == 1 && initial.added.isEmpty)
  }

  @Test func aSubscriberThatWentAwayIsForgotten() async throws {
    let s = Scratch()
    let store = s.store()
    do {
      let log = EventLog(store.events())
      #expect(await eventually { log.boards.count >= 1 })
    }  // the log (and its consumer task) is gone: the stream terminates
    try await Task.sleep(for: .milliseconds(200))
    _ = try await store.apply(.addTask(NewTask(title: "still works")))  // publishing to a dead subscriber is harmless
  }
}
