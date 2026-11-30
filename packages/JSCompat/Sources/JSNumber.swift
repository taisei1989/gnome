// MARK: Usage
//
//   // TASKBOARD_NOTIFY_WAIT_MS = Number(env) || 4000   ("0x1F4" -> 500, " 500 " -> 500, "abc" -> 4000, "-5" -> -5)
//   let ms = JSNumber.parse(JSString(env)); let wait = JSNumber.isTruthy(ms) ? ms : 4000
//   // id = "TB-" + String(nextNumber): 1e21 stays exact in the reference's own way
//   let id = "TB-" + JSNumber.toString(board.nextNumber)
//   // taskNumber(id) = Number(id.slice(3)): a Double on purpose ("TB-9007199254740993" -> 9007199254740992)
//   let n = JSNumber.parse(id.slice(3))

/// ECMAScript Number semantics: `Number::toString`, `StringToNumber`, `Number.isInteger`, ToBoolean of a Number.
public enum JSNumber {
  /// `Number::toString(x, 10)` (ECMA-262 `Number::toString`): shortest round-trip digits (from
  /// `Double.description`, which is shortest and closest like V8's), JS exponent rules (fixed notation for
  /// 1e-7 <= |x| < 1e21, else `1e+21` / `1e-7`), `-0` -> "0", NaN, Infinity.
  public static func toString(_ x: Double) -> JSString {
    if x.isNaN { return "NaN" }
    if x == 0 { return "0" }
    if x.isInfinite { return x < 0 ? "-Infinity" : "Infinity" }
    let (digits, pointPosition) = shortestDigits(x.magnitude)
    var out: [UInt16] = []
    if x < 0 { out.append(0x2D) }
    let k = digits.count
    let n = pointPosition
    if k <= n && n <= 21 {
      out.append(contentsOf: digits.map { UInt16($0) + 0x30 })
      out.append(contentsOf: [UInt16](repeating: 0x30, count: n - k))
    } else if 0 < n && n <= 21 {
      out.append(contentsOf: digits[..<n].map { UInt16($0) + 0x30 })
      out.append(0x2E)
      out.append(contentsOf: digits[n...].map { UInt16($0) + 0x30 })
    } else if -6 < n && n <= 0 {
      out.append(0x30)
      out.append(0x2E)
      out.append(contentsOf: [UInt16](repeating: 0x30, count: -n))
      out.append(contentsOf: digits.map { UInt16($0) + 0x30 })
    } else {
      out.append(UInt16(digits[0]) + 0x30)
      if k > 1 {
        out.append(0x2E)
        out.append(contentsOf: digits[1...].map { UInt16($0) + 0x30 })
      }
      out.append(0x65)  // e
      out.append(n - 1 < 0 ? 0x2D : 0x2B)
      out.append(contentsOf: String(abs(n - 1)).utf16)
    }
    return JSString(units: out)
  }

  /// The decimal digits d1...dk (no leading or trailing zero) and the position n of the decimal point such
  /// that `x == 0.d1...dk * 10^n`. `x` is finite and positive.
  private static func shortestDigits(_ x: Double) -> (digits: [UInt8], pointPosition: Int) {
    let text = x.description  // e.g. "0.1", "100000.0", "1e-07", "1.2345678901234568e+20"
    var mantissa = Substring(text)
    var exponent = 0
    if let e = text.firstIndex(where: { $0 == "e" || $0 == "E" }) {
      mantissa = text[..<e]
      exponent = Int(text[text.index(after: e)...]) ?? 0
    }
    var digits: [UInt8] = []
    var integerDigits = 0
    var seenPoint = false
    for ch in mantissa.utf8 {
      if ch == 0x2E {
        seenPoint = true
      } else {
        digits.append(ch - 0x30)
        if !seenPoint { integerDigits += 1 }
      }
    }
    var pointPosition = integerDigits + exponent
    var leading = 0
    while leading < digits.count - 1 && digits[leading] == 0 { leading += 1 }
    digits.removeFirst(leading)
    pointPosition -= leading
    while digits.count > 1 && digits[digits.count - 1] == 0 { digits.removeLast() }
    return (digits, pointPosition)
  }

  /// `Number.prototype.toString(radix)` (`Number::toString` for radix != 10; V8 `DoubleToRadixCString`, which
  /// is what makes `Date.now().toString(36)` and `Math.random().toString(36)` print what they print): the
  /// integer part exactly, then as many fraction digits as the double's precision justifies, rounded to even.
  /// Precondition: `radix` in 2...36 (JS throws a RangeError otherwise).
  public static func toString(_ x: Double, radix: Int) -> JSString {
    precondition((2...36).contains(radix), "radix must be in 2...36")
    if radix == 10 || x.isNaN || x.isInfinite || x == 0 { return toString(x) }
    let alphabet = Array("0123456789abcdefghijklmnopqrstuvwxyz".utf16)
    let base = Double(radix)
    let negative = x < 0
    let value = negative ? -x : x
    var integer = value.rounded(.down)
    var fraction = value - integer
    // Only fraction digits up to the double's precision are computed.
    var delta = 0.5 * (value.nextUp - value)
    delta = max(Double.leastNonzeroMagnitude, delta)
    var fractionDigits: [Int] = []
    if fraction >= delta {
      repeat {
        fraction *= base
        delta *= base
        let digit = Int(fraction)
        fractionDigits.append(digit)
        fraction -= Double(digit)
        if fraction > 0.5 || (fraction == 0.5 && (digit & 1) == 1) {
          if fraction + delta > 1 {
            // Round up: carry through the digits already written, then into the integer part.
            while true {
              guard let last = fractionDigits.popLast() else {
                integer += 1
                break
              }
              if last + 1 < radix {
                fractionDigits.append(last + 1)
                break
              }
            }
            break
          }
        }
      } while fraction >= delta
    }
    var integerDigits: [Int] = []  // least significant first
    // Digits below the double's precision are filled with zeros: V8 divides while the QUOTIENT still has more
    // than 53 significant bits (measured against Node 26.8.1: `1e21.toString(36)` is "5v1j4f4ds7c000").
    while integer / base >= 9_007_199_254_740_992 {
      integer /= base
      integerDigits.append(0)
    }
    repeat {
      let remainder = integer.truncatingRemainder(dividingBy: base)
      integerDigits.append(Int(remainder))
      integer = (integer - remainder) / base
    } while integer > 0
    var out: [UInt16] = []
    if negative { out.append(0x2D) }
    for digit in integerDigits.reversed() { out.append(alphabet[digit]) }
    if !fractionDigits.isEmpty {
      out.append(0x2E)
      for digit in fractionDigits { out.append(alphabet[digit]) }
    }
    return JSString(units: out)
  }

  /// `StringToNumber` (ECMA-262 7.1.4.1, what `Number(s)` applies to a string): trims JS whitespace, "" -> 0,
  /// `0x` / `0o` / `0b` prefixes (unsigned only), `Infinity` with an optional sign, decimal literals with an
  /// optional fraction and exponent (no digit separators), everything else NaN. Correctly rounded.
  public static func parse(_ s: JSString) -> Double {
    let text = s.trim().units
    if text.isEmpty { return 0 }
    if text.count > 2, text[0] == 0x30 {
      switch text[1] {
      case 0x78, 0x58: return parseRadixInteger(text[2...], bitsPerDigit: 4)
      case 0x6F, 0x4F: return parseRadixInteger(text[2...], bitsPerDigit: 3)
      case 0x62, 0x42: return parseRadixInteger(text[2...], bitsPerDigit: 1)
      default: break
      }
    }
    return parseDecimalLiteral(text)
  }

  /// Digits of a `0x` / `0o` / `0b` literal, rounded to nearest even like V8's `InternalStringToIntDouble`.
  /// NaN when empty or when a digit is not valid in the radix.
  private static func parseRadixInteger(_ digits: ArraySlice<UInt16>, bitsPerDigit: Int) -> Double {
    if digits.isEmpty { return .nan }
    var bits: [UInt8] = []  // from the most significant set bit
    for unit in digits {
      let value: Int
      switch unit {
      case 0x30...0x39: value = Int(unit) - 0x30
      case 0x61...0x66: value = Int(unit) - 0x61 + 10
      case 0x41...0x46: value = Int(unit) - 0x41 + 10
      default: return .nan
      }
      if value >= (1 << bitsPerDigit) { return .nan }
      for shift in stride(from: bitsPerDigit - 1, through: 0, by: -1) {
        let bit = UInt8((value >> shift) & 1)
        if bits.isEmpty && bit == 0 { continue }
        bits.append(bit)
      }
    }
    if bits.isEmpty { return 0 }
    var mantissa: UInt64 = 0
    for bit in bits.prefix(53) { mantissa = (mantissa << 1) | UInt64(bit) }
    if bits.count > 53 {
      let roundBit = bits[53] == 1
      let sticky = bits[54...].contains(1)
      if roundBit && (sticky || mantissa & 1 == 1) { mantissa += 1 }
    }
    let exponent = max(bits.count - 53, 0)
    return Double(sign: .plus, exponent: exponent, significand: Double(mantissa))
  }

  /// StrDecimalLiteral: `[+-]? (Infinity | digits [. digits?] | . digits) ([eE] [+-]? digits)?`, whole string.
  private static func parseDecimalLiteral(_ text: [UInt16]) -> Double {
    var index = 0
    var negative = false
    if text[index] == 0x2B || text[index] == 0x2D {
      negative = text[index] == 0x2D
      index += 1
    }
    let infinity = Array("Infinity".utf16)
    if text.count - index == infinity.count && text[index...].elementsEqual(infinity) {
      return negative ? -.infinity : .infinity
    }
    var integerPart: [UInt8] = []
    var fractionPart: [UInt8] = []
    while index < text.count, JSRegexClass.isDigit(text[index]) {
      integerPart.append(UInt8(text[index]))
      index += 1
    }
    if index < text.count, text[index] == 0x2E {
      index += 1
      while index < text.count, JSRegexClass.isDigit(text[index]) {
        fractionPart.append(UInt8(text[index]))
        index += 1
      }
    }
    if integerPart.isEmpty && fractionPart.isEmpty { return .nan }
    var exponent = 0
    if index < text.count, text[index] == 0x65 || text[index] == 0x45 {
      index += 1
      var exponentNegative = false
      if index < text.count, text[index] == 0x2B || text[index] == 0x2D {
        exponentNegative = text[index] == 0x2D
        index += 1
      }
      var seen = false
      while index < text.count, JSRegexClass.isDigit(text[index]) {
        seen = true
        // Saturate: anything past 10^9 is already infinity or zero.
        exponent = min(exponent * 10 + Int(text[index]) - 0x30, 1_000_000_000)
        index += 1
      }
      if !seen { return .nan }
      if exponentNegative { exponent = -exponent }
    }
    if index != text.count { return .nan }
    return correctlyRounded(negative: negative, integer: integerPart, fraction: fractionPart, exponent: exponent)
  }

  /// `[-]integer.fraction e exponent` as the nearest double (ties to even), through the C library's strtod.
  static func correctlyRounded(negative: Bool, integer: [UInt8], fraction: [UInt8], exponent: Int) -> Double {
    var literal = negative ? "-" : ""
    literal += integer.isEmpty ? "0" : String(decoding: integer, as: UTF8.self)
    literal += "."
    literal += fraction.isEmpty ? "0" : String(decoding: fraction, as: UTF8.self)
    literal += "e" + String(exponent)
    return Double(literal) ?? .nan
  }

  /// `ToBoolean` of a Number: false for +0, -0 and NaN (what `Number(x) || fallback` tests).
  public static func isTruthy(_ x: Double) -> Bool { !(x == 0 || x.isNaN) }

  /// `Number.isInteger`
  public static func isInteger(_ x: Double) -> Bool { x.isFinite && x.rounded(.towardZero) == x }
}
