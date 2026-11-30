import Foundation
import JSCompat
import TaskboardCore
import Testing

@testable import TaskboardStore

private let external =
  #"{"version":1,"entries":[{"key":"a","value":"1","updatedAt":"2026-01-01T00:00:00.000Z","by":"you"},{"key":"b","value":"theirs","updatedAt":"2026-01-01T00:00:00.000Z","by":"agent:codex"}]}"#

private func set(_ key: JSString, _ value: JSString, by author: ContextAuthor = .you) -> ContextChange {
  .set(key: key, value: value, by: author)
}

private func keys(_ context: UserContext) -> [String] { context.entries.map { $0.key.value.string } }

private func current(_ store: TaskboardStore) async throws -> UserContext {
  guard case .ok(let context) = try await store.context() else { throw Unreadable() }
  return context
}

private struct Unreadable: Error {}

private func leftovers(_ names: [String]) -> [String] { names.filter { $0.contains(".tmp-") || $0.hasSuffix(".lock") } }

@Suite("context.json in the store")
struct ContextStoreTests {
  @Test func theContextFilesSitNextToTheBoardFile() {
    let dev = StoreLocation(boardFile: ".gnome-dev/board.json")
    #expect(dev.contextFile == ".gnome-dev/context.json" && dev.contextLock == ".gnome-dev/context.lock")
    let live = StoreLocation.fromEnvironment(["HOME": "/h"])
    #expect(live.contextFile == "/h/.taskboard/context.json")
    let custom = StoreLocation.fromEnvironment(["TASKBOARD_FILE": "/tmp/x/board.json", "HOME": "/h"])
    #expect(custom.contextFile == "/tmp/x/context.json" && custom.contextLock == "/tmp/x/context.lock")
  }

  @Test func aMissingFileReadsAsMissingAndReadingCreatesNothing() async throws {
    let s = Scratch()
    #expect(try await s.store().context() == .missing)
    #expect(s.names().isEmpty)
  }

  @Test func theFirstWriteCreatesTheDirectoryAndLeavesOnlyContextJson() async throws {
    let s = Scratch()
    let nested = StoreLocation(boardFile: s.directory + "/new/dir/board.json")
    let store = TaskboardStore(location: nested)
    let written = try await store.applyContext(set("role", "engineer"))
    #expect(keys(written) == ["role"])
    #expect(try FileManager.default.contentsOfDirectory(atPath: s.directory + "/new/dir") == ["context.json"])
    let onDisk = try String(contentsOfFile: nested.contextFile, encoding: .utf8)
    #expect(onDisk == written.encodedForDisk().string)
    #expect(try await store.context() == .ok(written))
  }

  @Test func entriesCarryTheInjectedClockAndTheAuthor() async throws {
    let s = Scratch()
    let store = s.store(clock: FixedClock())
    let context = try await store.applyContext(set("status", "busy", by: .agent(name: "claude-code")))
    let entry = try #require(context.entries.first)
    #expect(entry.updatedAt == "2026-01-01T00:00:00.000Z" && entry.by == .agent(name: "claude-code"))
    #expect(context.updatedAt == "2026-01-01T00:00:00.000Z")
  }

  @Test func everyWriteRereadsTheFileUnderTheLockSoAnotherWritersEntriesSurvive() async throws {
    let s = Scratch()
    let store = s.store()
    try await store.applyContext(set("a", "mine"))
    s.writeAtomically("context.json", external)  // the app (or gnome-mcp) wrote behind our back
    let after = try await store.applyContext(set("c", "3"))
    #expect(keys(after) == ["a", "b", "c"])
    #expect(after.entries.map(\.value.string) == ["1", "theirs", "3"])
    try FileManager.default.removeItem(atPath: s.directory + "/context.json")  // and the owner deleted the file
    #expect(keys(try await store.applyContext(set("d", "4"))) == ["d"])
  }

  @Test func readsSeeAnExternalChangeAtOnce() async throws {
    let s = Scratch()
    let store = s.store()
    try await store.applyContext(set("a", "mine"))
    s.writeAtomically("context.json", external)
    #expect(keys(try await current(store)) == ["a", "b"])
    s.write("context.json", "")
    #expect(try await store.context() == .ok(.empty))
  }

  @Test func aCorruptFileIsReportedAndNeverOverwritten() async throws {
    let s = Scratch()
    let store = s.store()
    s.write("context.json", "{nope")
    #expect(try await store.context() == .corrupt)
    let merge = ContextChange.merge([(key: "a", value: "1")], by: .you)
    for change in [set("a", "1"), .remove(key: "a"), merge] {
      await #expect(throws: TaskboardError.contextCorrupt) { try await store.applyContext(change) }
    }
    #expect(s.read("context.json") == "{nope")
    #expect(leftovers(s.names()).isEmpty)
    try FileManager.default.removeItem(atPath: s.directory + "/context.json")  // the owner's fix
    #expect(keys(try await store.applyContext(set("a", "1"))) == ["a"])
  }

  @Test func aChangeThatBreaksALimitWritesNothing() async throws {
    let s = Scratch()
    let store = s.store()
    try await store.applyContext(set("a", "1"))
    let bytes = s.read("context.json")
    await #expect(throws: TaskboardError.contextValueTooLong) {
      try await store.applyContext(set("b", JSString(String(repeating: "v", count: 2001))))
    }
    await #expect(throws: TaskboardError.contextKeyInvalid) { try await store.applyContext(set("bad\nkey", "x")) }
    #expect(s.read("context.json") == bytes)
    #expect(leftovers(s.names()).isEmpty)
    let fresh = Scratch()
    await #expect(throws: TaskboardError.contextKeyInvalid) { try await fresh.store().applyContext(.remove(key: " ")) }
    #expect(fresh.read("context.json") == nil)
  }

  @Test func concurrentWritesInOneProcessAllLand() async throws {
    let s = Scratch()
    let timer = ManualTimer()
    let store = s.store(timer: timer)
    try await timer.run {
      try await withThrowingTaskGroup(of: Void.self) { group in
        for caller in 0..<3 {
          for i in 0..<10 {
            group.addTask { try await store.applyContext(set(JSString("c\(caller)-\(i)"), "v")) }
          }
        }
        try await group.waitForAll()
      }
    }
    let context = try await current(store)
    #expect(Set(keys(context)) == Set((0..<3).flatMap { c in (0..<10).map { "c\(c)-\($0)" } }))
    #expect(timer.sleptMilliseconds.isEmpty)  // the in-process gate serialized them: nobody polled the lock
    #expect(leftovers(s.names()).isEmpty)
  }

  @Test func contextAndBoardLocksAreIndependent() async throws {
    let s = Scratch()
    let store = s.store()
    try FileManager.default.createDirectory(atPath: s.directory + "/board.lock", withIntermediateDirectories: false)
    #expect(keys(try await store.applyContext(set("a", "1"))) == ["a"])  // a board write in progress does not block it
    try FileManager.default.removeItem(atPath: s.directory + "/board.lock")
    try FileManager.default.createDirectory(atPath: s.directory + "/context.lock", withIntermediateDirectories: false)
    let added = try await store.apply(.addTask(NewTask(title: "x")))  // nor the other way round
    #expect(added.requireTask().title.value == "x")
  }

  @Test func aFreshForeignContextLockTimesOutAndNamesItsPath() async throws {
    let s = Scratch()
    let timer = ManualTimer()
    let lock = s.directory + "/context.lock"
    try FileManager.default.createDirectory(atPath: lock, withIntermediateDirectories: false)
    let store = s.store(random: FixedRandom(value: 0), timer: timer)
    do {
      _ = try await timer.run { try await store.applyContext(set("a", "1")) }
      Issue.record("expected a lock timeout")
    } catch {
      #expect((error as? TaskboardError)?.message.string == "Board is locked by another process (\(lock))")
    }
    #expect(timer.elapsedMilliseconds == 3000)  // the reference constants, like board.lock
    #expect(s.read("context.json") == nil)
  }
}

/// Two stores on one directory are two processes as far as the protocol goes: each has its own in-process gate, so
/// only context.lock keeps them apart. Real timer, generous deadline: the outcome does not depend on how long it takes.
@Suite("context.json across writers", .serialized, .tags(.timing))
struct ContextWritersTests {
  @Test func writersWithSeparateGatesLoseNoUpdate() async throws {
    let s = Scratch()
    let timing = LockTiming(retry: .milliseconds(2), timeout: .seconds(30), stale: .seconds(60))
    let app = s.store(timing: timing)
    let mcp = s.store(timing: timing)
    try await withThrowingTaskGroup(of: Void.self) { group in
      for i in 0..<15 {
        group.addTask { try await app.applyContext(set(JSString("app-\(i)"), "v", by: .you)) }
        group.addTask { try await mcp.applyContext(set(JSString("mcp-\(i)"), "v", by: .agent(name: "claude-code"))) }
      }
      try await group.waitForAll()
    }
    let context = try await current(app)
    #expect(context.entries.count == 30)
    #expect(Set(keys(context)) == Set((0..<15).flatMap { ["app-\($0)", "mcp-\($0)"] }))
    #expect(leftovers(s.names()).isEmpty)
  }
}

@Suite("context.json safety")
struct ContextSafetyTests {
  @Test func contextJsonIsWrittenOwnerOnlyAndTheBoardKeepsItsMode() async throws {
    let s = Scratch()
    let store = s.store()
    let previous = umask(0o022)
    defer { umask(previous) }
    try await store.applyContext(set("a", "1"))
    _ = try await store.apply(.addTask(NewTask(title: "x")))
    func mode(_ name: String) throws -> Int {
      let attributes = try FileManager.default.attributesOfItem(atPath: s.directory + "/" + name)
      return (attributes[.posixPermissions] as? Int) ?? -1
    }
    #expect(try mode("context.json") == 0o600)
    #expect(try mode("board.json") == 0o644)
  }

  @Test func aBoardFileNamedContextJsonIsNeverOverwrittenByAContextWrite() async throws {
    let s = Scratch()
    let clash = StoreLocation(boardFile: s.directory + "/context.json")
    #expect(clash.contextFile == clash.boardFile)
    let store = TaskboardStore(location: clash)
    _ = try await store.apply(.addTask(NewTask(title: "keep me")))
    let before = s.read("context.json")
    #expect(before?.contains("keep me") == true)
    await #expect(throws: TaskboardError.contextUnavailable) { try await store.context() }
    await #expect(throws: TaskboardError.contextUnavailable) { try await store.applyContext(set("a", "1")) }
    #expect(s.read("context.json") == before)
  }

  @Test func aHardLinkToTheBoardIsRefusedToo() async throws {
    let s = Scratch()
    let store = s.store()
    _ = try await store.apply(.addTask(NewTask(title: "keep me")))
    link(s.board, s.directory + "/context.json")
    let before = s.read("board.json")
    await #expect(throws: TaskboardError.contextUnavailable) { try await store.applyContext(set("a", "1")) }
    #expect(s.read("board.json") == before)
  }

  @Test(.timeLimit(.minutes(1))) func aFifoIsUnavailableAndNeverBlocks() async throws {
    let s = Scratch()
    let store = s.store()
    #expect(mkfifo(s.directory + "/context.json", 0o600) == 0)
    await #expect(throws: TaskboardError.contextUnavailable) { try await store.context() }
    await #expect(throws: TaskboardError.contextUnavailable) { try await store.applyContext(set("a", "1")) }
  }
}
