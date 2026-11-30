import JSCompat
import Testing

@testable import TaskboardCore

private let tokyo: any JSTimeZone = JSFixedOffsetTimeZone(offsetMilliseconds: 9 * 3_600_000)
private let utc: any JSTimeZone = .utc
private func now() -> Timestamp { Timestamp(epochMilliseconds: 1_900_000_000_000) }  // 2030-03-17T17:46:40.000Z

private func decode(_ text: JSString, zone: any JSTimeZone = utc) -> Board { Board.decode(text, now: now, zone: zone) }

/// The repair rules of `parseBoard` (spec section 1.2-1.7); the goldens 19-23, 41-47 pin them through MCP.
@Suite("Board.decode")
struct DecodeTests {
  @Test func unusableFilesAreTheEmptyBoard() {
    for text: JSString in [
      "", "{not json", "[]", "null", "5", #"{"tasks":{}}"#, "\u{FEFF}{\"tasks\":[]}", #"{"tasks":"x"}"#,
    ] {
      #expect(decode(text) == .empty, "\(text)")
    }
  }

  @Test func nextNumberIsMaxOfDeclaredAndFloor() {
    func next(_ json: JSString) -> Double { decode(json).nextNumber }
    #expect(next(#"{"tasks":[]}"#) == 1)
    #expect(next(#"{"nextNumber":5.5,"tasks":[]}"#) == 1)  // not an integer
    #expect(next(#"{"nextNumber":5.0,"tasks":[]}"#) == 5)
    #expect(next(#"{"nextNumber":"9","tasks":[]}"#) == 1)
    #expect(next(#"{"nextNumber":0,"tasks":[]}"#) == 1)
    #expect(next(#"{"nextNumber":-4,"tasks":[]}"#) == 1)
    #expect(next(#"{"nextNumber":1e3,"tasks":[]}"#) == 1000)
    #expect(next(#"{"nextNumber":2,"tasks":[{"id":"TB-9","title":"x"}]}"#) == 10)
    #expect(next(#"{"nextNumber":50,"tasks":[{"id":"TB-3","title":"x"}]}"#) == 50)
    // a double, like V8
    #expect(next(#"{"tasks":[{"id":"TB-9007199254740993","title":"x"}]}"#) == 9_007_199_254_740_992)
    #expect(next(#"{"nextNumber":1e999,"tasks":[]}"#) == 1)  // Infinity is not an integer
  }

  @Test func invalidTasksAreDroppedAndTheFirstDuplicateWins() {
    let board = decode(
      """
      {"tasks":[null,5,"s",[],{"id":"tb-1","title":"a"},{"id":"TB-","title":"a"},{"id":"TB-1x","title":"a"},\
      {"id":"TB-1\\n","title":"a"},{"id":7,"title":"a"},{"id":"TB-2","title":"  "},{"id":"TB-3","title":5},\
      {"id":"TB-007","title":"keep"},{"id":"TB-7","title":"first"},{"id":"TB-7","title":"second"}]}
      """)
    #expect(board.tasks.map { $0.id.raw.string } == ["TB-007", "TB-7"])
    #expect(board.task(id: "TB-7")?.title.value == "first")
    #expect(board.nextNumber == 8)
  }

  @Test func fieldsAreRepairedToTheirTypes() {
    let board = decode(
      """
      {"tasks":[{"id":"TB-1","title":"  padded  ","description":5,"status":"Todo","tags":["a","A"," b ",5,null,""],
      "links":[{"url":"HTTPS://Example.com/x","title":"","kind":"slack","state":"ok"},"x",null,{"url":"ftp://x"},
      {"url":"https://example.com/x"},{"url":"https://a.test/","state":"error","error":""},{"url":"https://b.test/","state":"ok","error":"x"}],
      "due":"2026-02-30","source":"  ","parent":5,"createdAt":"2026-01-01","updatedAt":"garbage"}]}
      """)
    let task = board.tasks[0]
    #expect(task.title.value == "padded")
    #expect(task.description == "")
    #expect(task.status == .todo)
    #expect(Array(task.tags) == ["a", "b"])
    #expect(task.links.map { $0.url.href.string } == ["https://example.com/x", "https://a.test/", "https://b.test/"])
    #expect(task.links[0].kind == .web && task.links[0].title == nil && task.links[0].state == .ok)
    #expect(task.links[1].state == .error(code: ""))  // the empty error text is kept for state error
    #expect(task.links[2].state == .ok)  // error ignored unless state is error
    #expect(task.due == nil && task.source == nil && task.parent == nil)
    #expect(task.createdAt.raw == "2026-01-01")  // verbatim, not reformatted
    #expect(task.updatedAt.raw == "2026-01-01")  // invalid -> createdAt
  }

  @Test func invalidDatesBecomeNowOncePerTaskAndTheTaskKeepsOneValue() {
    var reads = 0
    let board = Board.decode(
      #"{"tasks":[{"id":"TB-1","title":"a"},{"id":"TB-2","title":"b","createdAt":"2026-01-01T00:00:00.000Z"},{"id":"TB-x","title":"c"}]}"#,
      now: {
        reads += 1
        return Timestamp(epochMilliseconds: 1_900_000_000_000 + Double(reads))
      }, zone: utc)
    #expect(reads == 2)  // one read per entry with a valid id and title, needed or not (like the reference)
    #expect(board.tasks[0].createdAt == board.tasks[0].updatedAt)
    #expect(board.tasks[1].createdAt.raw == "2026-01-01T00:00:00.000Z")
  }

  @Test func legacyRunsMigrateIntoTheTimelineAndDedupeByThread() {
    let board = decode(
      """
      {"tasks":[{"id":"TB-1","title":"a","timeline":[{"kind":"run","at":"2026-01-02T00:00:00.000Z","threadId":"t","projectId":"p","providerId":"x","modelId":"m"}],
      "runs":[{"threadId":"t","projectId":"p2","providerId":"x","modelId":"m","startedAt":"2026-01-01T00:00:00.000Z"},
      {"threadId":"u","projectId":"p","providerId":"x","modelId":"m","startedAt":"2026-01-01T12:00:00.000Z","at":"junk","kind":"comment","url":"t3code://x","options":{"b":1,"2":true,"a":"s","c":[1]}},
      {"threadId":"v","projectId":"p","providerId":"x","modelId":"m","at":"2026-01-01T00:00:00.000Z"}, 5, null]}]}
      """)
    let items = Array(board.tasks[0].timeline)
    #expect(items.count == 2)  // t from the timeline wins over the legacy t; v has no startedAt; junk elements dropped
    guard case .run(let migrated) = items[0] else {
      Issue.record("expected the migrated run first (earlier instant)"); return
    }
    #expect(migrated.threadId.value == "u" && migrated.url == "t3code://x")
    #expect(migrated.options.object.keys == ["2", "a"])  // array-index keys first, non string/bool values dropped
    guard case .run(let kept) = items[1] else { Issue.record("expected the timeline's run second"); return }
    #expect(kept.threadId.value == "t" && kept.projectId.value == "p")
  }

  @Test func timelineKindsAreParsedAndSortedByInstantNotText() {
    let board = decode(
      """
      {"tasks":[{"id":"TB-1","title":"a","timeline":[
      {"kind":"comment","at":"2026-01-10T09:00:00+09:00","body":"  tokyo morning  "},
      {"kind":"completed","at":"2026-01-10T00:00:00.000Z","report":"  r "},
      {"kind":"reopened","at":"2026-01-09T23:00:00Z"},
      {"kind":"comment","at":"2026-01-10T00:00:00Z","body":"   "},
      {"kind":"completed","at":"not a date"},
      {"kind":"unknown","at":"2026-01-10T00:00:00Z"},
      {"at":"2026-01-10T00:00:00Z"},
      {"kind":"completed","at":"2026-01-10T00:00:00Z","report":5}]}]}
      """)
    let items = Array(board.tasks[0].timeline)
    #expect(
      items.map(\.at.raw) == [
        "2026-01-09T23:00:00Z", "2026-01-10T09:00:00+09:00", "2026-01-10T00:00:00.000Z", "2026-01-10T00:00:00Z",
      ])
    // the +09:00 comment and the two Z completions share one instant: recorded order is kept
    guard case .comment(_, let body) = items[1], case .completed(_, let report) = items[2],
      case .completed(_, let emptyReport) = items[3]
    else { Issue.record("unexpected kinds"); return }
    #expect(body == "tokyo morning" && report == "r" && emptyReport == "")
  }

  @Test func zonelessTimelineSpellingsFollowTheProcessZone() {
    let json: JSString =
      #"{"tasks":[{"id":"TB-1","title":"a","timeline":[{"kind":"reopened","at":"2026-02-01"},{"kind":"reopened","at":"2026-02-01T00:00:00"}]}]}"#
    // date-only is UTC midnight; the zone-less form is LOCAL midnight (Tokyo: nine hours earlier)
    #expect(Array(decode(json, zone: tokyo).tasks[0].timeline).map(\.at.raw) == ["2026-02-01T00:00:00", "2026-02-01"])
    #expect(Array(decode(json, zone: utc).tasks[0].timeline).map(\.at.raw) == ["2026-02-01", "2026-02-01T00:00:00"])
  }

  @Test func parentsAreRepairedAndLoopsAreDetached() {
    func parents(_ spec: [(String, String?)]) -> [String?] {
      let tasks = spec.map { id, parent in
        #"{"id":"\#(id)","title":"\#(id)","createdAt":"2026-01-01"\#(parent.map { #","parent":"\#($0)""# } ?? "")}"#
      }
      return decode(JSString("{\"tasks\":[" + tasks.joined(separator: ",") + "]}")).tasks.map { $0.parent?.raw.string }
    }
    // chain / unknown / self / 2-cycle / leads into a cycle / wrong case / valid deep chain
    #expect(
      parents([
        ("TB-1", nil), ("TB-2", "TB-1"), ("TB-3", "TB-2"), ("TB-4", "TB-99"), ("TB-5", "TB-5"), ("TB-6", "TB-7"),
        ("TB-7", "TB-6"), ("TB-8", "TB-6"), ("TB-9", "tb-1"),
      ])
        == [nil, "TB-1", "TB-2", nil, nil, nil, nil, nil, nil])
  }

  @Test func encodingIsTheNormalizedFixedPoint() {
    let board = decode(
      #"{"version":7,"junk":1,"tasks":[{"id":"TB-2","title":"x","runs":[],"extra":true,"due":"2026-03-15 09:30:11","source":" s "}]}"#
    )
    let text = board.encodedForDisk()
    #expect(
      text.string.hasPrefix("{\n  \"version\": 1,\n  \"nextNumber\": 3,\n  \"tasks\": [\n    {\n      \"id\": \"TB-2\"")
    )
    #expect(text.string.hasSuffix("}\n"))
    #expect(decode(text) == board)  // decode(encode(b)) == b
    #expect(text.string.contains("\"due\": \"2026-03-15T09:30\""))
    #expect(!text.string.contains("extra") && !text.string.contains("runs"))
  }
}
