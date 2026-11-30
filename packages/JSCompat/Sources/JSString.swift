// JSCompat: the ONLY place in the repo that knows ECMAScript / WHATWG semantics.
// Every public symbol cites the spec operation it reproduces. Behaviour is proven against the
// frozen Node 26.8.1 oracle by vector files (packages/JSCompat/Tests/Vectors, later generated into
// conformance/vectors by refresh.mjs). Foundation-free on purpose: TaskboardCore (and a future
// wasm/web build) depend on this module.
//
// MARK: Usage (call sites this file exists for)
//
//   // TaskboardCore.Title: requireTitle() is `typeof title === 'string' ? title.trim() : ''`
//   let t = raw.trim(); if t.isEmpty { throw .titleEmpty }
//   // normalizeTags dedupe key: `tag.toLowerCase()` (full mapping + Final_Sigma: "ΑΣ" ~ "ας")
//   let key = tag.toLowerCase()
//   // validateNotice: `text.length > 300` counts UTF-16 units (151 emoji = 302, rejected)
//   if text.length > 300 { throw .noticeTooLong }
//   // strictUrls error: `${String(raw).slice(0, 80)}` may split a surrogate pair, kept exact
//   throw .invalidLink(raw.slice(0, 80))
//   // App boundary: SwiftUI wants String. Lossy only for lone surrogates (they become U+FFFD).
//   Text(task.title.value.string)
//
// Why the methods carry the JS names (`trim`, `toLowerCase`): repo-checks bans Swift's
// `lowercased()` / Foundation's `trimmingCharacters` in wire modules, so the JS-named method is
// unmistakable at the call site and the ban can be a plain grep.

/// A JavaScript string: a sequence of UTF-16 code units that may contain lone surrogates.
///
/// Why not `String`: the reference stores and echoes lone surrogates (`"\ud83d"` round-trips,
/// fixture 33), measures length in UTF-16 units, and uses JS trim/toLowerCase whose character sets
/// differ from Foundation's (`.whitespacesAndNewlines` strips U+200B but not U+FEFF; `lowercased()`
/// has no Final_Sigma). Making domain text a distinct type turns "used a Foundation string op on
/// wire text" into a compile error instead of a conformance bug.
///
/// Invariant: none beyond "any UInt16 sequence". Equality and `<` are code-unit order (ECMAScript
/// IsLessThan for strings), which equals `localeCompare` for ISO-8601 timestamps (divergence D4).
public struct JSString: Hashable, Comparable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
  public private(set) var units: [UInt16]

  /// A string literal / USVString-free conversion: the UTF-16 code units of `string` (ECMAScript String value).
  public init(_ string: String) {
    // ASCII (every literal in the code base) widens straight from the UTF-8 bytes; walking `utf16` is several times
    // slower and this runs on every string literal used as a `JSString`.
    let widened = string.utf8.withContiguousStorageIfAvailable { bytes -> [UInt16]? in
      guard bytes.allSatisfy({ $0 < 0x80 }) else { return nil }
      return [UInt16](unsafeUninitializedCapacity: bytes.count) { buffer, count in
        for index in 0..<bytes.count { buffer[index] = UInt16(bytes[index]) }
        count = bytes.count
      }
    }
    units = widened.flatMap { $0 } ?? Array(string.utf16)
  }
  /// The String value with exactly these code units (any `UInt16` sequence is a valid JS string).
  public init(units: some Sequence<UInt16>) { self.units = Array(units) }
  /// Takes the array as is: no copy, unlike the generic overload, which a builder of a large text would pay for.
  public init(units: [UInt16]) { self.units = units }
  public init(stringLiteral value: String) { self.init(value) }

  /// Decodes bytes like Node's `fs.readFile(path, 'utf8')` / `Buffer#toString('utf8')`: the WHATWG Encoding
  /// Standard "UTF-8 decoder" (invalid sequences become U+FFFD by the maximal-subpart rule: overlongs, encoded
  /// surrogates, > U+10FFFF and truncated sequences each replace the longest prefix that could still have been
  /// valid). A leading BOM is KEPT (so `JSON.parse` fails and the board is empty, fixture 23): `TextDecoder`'s
  /// BOM stripping is not applied by `Buffer#toString`.
  public init(utf8Decoding bytes: some Collection<UInt8>) {
    if let decoded = bytes.withContiguousStorageIfAvailable({ JSString.decodeUTF8($0) }) {
      units = decoded
    } else {
      units = Array(bytes).withUnsafeBufferPointer { JSString.decodeUTF8($0) }
    }
  }

  /// WHATWG Encoding Standard, "UTF-8 decoder" (without BOM handling), emitting UTF-16 code units.
  ///
  /// Well-formed sequences (ASCII, 2-, 3- and 4-byte forms with the standard's lower / upper bounds for E0, ED, F0
  /// and F4) are decoded here in one pass into an exactly bounded buffer (a byte never yields more than one unit,
  /// a 4-byte sequence yields two). At the first byte that is not the start of a well-formed sequence the original
  /// state machine (`decodeUTF8General`) takes over from that character boundary, where its state is the initial
  /// one, so the invalid-sequence replacement rules are untouched.
  static func decodeUTF8(_ bytes: UnsafeBufferPointer<UInt8>) -> [UInt16] {
    var resume = bytes.count
    var out = [UInt16](unsafeUninitializedCapacity: bytes.count) { buffer, initialized in
      var written = 0
      var index = 0
      let count = bytes.count
      scan: while index < count {
        let lead = bytes[index]
        if lead < 0x80 {
          buffer[written] = UInt16(lead)
          written += 1
          index += 1
        } else if lead < 0xC2 {
          break scan  // a stray continuation byte or an overlong 2-byte lead
        } else if lead < 0xE0 {
          guard index + 1 < count, bytes[index + 1] & 0xC0 == 0x80 else { break scan }
          buffer[written] = UInt16(lead & 0x1F) << 6 | UInt16(bytes[index + 1] & 0x3F)
          written += 1
          index += 2
        } else if lead < 0xF0 {
          guard index + 2 < count else { break scan }
          let second = bytes[index + 1]
          let third = bytes[index + 2]
          guard third & 0xC0 == 0x80 else { break scan }
          switch lead {
          case 0xE0: guard second >= 0xA0 && second <= 0xBF else { break scan }
          case 0xED: guard second >= 0x80 && second <= 0x9F else { break scan }
          default: guard second & 0xC0 == 0x80 else { break scan }
          }
          buffer[written] = UInt16(lead & 0x0F) << 12 | UInt16(second & 0x3F) << 6 | UInt16(third & 0x3F)
          written += 1
          index += 3
        } else if lead <= 0xF4 {
          guard index + 3 < count else { break scan }
          let second = bytes[index + 1]
          let third = bytes[index + 2]
          let fourth = bytes[index + 3]
          guard third & 0xC0 == 0x80, fourth & 0xC0 == 0x80 else { break scan }
          switch lead {
          case 0xF0: guard second >= 0x90 && second <= 0xBF else { break scan }
          case 0xF4: guard second >= 0x80 && second <= 0x8F else { break scan }
          default: guard second & 0xC0 == 0x80 else { break scan }
          }
          let scalar =
            UInt32(lead & 0x07) << 18 | UInt32(second & 0x3F) << 12 | UInt32(third & 0x3F) << 6
            | UInt32(fourth & 0x3F)
          let offset = scalar - 0x10000
          buffer[written] = UInt16(truncatingIfNeeded: 0xD800 + (offset >> 10))
          buffer[written + 1] = UInt16(truncatingIfNeeded: 0xDC00 + (offset & 0x3FF))
          written += 2
          index += 4
        } else {
          break scan  // 0xF5...0xFF never start a sequence
        }
      }
      resume = index
      initialized = written
    }
    if resume < bytes.count {
      out.append(contentsOf: decodeUTF8General(UnsafeBufferPointer(rebasing: bytes[resume...])))
    }
    return out
  }

  /// The WHATWG "UTF-8 decoder" as a byte-at-a-time state machine, from its initial state.
  static func decodeUTF8General(_ bytes: UnsafeBufferPointer<UInt8>) -> [UInt16] {
    var out: [UInt16] = []
    out.reserveCapacity(bytes.count)
    var codePoint: UInt32 = 0
    var bytesSeen = 0
    var bytesNeeded = 0
    var lower: UInt8 = 0x80
    var upper: UInt8 = 0xBF
    var index = 0
    while index < bytes.count {
      let byte = bytes[index]
      if bytesNeeded == 0 {
        index += 1
        switch byte {
        case 0x00...0x7F: out.append(UInt16(byte))
        case 0xC2...0xDF:
          bytesNeeded = 1
          codePoint = UInt32(byte & 0x1F)
        case 0xE0...0xEF:
          if byte == 0xE0 { lower = 0xA0 }
          if byte == 0xED { upper = 0x9F }
          bytesNeeded = 2
          codePoint = UInt32(byte & 0x0F)
        case 0xF0...0xF4:
          if byte == 0xF0 { lower = 0x90 }
          if byte == 0xF4 { upper = 0x8F }
          bytesNeeded = 3
          codePoint = UInt32(byte & 0x07)
        default: out.append(0xFFFD)
        }
        continue
      }
      guard byte >= lower && byte <= upper else {
        // The byte is not consumed: it is processed again as the start of the next sequence.
        codePoint = 0
        bytesNeeded = 0
        bytesSeen = 0
        lower = 0x80
        upper = 0xBF
        out.append(0xFFFD)
        continue
      }
      index += 1
      lower = 0x80
      upper = 0xBF
      codePoint = (codePoint << 6) | UInt32(byte & 0x3F)
      bytesSeen += 1
      if bytesSeen == bytesNeeded {
        appendScalar(codePoint, to: &out)
        codePoint = 0
        bytesNeeded = 0
        bytesSeen = 0
      }
    }
    if bytesNeeded != 0 { out.append(0xFFFD) }
    return out
  }

  /// Appends one scalar value (not a surrogate) as one or two UTF-16 code units.
  private static func appendScalar(_ scalar: UInt32, to out: inout [UInt16]) {
    if scalar < 0x10000 {
      out.append(UInt16(truncatingIfNeeded: scalar))
    } else {
      let v = scalar - 0x10000
      out.append(UInt16(truncatingIfNeeded: 0xD800 + (v >> 10)))
      out.append(UInt16(truncatingIfNeeded: 0xDC00 + (v & 0x3FF)))
    }
  }

  /// `writeFile(..., 'utf8')` / `Buffer.from(s, 'utf8')`: lone surrogates encode as U+FFFD (never happens for
  /// JSON text, because `JSON.stringify` escapes them). Spec: USVString conversion (WebIDL), then UTF-8 encode.
  public var utf8Bytes: [UInt8] {
    units.withUnsafeBufferPointer { text -> [UInt8] in
      // One pass into a buffer that cannot overflow (3 bytes a unit: a surrogate pair is 4 bytes for 2 units).
      var out = [UInt8](unsafeUninitializedCapacity: text.count * 3) { out, initialized in
        var written = 0
        var index = 0
        while index < text.count {
          let unit = text[index]
          index += 1
          if unit < 0x80 {
            out[written] = UInt8(truncatingIfNeeded: unit)
            written += 1
          } else if unit < 0x800 {
            out[written] = UInt8(truncatingIfNeeded: 0xC0 | (unit >> 6))
            out[written + 1] = UInt8(truncatingIfNeeded: 0x80 | (unit & 0x3F))
            written += 2
          } else if unit >= 0xD800 && unit <= 0xDBFF, index < text.count, text[index] >= 0xDC00, text[index] <= 0xDFFF {
            let scalar = 0x10000 + ((UInt32(unit) - 0xD800) << 10) + (UInt32(text[index]) - 0xDC00)
            index += 1
            out[written] = UInt8(truncatingIfNeeded: 0xF0 | (scalar >> 18))
            out[written + 1] = UInt8(truncatingIfNeeded: 0x80 | ((scalar >> 12) & 0x3F))
            out[written + 2] = UInt8(truncatingIfNeeded: 0x80 | ((scalar >> 6) & 0x3F))
            out[written + 3] = UInt8(truncatingIfNeeded: 0x80 | (scalar & 0x3F))
            written += 4
          } else {
            let scalar: UInt16 = unit >= 0xD800 && unit <= 0xDFFF ? 0xFFFD : unit
            out[written] = UInt8(truncatingIfNeeded: 0xE0 | (scalar >> 12))
            out[written + 1] = UInt8(truncatingIfNeeded: 0x80 | ((scalar >> 6) & 0x3F))
            out[written + 2] = UInt8(truncatingIfNeeded: 0x80 | (scalar & 0x3F))
            written += 3
          }
        }
        initialized = written
      }
      // Trim the over-allocation unless the text was mostly multi-byte (then it is at most a third too large).
      if out.count * 2 < out.capacity {
        let filled = out
        out = [UInt8](unsafeUninitializedCapacity: filled.count) { buffer, initialized in
          _ = filled.withUnsafeBufferPointer { buffer.initialize(from: $0) }
          initialized = filled.count
        }
      }
      return out
    }
  }

  /// Lossy bridge for UI. Lone surrogates become U+FFFD.
  public var string: String { String(decoding: units, as: UTF16.self) }
  /// Lossy `String` description (see `string`).
  public var description: String { string }

  /// `.length` (ECMAScript String exotic object: the number of UTF-16 code units).
  public var length: Int { units.count }
  /// `s.length === 0` (String exotic object `length`).
  public var isEmpty: Bool { units.isEmpty }

  /// `String.prototype.trim` (TrimString, "start+end"): strips ECMA-262 WhiteSpace + LineTerminator:
  /// U+0009 U+000A U+000B U+000C U+000D U+0020 U+00A0 U+1680 U+2000-U+200A U+2028 U+2029
  /// U+202F U+205F U+3000 U+FEFF. Does NOT strip U+200B, U+0085, U+180E.
  public func trim() -> JSString {
    var start = 0
    var end = units.count
    while start < end && JSRegexClass.isSpace(units[start]) { start += 1 }
    while end > start && JSRegexClass.isSpace(units[end - 1]) { end -= 1 }
    if start == 0 && end == units.count { return self }
    return JSString(units: units[start..<end])
  }

  /// `String.prototype.toLowerCase` (locale-independent; `toLowerCase` runs the Unicode Default Case
  /// Conversion algorithm of Unicode 3.13 over the code points): full mapping from SpecialCasing/UnicodeData
  /// (`İ` -> `i̇`, two scalars) plus the Final_Sigma context rule (Σ -> ς at the end of a word). Lone
  /// surrogates are code points of their own and pass through unchanged.
  public func toLowerCase() -> JSString {
    if units.allSatisfy({ $0 < 0x80 }) {
      guard units.contains(where: { $0 >= 0x41 && $0 <= 0x5A }) else { return self }
      return JSString(units: units.map { $0 >= 0x41 && $0 <= 0x5A ? $0 | 0x20 : $0 })
    }
    var out: [UInt16] = []
    out.reserveCapacity(units.count + 2)
    var index = 0
    while index < units.count {
      let unit = units[index]
      let (scalar, width) = scalarStarting(at: index)
      defer { index += width }
      guard let scalar else {  // a lone surrogate
        out.append(unit)
        continue
      }
      if scalar.value < 0x80 {
        out.append(unit >= 0x41 && unit <= 0x5A ? unit | 0x20 : unit)
      } else if scalar.value == 0x03A3 {
        let final = isPrecededByCasedLetter(index) && !isFollowedByCasedLetter(index + width)
        out.append(final ? 0x03C2 : 0x03C3)
      } else if scalar.properties.changesWhenLowercased {
        out.append(contentsOf: scalar.properties.lowercaseMapping.utf16)
      } else {
        out.append(contentsOf: units[index..<index + width])
      }
    }
    return JSString(units: out)
  }

  /// The scalar value whose code units start at `index` (`nil` for a lone surrogate) and its width in units.
  private func scalarStarting(at index: Int) -> (Unicode.Scalar?, Int) {
    let unit = units[index]
    if unit >= 0xD800 && unit <= 0xDBFF, index + 1 < units.count, units[index + 1] >= 0xDC00, units[index + 1] <= 0xDFFF
    {
      let value = 0x10000 + ((UInt32(unit) - 0xD800) << 10) + (UInt32(units[index + 1]) - 0xDC00)
      return (Unicode.Scalar(value), 2)
    }
    if unit >= 0xD800 && unit <= 0xDFFF { return (nil, 1) }
    return (Unicode.Scalar(unit), 1)
  }

  /// The scalar value whose code units END just before `end` (`nil` for a lone surrogate) and its width.
  private func scalarEnding(before end: Int) -> (Unicode.Scalar?, Int) {
    let unit = units[end - 1]
    if unit >= 0xDC00 && unit <= 0xDFFF, end >= 2, units[end - 2] >= 0xD800, units[end - 2] <= 0xDBFF {
      let value = 0x10000 + ((UInt32(units[end - 2]) - 0xD800) << 10) + (UInt32(unit) - 0xDC00)
      return (Unicode.Scalar(value), 2)
    }
    if unit >= 0xD800 && unit <= 0xDFFF { return (nil, 1) }
    return (Unicode.Scalar(unit), 1)
  }

  /// Unicode 3.13 `Final_Sigma`, first half: "C is preceded by a sequence consisting of a cased letter and then
  /// zero or more case-ignorable characters".
  private func isPrecededByCasedLetter(_ index: Int) -> Bool {
    var end = index
    while end > 0 {
      let (scalar, width) = scalarEnding(before: end)
      guard let scalar else { return false }
      if scalar.properties.isCaseIgnorable {
        end -= width
        continue
      }
      return scalar.properties.isCased
    }
    return false
  }

  /// Unicode 3.13 `Final_Sigma`, second half: "followed by a sequence of zero or more case-ignorable characters
  /// and then a cased letter".
  private func isFollowedByCasedLetter(_ index: Int) -> Bool {
    var start = index
    while start < units.count {
      let (scalar, width) = scalarStarting(at: start)
      guard let scalar else { return false }
      if scalar.properties.isCaseIgnorable {
        start += width
        continue
      }
      return scalar.properties.isCased
    }
    return false
  }

  /// `String.prototype.slice(start, end)` (ToIntegerOrInfinity, then clamp; negative counts from the end) on
  /// UTF-16 units: can split surrogate pairs. `end == nil` is `undefined`.
  public func slice(_ start: Int, _ end: Int? = nil) -> JSString {
    let from = JSString.clampIndex(start, length: units.count)
    let to = end.map { JSString.clampIndex($0, length: units.count) } ?? units.count
    guard from < to else { return JSString(units: []) }
    if from == 0 && to == units.count { return self }
    return JSString(units: units[from..<to])
  }

  /// The "relative index" step shared by `slice`: negative counts from the end, then clamp to `0...length`.
  private static func clampIndex(_ relative: Int, length: Int) -> Int {
    if relative < 0 { return max(length + max(relative, -length), 0) }
    return min(relative, length)
  }

  /// `String.prototype.indexOf(searchString, position)`: -1 when absent; `position` is clamped to `0...length`.
  public func indexOf(_ needle: JSString, from position: Int = 0) -> Int {
    let start = min(max(position, 0), units.count)
    let n = needle.units.count
    if n == 0 { return start }
    if n > units.count - start { return -1 }
    let first = needle.units[0]
    var i = start
    let last = units.count - n
    while i <= last {
      if units[i] == first {
        var j = 1
        while j < n && units[i + j] == needle.units[j] { j += 1 }
        if j == n { return i }
      }
      i += 1
    }
    return -1
  }

  /// `String.prototype.includes`
  public func includes(_ needle: JSString) -> Bool { indexOf(needle) >= 0 }

  /// `String.prototype.startsWith`
  public func startsWith(_ prefix: JSString) -> Bool { units.starts(with: prefix.units) }

  /// `String.prototype.endsWith`
  public func endsWith(_ suffix: JSString) -> Bool {
    suffix.units.count <= units.count && units[(units.count - suffix.units.count)...].elementsEqual(suffix.units)
  }

  /// `String.prototype.padStart(maxLength, fillString)` (StringPaddingBuiltinsImpl, "start"): the fill is
  /// repeated and truncated to the missing length in code units (it can end inside a surrogate pair); an empty
  /// fill or a `maxLength` not above the length returns the string unchanged. `maxLength` must stay within the
  /// engine's string limit (JS throws a RangeError beyond it); real callers pass 2 or 4.
  public func padStart(_ maxLength: Int, _ fill: JSString = " ") -> JSString {
    guard maxLength > units.count, !fill.units.isEmpty else { return self }
    let missing = maxLength - units.count
    var padded: [UInt16] = []
    padded.reserveCapacity(maxLength)
    var i = 0
    while padded.count < missing {
      padded.append(fill.units[i])
      i = (i + 1) % fill.units.count
    }
    padded.append(contentsOf: units)
    return JSString(units: padded)
  }

  /// `String.prototype.split(separator)` with a string separator (the domain splits descriptions on "\n"):
  /// an empty input yields `[""]` unless the separator is empty too (then `[]`), like JS; an empty separator
  /// splits into code units.
  public func split(_ separator: JSString) -> [JSString] {
    if separator.units.isEmpty { return units.map { JSString(units: [$0]) } }
    var parts: [JSString] = []
    var start = 0
    while true {
      let hit = indexOf(separator, from: start)
      if hit < 0 { break }
      parts.append(JSString(units: units[start..<hit]))
      start = hit + separator.units.count
    }
    parts.append(JSString(units: units[start...]))
    return parts
  }

  /// `for (const ch of s)` / `Array.from(s)` (String.prototype[@@iterator]): code points; a lone surrogate
  /// yields itself.
  public var codePoints: [UInt32] {
    var out: [UInt32] = []
    out.reserveCapacity(units.count)
    var index = 0
    while index < units.count {
      let (scalar, width) = scalarStarting(at: index)
      out.append(scalar?.value ?? UInt32(units[index]))
      index += width
    }
    return out
  }

  /// `Array.from(s).length`: number of code points (Slack titles cut at 80 code points).
  public var codePointCount: Int { codePoints.count }

  /// String concatenation (ApplyStringOrNumericBinaryOperator, `+` on two Strings): code units appended.
  public static func + (l: JSString, r: JSString) -> JSString { JSString(units: l.units + r.units) }
  /// `IsLessThan` for Strings (IsStrictlyLessThan): UTF-16 code unit order, not scalar order.
  public static func < (l: JSString, r: JSString) -> Bool { l.units.lexicographicallyPrecedes(r.units) }
}

extension Sequence where Element == JSString {
  /// `Array.prototype.join(sep)` over strings (the separator is inserted between elements only).
  public func joined(separator: JSString) -> JSString {
    var out: [UInt16] = []
    var first = true
    for part in self {
      if !first { out.append(contentsOf: separator.units) }
      first = false
      out.append(contentsOf: part.units)
    }
    return JSString(units: out)
  }
}

/// ASCII-only character classes as JS regex `\d` / `\w` see them (no Unicode digits), plus `\s`.
/// Spec: RegExp CharacterClassEscape (`\d` = [0-9], `\w` = WordCharacters without the `u`/`i` extras,
/// `\s` = WhiteSpace + LineTerminator).
public enum JSRegexClass {
  /// `[0-9]`
  public static func isDigit(_ u: UInt16) -> Bool { u >= 0x30 && u <= 0x39 }
  /// `[A-Za-z0-9_]`
  public static func isWord(_ u: UInt16) -> Bool {
    (u >= 0x30 && u <= 0x39) || (u >= 0x41 && u <= 0x5A) || (u >= 0x61 && u <= 0x7A) || u == 0x5F
  }
  /// `\s`: ECMA-262 WhiteSpace + LineTerminator, the same set `trim` strips.
  public static func isSpace(_ u: UInt16) -> Bool {
    switch u {
    case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: true
    default: false
    }
  }
}
