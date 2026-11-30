import Testing

@testable import JSCompat

/// Fuzzes the shipped `JSON.parse` / `JSON.stringify` / `JSObject` against `ReferenceJSON.swift`, the implementation
/// they replaced. The oracle vectors (`JSONTests`) pin the behaviour against Node; this pins "the optimized code
/// does exactly what the previous code did" on inputs the vectors do not enumerate: escapes, lone surrogates,
/// non-BMP, control characters, odd numbers, odd whitespace, duplicate keys, array-index keys, truncated and
/// corrupted text.
@Suite("JSON differential (optimized vs reference)")
struct JSONDifferentialTests {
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

  static let keyPool: [[UInt16]] =
    [
      "id", "title", "a", "b", "kind", "0", "7", "42", "007", "4294967294", "4294967295", "-1", "1.5", "__proto__",
      "toString",
      "", "key with space", "ü", "日本語", "\"", "\\", "\n",
    ].map { Array($0.utf16) } + [[0xD83D], [0xDE00], [0xD83D, 0xDE00]]

  static let fragments: [[UInt16]] =
    [
      "plain", " ", "", "x", "TB-1", "/", "é", "日本語のテキスト", "\u{2028}", "\u{2029}", "\u{7F}", "\u{FEFF}", "\u{0}",
      "\u{1}", "\u{8}", "\u{9}", "\u{A}", "\u{C}", "\u{D}", "\u{1F}", "\"", "\\", "\\u0041", "\u{1F600}", "a\u{1F600}b",
    ].map { Array($0.utf16) } + [
      [0xD83D], [0xDE00], [0xDE00, 0xD83D], [0xD83D, 0x61], [0xDBFF, 0xDFFF], [0xD800], [0xDFFF],
    ]

  static let numbers: [Double] = [
    0, -0.0, 1, -1, 0.5, 0.1 + 0.2, 1e21, 1e-7, 123456789012345, 1234567890123456, 9_007_199_254_740_992,
    5e-324, 1.7976931348623157e308, -1e300, 3.14159, 100, 1e20, 123e-20, .nan, .infinity, -.infinity,
  ]

  static func string(_ rng: inout Random) -> [UInt16] {
    var out: [UInt16] = []
    for _ in 0..<rng.next(5) { out += rng.pick(fragments) }
    return out
  }

  static func value(_ rng: inout Random, depth: Int) -> RefJSON {
    switch rng.next(depth >= 4 ? 5 : 7) {
    case 0: return .null
    case 1: return .bool(rng.next(2) == 0)
    case 2: return .number(rng.pick(numbers))
    case 3, 4: return .string(string(&rng))
    case 5:
      return .array((0..<rng.next(5)).map { _ in value(&rng, depth: depth + 1) })
    default:
      var object = RefObject()
      for _ in 0..<rng.next(6) { object[rng.pick(keyPool)] = value(&rng, depth: depth + 1) }
      return .object(object)
    }
  }

  /// Walks a reference value into the shipped model, the way a caller builds one.
  static func shipped(_ ref: RefJSON) -> JSONValue {
    switch ref {
    case .null: return .null
    case .bool(let b): return .bool(b)
    case .number(let n): return .number(n)
    case .string(let u): return .string(JSString(units: u))
    case .array(let items): return .array(items.map(shipped))
    case .object(let o):
      var object = JSObject()
      for entry in o.entries { object[JSString(units: entry.key)] = shipped(entry.value) }
      return .object(object)
    }
  }

  static func reference(_ value: JSONValue) -> RefJSON {
    switch value {
    case .null: return .null
    case .bool(let b): return .bool(b)
    case .number(let n): return .number(n)
    case .string(let s): return .string(s.units)
    case .array(let items): return .array(items.map(reference))
    case .object(let o):
      var object = RefObject()
      for entry in o.entries { object[entry.key.units] = reference(entry.value) }
      return .object(object)
    }
  }

  /// Text with random insignificant whitespace and random `\uXXXX` spellings of ordinary characters, built from
  /// the reference writer's compact output so the structure is valid.
  static func messy(_ ref: RefJSON, _ rng: inout Random) -> [UInt16] {
    let compact = RefJSONText.stringify(ref, indent: 0)
    var out: [UInt16] = []
    var inString = false
    var escaped = false
    for unit in compact {
      if inString {
        if !escaped, unit != 0x22, unit != 0x5C, unit >= 0x20, rng.next(12) == 0 {
          out += Array("\\u".utf16) + Array(hex4(unit).utf16)
          continue
        }
        if !escaped, unit == 0x2F, rng.next(2) == 0 {  // `\/` is a valid spelling of `/`
          out += [0x5C, 0x2F]
          continue
        }
        out.append(unit)
        if escaped { escaped = false } else if unit == 0x5C { escaped = true } else if unit == 0x22 { inString = false }
        continue
      }
      if unit == 0x22 { inString = true }
      if rng.next(5) == 0 { out.append(rng.pick([0x20, 0x09, 0x0A, 0x0D])) }
      out.append(unit)
    }
    return out
  }

  static func hex4(_ unit: UInt16) -> String {
    let digits = Array(unit % 2 == 0 ? "0123456789abcdef" : "0123456789ABCDEF")
    return String((0..<4).map { digits[Int((unit >> UInt16(12 - 4 * $0)) & 0xF)] })
  }

  static func corrupt(_ text: [UInt16], _ rng: inout Random) -> [UInt16] {
    var out = text
    guard !out.isEmpty else { return out }
    let pool: [UInt16] = [
      0x22, 0x5C, 0x7B, 0x7D, 0x5B, 0x5D, 0x2C, 0x3A, 0x30, 0x2D, 0x2E, 0x65, 0x75, 0x00, 0x0A, 0xD83D, 0xFEFF, 0x74,
      0x6E, 0x66,
      0x20, 0x2B, 0x45, 0x78,
    ]
    switch rng.next(5) {
    case 0: out.removeLast(rng.next(out.count))
    case 1: out.remove(at: rng.next(out.count))
    case 2: out.insert(rng.pick(pool), at: rng.next(out.count + 1))
    case 3: out[rng.next(out.count)] = rng.pick(pool)
    default: out.append(rng.pick(pool))
    }
    return out
  }

  /// Both parsers must agree on success (same structure, same key order) or fail with the same offset.
  static func compareParse(_ text: [UInt16], _ note: @autoclosure () -> String) {
    func outcome(_ parse: () throws(JSONParseError) -> JSONValue) -> Result<RefJSON, JSONParseError> {
      do { return .success(reference(try parse())) } catch { return .failure(error) }
    }
    let expected: Result<RefJSON, JSONParseError>
    do { expected = .success(try RefJSONText.parse(text)) } catch { expected = .failure(error) }
    let actual = outcome { () throws(JSONParseError) in try JSON.parse(JSString(units: text)) }
    switch (expected, actual) {
    case (.success(let e), .success(let a)): #expect(a == e, "\(note())")
    case (.failure(let e), .failure(let a)):
      #expect(e.offset == a.offset && e.tooDeep == a.tooDeep, "\(note()): offset \(e.offset) vs \(a.offset)")
    default: Issue.record("\(note()): parse outcome differs: \(expected) vs \(actual)")
    }
  }

  @Test func stringifyMatchesReference() {
    var rng = Random(state: 1)
    for round in 0..<1500 {
      let ref = Self.value(&rng, depth: 0)
      let value = Self.shipped(ref)
      for indent in [0, 2, 4, 10, 11, -3] {
        let expected = RefJSONText.stringify(ref, indent: indent)
        let actual = JSON.stringify(value, indent: indent).units
        #expect(actual == expected, "round \(round) indent \(indent)")
      }
    }
  }

  /// A short escaped string parsed after a long one owns a buffer of its own size: sharing the reused scratch buffer
  /// would keep the longest string's capacity alive in every later escaped string.
  @Test func anEscapedStringDoesNotKeepTheScratchBuffersCapacity() throws {
    let long = String(repeating: "a", count: 65_536) + "\\n"
    let parsed = try JSON.parse(JSString("[\"" + long + "\",\"\\n\",\"x\\ty\"]"))
    guard case .array(let items) = parsed else {
      Issue.record("not an array")
      return
    }
    #expect(items.count == 3)
    for item in items.dropFirst() {
      let units = try #require(item.stringValue).units
      #expect(units.capacity < 1024, "capacity \(units.capacity) for \(units.count) units")
    }
  }

  @Test func parseMatchesReferenceOnValidText() {
    var rng = Random(state: 2)
    for round in 0..<1500 {
      let ref = Self.value(&rng, depth: 0)
      let compact = RefJSONText.stringify(ref, indent: 0)
      let pretty = RefJSONText.stringify(ref, indent: 2)
      Self.compareParse(compact, "compact round \(round)")
      Self.compareParse(pretty, "pretty round \(round)")
      Self.compareParse(Self.messy(ref, &rng), "messy round \(round)")
    }
  }

  @Test func parseMatchesReferenceOnCorruptedText() {
    var rng = Random(state: 3)
    for round in 0..<3000 {
      let ref = Self.value(&rng, depth: 0)
      var text = round % 2 == 0 ? RefJSONText.stringify(ref, indent: 0) : Self.messy(ref, &rng)
      for _ in 0..<(1 + rng.next(3)) { text = Self.corrupt(text, &rng) }
      Self.compareParse(text, "corrupt round \(round)")
    }
  }

  @Test func parseMatchesReferenceOnNumbersAndLiterals() {
    var rng = Random(state: 4)
    let pieces = [
      "0", "-0", "1", "12", "-12", "0.5", "1e5", "1E+5", "1e-5", "01", "-", "1.", ".5", "1e", "1e+", "+1", "1.5e3x",
    ]
    for _ in 0..<500 {
      let text = Array(rng.pick(pieces).utf16)
      Self.compareParse(text, "number \(String(decoding: text, as: UTF16.self))")
      Self.compareParse(Array("[\(rng.pick(pieces)),\(rng.pick(pieces))]".utf16), "numbers in array")
    }
    for literal in [
      "null", "true", "false", "nul", "nulll", "tru", "falsey", "[null,true,false]", "{\"a\":nul}", "NULL",
      "\u{FEFF}null", "  null  ",
      "null null", "[true false]",
    ] {
      Self.compareParse(Array(literal.utf16), "literal \(literal)")
    }
  }

  @Test func parseMatchesReferenceAtTheDepthLimit() {
    for depth in [1, 100, 127, 128, 129, 500] {
      let text = Array((String(repeating: "[", count: depth) + String(repeating: "]", count: depth)).utf16)
      Self.compareParse(text, "depth \(depth)")
      let objects = Array(
        (String(repeating: "{\"a\":", count: depth) + "1" + String(repeating: "}", count: depth)).utf16)
      Self.compareParse(objects, "object depth \(depth)")
    }
  }

  @Test func duplicateAndIndexKeysKeepTheReferenceOrder() {
    for text in [
      #"{"b":1,"2":true,"a":[],"b":3}"#, #"{"a":1,"a":2,"a":3}"#, #"{"10":1,"9":2,"x":3,"1":4,"9":5}"#,
      #"{"4294967295":1,"4294967294":2,"0":3,"00":4,"-0":5}"#, #"{"":1,"__proto__":2,"toString":3}"#,
    ] {
      Self.compareParse(Array(text.utf16), text)
    }
    // many keys: past any small-object fast path
    var big = "{"
    for index in 0..<200 { big += "\"k\(index % 120)\":\(index),\"\(index % 40)\":\(index)," }
    big += "\"end\":null}"
    Self.compareParse(Array(big.utf16), "200 members with duplicates")
  }

  @Test func keysAroundTheCacheLimitsMatchReference() {
    // lengths 0...40 straddle the 32-unit cap on cached names; a tiny alphabet makes equal names, equal-length
    // different names and slot collisions all frequent
    var rng = Random(state: 7)
    for round in 0..<600 {
      var members: [String] = []
      for _ in 0..<(1 + rng.next(30)) {
        let length = rng.pick([0, 1, 2, 3, 5, 8, 16, 31, 32, 33, 40])
        var key = String((0..<length).map { _ in rng.pick(Array("ab")) })
        if rng.next(8) == 0, !key.isEmpty { key += "\\n" }  // an escaped name takes the slow path
        members.append("\"\(key)\":\(rng.next(100))")
      }
      Self.compareParse(Array("{\(members.joined(separator: ","))}".utf16), "keys round \(round)")
      Self.compareParse(
        Array("[{\(members.joined(separator: ","))},{\(members.joined(separator: ","))}]".utf16), "twice \(round)")
    }
  }

  @Test func escapedStringsOfEveryShapeMatchReference() {
    var rng = Random(state: 8)
    let pieces = [
      "a", "bc", "\\n", "\\\"", "\\\\", "\\/", "\\u0041", "\\ud83d", "\\ude00", "\\u00e9", "日本", "\u{1F600}", " ",
    ]
    for round in 0..<600 {
      var body = ""
      for _ in 0..<rng.pick([0, 1, 3, 20, 200, 600]) { body += rng.pick(pieces) }
      Self.compareParse(Array("\"\(body)\"".utf16), "string round \(round)")
      Self.compareParse(Array("[\"\(body)\",\"x\",\"\(body)\"]".utf16), "strings round \(round)")
    }
  }

  @Test func objectMutationMatchesReference() {
    var rng = Random(state: 5)
    for round in 0..<400 {
      var shipped = JSObject()
      var reference = RefObject()
      for step in 0..<rng.next(40) {
        let key = rng.pick(Self.keyPool)
        if rng.next(4) == 0 {
          shipped[JSString(units: key)] = nil
          reference[key] = nil
        } else {
          let value = Self.value(&rng, depth: 3)
          shipped[JSString(units: key)] = Self.shipped(value)
          reference[key] = value
        }
        let probe = rng.pick(Self.keyPool)
        #expect(
          shipped[JSString(units: probe)].map(Self.reference) == reference[probe], "round \(round) step \(step) lookup")
        #expect(shipped.keys.map(\.units) == reference.keys, "round \(round) step \(step) keys")
        #expect(shipped.count == reference.keys.count, "round \(round) step \(step) count")
      }
      #expect(Self.reference(.object(shipped)) == .object(reference), "round \(round)")
    }
  }

  @Test func writerStreamingMatchesTreeWriter() {
    var rng = Random(state: 6)
    for round in 0..<300 {
      let ref = Self.value(&rng, depth: 0)
      let value = Self.shipped(ref)
      for indent in [0, 2] {
        var writer = JSONTextWriter(indent: indent)
        writer.write(value)
        #expect(writer.units == RefJSONText.stringify(ref, indent: indent), "round \(round) indent \(indent)")
      }
    }
  }
}
