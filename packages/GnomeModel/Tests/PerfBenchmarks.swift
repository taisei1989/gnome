// Opt-in performance baseline for the move-a-card / open-the-inspector hot path. Off unless `GNOME_PERF=1`, so
// `make check` is unaffected. Run it in Release, which is what ships:
//
//   GNOME_PERF=1 swift test -c release -Xswiftc -enable-testing --filter GnomeModelTests.PerfBenchmarks
//   GNOME_PERF=1 swift test --filter GnomeModelTests.PerfBenchmarks            # debug
//
// It builds synthetic boards (100 / 500 / 2000 tasks) in the reference file format on a temp directory (never the live
// `~/.taskboard`, R6), opens them with a real `TaskboardStore`, and prints median / p95 per step (milliseconds).

import Foundation
import JSCompat
import TaskboardCore
import TaskboardStore
import Testing

@testable import GnomeModel

enum PerfEnvironment {
  static let enabled = ProcessInfo.processInfo.environment["GNOME_PERF"] == "1"
}

/// Median and p95 of a sample of durations, in milliseconds.
struct PerfStats {
  let median: Double
  let p95: Double
  let count: Int

  init(_ samples: [Duration]) {
    let millis = samples.map { Double($0.components.seconds) * 1000 + Double($0.components.attoseconds) / 1e15 }
      .sorted()
    count = millis.count
    median = millis[millis.count / 2]
    p95 = millis[Swift.min(millis.count - 1, Int((Double(millis.count) * 0.95).rounded(.up)) - 1)]
  }

  func line(_ label: String, size: Int) -> String {
    let name = label.padding(toLength: 44, withPad: " ", startingAt: 0)
    return
      "PERF model n=\(size) \(name) median \(String(format: "%9.3f", median)) ms  p95 \(String(format: "%9.3f", p95)) ms"
  }
}

/// A synthetic board in the reference file format: realistic titles, multi-line descriptions with checklist lines, 2-3
/// tags, 0-2 links, 5-20 timeline items (comments, a run, completions), some parents, spread over the four statuses.
/// Deterministic (a fixed generator), so every run measures the same bytes. `TB-1` always has 20 timeline items.
enum PerfBoard {
  static let statuses = ["backlog", "todo", "in_progress", "done"]
  static let tagNames = ["bug", "design", "search", "board", "infra", "docs", "perf", "mcp", "ui", "release"]

  static func text(tasks count: Int) -> String {
    var generator = SplitMix(seed: 42)
    var tasks: [JSONValue] = []
    for number in 1...count {
      tasks.append(task(number, &generator))
    }
    var root = JSObject()
    root["version"] = .number(1)
    root["nextNumber"] = .number(Double(count + 1))
    root["tasks"] = .array(tasks)
    return JSON.stringify(.object(root), indent: 2).string + "\n"
  }

  private static func str(_ text: String) -> JSONValue { .string(JSString(text)) }

  private static func stamp(_ minutes: Int) -> JSONValue {
    let total = 1_764_500_000 + minutes * 60
    let date = Date(timeIntervalSince1970: TimeInterval(total))
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return str(f.string(from: date))
  }

  private static func task(_ number: Int, _ g: inout SplitMix) -> JSONValue {
    var object = JSObject()
    object["id"] = str("TB-\(number)")
    object["title"] = str("Issue \(number): ドロップ後にスクロール位置が戻らない問題を調査して修正する (\(number % 17))")
    var lines = ["タスク \(number) の背景と再現手順。", "", "最初に現象を確認し、原因を切り分けてから修正する。"]
    for item in 0..<(2 + g.next(4)) { lines.append("- [\(g.next(2) == 0 ? " " : "x")] チェック項目 \(item + 1)") }
    lines.append("")
    lines.append("備考: https://example.com/notes/\(number) を参照。")
    object["description"] = str(lines.joined(separator: "\n"))
    let status = statuses[g.next(4)]
    object["status"] = str(status)
    object["tags"] = .array(
      Array(Set((0..<(2 + g.next(2))).map { _ in tagNames[g.next(tagNames.count)] })).sorted().map(str))
    var links: [JSONValue] = []
    for index in 0..<g.next(3) {
      var link = JSObject()
      link["url"] = str("https://github.com/acme/taskboard/issues/\(number * 3 + index)")
      link["title"] = str("#\(number * 3 + index) Board scroll jumps after drop")
      link["kind"] = str("github")
      link["state"] = str("ok")
      links.append(.object(link))
    }
    object["links"] = .array(links)
    let items = number == 1 ? 20 : 5 + g.next(16)
    var timeline: [JSONValue] = []
    for index in 0..<items {
      var item = JSObject()
      item["kind"] = str("comment")
      item["at"] = stamp(number + index)
      item["body"] = str("コメント \(index + 1): 調査メモ。\n再現した。原因は列の再描画と思われる。\n- 次の手順を試す")
      timeline.append(.object(item))
    }
    object["timeline"] = .array(timeline)
    object["due"] = .null
    object["source"] = .null
    object["parent"] = number > 10 && number % 7 == 0 ? str("TB-\(1 + g.next(number - 1))") : .null
    object["createdAt"] = stamp(number)
    object["updatedAt"] = stamp(number * 2 + g.next(1000))
    return .object(object)
  }
}

struct SplitMix {
  var state: UInt64
  init(seed: UInt64) { state = seed }
  mutating func next(_ bound: Int) -> Int {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    z ^= z >> 31
    return Int(z % UInt64(Swift.max(bound, 1)))
  }
}

@MainActor
@Suite("Perf benchmarks (GNOME_PERF=1)", .serialized, .enabled(if: PerfEnvironment.enabled))
struct PerfBenchmarks {
  nonisolated static let sizes = [100, 500, 2000]
  nonisolated static let iterations = 30
  let zone = JSFixedOffsetTimeZone(offsetMilliseconds: 9 * 3_600_000)

  func measure(_ iterations: Int = PerfBenchmarks.iterations, _ body: () throws -> Void) rethrows -> PerfStats {
    var samples: [Duration] = []
    for _ in 0..<3 { try body() }  // warm-up
    for _ in 0..<iterations {
      let start = ContinuousClock.now
      try body()
      samples.append(ContinuousClock.now - start)
    }
    return PerfStats(samples)
  }

  func report(_ lines: [String]) { for line in lines { print(line) } }

  @Test(arguments: PerfBenchmarks.sizes)
  func hotPathBreakdown(size: Int) async throws {
    let harness = try Harness()
    defer { harness.finish() }
    let text = PerfBoard.text(tasks: size)
    try text.write(toFile: harness.box.boardFile, atomically: true, encoding: .utf8)
    var out: [String] = ["PERF model n=\(size) file \(text.utf8.count / 1024) KiB"]

    let jsText = JSString(text)
    let decode: () -> Board = {
      Board.decode(jsText, now: { Timestamp(epochMilliseconds: 1_764_500_000_000) }, zone: self.zone)
    }
    let board = decode()
    #expect(board.tasks.count == size)

    // b. pieces
    out.append(measure { _ = decode() }.line("Board.decode(file text)", size: size))
    out.append(measure { _ = board.encodedForDisk() }.line("Board.encodedForDisk()", size: size))
    out.append(measure { _ = BoardIndex(board: board) }.line("BoardIndex(board:)", size: size))
    let other = decode()
    out.append(measure { _ = (board == other) }.line("Board == (equal, separately decoded)", size: size))
    let index = BoardIndex(board: board)
    let empty = BoardFilter()
    out.append(
      measure { for status in StatusID.allCases { _ = index.column(status, matching: empty) } }
        .line("4 x column(empty filter)", size: size))
    let query = BoardFilter(query: "調査")
    out.append(
      measure { for status in StatusID.allCases { _ = index.column(status, matching: query) } }
        .line("4 x column(query)", size: size))
    try await deliverAndOpen(harness, board)
    out.append(
      measure {
        harness.gnome.open(issue(2))
        harness.gnome.open(issue(1))
        _ = harness.gnome.inspector
      }.line("open(TB-1)+inspector, 20 timeline items", size: size))
    out.append(
      measure { _ = harness.gnome.inspector }.line("inspector only (InspectorFacts build)", size: size))
    out.append(
      measure { deliver(harness.gnome, board) }.line("gnome.receive(equal board) (== skips?)", size: size))
    out.append(
      measure { deliver(harness.gnome, other) }.line("gnome.receive(equal board, separately decoded)", size: size))
    let stampA = Timestamp(epochMilliseconds: 1_764_600_000_000)
    let moved = setup {
      try board.applying(
        .updateTask(JSString("TB-1"), .status(.done)), now: stampA, zone: JSFixedOffsetTimeZone(offsetMilliseconds: 0)
      ).board
    }
    var toggle = false
    out.append(
      measure {
        toggle.toggle()
        deliver(harness.gnome, toggle ? moved : board)
      }.line("gnome.receive(a moved card): == + BoardIndex", size: size))

    // The store hands over a board it just DECODED, so no task shares storage with the previous snapshot (the rows
    // above reuse `board`'s storage, which lets `==` skip equal buffers by identity).
    let movedDecoded = Board.decode(moved.encodedForDisk(), now: { Timestamp(epochMilliseconds: 0) }, zone: zone)
    let boardDecoded = Board.decode(board.encodedForDisk(), now: { Timestamp(epochMilliseconds: 0) }, zone: zone)
    var decodedToggle = false
    out.append(
      measure {
        decodedToggle.toggle()
        deliver(harness.gnome, decodedToggle ? movedDecoded : boardDecoded)
      }.line("gnome.receive(a moved card, decoded boards)", size: size))
    let previousDecoded = BoardIndex(board: boardDecoded)
    out.append(
      measure { _ = BoardIndex(board: movedDecoded, reusing: previousDecoded) }
        .line("BoardIndex(board:reusing:) moved, decoded", size: size))
    let previousShared = BoardIndex(board: board)
    out.append(
      measure { _ = BoardIndex(board: moved, reusing: previousShared) }
        .line("BoardIndex(board:reusing:) moved, shared", size: size))
    out.append(
      measure { _ = index.updated(to: other) }
        .line("index.updated(to:) unchanged, decoded", size: size))
    out.append(
      measure { _ = index.updated(to: board) }
        .line("index.updated(to:) unchanged, shared", size: size))

    // store.apply alone (lock, read, decode, apply, encode, atomic write, publish)
    let store = harness.store
    var flip = false
    var samples: [Duration] = []
    for round in 0..<(Self.iterations + 3) {
      flip.toggle()
      let patch = TaskPatch.status(flip ? .inProgress : .todo)
      let start = ContinuousClock.now
      _ = try await store.apply(.updateTask(JSString("TB-1"), patch))
      if round >= 3 { samples.append(ContinuousClock.now - start) }
    }
    out.append(PerfStats(samples).line("store.apply(updateTask status) alone", size: size))
    report(out)
  }

  private func deliverAndOpen(_ harness: Harness, _ board: Board) async throws {
    deliver(harness.gnome, board)
    harness.gnome.open(issue(1))
    #expect(harness.gnome.inspector?.timeline.count ?? 0 >= 20)
  }

  /// a. End to end: `setStatus` until the index shows the new status, through the real event stream.
  @Test(arguments: PerfBenchmarks.sizes)
  func endToEndSetStatus(size: Int) async throws {
    let harness = try Harness()
    defer { harness.finish() }
    try PerfBoard.text(tasks: size).write(toFile: harness.box.boardFile, atomically: true, encoding: .utf8)
    harness.gnome.start()
    #expect(await eventually { harness.gnome.index.total == size && harness.gnome.connection == .ready })
    let id = issue(1)
    #expect(harness.gnome.index.card(id) != nil)
    var target: StatusID = harness.gnome.index.card(id)?.status == .inProgress ? .todo : .inProgress
    var samples: [Duration] = []
    for round in 0..<(Self.iterations + 3) {
      let start = ContinuousClock.now
      harness.gnome.setStatus(id, target)
      var spins = 0
      while harness.gnome.index.card(id)?.status != target {
        await Task.yield()
        spins += 1
        if ContinuousClock.now - start > .seconds(30) { Issue.record("timed out waiting for the move"); return }
      }
      let elapsed = ContinuousClock.now - start
      if round >= 3 { samples.append(elapsed) }
      target = target == .inProgress ? .todo : .inProgress
    }
    print(PerfStats(samples).line("END-TO-END setStatus -> index updated", size: size))
  }
}
