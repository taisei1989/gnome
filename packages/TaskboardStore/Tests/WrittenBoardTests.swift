import Foundation
import JSCompat
import Synchronization
import TaskboardCore
import Testing

@testable import TaskboardStore

// `apply` remembers the bytes it wrote and skips parsing them again; the file itself is still read every time (S2).
// A temp directory per test, never the live ~/.taskboard (S7).

/// Advances on every read, like the conformance `FrozenClock`: each read is visible in the timestamps that get written.
final class TickingClock: TimestampClock {
  private let count = Mutex(0)
  var reads: Int { count.withLock { $0 } }
  func epochMilliseconds() -> Double {
    count.withLock { n in
      defer { n += 1 }
      return 1_767_225_600_000 + Double(n) * 1000
    }
  }
}

private let foreignBoard =
  #"{"version":1,"nextNumber":3,"tasks":[{"id":"TB-1","title":"mine","createdAt":"2026-01-01T00:00:00.000Z"},{"id":"TB-2","title":"theirs","createdAt":"2026-01-01T00:00:00.000Z"}]}"#

@Suite("Reading back what we wrote")
struct WrittenBoardTests {
  @Test func ourOwnBytesAreReadButNotParsedAgain() async throws {
    let s = Scratch()
    let store = s.store()
    _ = try await store.apply(.addTask(NewTask(title: "a")))  // no file yet: nothing to read
    _ = try await store.apply(.addTask(NewTask(title: "b")))
    _ = try await store.apply(.updateTask("TB-1", .status(.done)))
    _ = try await store.readBoard()
    #expect(await store.boardReads == 3)
    #expect(await store.boardParses == 0)
  }

  @Test func readBoardAfterApplyReturnsTheWrittenBoard() async throws {
    let s = Scratch()
    let store = s.store()
    _ = try await store.apply(.addTask(NewTask(title: "a", tags: ["x"])))
    let result = try await store.apply(.updateTask("TB-1", .status(.inProgress)))
    #expect(try await store.readBoard() == result.board)
    #expect(await store.boardParses == 0)
  }

  @Test func aForeignWriteBetweenTwoAppliesIsSeenAndNothingIsLost() async throws {
    let s = Scratch()
    let store = s.store()
    _ = try await store.apply(.addTask(NewTask(title: "mine")))
    s.writeAtomically("board.json", foreignBoard)
    let result = try await store.apply(.addTask(NewTask(title: "next")))
    #expect(result.requireTask().id.raw == "TB-3")
    #expect(result.board.tasks.map { $0.title.value.string } == ["mine", "theirs", "next"])
    #expect(await store.boardParses == 1)  // their bytes
    _ = try await store.apply(.addTask(NewTask(title: "after")))
    #expect(await store.boardParses == 1)  // ours again
    #expect(try await store.readBoard().tasks.count == 4)
  }

  @Test func foreignBytesAfterOurWriteAreParsedOnEveryRead() async throws {
    let s = Scratch()
    let store = s.store()
    _ = try await store.apply(.addTask(NewTask(title: "mine")))
    // the same length as ours, one byte different: only comparing the bytes can tell
    let ours = try #require(s.read("board.json"))
    s.writeAtomically("board.json", ours.replacingOccurrences(of: "mine", with: "MINE"))
    #expect(try await store.readBoard().tasks.map { $0.title.value.string } == ["MINE"])
    #expect(await store.boardParses == 1)
    // what a foreign writer left is never remembered
    #expect(try await store.readBoard().tasks.map { $0.title.value.string } == ["MINE"])
    #expect(await store.boardParses == 2)
  }

  @Test func aForeignFileWithInvalidDatesIsNeverRemembered() async throws {
    // decoding it reads `now` for the repair; remembering that board would freeze one reading of the clock
    let s = Scratch()
    let clock = TickingClock()
    let store = s.store(clock: clock)
    s.write("board.json", #"{"version":1,"nextNumber":2,"tasks":[{"id":"TB-1","title":"old","createdAt":"nope"}]}"#)
    let first = try await store.readBoard()
    let second = try await store.readBoard()
    #expect(first.tasks[0].createdAt != second.tasks[0].createdAt)
    #expect(await store.boardParses == 2)
  }

  @Test func aTaskThatADecodeWouldDropIsNotRemembered() async throws {
    // nextNumber 1e21 mints `TB-1e+21`, which `^TB-\d+$` rejects: the reference loses that task on the next read, so
    // the bytes we wrote do not decode to the board we wrote and must be parsed, not remembered.
    let s = Scratch()
    let store = s.store()
    s.write("board.json", #"{"version":1,"nextNumber":1e21,"tasks":[]}"#)
    let added = try await store.apply(.addTask(NewTask(title: "x")))
    #expect(added.requireTask().id.raw == "TB-1e+21")
    #expect(try await store.readBoard().tasks.isEmpty)
    #expect(await store.boardParses == 2)  // the seed, then our own bytes
    let again = try await store.apply(.addTask(NewTask(title: "y")))  // no "already in use": the first one is gone
    #expect(again.requireTask().id.raw == "TB-1e+21")
    #expect(again.board.tasks.count == 1)
  }

  @Test func aSkippedParseTicksTheClockLikeAParse() async throws {
    // `Board.decode` reads the clock once per task and the frozen conformance clock advances on every read.
    func run(foreignRewrite: Bool) async throws -> (file: String?, reads: Int, parses: Int) {
      let s = Scratch()
      let clock = TickingClock()
      let store = s.store(clock: clock)
      for title: JSString in ["a", "b", "c"] {
        _ = try await store.apply(.addTask(NewTask(title: title)))
        // different bytes, same board: the next read has to parse them
        if foreignRewrite, let text = s.read("board.json") { s.writeAtomically("board.json", text + " ") }
      }
      _ = try await store.apply(.updateTask("TB-2", .status(.done)))
      return (s.read("board.json"), clock.reads, await store.boardParses)
    }
    let remembered = try await run(foreignRewrite: false)
    let parsed = try await run(foreignRewrite: true)
    #expect(remembered.parses == 0 && parsed.parses == 3)
    // one `now` per apply, plus one per task in every read of the board
    #expect(remembered.reads == 1 + 2 + 3 + 4 && parsed.reads == remembered.reads)
    #expect(remembered.file == parsed.file)  // every persisted timestamp is the same
  }

  /// The remembered board stands in for decoding the bytes we wrote, so the two must be the same board for whatever
  /// the commands produce: odd strings, lone surrogates, repaired tags and links, parents, runs, a non-UTC zone.
  @Test func whatWeWriteDecodesToTheBoardWeWrote() async throws {
    let zone = SystemTimeZone(identifier: "Asia/Tokyo")
    let s = Scratch()
    let store = s.store(clock: TickingClock(), zone: zone)
    let lone = JSString(units: [0x61, 0xD800, 0x62, 0xDC00, 0x63, 0xD83D, 0xDE00])
    var raw = JSObject()
    raw["threadId"] = "t-1"
    raw["projectId"] = "p-1"
    raw["providerId"] = "codex"
    raw["modelId"] = "m"
    raw["options"] = .object(JSObject())
    raw["url"] = "t3code://thread/t-1"
    raw["at"] = "2026-01-02T03:04:05.000Z"
    let commands: [BoardCommand] = [
      .addTask(
        NewTask(
          title: "  padded " + lone + "  ", description: lone + "\n- [ ] one\n- [x] two", status: "in_progress",
          tags: ["  Bug ", "bug", "", "Ünï", "日本語"], links: ["https://example.com/a#x", "HTTPS://EXAMPLE.com/a"],
          due: "2026-03-01T10:30", source: "gcal:abc")),
      .addTask(NewTask(title: "child", parent: "TB-1")),
      .addTask(NewTask(title: "third", status: "backlog", due: "2026-03-02")),
      .toggleChecklistItem("TB-1", line: 1, expectedText: "one"),
      .updateTask("TB-3", .status(.done)),
      .updateTask("TB-3", .status(.todo)),
      .updateTask(
        "TB-1",
        TaskPatch(
          title: " renamed ", description: "new\r\ntext", due: .clear, source: .set("  s  "), addTags: ["Docs", "bug"],
          removeTags: ["日本語"], addLinks: ["https://example.org/x"])),
      .completeTask("TB-2", report: "done " + lone + " 🎉"),
      .addComment("TB-1", body: "a comment\nwith two lines"),
      .recordRun("TB-3", RunRecord(raw: .object(raw))),
      .setLinkMeta("TB-1", url: "https://example.com/a#x", LinkMeta(title: "Example", state: .error(code: "404"))),
      .resetLinkMeta,
      .deleteTask("TB-1"),
    ]
    for command in commands {
      let result = try await store.apply(command)
      let bytes = try #require(s.read("board.json"))
      let decoded = Board.decode(JSString(bytes), now: { Timestamp(epochMilliseconds: 0) }, zone: zone)
      #expect(decoded == result.board, "\(command)")
    }
    #expect(await store.boardParses == 0)
  }
}

/// The change feed is kqueue plus a 1.5 s timer: real time by nature, so the wait is on a count with a high ceiling.
@Suite("events() after our own write", .serialized, .tags(.timing))
struct OwnWriteEventTests {
  @Test func theWatcherReadsOurOwnWriteButNeitherParsesNorEmitsIt() async throws {
    let s = Scratch()
    let store = s.store()
    _ = try await store.apply(.addTask(NewTask(title: "existing")))
    let log = EventLog(store.events())
    #expect(await eventually { log.boards.count >= 1 })
    let reads = await store.boardReads
    let parses = await store.boardParses
    _ = try await store.apply(.addTask(NewTask(title: "mine")))
    // our own locked read, then the watcher's check of the file we just renamed into place
    #expect(await eventually { await store.boardReads >= reads + 2 })
    #expect(await store.boardParses == parses)
    try await Task.sleep(for: .milliseconds(300))
    #expect(log.boards.map(\.origin) == [.external, .local])  // nothing extra after our own write
    // the same watcher still sees a foreign write
    let theirs =
      #"{"version":1,"nextNumber":4,"tasks":[{"id":"TB-1","title":"existing","createdAt":"2026-01-01T00:00:00.000Z"},{"id":"TB-2","title":"mine","createdAt":"2026-01-01T00:00:00.000Z"},{"id":"TB-3","title":"theirs","createdAt":"2026-01-01T00:00:00.000Z"}]}"#
    s.writeAtomically("board.json", theirs)
    #expect(await eventually { log.boards.contains { $0.origin == .external && $0.added == ["theirs"] } })
    #expect(await store.boardParses == parses + 1)
  }
}
