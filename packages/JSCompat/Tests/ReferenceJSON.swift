// The ORIGINAL (pre-optimization) JSON.parse / JSON.stringify and JSObject, kept as a differential oracle:
// `JSONDifferentialTests` fuzzes the optimized implementations against these, so "byte-identical output, identical
// semantics" is a standing test and not a one-time claim. Deliberately slow and simple: do not "improve" it.

@testable import JSCompat

/// A JSON value over the reference object model.
indirect enum RefJSON: Equatable {
  case null
  case bool(Bool)
  case number(Double)
  case string([UInt16])
  case array([RefJSON])
  case object(RefObject)

  /// Numbers compare by bit pattern: NaN equals NaN and `-0` differs from `0`, so a lost sign or payload fails.
  static func == (lhs: RefJSON, rhs: RefJSON) -> Bool {
    switch (lhs, rhs) {
    case (.null, .null): true
    case (.bool(let a), .bool(let b)): a == b
    case (.number(let a), .number(let b)): a.bitPattern == b.bitPattern
    case (.string(let a), .string(let b)): a == b
    case (.array(let a), .array(let b)): a == b
    case (.object(let a), .object(let b)): a == b
    default: false
    }
  }
}

/// The original `JSObject`: insertion order + table, array-index keys first on enumeration.
struct RefObject: Equatable {
  private var insertionOrder: [[UInt16]] = []
  private var table: [[UInt16]: RefJSON] = [:]
  private var hasIndexKeys = false

  subscript(key: [UInt16]) -> RefJSON? {
    get { table[key] }
    set {
      if let newValue {
        if table.updateValue(newValue, forKey: key) == nil {
          insertionOrder.append(key)
          if !hasIndexKeys && RefObject.arrayIndex(of: key) != nil { hasIndexKeys = true }
        }
      } else if table.removeValue(forKey: key) != nil {
        if let at = insertionOrder.lastIndex(of: key) { insertionOrder.remove(at: at) }
        if hasIndexKeys { hasIndexKeys = insertionOrder.contains { RefObject.arrayIndex(of: $0) != nil } }
      }
    }
  }

  var keys: [[UInt16]] {
    guard hasIndexKeys else { return insertionOrder }
    var indexed: [(index: UInt32, key: [UInt16])] = []
    var named: [[UInt16]] = []
    for key in insertionOrder {
      if let index = RefObject.arrayIndex(of: key) {
        indexed.append((index, key))
      } else {
        named.append(key)
      }
    }
    indexed.sort { $0.index < $1.index }
    return indexed.map(\.key) + named
  }

  var entries: [(key: [UInt16], value: RefJSON)] { keys.compactMap { key in table[key].map { (key, $0) } } }

  static func arrayIndex(of u: [UInt16]) -> UInt32? {
    guard !u.isEmpty, u.count <= 10 else { return nil }
    if u[0] == 0x30 { return u.count == 1 ? 0 : nil }
    var value: UInt64 = 0
    for unit in u {
      guard JSRegexClass.isDigit(unit) else { return nil }
      value = value * 10 + UInt64(unit - 0x30)
    }
    return value < 0xFFFF_FFFF ? UInt32(value) : nil
  }

  static func == (lhs: RefObject, rhs: RefObject) -> Bool {
    guard lhs.table.count == rhs.table.count else { return false }
    let l = lhs.keys
    guard l == rhs.keys else { return false }
    return l.allSatisfy { lhs.table[$0] == rhs.table[$0] }
  }
}

enum RefJSONText {
  static let maxDepth = 128

  static func parse(_ text: [UInt16]) throws(JSONParseError) -> RefJSON {
    var parser = RefParser(text)
    return try parser.parseDocument()
  }

  static func stringify(_ value: RefJSON, indent: Int = 0) -> [UInt16] {
    var writer = RefWriter(gap: [UInt16](repeating: 0x20, count: min(max(indent, 0), 10)))
    writer.write(value, level: 0)
    return writer.out
  }
}

private struct RefWriter {
  let gap: [UInt16]
  var out: [UInt16] = []

  init(gap: [UInt16]) { self.gap = gap }

  private mutating func newline(_ level: Int) {
    guard !gap.isEmpty else { return }
    out.append(0x0A)
    for _ in 0..<level { out.append(contentsOf: gap) }
  }

  mutating func write(_ value: RefJSON, level: Int) {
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
    for shift in stride(from: 12, through: 0, by: -4) { out.append(RefWriter.hex[Int((unit >> UInt16(shift)) & 0xF)]) }
  }

  private mutating func quote(_ u: [UInt16]) {
    out.append(0x22)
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

private struct RefParser {
  private let text: [UInt16]
  private var position = 0

  private struct Frame {
    var isObject: Bool
    var items: [RefJSON] = []
    var object = RefObject()
    var pendingKey: [UInt16] = []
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

  mutating func parseDocument() throws(JSONParseError) -> RefJSON {
    var frames: [Frame] = []
    var completed: RefJSON
    parse: while true {
      skipWhitespace()
      guard position < text.count else { throw failure() }
      switch text[position] {
      case 0x5B:
        guard frames.count < RefJSONText.maxDepth else { throw failure(tooDeep: true) }
        position += 1
        skipWhitespace()
        if position < text.count, text[position] == 0x5D {
          position += 1
          completed = .array([])
        } else {
          frames.append(Frame(isObject: false))
          continue parse
        }
      case 0x7B:
        guard frames.count < RefJSONText.maxDepth else { throw failure(tooDeep: true) }
        position += 1
        skipWhitespace()
        if position < text.count, text[position] == 0x7D {
          position += 1
          completed = .object(RefObject())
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

  private mutating func parseMemberKey() throws(JSONParseError) -> [UInt16] {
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

  private mutating func parseString() throws(JSONParseError) -> [UInt16] {
    position += 1
    var out: [UInt16] = []
    while true {
      guard position < text.count else { throw failure() }
      let unit = text[position]
      switch unit {
      case 0x22:
        position += 1
        return out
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
            guard let digit = RefParser.hexValue(text[position + k]) else { throw failure(position + k) }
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
      for digit in integer { value = value * 10 + Double(digit - 0x30) }
      return negative ? -value : value
    }
    return JSNumber.correctlyRounded(negative: negative, integer: integer, fraction: fraction, exponent: exponent)
  }
}
