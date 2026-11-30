// A small TOML reader and table editor for ONE job: find `[mcp_servers.taskboard]` in Codex's `~/.codex/config.toml`,
// swap just that table for a new one (the real `codex mcp add|remove` would re-serialize the whole file), and prove
// that every OTHER byte is identical afterwards (MIGRATION.md Phase 3; the editing half is at the end of this file).
//
// Three layers, on purpose:
//   - `segments(of:)` cuts the file into header-delimited slices of the ORIGINAL bytes. It understands strings
//     (basic, literal, multi-line), comments and bracket nesting only far enough to know which `[` starts a table
//     header, and it never fails: a table it cannot make sense of is still a byte slice that is compared as is.
//   - `entry(of:)` parses the taskboard table (and `[mcp_servers.taskboard.env]`) with a real value parser
//     (strings, arrays, inline tables, scalars, comments). Only this table can make `status` fail.
//   - `planRegistration` / `planRestore` splice a new taskboard table in, or the recorded original bytes back, keeping
//     every other slice untouched.
//
// Not a general TOML implementation: no dates, no key validation, no duplicate-key errors.

internal import Foundation
internal import JSCompat

/// One table of a TOML file as the exact bytes it occupies: its header line through the byte before the next
/// header. `path` is empty for the preamble (everything before the first header).
struct TOMLSegment: Sendable, Equatable {
  let path: [String]
  let isArrayTable: Bool
  let bytes: [UInt8]

  /// The bytes without trailing blank space: blank lines between tables carry no meaning, and removing a table
  /// can leave one behind on its neighbour.
  var trimmedBytes: [UInt8] {
    var end = bytes.count
    while end > 0, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[end - 1]) { end -= 1 }
    return Array(bytes[..<end])
  }

  var name: String {
    path.isEmpty
      ? "(top level)" : (isArrayTable ? "[[\(path.joined(separator: "."))]]" : "[\(path.joined(separator: "."))]")
  }
}

struct TOMLError: Error, Sendable {
  let message: String
}

private indirect enum TOMLValue {
  case string(String)
  case scalar(String)
  case array([TOMLValue])
  case table([(path: [String], value: TOMLValue)])

  var json: JSONValue {
    switch self {
    case .string(let s): return .text(s)
    case .scalar(let raw):
      if raw == "true" { return .bool(true) }
      if raw == "false" { return .bool(false) }
      if let number = Double(raw.replacingOccurrences(of: "_", with: "")) { return .number(number) }
      return .text(raw)
    case .array(let items): return .array(items.map(\.json))
    case .table(let entries): return TOMLLite.object(from: entries.map { ($0.path, $0.value.json) })
    }
  }
}

enum TOMLLite {
  static let taskboardPath = ["mcp_servers", "taskboard"]

  // MARK: segments

  static func segments(of bytes: [UInt8]) -> [TOMLSegment] {
    var result: [TOMLSegment] = []
    var segmentStart = 0
    var path: [String] = []
    var isArray = false
    // `arrays` counts `[` that belong to a value and are still open (a multi-line array keeps the scan out of header
    // detection); `braces` counts `{` and never survives a line break. A `[` or `{` before any `=` on its line is
    // not part of a value (a mangled header such as `[broken`), so it opens nothing and cannot swallow the tables
    // that follow it. An unterminated array in a value is the one thing that still hides later tables: not valid
    // TOML, and Codex itself would refuse the file.
    var arrays = 0
    var braces = 0
    var inValue = false
    var atLineStart = true
    var i = 0
    let n = bytes.count

    func close(at end: Int) {
      if path.isEmpty && end == segmentStart { return }
      result.append(TOMLSegment(path: path, isArrayTable: isArray, bytes: Array(bytes[segmentStart..<end])))
    }

    while i < n {
      if atLineStart && arrays == 0 {
        var j = i
        while j < n, bytes[j] == 0x20 || bytes[j] == 0x09 { j += 1 }
        if j < n, bytes[j] == 0x5B, let header = parseHeader(bytes, at: j) {
          close(at: i)
          segmentStart = i
          path = header.path
          isArray = header.isArray
          i = header.end
        } else {
          i = j
        }
        atLineStart = false
        continue
      }
      let b = bytes[i]
      if b != 0x0A && b != 0x20 && b != 0x09 && b != 0x0D { atLineStart = false }
      switch b {
      case 0x0A:
        atLineStart = true
        braces = 0
        if arrays == 0 { inValue = false }
        i += 1
      case 0x23:
        while i < n && bytes[i] != 0x0A { i += 1 }
      case 0x22, 0x27:
        i = skipString(bytes, at: i)
      case 0x3D:
        inValue = true
        i += 1
      case 0x5B:
        if inValue { arrays += 1 }
        i += 1
      case 0x7B:
        if inValue { braces += 1 }
        i += 1
      case 0x5D:
        arrays = max(0, arrays - 1)
        i += 1
      case 0x7D:
        braces = max(0, braces - 1)
        i += 1
      default:
        i += 1
      }
    }
    close(at: n)
    return result
  }

  /// Index just past the string literal that starts at `start` (`"`, `'`, `"""` or `'''`).
  private static func skipString(_ bytes: [UInt8], at start: Int) -> Int {
    let quote = bytes[start]
    let n = bytes.count
    var i = start
    if i + 2 < n, bytes[i + 1] == quote, bytes[i + 2] == quote {
      i += 3
      while i < n {
        if quote == 0x22 && bytes[i] == 0x5C {
          i += 2
          continue
        }
        if bytes[i] == quote, i + 2 < n, bytes[i + 1] == quote, bytes[i + 2] == quote {
          return i + 3
        }
        i += 1
      }
      return n
    }
    i += 1
    while i < n, bytes[i] != quote, bytes[i] != 0x0A {
      if quote == 0x22 && bytes[i] == 0x5C { i += 1 }
      i += 1
    }
    return i < n && bytes[i] == quote ? i + 1 : min(i, n)
  }

  private static func parseHeader(_ b: [UInt8], at start: Int) -> (path: [String], isArray: Bool, end: Int)? {
    let n = b.count
    var i = start + 1
    var isArray = false
    if i < n, b[i] == 0x5B {
      isArray = true
      i += 1
    }
    var path: [String] = []
    while true {
      while i < n, b[i] == 0x20 || b[i] == 0x09 { i += 1 }
      guard i < n, let key = parseKey(b, at: &i) else { return nil }
      path.append(key)
      while i < n, b[i] == 0x20 || b[i] == 0x09 { i += 1 }
      guard i < n else { return nil }
      if b[i] == 0x2E {
        i += 1
        continue
      }
      guard b[i] == 0x5D else { return nil }
      i += 1
      if isArray {
        guard i < n, b[i] == 0x5D else { return nil }
        i += 1
      }
      return (path, isArray, i)
    }
  }

  /// A bare, basic-quoted or literal-quoted key at `i` (advanced past it).
  private static func parseKey(_ b: [UInt8], at i: inout Int) -> String? {
    let n = b.count
    guard i < n else { return nil }
    if b[i] == 0x22 {
      var out: [UInt8] = []
      i += 1
      while i < n, b[i] != 0x22, b[i] != 0x0A {
        if b[i] == 0x5C, i + 1 < n {
          i += 1
          switch b[i] {
          case 0x6E: out.append(0x0A)
          case 0x74: out.append(0x09)
          default: out.append(b[i])
          }
        } else {
          out.append(b[i])
        }
        i += 1
      }
      guard i < n, b[i] == 0x22 else { return nil }
      i += 1
      return String(decoding: out, as: UTF8.self)
    }
    if b[i] == 0x27 {
      let from = i + 1
      var end = from
      while end < n, b[end] != 0x27, b[end] != 0x0A { end += 1 }
      guard end < n, b[end] == 0x27 else { return nil }
      i = end + 1
      return String(decoding: b[from..<end], as: UTF8.self)
    }
    let from = i
    while i < n, isBare(b[i]) { i += 1 }
    return i > from ? String(decoding: b[from..<i], as: UTF8.self) : nil
  }

  private static func isBare(_ c: UInt8) -> Bool {
    (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F || c == 0x2D
  }

  // MARK: the taskboard entry

  static func isTaskboard(_ segment: TOMLSegment) -> Bool {
    !segment.isArrayTable && segment.path.count >= 2 && Array(segment.path.prefix(2)) == taskboardPath
  }

  /// Every table that is NOT `[mcp_servers.taskboard]` or one of its sub-tables, in file order.
  static func otherSegments(_ segments: [TOMLSegment]) -> [TOMLSegment] {
    segments.filter { !isTaskboard($0) }
  }

  /// The taskboard server entry as a JSON object (`command`, `args`, `env`, plus any other key as written);
  /// nil when the file has no `[mcp_servers.taskboard]` table.
  static func entry(of segments: [TOMLSegment]) throws(TOMLError) -> JSONValue? {
    guard let main = segments.first(where: { isTaskboard($0) && $0.path.count == 2 }) else { return nil }
    var entries = try parseBody(main)
    for sub in segments where isTaskboard(sub) && sub.path.count > 2 {
      let nested = try parseBody(sub)
      let prefix = Array(sub.path.dropFirst(2))
      for item in nested { entries.append((prefix + item.path, item.value)) }
    }
    return object(from: entries.map { ($0.path, $0.value.json) })
  }

  static func object(from entries: [(path: [String], value: JSONValue)]) -> JSONValue {
    var root = JSObject()
    for (path, value) in entries { insert(&root, path: path[...], value: value) }
    return .object(root)
  }

  private static func insert(_ object: inout JSObject, path: ArraySlice<String>, value: JSONValue) {
    guard let first = path.first else { return }
    let key = JSString(first)
    if path.count == 1 {
      object[key] = value
      return
    }
    var child = object[key]?.objectValue ?? JSObject()
    insert(&child, path: path.dropFirst(), value: value)
    object[key] = .object(child)
  }

  /// Differences between two sets of tables (the taskboard table excluded by the caller), compared byte for byte
  /// apart from trailing blank lines. Names the table.
  static func differences(before: [TOMLSegment], after: [TOMLSegment]) -> [String] {
    func keyed(_ segments: [TOMLSegment]) -> [(key: String, segment: TOMLSegment)] {
      var seen: [String: Int] = [:]
      return segments.map { segment in
        let base = segment.name
        let index = seen[base, default: 0]
        seen[base] = index + 1
        return (index == 0 ? base : "\(base)#\(index + 1)", segment)
      }
    }
    let was = keyed(before), now = keyed(after)
    var out: [String] = []
    let wasByKey = Dictionary(was.map { ($0.key, $0.segment) }, uniquingKeysWith: { a, _ in a })
    let nowByKey = Dictionary(now.map { ($0.key, $0.segment) }, uniquingKeysWith: { a, _ in a })
    for (key, segment) in was {
      guard let other = nowByKey[key] else {
        out.append("\(key) disappeared")
        continue
      }
      if other.trimmedBytes != segment.trimmedBytes { out.append("\(key) changed") }
    }
    for (key, _) in now where wasByKey[key] == nil { out.append("\(key) appeared") }
    return out
  }

  // MARK: value parser

  private static func parseBody(_ segment: TOMLSegment) throws(TOMLError) -> [(path: [String], value: TOMLValue)] {
    var parser = ValueParser(bytes: segment.bytes)
    parser.skipHeaderLine()
    return try parser.parseKeyValues(until: nil)
  }

  private struct ValueParser {
    let bytes: [UInt8]
    var i = 0

    init(bytes: [UInt8]) { self.bytes = bytes }

    var atEnd: Bool { i >= bytes.count }

    mutating func skipHeaderLine() {
      while i < bytes.count, bytes[i] != 0x0A { i += 1 }
    }

    mutating func skipBlanks() {
      while i < bytes.count, bytes[i] == 0x20 || bytes[i] == 0x09 { i += 1 }
    }

    mutating func skipTrivia() {
      while i < bytes.count {
        let c = bytes[i]
        if c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D {
          i += 1
        } else if c == 0x23 {
          while i < bytes.count, bytes[i] != 0x0A { i += 1 }
        } else {
          return
        }
      }
    }

    /// `key = value` pairs until the end (`until == nil`) or the closing byte of an inline table.
    mutating func parseKeyValues(until closing: UInt8?) throws(TOMLError) -> [(path: [String], value: TOMLValue)] {
      var out: [(path: [String], value: TOMLValue)] = []
      while true {
        skipTrivia()
        guard !atEnd else {
          if closing == nil { return out }
          throw TOMLError(message: "unterminated inline table")
        }
        if let closing, bytes[i] == closing {
          i += 1
          return out
        }
        var path: [String] = []
        while true {
          skipBlanks()
          guard let key = TOMLLite.parseKey(bytes, at: &i) else {
            throw TOMLError(message: "expected a key at byte \(i)")
          }
          path.append(key)
          skipBlanks()
          if !atEnd, bytes[i] == 0x2E {
            i += 1
            continue
          }
          break
        }
        guard !atEnd, bytes[i] == 0x3D else {
          throw TOMLError(message: "expected `=` after \(path.joined(separator: "."))")
        }
        i += 1
        skipBlanks()
        let value = try parseValue()
        out.append((path, value))
        skipBlanks()
        if closing != nil {
          skipTrivia()
          if !atEnd, bytes[i] == 0x2C { i += 1 }
        } else if !atEnd, bytes[i] == 0x23 {
          while i < bytes.count, bytes[i] != 0x0A { i += 1 }
        } else if !atEnd, bytes[i] != 0x0A, bytes[i] != 0x0D {
          throw TOMLError(message: "unexpected text after the value of \(path.joined(separator: ".")) at byte \(i)")
        }
      }
    }

    mutating func parseValue() throws(TOMLError) -> TOMLValue {
      guard !atEnd else { throw TOMLError(message: "missing value") }
      switch bytes[i] {
      case 0x22: return .string(try parseBasicString())
      case 0x27: return .string(try parseLiteralString())
      case 0x5B:
        i += 1
        var items: [TOMLValue] = []
        while true {
          skipTrivia()
          guard !atEnd else { throw TOMLError(message: "unterminated array") }
          if bytes[i] == 0x5D {
            i += 1
            return .array(items)
          }
          items.append(try parseValue())
          skipTrivia()
          if !atEnd, bytes[i] == 0x2C { i += 1 }
        }
      case 0x7B:
        i += 1
        return .table(try parseKeyValues(until: 0x7D))
      default:
        let from = i
        while i < bytes.count, ![0x2C, 0x5D, 0x7D, 0x23, 0x0A, 0x0D, 0x20, 0x09].contains(bytes[i]) { i += 1 }
        guard i > from else { throw TOMLError(message: "unexpected byte \(bytes[i]) at \(i)") }
        return .scalar(String(decoding: bytes[from..<i], as: UTF8.self))
      }
    }

    mutating func parseLiteralString() throws(TOMLError) -> String {
      if i + 2 < bytes.count, bytes[i + 1] == 0x27, bytes[i + 2] == 0x27 {
        i += 3
        if i < bytes.count, bytes[i] == 0x0A { i += 1 }
        let from = i
        while i + 2 < bytes.count {
          if bytes[i] == 0x27, bytes[i + 1] == 0x27, bytes[i + 2] == 0x27 {
            let text = String(decoding: bytes[from..<i], as: UTF8.self)
            i += 3
            return text
          }
          i += 1
        }
        throw TOMLError(message: "unterminated multi-line literal string")
      }
      i += 1
      let from = i
      while i < bytes.count, bytes[i] != 0x27, bytes[i] != 0x0A { i += 1 }
      guard i < bytes.count, bytes[i] == 0x27 else { throw TOMLError(message: "unterminated literal string") }
      let text = String(decoding: bytes[from..<i], as: UTF8.self)
      i += 1
      return text
    }

    mutating func parseBasicString() throws(TOMLError) -> String {
      let multiline = i + 2 < bytes.count && bytes[i + 1] == 0x22 && bytes[i + 2] == 0x22
      i += multiline ? 3 : 1
      if multiline, i < bytes.count, bytes[i] == 0x0A { i += 1 }
      var out: [UInt8] = []
      while i < bytes.count {
        let c = bytes[i]
        if c == 0x22 {
          if !multiline {
            i += 1
            return String(decoding: out, as: UTF8.self)
          }
          if i + 2 < bytes.count, bytes[i + 1] == 0x22, bytes[i + 2] == 0x22 {
            i += 3
            return String(decoding: out, as: UTF8.self)
          }
        }
        if c == 0x0A, !multiline { throw TOMLError(message: "unterminated string") }
        if c == 0x5C {
          i += 1
          guard i < bytes.count else { break }
          switch bytes[i] {
          case 0x6E: out.append(0x0A)
          case 0x74: out.append(0x09)
          case 0x72: out.append(0x0D)
          case 0x62: out.append(0x08)
          case 0x66: out.append(0x0C)
          case 0x75, 0x55:
            let length = bytes[i] == 0x75 ? 4 : 8
            let from = i + 1
            guard from + length <= bytes.count,
              let code = UInt32(String(decoding: bytes[from..<(from + length)], as: UTF8.self), radix: 16),
              let scalar = Unicode.Scalar(code)
            else { throw TOMLError(message: "bad unicode escape") }
            out.append(contentsOf: Array(String(Character(scalar)).utf8))
            i += length
          case 0x0A, 0x20, 0x09:
            // line-ending backslash: trim the whitespace and newlines that follow
            while i < bytes.count, [0x0A, 0x0D, 0x20, 0x09].contains(bytes[i]) { i += 1 }
            continue
          default: out.append(bytes[i])
          }
          i += 1
          continue
        }
        out.append(c)
        i += 1
      }
      throw TOMLError(message: "unterminated string")
    }
  }
}

// MARK: - editing `[mcp_servers.taskboard]` in place
//
// The real `codex mcp add|remove` re-serializes the WHOLE config.toml (probed against codex 0.172.0: comments dropped,
// inline tables turned into sub-tables, `30` written back as `30.0`, unknown keys lost), so gnome-mcp never calls it.
// It cuts the file into its tables (`segments`, which are exact byte slices of the original), swaps only the taskboard
// table(s) and writes the other slices back as they were. The same pieces are recorded so `unregister --restore` can
// put the original bytes back.

extension TOMLLite {
  /// The text of one taskboard table (`[mcp_servers.taskboard]` or a sub-table) as the file spells it, and the number
  /// of other tables that precede it (`anchor`): where it goes back.
  struct Piece: Equatable, Sendable {
    var anchor: Int
    var text: String
  }

  /// What registering changes: the new bytes, and what is needed to undo it.
  struct Plan {
    let bytes: [UInt8]
    let original: [Piece]
    /// Blank-line separator added before an appended table (the file had no taskboard table).
    let separator: String
  }

  static func taskboardPieces(of segments: [TOMLSegment]) -> [Piece] {
    var pieces: [Piece] = []
    var others = 0
    for segment in segments {
      if isTaskboard(segment) {
        pieces.append(Piece(anchor: others, text: String(decoding: segment.bytes, as: UTF8.self)))
      } else {
        others += 1
      }
    }
    return pieces
  }

  /// The file with its taskboard tables replaced by `pieces`, each placed after as many other tables as its anchor
  /// says; every other table keeps every byte. `separator` is written before pieces that land at the very end.
  static func splice(_ segments: [TOMLSegment], pieces: [Piece], separator: String = "") -> [UInt8] {
    var out: [UInt8] = []
    var pending = pieces.sorted { $0.anchor < $1.anchor }[...]
    var seen = 0
    for segment in segments where !isTaskboard(segment) {
      while let piece = pending.first, piece.anchor <= seen {
        out += Array(piece.text.utf8)
        pending.removeFirst()
      }
      out += segment.bytes
      seen += 1
    }
    if !pending.isEmpty {
      out += Array(separator.utf8)
      for piece in pending { out += Array(piece.text.utf8) }
    }
    return out
  }

  /// `bytes` with the taskboard table replaced by `entry`, or the table appended at the end after a blank line.
  /// The blank lines that followed a replaced table stay with the new one, so the file keeps its rhythm.
  static func planRegistration(of bytes: [UInt8], entry: ServerEntry) -> Plan {
    let all = segments(of: bytes)
    let original = taskboardPieces(of: all)
    var table = render(entry)
    var anchor = all.filter { !isTaskboard($0) }.count
    var separator = ""
    if let first = original.first {
      anchor = first.anchor
      let text = Array(first.text.utf8)
      var end = text.count
      while end > 0, [0x20, 0x09, 0x0A, 0x0D].contains(text[end - 1]) { end -= 1 }
      table = String(table.dropLast()) + String(decoding: text[end...], as: UTF8.self)
    } else if !bytes.isEmpty {
      separator = bytes.last == 0x0A ? "\n" : "\n\n"
    }
    return Plan(
      bytes: splice(all, pieces: [Piece(anchor: anchor, text: table)], separator: separator), original: original,
      separator: separator)
  }

  /// `bytes` with the taskboard table(s) taken out and the recorded original table(s) put back where they were. With
  /// nothing recorded (there was no table) ours is removed along with the separator that was added before it.
  static func planRestore(of bytes: [UInt8], pieces: [Piece], separator: String) -> [UInt8] {
    let all = segments(of: bytes)
    var out = splice(all, pieces: pieces)
    if pieces.isEmpty, !separator.isEmpty {
      let others = all.filter { !isTaskboard($0) }.count
      let atTheEnd = taskboardPieces(of: all).allSatisfy { $0.anchor == others }
      let tail = Array(separator.utf8)
      if atTheEnd, out.count >= tail.count, Array(out.suffix(tail.count)) == tail { out.removeLast(tail.count) }
    }
    return out
  }

  /// The taskboard table as `codex mcp add` writes it: `command`, `args` when there are any, and `[….env]` for a
  /// non-empty environment.
  static func render(_ entry: ServerEntry) -> String {
    var out = "[mcp_servers.taskboard]\ncommand = \(quote(entry.command))\n"
    if !entry.args.isEmpty { out += "args = [\(entry.args.map(quote).joined(separator: ", "))]\n" }
    if !entry.env.isEmpty {
      out += "\n[mcp_servers.taskboard.env]\n"
      for key in entry.env.keys.sorted() { out += "\(quoteKey(key)) = \(quote(entry.env[key] ?? ""))\n" }
    }
    return out
  }

  /// A TOML basic string.
  static func quote(_ text: String) -> String {
    var out = "\""
    for scalar in text.unicodeScalars {
      switch scalar {
      case "\\": out += "\\\\"
      case "\"": out += "\\\""
      case "\n": out += "\\n"
      case "\t": out += "\\t"
      case "\r": out += "\\r"
      default:
        if scalar.value < 0x20 || scalar.value == 0x7F {
          out += "\\u" + String(format: "%04X", scalar.value)
        } else {
          out.unicodeScalars.append(scalar)
        }
      }
    }
    return out + "\""
  }

  private static func quoteKey(_ key: String) -> String {
    !key.isEmpty && key.utf8.allSatisfy(isBare) ? key : quote(key)
  }

  /// `taskboard` (bare or quoted) as a whole key at the start of `text`, after blanks.
  private static func startsWithTaskboardKey(_ text: Substring) -> Bool {
    let key = text.drop { $0 == " " || $0 == "\t" || $0 == "\"" || $0 == "'" }
    guard key.hasPrefix("taskboard") else { return false }
    guard let next = key.dropFirst("taskboard".count).utf8.first else { return true }
    return !isBare(next)
  }

  /// Why a taskboard server in this file cannot be replaced by swapping one table, or nil. Dotted keys and inline tables
  /// define it somewhere else than a `[mcp_servers.taskboard]` header, and an array table is not a server at all:
  /// appending a table beside any of them would give a file Codex refuses (a duplicate key).
  static func unsupportedTaskboardDefinition(in segments: [TOMLSegment]) -> String? {
    for segment in segments {
      if segment.isArrayTable, segment.path.count >= 2, Array(segment.path.prefix(2)) == taskboardPath {
        return "it is an array table `[[mcp_servers.taskboard]]`"
      }
      let text = String(decoding: segment.bytes, as: UTF8.self)
      for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
        let trimmed = line.drop { $0 == " " || $0 == "\t" }
        switch segment.path {
        case []:
          guard trimmed.hasPrefix("mcp_servers") else { continue }
          let rest = trimmed.dropFirst("mcp_servers".count).drop { $0 == " " || $0 == "\t" }
          if rest.hasPrefix("=") && trimmed.contains("taskboard") {
            return "it is inside an inline `mcp_servers = { ... }`"
          }
          if rest.hasPrefix("."), startsWithTaskboardKey(rest.dropFirst()) {
            return "it is written with dotted keys (`mcp_servers.taskboard....`)"
          }
        case ["mcp_servers"]:
          if startsWithTaskboardKey(trimmed) {
            return "it is written inside the `[mcp_servers]` table (an inline table or dotted keys)"
          }
        default: continue
        }
      }
    }
    return nil
  }
}
