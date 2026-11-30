// MARK: Usage
//
//   // JSON-RPC id echo must round-trip like V8: 1.0 -> 1, 1e2 -> 100, 12345678901234567890 -> 12345678901234567000
//   let msg = try JSON.parse(line)                       // JSON.parse semantics (dup keys: last wins)
//   writer.send(.object(["jsonrpc": "2.0", "id": msg["id"] ?? .null, "result": result]))
//   // board.json bytes: JSON.stringify(board, null, 2) + "\n"
//   let text = JSON.stringify(board.jsonValue, indent: 2) + "\n"
//   // `Unknown tool: ${params?.name}`: ToString of ANY value: ["a","b"] -> "a,b", {} -> "[object Object]"
//   //   (a TypeError for `{"toString": 1}`: V8 throws there, and the reference answers -32603 with its message)
//   throw RPCFailure(code: -32602, message: "Unknown tool: " + (try name?.jsToString() ?? "undefined"))
//   // notifications.json keeps foreign fields verbatim, in JS own-property order
//   var entry = JSObject(); entry["id"] = .string(id); entry["deliveredAt"] = .null

/// A JSON value as JavaScript sees it after `JSON.parse`.
/// Numbers are IEEE doubles (JS Number). Strings are `JSString` (lone surrogates survive).
public enum JSONValue: Hashable, Sendable {
  case null
  case bool(Bool)
  case number(Double)
  case string(JSString)
  case array([JSONValue])
  case object(JSObject)

  /// Property get (`v.key`): nil means `undefined` (missing key, or `v` is not an object).
  public subscript(key: JSString) -> JSONValue? {
    if case .object(let o) = self { return o[key] }
    return nil
  }

  /// `ToBoolean` (ECMA-262 7.1.2): false for null, false, 0, -0, NaN, "". Arrays and objects are truthy.
  public var jsTruthy: Bool {
    switch self {
    case .null: false
    case .bool(let b): b
    case .number(let n): JSNumber.isTruthy(n)
    case .string(let s): !s.isEmpty
    case .array, .object: true
    }
  }

  /// `ToString` (ECMA-262 7.1.17) as used by template literals / `String(v)`:
  /// null -> "null", numbers via Number::toString, arrays -> `Array.prototype.join(",")` (null elements join as
  /// the empty string, nested arrays recurse), plain objects -> "[object Object]".
  /// Throws the `TypeError` V8 throws (`Cannot convert object to primitive value`) for an object with an own
  /// `toString` property: `JSON.parse` can create one, its value is never callable, and `OrdinaryToPrimitive`
  /// then finds no callable `toString` / `valueOf` that returns a primitive. Reachable from `String(raw)` on
  /// arbitrary tool arguments and from `Unknown tool: ${name}`.
  public func jsToString() throws(JSTypeError) -> JSString {
    switch self {
    case .null: return "null"
    case .bool(let b): return b ? "true" : "false"
    case .number(let n): return JSNumber.toString(n)
    case .string(let s): return s
    case .array(let items):
      var out: [UInt16] = []
      for (index, item) in items.enumerated() {
        if index > 0 { out.append(0x2C) }
        if item.isNull { continue }
        out.append(contentsOf: try item.jsToString().units)
      }
      return JSString(units: out)
    case .object(let o):
      if o["toString"] != nil { throw JSTypeError.cannotConvertObjectToPrimitive }
      return "[object Object]"
    }
  }

  /// Typed accessors (`typeof v === 'string'` and friends): nil when the value is another type.
  public var stringValue: JSString? { if case .string(let s) = self { s } else { nil } }
  public var arrayValue: [JSONValue]? { if case .array(let a) = self { a } else { nil } }
  public var objectValue: JSObject? { if case .object(let o) = self { o } else { nil } }
  public var numberValue: Double? { if case .number(let n) = self { n } else { nil } }
  public var boolValue: Bool? { if case .bool(let b) = self { b } else { nil } }
  public var isNull: Bool { if case .null = self { true } else { false } }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByNilLiteral,
  ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByIntegerLiteral
{
  public init(stringLiteral v: String) { self = .string(JSString(v)) }
  public init(booleanLiteral v: Bool) { self = .bool(v) }
  public init(nilLiteral: ()) { self = .null }
  public init(integerLiteral v: Int) { self = .number(Double(v)) }
  public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
  public init(dictionaryLiteral elements: (JSString, JSONValue)...) {
    var o = JSObject()
    for (k, v) in elements { o[k] = v }
    self = .object(o)
  }
}

/// An ordinary JS object's own enumerable properties, in ECMAScript OrdinaryOwnPropertyKeys order:
/// array-index keys ("0", "7", "42": canonical numerics < 2^32-1) first in ascending numeric
/// order, then string keys in insertion order. Re-setting a key keeps its original position; deleting a key
/// and setting it again appends it. This matters for run `options` and foreign notification fields:
/// `{"b":1,"2":true}` re-serializes as `{"2":true,"b":1}` in the reference.
///
/// Equality is "serializes identically": same keys in the same enumeration order with equal values.
public struct JSObject: Hashable, Sendable {
  /// Insertion order of the keys currently present (array-index ordering is applied by `keys`).
  private var insertionOrder: [JSString] = []
  private var table: [JSString: JSONValue] = [:]
  /// True once an array-index key was inserted, so `keys` can skip the sort for the common case.
  private var hasIndexKeys = false

  public init() {}

  /// Own data property get / `[[Set]]` (`CreateDataProperty` for JSON.parse) / `delete`.
  /// `nil` deletes (used by setLinkMeta's `{error: _drop, ...rest}`); a new key appends to the insertion
  /// order; an existing key keeps its position.
  public subscript(key: JSString) -> JSONValue? {
    get { table[key] }
    set {
      if let newValue {
        if table.updateValue(newValue, forKey: key) == nil {
          insertionOrder.append(key)
          if !hasIndexKeys && JSObject.arrayIndex(of: key) != nil { hasIndexKeys = true }
        }
      } else if table.removeValue(forKey: key) != nil {
        if let at = insertionOrder.lastIndex(of: key) { insertionOrder.remove(at: at) }
        if hasIndexKeys { hasIndexKeys = insertionOrder.contains { JSObject.arrayIndex(of: $0) != nil } }
      }
    }
  }

  /// Keys in JS enumeration order (what `Object.keys` / `Object.entries` / `JSON.stringify` visit).
  public var keys: [JSString] {
    guard hasIndexKeys else { return insertionOrder }
    var indexed: [(index: UInt32, key: JSString)] = []
    var named: [JSString] = []
    for key in insertionOrder {
      if let index = JSObject.arrayIndex(of: key) {
        indexed.append((index, key))
      } else {
        named.append(key)
      }
    }
    indexed.sort { $0.index < $1.index }
    return indexed.map(\.key) + named
  }

  /// `Object.entries(o)`.
  public var entries: [(key: JSString, value: JSONValue)] {
    keys.compactMap { key in table[key].map { (key, $0) } }
  }

  /// `Object.keys(o).length`.
  public var count: Int { table.count }

  /// ECMA-262 "array index": the canonical decimal form of an integer in 0 ... 2^32 - 2.
  static func arrayIndex(of key: JSString) -> UInt32? {
    let u = key.units
    guard !u.isEmpty, u.count <= 10 else { return nil }
    if u[0] == 0x30 { return u.count == 1 ? 0 : nil }
    var value: UInt64 = 0
    for unit in u {
      guard JSRegexClass.isDigit(unit) else { return nil }
      value = value * 10 + UInt64(unit - 0x30)
    }
    return value < 0xFFFF_FFFF ? UInt32(value) : nil
  }

  public static func == (lhs: JSObject, rhs: JSObject) -> Bool {
    guard lhs.table.count == rhs.table.count else { return false }
    let l = lhs.keys
    guard l == rhs.keys else { return false }
    return l.allSatisfy { lhs.table[$0] == rhs.table[$0] }
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(table.count)
    for key in keys {
      hasher.combine(key)
      hasher.combine(table[key])
    }
  }
}

/// The `TypeError` a JS operation throws. Its message is wire text (it becomes a tool error or a JSON-RPC
/// error message verbatim).
public struct JSTypeError: Error, Sendable, Equatable {
  public let message: JSString
  public init(_ message: JSString) { self.message = message }
  /// V8's text for `ToPrimitive` finding no usable `toString` / `valueOf`.
  public static let cannotConvertObjectToPrimitive = JSTypeError("Cannot convert object to primitive value")
}

/// `JSON.parse` failed (a V8 `SyntaxError`). `offset` is the UTF-16 index where the grammar broke (V8's message
/// text is not reproduced: the reference answers every failure with the fixed `Parse error`).
public struct JSONParseError: Error, Sendable {
  public let offset: Int
  /// Set when the text is valid JSON but nests deeper than `JSON.maxDepth` (divergence, see `JSON.maxDepth`).
  public let tooDeep: Bool

  public init(offset: Int, tooDeep: Bool = false) {
    self.offset = offset
    self.tooDeep = tooDeep
  }
}

/// The `JSON` namespace object: `JSON.parse` and `JSON.stringify`.
public enum JSON {
  /// Deepest array / object nesting `parse` accepts. V8's `JsonParser` is iterative and accepts millions of
  /// levels, but Swift releases, converts and serializes a nested value recursively: measured on a 512 KB worker
  /// thread (the size of a Swift concurrency thread), a debug build overflows the stack a little past 400 levels.
  /// An unbounded depth would let one request of `[[[[...` kill the server, so anything deeper than this fails
  /// like a syntax error and sets `JSONParseError.tooDeep`. No real tool argument nests past a handful.
  /// Registered as a divergence proposal (the oracle parses such input).
  public static let maxDepth = 128

  /// `JSON.parse(text)` (ECMA-262 25.5.1 with V8's `JsonParser`): RFC 8259 grammar exactly as V8 accepts it
  /// (whitespace = TAB/LF/CR/SP only, so a BOM is a SyntaxError), numbers -> Double (correctly rounded),
  /// duplicate keys -> last value wins at the first key's position (`CreateDataProperty`), `__proto__` is an
  /// ordinary key, `\uD83D` escapes and raw lone surrogates are kept as lone surrogates.
  public static func parse(_ text: JSString) throws(JSONParseError) -> JSONValue {
    var parser = JSONParser(text.units)
    return try parser.parseDocument()
  }

  /// `JSON.stringify(value, null, space)` (ECMA-262 25.5.2, well-formed JSON.stringify of ES2019): `indent` 0
  /// is compact; `indent` n (clamped to 0...10) puts each member on its own line with n spaces per level
  /// (`"key": value`), empty `[]` / `{}`, no trailing newline.
  /// Escapes (QuoteJSONString): `"` `\\` `\b \f \n \r \t`, other C0 as `\u00xx` (lowercase hex), lone surrogates as
  /// `\udxxx`; `/`, non-ASCII, U+007F, U+2028, U+2029 are emitted raw. Numbers via Number::toString;
  /// non-finite numbers -> `null` (`-0` -> `0`). Object members in `JSObject.keys` order.
  public static func stringify(_ value: JSONValue, indent: Int = 0) -> JSString {
    var writer = JSONWriter(gap: [UInt16](repeating: 0x20, count: min(max(indent, 0), 10)))
    writer.write(value, level: 0)
    return JSString(units: writer.out)
  }
}

private struct JSONWriter {
  let gap: [UInt16]
  var out: [UInt16] = []

  init(gap: [UInt16]) { self.gap = gap }

  private mutating func newline(_ level: Int) {
    guard !gap.isEmpty else { return }
    out.append(0x0A)
    for _ in 0..<level { out.append(contentsOf: gap) }
  }

  mutating func write(_ value: JSONValue, level: Int) {
    switch value {
    case .null: out.append(contentsOf: "null".utf16)
    case .bool(let b): out.append(contentsOf: (b ? "true" : "false").utf16)
    case .number(let n):
      if n.isFinite { out.append(contentsOf: JSNumber.toString(n).units) } else { out.append(contentsOf: "null".utf16) }
    case .string(let s): quote(s)
    case .array(let items):
      if items.isEmpty {
        out.append(0x5B)
        out.append(0x5D)
        return
      }
      out.append(0x5B)
      for (index, item) in items.enumerated() {
        if index > 0 { out.append(0x2C) }
        newline(level + 1)
        write(item, level: level + 1)
      }
      newline(level)
      out.append(0x5D)
    case .object(let o):
      let entries = o.entries
      if entries.isEmpty {
        out.append(0x7B)
        out.append(0x7D)
        return
      }
      out.append(0x7B)
      for (index, entry) in entries.enumerated() {
        if index > 0 { out.append(0x2C) }
        newline(level + 1)
        quote(entry.key)
        out.append(0x3A)
        if !gap.isEmpty { out.append(0x20) }
        write(entry.value, level: level + 1)
      }
      newline(level)
      out.append(0x7D)
    }
  }

  private static let hex = Array("0123456789abcdef".utf16)

  private mutating func escape(_ unit: UInt16) {
    out.append(0x5C)
    out.append(0x75)
    for shift in stride(from: 12, through: 0, by: -4) { out.append(JSONWriter.hex[Int((unit >> UInt16(shift)) & 0xF)]) }
  }

  /// QuoteJSONString (ECMA-262 25.5.2.3).
  private mutating func quote(_ s: JSString) {
    out.append(0x22)
    let u = s.units
    var index = 0
    while index < u.count {
      let unit = u[index]
      index += 1
      switch unit {
      case 0x22:
        out.append(0x5C)
        out.append(0x22)
      case 0x5C:
        out.append(0x5C)
        out.append(0x5C)
      case 0x08:
        out.append(0x5C)
        out.append(0x62)
      case 0x0C:
        out.append(0x5C)
        out.append(0x66)
      case 0x0A:
        out.append(0x5C)
        out.append(0x6E)
      case 0x0D:
        out.append(0x5C)
        out.append(0x72)
      case 0x09:
        out.append(0x5C)
        out.append(0x74)
      case 0..<0x20: escape(unit)
      case 0xD800...0xDBFF:
        if index < u.count, u[index] >= 0xDC00, u[index] <= 0xDFFF {
          out.append(unit)
          out.append(u[index])
          index += 1
        } else {
          escape(unit)
        }
      case 0xDC00...0xDFFF: escape(unit)
      default: out.append(unit)
      }
    }
    out.append(0x22)
  }
}

/// An iterative (explicit stack) JSON text parser over UTF-16 units.
private struct JSONParser {
  private let text: [UInt16]
  private var position = 0

  private struct Frame {
    var isObject: Bool
    var items: [JSONValue] = []
    var object = JSObject()
    var pendingKey = JSString(units: [])
  }

  init(_ text: [UInt16]) { self.text = text }

  private func failure(_ at: Int? = nil, tooDeep: Bool = false) -> JSONParseError {
    JSONParseError(offset: at ?? position, tooDeep: tooDeep)
  }

  private mutating func skipWhitespace() {
    while position < text.count {
      switch text[position] {
      case 0x20, 0x09, 0x0A, 0x0D: position += 1
      default: return
      }
    }
  }

  mutating func parseDocument() throws(JSONParseError) -> JSONValue {
    var frames: [Frame] = []
    var completed: JSONValue
    parse: while true {
      // A value starts here.
      skipWhitespace()
      guard position < text.count else { throw failure() }
      switch text[position] {
      case 0x5B:  // [
        guard frames.count < JSON.maxDepth else { throw failure(tooDeep: true) }
        position += 1
        skipWhitespace()
        if position < text.count, text[position] == 0x5D {
          position += 1
          completed = .array([])
        } else {
          frames.append(Frame(isObject: false))
          continue parse
        }
      case 0x7B:  // {
        guard frames.count < JSON.maxDepth else { throw failure(tooDeep: true) }
        position += 1
        skipWhitespace()
        if position < text.count, text[position] == 0x7D {
          position += 1
          completed = .object(JSObject())
        } else {
          var frame = Frame(isObject: true)
          frame.pendingKey = try parseMemberKey()
          frames.append(frame)
          continue parse
        }
      case 0x22: completed = .string(try parseString())
      case 0x2D, 0x30...0x39: completed = .number(try parseNumber())
      case 0x74:
        try expectLiteral("true")
        completed = .bool(true)
      case 0x66:
        try expectLiteral("false")
        completed = .bool(false)
      case 0x6E:
        try expectLiteral("null")
        completed = .null
      default: throw failure()
      }
      // A value is complete: attach it, closing containers as long as they end here.
      while true {
        guard frames.count > 0 else {
          skipWhitespace()
          guard position == text.count else { throw failure() }
          return completed
        }
        let top = frames.count - 1
        skipWhitespace()
        guard position < text.count else { throw failure() }
        let unit = text[position]
        if frames[top].isObject {
          let key = frames[top].pendingKey
          frames[top].object[key] = completed
          if unit == 0x2C {
            position += 1
            skipWhitespace()
            frames[top].pendingKey = try parseMemberKey()
            continue parse
          }
          guard unit == 0x7D else { throw failure() }
          position += 1
          completed = .object(frames[top].object)
        } else {
          frames[top].items.append(completed)
          if unit == 0x2C {
            position += 1
            continue parse
          }
          guard unit == 0x5D else { throw failure() }
          position += 1
          completed = .array(frames[top].items)
        }
        frames.removeLast()
      }
    }
  }

  /// `"key" :` of an object member; leaves `position` at the start of the member's value.
  private mutating func parseMemberKey() throws(JSONParseError) -> JSString {
    skipWhitespace()
    guard position < text.count, text[position] == 0x22 else { throw failure() }
    let key = try parseString()
    skipWhitespace()
    guard position < text.count, text[position] == 0x3A else { throw failure() }
    position += 1
    return key
  }

  private mutating func expectLiteral(_ word: StaticString) throws(JSONParseError) {
    let expected = Array(String(describing: word).utf16)
    guard position + expected.count <= text.count, text[position..<position + expected.count].elementsEqual(expected)
    else {
      throw failure()
    }
    position += expected.count
  }

  private static func hexValue(_ unit: UInt16) -> UInt16? {
    switch unit {
    case 0x30...0x39: unit - 0x30
    case 0x41...0x46: unit - 0x41 + 10
    case 0x61...0x66: unit - 0x61 + 10
    default: nil
    }
  }

  /// A JSON string literal; `position` is at the opening quote.
  private mutating func parseString() throws(JSONParseError) -> JSString {
    position += 1
    var out: [UInt16] = []
    while true {
      guard position < text.count else { throw failure() }
      let unit = text[position]
      switch unit {
      case 0x22:
        position += 1
        return JSString(units: out)
      case 0x5C:
        position += 1
        guard position < text.count else { throw failure() }
        let escape = text[position]
        switch escape {
        case 0x22, 0x5C, 0x2F: out.append(escape)
        case 0x62: out.append(0x08)
        case 0x66: out.append(0x0C)
        case 0x6E: out.append(0x0A)
        case 0x72: out.append(0x0D)
        case 0x74: out.append(0x09)
        case 0x75:
          guard position + 4 < text.count else { throw failure(text.count) }
          var value: UInt16 = 0
          for k in 1...4 {
            guard let digit = JSONParser.hexValue(text[position + k]) else { throw failure(position + k) }
            value = value << 4 | digit
          }
          out.append(value)
          position += 4
        default: throw failure()
        }
        position += 1
      case 0..<0x20: throw failure()
      default:
        out.append(unit)
        position += 1
      }
    }
  }

  /// `-? (0 | [1-9][0-9]*) (. [0-9]+)? ([eE] [+-]? [0-9]+)?`
  private mutating func parseNumber() throws(JSONParseError) -> Double {
    var negative = false
    if text[position] == 0x2D {
      negative = true
      position += 1
    }
    var integer: [UInt8] = []
    var fraction: [UInt8] = []
    var exponent = 0
    guard position < text.count, JSRegexClass.isDigit(text[position]) else { throw failure() }
    if text[position] == 0x30 {
      integer.append(0x30)
      position += 1
    } else {
      while position < text.count, JSRegexClass.isDigit(text[position]) {
        integer.append(UInt8(text[position]))
        position += 1
      }
    }
    var simple = true
    if position < text.count, text[position] == 0x2E {
      simple = false
      position += 1
      guard position < text.count, JSRegexClass.isDigit(text[position]) else { throw failure() }
      while position < text.count, JSRegexClass.isDigit(text[position]) {
        fraction.append(UInt8(text[position]))
        position += 1
      }
    }
    if position < text.count, text[position] == 0x65 || text[position] == 0x45 {
      simple = false
      position += 1
      var exponentNegative = false
      if position < text.count, text[position] == 0x2B || text[position] == 0x2D {
        exponentNegative = text[position] == 0x2D
        position += 1
      }
      guard position < text.count, JSRegexClass.isDigit(text[position]) else { throw failure() }
      while position < text.count, JSRegexClass.isDigit(text[position]) {
        exponent = min(exponent * 10 + Int(text[position]) - 0x30, 1_000_000_000)
        position += 1
      }
      if exponentNegative { exponent = -exponent }
    }
    if simple && integer.count <= 15 {
      var value = 0.0
      for digit in integer { value = value * 10 + Double(digit - 0x30) }  // exact below 2^53
      return negative ? -value : value
    }
    return JSNumber.correctlyRounded(negative: negative, integer: integer, fraction: fraction, exponent: exponent)
  }
}
