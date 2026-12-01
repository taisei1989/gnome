import JSCompat
import Testing

@testable import TaskboardCore

private let tokyo: any JSTimeZone = JSFixedOffsetTimeZone(offsetMilliseconds: 9 * 3_600_000)
private func now() -> Timestamp { Timestamp(epochMilliseconds: 1_900_000_000_000) }

/// `Board.encodedForDisk()` streams the typed board; `jsonValue` + `JSON.stringify` is the tree path the MCP wire
/// uses. They are two spellings of one format and must never drift.
@Suite("Board codec equivalence")
struct CodecEquivalenceTests {
  static func treeEncoding(_ board: Board) -> JSString { JSON.stringify(board.jsonValue, indent: 2) + "\n" }

  /// JSON string literal source for `units`, escaping everything that is not plain printable ASCII.
  static func literal(_ units: [UInt16]) -> String {
    var out = "\""
    for unit in units {
      switch unit {
      case 0x22: out += "\\\""
      case 0x5C: out += "\\\\"
      case 0x20...0x7E: out.unicodeScalars.append(Unicode.Scalar(UInt8(unit)))
      default:
        let hex = String(unit, radix: 16)
        out += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
      }
    }
    return out + "\""
  }

  struct Random {
    var state: UInt64
    mutating func next(_ bound: Int) -> Int {
      state &+= 0x9E37_79B9_7F4A_7C15
      var z = state
      z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
      z ^= z >> 31
      return Int(z % UInt64(max(bound, 1)))
    }
    mutating func pick<T>(_ items: [T]) -> T { items[next(items.count)] }
  }

  static let texts: [[UInt16]] =
    [
      "plain", "two words", "日本語のタイトル", "a\nb", "tab\there", "quote\"back\\slash", "emoji \u{1F600} pair",
      "ctl\u{1}\u{1F}\u{8}\u{C}\u{D}",
      "line\u{2028}sep\u{2029}", "del\u{7F}", "- [ ] item\n- [x] done", "x", "/slash/",
    ].map { Array($0.utf16) } + [
      [0xD83D, 0x61], [0x61, 0xDE00], [0xD83D], [0xDE00, 0xD83D], [0x61, 0xD800, 0xDC00],
    ]

  static func text(_ rng: inout Random) -> String {
    var units: [UInt16] = []
    for _ in 0..<(1 + rng.next(3)) { units += rng.pick(texts) }
    return literal(units)
  }

  static func randomBoardText(_ rng: inout Random) -> String {
    var tasks: [String] = []
    for number in 1...(1 + rng.next(6)) {
      var fields = ["\"id\":\"TB-\(number)\"", "\"title\":\"t\(number) x\""]
      if rng.next(2) == 0 { fields.append("\"title\":" + text(&rng)) }  // a duplicate key: the last one wins
      fields.append("\"description\":" + text(&rng))
      fields.append(
        "\"status\":\""
          + rng.pick(["backlog", "todo", "in_progress", "in_review", "done", "canceled", "duplicate", "bogus"]) + "\"")
      // D20: a valid id, a bad one and a wrong type decode to a priority or to none; the encoders must agree either way
      if rng.next(2) == 0 {
        fields.append(
          "\"priority\":"
            + rng.pick(["\"urgent\"", "\"high\"", "\"medium\"", "\"low\"", "\"none\"", "\"HIGH\"", "5", "null"]))
      }
      fields.append("\"tags\":[" + (0..<rng.next(4)).map { _ in text(&rng) }.joined(separator: ",") + "]")
      var links: [String] = []
      for _ in 0..<rng.next(4) {
        var link =
          "{\"url\":\""
          + rng.pick([
            "https://example.com/a", "https://github.com/x/y/issues/\(rng.next(50))", "http://slack.com/z", "ftp://no",
          ])
        link += "\",\"title\":" + (rng.next(3) == 0 ? "\"\"" : text(&rng))
        link += ",\"state\":\"" + rng.pick(["ok", "error", "pending", "weird"]) + "\""
        if rng.next(2) == 0 { link += ",\"error\":" + text(&rng) }
        links.append(link + "}")
      }
      fields.append("\"links\":[" + links.joined(separator: ",") + "]")
      var items: [String] = []
      for index in 0..<rng.next(7) {
        let at = "\"2026-01-0\(1 + rng.next(9))T0\(rng.next(10)):00:0\(index % 10).000Z\""
        switch rng.next(5) {
        case 0: items.append("{\"kind\":\"comment\",\"at\":\(at),\"body\":" + text(&rng) + "}")
        case 1: items.append("{\"kind\":\"completed\",\"at\":\(at),\"report\":" + text(&rng) + "}")
        case 2: items.append("{\"kind\":\"reopened\",\"at\":\(at)}")
        case 3:
          var run =
            "{\"kind\":\"run\",\"at\":\(at),\"threadId\":\"th\(index)\",\"projectId\":\"p\",\"providerId\":\"pr\",\"modelId\":\"m\""
          run +=
            ",\"options\":{"
            + (0..<rng.next(5)).map { _ in
              "\"" + rng.pick(["a", "b", "7", "0", "key", "42", "x y"]) + "\":"
                + rng.pick(["true", "false", "\"s\"", "\"\\u00e9\"", "5", "null"])
            }.joined(separator: ",") + "}"
          run += ",\"url\":\"" + rng.pick(["t3code://thread/1", "https://no", ""]) + "\"}"
          items.append(run)
        default: items.append("{\"kind\":\"nope\",\"at\":\(at)}")
        }
      }
      fields.append("\"timeline\":[" + items.joined(separator: ",") + "]")
      if rng.next(2) == 0 {
        fields.append(
          "\"due\":\"" + rng.pick(["2026-05-01", "2026-05-01T10:30", "2026-05-01 10:30:15", "nope"]) + "\"")
      }
      if rng.next(2) == 0 { fields.append("\"source\":" + (rng.next(3) == 0 ? "\"gcal:abc\"" : text(&rng))) }
      if number > 1, rng.next(2) == 0 { fields.append("\"parent\":\"TB-\(1 + rng.next(number))\"") }
      if rng.next(2) == 0 { fields.append("\"createdAt\":\"2025-12-31T23:59:59.999Z\"") }
      tasks.append("{" + fields.joined(separator: ",") + "}")
    }
    return "{\"version\":1,\"nextNumber\":\(rng.pick([1, 5, 50])),\"tasks\":[" + tasks.joined(separator: ",") + "]}"
  }

  @Test func theEmptyBoardEncodesTheSameWay() {
    #expect(Board.empty.encodedForDisk() == Self.treeEncoding(.empty))
    #expect(Board.empty.encodedForDisk() == "{\n  \"version\": 1,\n  \"nextNumber\": 1,\n  \"tasks\": []\n}\n")
  }

  @Test func everyTaskShapeEncodesTheSameWay() {
    let board = Board.decode(
      JSString(
        """
        {"nextNumber":9,"tasks":[
        {"id":"TB-1","title":"Everything","description":"- [ ] a\\n- [x] b","status":"in_progress","priority":"urgent","tags":["Bug","ui"],
         "links":[{"url":"https://github.com/a/b/issues/1","title":"#1","state":"ok"},
                  {"url":"https://notion.so/x","state":"error","error":"timeout"},
                  {"url":"https://slack.com/y","state":"error"},
                  {"url":"https://example.com/z","title":"Z"}],
         "timeline":[{"kind":"comment","at":"2026-01-01T00:00:00.000Z","body":"hi"},
                     {"kind":"run","at":"2026-01-02T00:00:00.000Z","threadId":"t","projectId":"p","providerId":"pr","modelId":"m",
                      "options":{"b":true,"2":"x","a":"y","10":false},"url":"t3code://thread/1"},
                     {"kind":"completed","at":"2026-01-03T00:00:00.000Z","report":"done"},
                     {"kind":"reopened","at":"2026-01-04T00:00:00.000Z"}],
         "due":"2026-06-01T09:00","source":"gcal:evt","parent":null,"createdAt":"2025-12-31T00:00:00.000Z",
         "updatedAt":"2026-01-04T00:00:00.000Z"},
        {"id":"TB-2","title":"Child","parent":"TB-1"},
        {"id":"TB-3","title":"Lone \\ud83d surrogate \\ude00 and \\u0001 control and \\u2028 \\u007f"}]}
        """), now: now, zone: tokyo)
    #expect(board.tasks.count == 3)
    #expect(board.encodedForDisk() == Self.treeEncoding(board))
  }

  @Test func randomBoardsEncodeTheSameWay() {
    var rng = Random(state: 11)
    var runs = 0
    var errorLinks = 0
    var optioned = 0
    var parented = 0
    for round in 0..<400 {
      let text = Self.randomBoardText(&rng)
      let board = Board.decode(JSString(text), now: now, zone: tokyo)
      #expect(board.encodedForDisk() == Self.treeEncoding(board), "round \(round): \(text)")
      for task in board.tasks {
        if task.parent != nil { parented += 1 }
        for link in task.links { if case .error = link.state { errorLinks += 1 } }
        for case .run(let run) in task.timeline {
          runs += 1
          if run.options.object.count > 0 { optioned += 1 }
        }
      }
    }
    // the corpus really reaches the shapes it claims to cover
    #expect(
      runs > 100 && errorLinks > 100 && optioned > 50 && parented > 100, "\(runs) \(errorLinks) \(optioned) \(parented)"
    )
  }

  @Test func decodingTheEncodingIsAFixedPoint() {
    var rng = Random(state: 12)
    for round in 0..<200 {
      let board = Board.decode(JSString(Self.randomBoardText(&rng)), now: now, zone: tokyo)
      let again = Board.decode(board.encodedForDisk(), now: now, zone: tokyo)
      #expect(again == board, "round \(round)")
      #expect(again.encodedForDisk() == board.encodedForDisk(), "round \(round)")
    }
  }
}
