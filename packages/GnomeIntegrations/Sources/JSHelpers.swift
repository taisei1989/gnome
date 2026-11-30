// Small JavaScript idioms the ported reference code uses, on `JSString` (rule R3: wire and persisted text keeps JS
// semantics; Foundation string operations would differ on U+FEFF, U+200B, lone surrogates and case folding).

internal import JSCompat

enum JS {
  /// `text.trim().split('\n').find((l) => l.trim())?.trim() ?? ''` (t3-bridge.mjs `firstLine`).
  static func firstLine(_ text: JSString) -> JSString {
    for line in text.trim().split("\n") where !line.trim().isEmpty { return line.trim() }
    return ""
  }

  /// ASCII case folding, which is all a non-unicode JS `/…/i` does for the patterns used here (the Canonicalize step
  /// never maps a non-ASCII character onto an ASCII one).
  static func foldASCII(_ unit: UInt16) -> UInt16 { unit >= 0x41 && unit <= 0x5A ? unit | 0x20 : unit }

  /// `/needle/i.test(text)` for a literal ASCII needle.
  static func containsIgnoringASCIICase(_ text: JSString, _ needle: JSString) -> Bool {
    let n = needle.units.map(foldASCII)
    let t = text.units.map(foldASCII)
    guard n.count <= t.count else { return n.isEmpty }
    var start = 0
    while start + n.count <= t.count {
      if t[start..<start + n.count].elementsEqual(n) { return true }
      start += 1
    }
    return false
  }

  /// `s.replace(/\s+/g, ' ')`: every run of JS whitespace becomes one space.
  static func collapseWhitespace(_ text: JSString) -> JSString {
    var out: [UInt16] = []
    out.reserveCapacity(text.units.count)
    var inRun = false
    for unit in text.units {
      if JSRegexClass.isSpace(unit) {
        if !inRun { out.append(0x20) }
        inRun = true
      } else {
        out.append(unit)
        inRun = false
      }
    }
    return JSString(units: out)
  }

  /// A line terminator for `.`, `^` and `$` in JS regular expressions: LF, CR, U+2028, U+2029.
  static func isLineTerminator(_ unit: UInt16) -> Bool {
    unit == 0x0A || unit == 0x0D || unit == 0x2028 || unit == 0x2029
  }

  /// `encodeURIComponent(text)`: everything but `A-Z a-z 0-9 - _ . ! ~ * ' ( )` as UTF-8 percent escapes; `nil` is the
  /// `URIError` of a lone surrogate.
  static func encodeURIComponent(_ text: JSString) -> JSString? {
    var out: [UInt16] = []
    let hex = Array("0123456789ABCDEF".utf16)
    var index = 0
    let units = text.units
    while index < units.count {
      let unit = units[index]
      index += 1
      let unreserved =
        (unit >= 0x30 && unit <= 0x39) || (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A)
        || "-_.!~*'()".utf16.contains(unit)
      if unreserved {
        out.append(unit)
        continue
      }
      var scalar = UInt32(unit)
      if unit >= 0xDC00 && unit <= 0xDFFF { return nil }
      if unit >= 0xD800 && unit <= 0xDBFF {
        guard index < units.count, units[index] >= 0xDC00, units[index] <= 0xDFFF else { return nil }
        scalar = 0x10000 + ((UInt32(unit) - 0xD800) << 10) + (UInt32(units[index]) - 0xDC00)
        index += 1
      }
      for byte in JS.utf8(scalar) {
        out.append(0x25)
        out.append(hex[Int(byte >> 4)])
        out.append(hex[Int(byte & 0xF)])
      }
    }
    return JSString(units: out)
  }

  private static func utf8(_ scalar: UInt32) -> [UInt8] {
    switch scalar {
    case 0..<0x80: [UInt8(scalar)]
    case 0x80..<0x800: [UInt8(0xC0 | (scalar >> 6)), UInt8(0x80 | (scalar & 0x3F))]
    case 0x800..<0x10000:
      [UInt8(0xE0 | (scalar >> 12)), UInt8(0x80 | ((scalar >> 6) & 0x3F)), UInt8(0x80 | (scalar & 0x3F))]
    default:
      [
        UInt8(0xF0 | (scalar >> 18)), UInt8(0x80 | ((scalar >> 12) & 0x3F)), UInt8(0x80 | ((scalar >> 6) & 0x3F)),
        UInt8(0x80 | (scalar & 0x3F)),
      ]
    }
  }
}

extension Optional where Wrapped == JSONValue {
  /// `v ?? undefined` for a value that may be JSON `null`: `null` becomes `nil` (the `??` operator treats `null` and
  /// `undefined` alike). Written as a method because `nil` in a ternary would be typed `JSONValue.null`
  /// (`JSONValue` is `ExpressibleByNilLiteral`).
  var nonNull: JSONValue? {
    switch self {
    case .some(.null), .none: Optional<JSONValue>.none
    case .some(let value): Optional<JSONValue>.some(value)
    }
  }
}
