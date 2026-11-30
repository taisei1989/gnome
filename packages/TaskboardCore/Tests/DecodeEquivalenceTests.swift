import JSCompat
import Testing

@testable import TaskboardCore

private let tokyo: any JSTimeZone = JSFixedOffsetTimeZone(offsetMilliseconds: 9 * 3_600_000)
private func now() -> Timestamp { Timestamp(epochMilliseconds: 1_900_000_000_000) }

/// The decode repairs that were restructured for speed (parent resolution on the ordered dictionary, the timeline
/// sorting from times read while validating) against straightforward statements of the rules they implement.
@Suite("Board.decode equivalence")
struct DecodeEquivalenceTests {
  /// The original `resolveParents`: a `parent` naming no task becomes nil; a task on a parent loop or leading into
  /// one is detached. `parents` maps each kept id (in board order) to its declared parent.
  static func referenceParents(_ declared: [(id: String, parent: String?)]) -> [String: String?] {
    var parentOf: [String: String] = [:]
    let ids = Set(declared.map(\.id))
    for entry in declared { if let parent = entry.parent, ids.contains(parent) { parentOf[entry.id] = parent } }
    func endsAtRoot(_ id: String) -> Bool {
      var seen = Set<String>()
      var current: String? = id
      while let at = current {
        if !seen.insert(at).inserted { return false }
        current = parentOf[at]
      }
      return true
    }
    var out: [String: String?] = [:]
    for entry in declared { out[entry.id] = endsAtRoot(entry.id) ? parentOf[entry.id] : .some(nil) }
    return out
  }

  @Test func parentRepairMatchesTheOriginalAlgorithmOnRandomGraphs() {
    var rng = CodecEquivalenceTests.Random(state: 61)
    for round in 0..<1500 {
      let count = 1 + rng.next(14)
      var declared: [(id: String, parent: String?)] = []
      var tasks: [String] = []
      for number in 1...count {
        let id = "TB-\(number)"
        let parent: String?
        switch rng.next(6) {
        case 0: parent = nil
        case 1: parent = id  // itself
        case 2: parent = "TB-\(1 + rng.next(count + 3))"  // maybe missing
        case 3: parent = "TB-\(max(1, number - 1))"  // a chain
        case 4: parent = "TB-\(1 + rng.next(count))"
        default: parent = nil
        }
        declared.append((id, parent))
        tasks.append(
          "{\"id\":\"\(id)\",\"title\":\"t\(number)\"" + (parent.map { ",\"parent\":\"\($0)\"" } ?? "") + "}")
      }
      let board = Board.decode(JSString("{\"tasks\":[" + tasks.joined(separator: ",") + "]}"), now: now, zone: tokyo)
      let expected = Self.referenceParents(declared)
      #expect(board.tasks.count == count, "round \(round)")
      for task in board.tasks {
        let wanted = expected[task.id.raw.string] ?? nil
        #expect(
          task.parent?.raw.string == wanted,
          "round \(round): \(task.id.raw.string) parent \(String(describing: wanted))")
      }
    }
  }

  /// A hostile file of many short loops: each walk stops at the first task already decided, so this is one pass (a
  /// walk of `count` hops per task took about 10^10 steps here).
  @Test func manySelfParentedTasksAreDetachedInOnePass() {
    let count = 100_000
    var tasks: [String] = []
    tasks.reserveCapacity(count + 1)
    for number in 1...count { tasks.append("{\"id\":\"TB-\(number)\",\"title\":\"t\",\"parent\":\"TB-\(number)\"}") }
    tasks.append("{\"id\":\"TB-\(count + 1)\",\"title\":\"child\",\"parent\":\"TB-\(count + 2)\"}")
    let board = Board.decode(JSString("{\"tasks\":[" + tasks.joined(separator: ",") + "]}"), now: now, zone: tokyo)
    #expect(board.tasks.count == count + 1)
    #expect(board.tasks.allSatisfy { $0.parent == nil })
  }

  @Test func duplicateIdsKeepTheFirstAndDoNotRaiseNextNumber() {
    let board = Board.decode(
      #"{"nextNumber":2,"tasks":[{"id":"TB-5","title":"first"},{"id":"TB-5","title":"second"},{"id":"TB-900","title":"x"},{"id":"TB-900","title":"y"},{"id":"TB-6","title":"z","parent":"TB-900"}]}"#,
      now: now, zone: tokyo)
    #expect(board.tasks.map { $0.id.raw.string } == ["TB-5", "TB-900", "TB-6"])
    #expect(board.task(id: "TB-5")?.title.value == "first")
    #expect(board.task(id: "TB-900")?.title.value == "x")
    #expect(board.nextNumber == 901)
    #expect(board.task(id: "TB-6")?.parent?.raw == "TB-900")
  }

  @Test func taskNumbersParseLikeNumber() {
    for (id, expected) in [
      ("TB-1", 1.0), ("TB-007", 7), ("TB-0", 0), ("TB-123456789012345", 123_456_789_012_345),
      ("TB-1234567890123456", 1_234_567_890_123_456), ("TB-9007199254740993", 9_007_199_254_740_992),
      ("TB-99999999999999999999", 1e20),
    ] {
      #expect(TaskID(validating: JSString(id))?.number == expected, "\(id)")
    }
    #expect(TaskID(minting: 1e21).number == 1e21)  // "TB-1e+21": not all digits
    #expect(TaskID(minting: 12).number == 12)
  }

  /// Timeline items keep file order among equal times and are otherwise ordered by `Date.parse`.
  @Test func timelineOrderIsAStableSortByDateParse() {
    var rng = CodecEquivalenceTests.Random(state: 62)
    let stamps = [
      "2026-01-01T00:00:00.000Z", "2026-01-01T00:00:00.001Z", "2026-01-01T09:00:00.000+09:00",  // equals the first
      "2026-01-01T09:00:00.000Z", "2025-12-31T23:59:59.999Z", "2026-01-01T00:00:00.000Z", "2026-01-01",
      "2026-01-01T09:00", "2026-01-01T09:00:00", "Jan 1, 2026 00:00:00 GMT", "2026-02-30T00:00:00.000Z",
      "2027-06-01T00:00:00.000Z", "garbage", "", "2026-13-01T00:00:00.000Z", "0000-01-01T00:00:00.000Z",
    ]
    for round in 0..<800 {
      var items: [String] = []
      var wanted: [(label: String, time: Double, order: Int)] = []
      for index in 0..<rng.next(12) {
        let stamp = rng.pick(stamps)
        let label = "item\(index)"
        items.append("{\"kind\":\"comment\",\"at\":\"\(stamp)\",\"body\":\"\(label)\"}")
        if let time = JSDate.parse(JSString(stamp), in: tokyo) { wanted.append((label, time, index)) }
      }
      let board = Board.decode(
        JSString("{\"tasks\":[{\"id\":\"TB-1\",\"title\":\"t\",\"timeline\":[" + items.joined(separator: ",") + "]}]}"),
        now: now, zone: tokyo)
      let expected = wanted.sorted { $0.time != $1.time ? $0.time < $1.time : $0.order < $1.order }.map(\.label)
      let actual = board.tasks[0].timeline.compactMap { item -> String? in
        if case .comment(_, let body) = item { body.string } else { nil }
      }
      #expect(actual == expected, "round \(round)")
    }
  }

  @Test func legacyRunsAndNewItemsSortTogether() {
    let board = Board.decode(
      """
      {"tasks":[{"id":"TB-1","title":"t",
       "timeline":[{"kind":"comment","at":"2026-03-01T00:00:00.000Z","body":"late"},
                   {"kind":"run","at":"2026-01-01T00:00:00.000Z","threadId":"a","projectId":"p","providerId":"x","modelId":"m"}],
       "runs":[{"startedAt":"2026-02-01T00:00:00.000Z","threadId":"b","projectId":"p","providerId":"x","modelId":"m"},
               {"startedAt":"2026-01-15T00:00:00.000Z","threadId":"a","projectId":"p","providerId":"x","modelId":"m"}]}]}
      """, now: now, zone: tokyo)
    let times = board.tasks[0].timeline.map { $0.at.raw.string }
    #expect(times == ["2026-01-01T00:00:00.000Z", "2026-02-01T00:00:00.000Z", "2026-03-01T00:00:00.000Z"])
  }
}
