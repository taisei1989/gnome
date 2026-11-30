// MARK: Usage
//
//   // Timestamp(validating:): `!Number.isNaN(Date.parse(v))` decides validity, the string is kept verbatim
//   if JSDate.isParsable(raw, in: zone) { ... }
//   // Timeline order: `Date.parse(a.at) - Date.parse(b.at)` needs the VALUE (and zone-less spellings
//   // such as "2026-02-01T00:00:00" or "Feb 1, 2026" are LOCAL time, so the zone is an input)
//   let ms = JSDate.parse(item.at.raw, in: zone)          // nil == NaN
//   // new Date().toISOString()
//   let now = JSDate.isoString(epochMilliseconds: clock.epochMilliseconds())
//   // the zone seam: TaskboardStore wraps Foundation's TimeZone in ONE line, JSCompat resolves local -> UTC
//   //   let zone = JSUTCOffsetTimeZone { ms in Double(tz.secondsFromGMT(for: Date(timeIntervalSince1970: ms / 1000))) * 1000 }
//   // localStamp(): the due / overdue comparison key, "YYYY-MM-DDTHH:MM" in the process zone
//   let stamp = JSDate.localStamp(epochMilliseconds: clock.epochMilliseconds(), in: zone)

/// The host time zone as ECMAScript sees it. Foundation-free: JSCompat never asks the OS, the zone
/// is injected (TaskboardStore provides a `TimeZone`-backed one, tests and the conformance
/// harness inject fixed ones such as Asia/Tokyo and UTC, because the oracle's `TZ` is a conformance
/// input: goldens 39, 40, 43 differ per zone).
///
/// Conforming types only need to answer ECMA-262 `LocalTZA`. A platform that can only answer "what is the
/// offset at this UTC instant" (Foundation's `TimeZone.secondsFromGMT(for:)`) should use
/// `JSUTCOffsetTimeZone`, which derives the local-to-UTC direction, DST gaps and overlaps included.
public protocol JSTimeZone: Sendable {
  /// ECMAScript `LocalTZA(t, isUTC)` in milliseconds, east of UTC positive.
  /// `isUTC == true`: `t` is a time value in UTC. `false`: `t` is a local time value (the ambiguous
  /// and skipped local times around a DST change follow the spec's "interpret as before the
  /// transition" rule, which is what V8 implements).
  func localTZA(_ t: Double, isUTC: Bool) -> Double
}

/// A zone with a constant UTC offset (UTC itself, or a fixed offset in tests).
public struct JSFixedOffsetTimeZone: JSTimeZone {
  public let offsetMilliseconds: Double
  public init(offsetMilliseconds: Double) { self.offsetMilliseconds = offsetMilliseconds }
  /// `LocalTZA` of a zone without DST: the constant offset, in either direction.
  public func localTZA(_ t: Double, isUTC: Bool) -> Double { offsetMilliseconds }
}

extension JSTimeZone where Self == JSFixedOffsetTimeZone {
  /// `TZ=UTC`: `LocalTZA` is 0.
  public static var utc: JSFixedOffsetTimeZone { JSFixedOffsetTimeZone(offsetMilliseconds: 0) }
}

/// A zone described only by the offset in force at a UTC instant: the single question every platform can
/// answer (`TimeZone.secondsFromGMT(for:)` in Foundation, a transition table in tests). JSCompat derives the
/// other direction (ECMA-262 `LocalTZA(t, false)`: wall-clock time to offset) from it.
///
/// Resolution rule, which is the spec's and V8's: a local time that happens twice (clocks fall back) takes the
/// offset BEFORE the transition, i.e. the first occurrence; a local time that never happens (clocks spring
/// forward) is read with the offset before the transition too, so it lands after the gap
/// (`2026-03-08T02:30:00` in America/Los_Angeles is 03:30 PDT).
public struct JSUTCOffsetTimeZone: JSTimeZone {
  private let offsetAtUTC: @Sendable (Double) -> Double

  /// - Parameter offsetAtUTC: the UTC offset in milliseconds (east positive) in force at the UTC time value.
  public init(offsetAtUTC: @escaping @Sendable (_ utcMilliseconds: Double) -> Double) {
    self.offsetAtUTC = offsetAtUTC
  }

  /// ECMA-262 `LocalTZA`, derived from the UTC-to-offset function.
  public func localTZA(_ t: Double, isUTC: Bool) -> Double {
    if isUTC { return offsetAtUTC(t) }
    // `t` is a wall-clock value. The offset in force a day before and a day after bracket any single
    // transition near it; the wall-clock value lies in a gap or an overlap only when they differ.
    let before = offsetAtUTC(t - JSDate.msPerDay)
    let after = offsetAtUTC(t + JSDate.msPerDay)
    if offsetAtUTC(t - before) == before { return before }  // also the first occurrence in an overlap
    if after != before, offsetAtUTC(t - after) == after { return after }
    return before  // inside a gap: the offset before the transition
  }
}

/// ECMAScript Date semantics as V8 computes them: `Date.parse`, `Date.prototype.toISOString`, the local-time getters.
public enum JSDate {
  static let msPerDay = 86_400_000.0

  /// `Date.parse(s)` as V8 computes it; `nil` stands for NaN. Covers the ES Date Time String Format
  /// (`YYYY[-MM[-DD]][THH:mm[:ss[.sss]]][Z|±HH:mm]`, `±YYYYYY`, `T24:00`; date-only forms are UTC,
  /// date-time forms without an offset are LOCAL time) PLUS V8's legacy fallback parser
  /// (`Jan 1, 2026`, RFC 2822, `2026/01/01`, `01/02/2026`, `2026-1-1`, bare numbers, day roll-over
  /// `2026-02-30`), then ES TimeClip. A faithful port of V8's `DateParser` (src/date/dateparser*) and
  /// `ParseDateTimeString` (src/date/date.cc), including its quirks (`Date.parse("12")` is 2001-12-01, a NUL
  /// character ends the input, `Jan 5` has year 2001).
  /// NOTE: JavaScriptCore disagrees with V8 here (`2026-02-30` is NaN in JSC): this is V8's rule.
  public static func parse(_ s: JSString, in zone: any JSTimeZone) -> Double? {
    if let canonical = parseCanonicalISO(s.units) { return canonical }
    return parseGeneral(s, in: zone)
  }

  /// Whether `Date.parse(s)` is the `toISOString` form (`parseCanonicalISO` answers it), whose value and validity are
  /// the same in every time zone. A zone-less spelling is read as LOCAL time (ES `Date.parse`, date-time forms
  /// without an offset), so the instant, and the order of timeline items, depends on the zone.
  public static func isCanonicalISOString(_ s: JSString) -> Bool { parseCanonicalISO(s.units) != nil }

  /// `Date.parse` for the one spelling every Gnome write uses, `YYYY-MM-DDTHH:mm:ss.sssZ` (`toISOString` form,
  /// year 0000-9999), without the general scanner. It answers only when the text is exactly that shape with an
  /// uppercase `T` and `Z`, month 01-12, day 01-31, hour 00-23, minute and second 00-59 and three millisecond
  /// digits; V8's `ParseES5DateTime` then accepts it as UTC with those very fields (day 29-31 of a short month
  /// rolls over in `MakeDay`, as in `parseGeneral`: the arithmetic below is the same). Anything else is `nil`
  /// here and goes to `parseGeneral`; `DateTests` pins both paths to each other on shape-near inputs.
  static func parseCanonicalISO(_ u: [UInt16]) -> Double? {
    guard u.count == 24 else { return nil }
    return u.withUnsafeBufferPointer { text -> Double? in
      guard text[4] == 0x2D, text[7] == 0x2D, text[10] == 0x54, text[13] == 0x3A, text[16] == 0x3A, text[19] == 0x2E,
        text[23] == 0x5A
      else { return nil }
      // A unit minus U+0030 wraps to a large value unless it is a digit; the flag collects every non-digit.
      var notADigit = false
      func digit(_ index: Int) -> Int {
        let value = text[index] &- 0x30
        notADigit = notADigit || value > 9
        return Int(value)
      }
      func pair(_ index: Int) -> Int { digit(index) * 10 + digit(index + 1) }
      let year = pair(0) * 100 + pair(2)
      let month = pair(5)
      let day = pair(8)
      let hour = pair(11)
      let minute = pair(14)
      let second = pair(17)
      let millisecond = pair(20) * 10 + digit(22)
      guard !notADigit, month >= 1, month <= 12, day >= 1, day <= 31, hour <= 23, minute <= 59, second <= 59
      else { return nil }
      let days = Double(daysFromCivil(year: year, month: month - 1, day: day))
      let time = Double(hour) * 3_600_000 + Double(minute) * 60_000 + Double(second) * 1000 + Double(millisecond)
      return timeClip(days * msPerDay + time)
    }
  }

  /// The full `Date.parse`: V8's ES5 parser plus the legacy fallback, any zone.
  static func parseGeneral(_ s: JSString, in zone: any JSTimeZone) -> Double? {
    var parser = V8DateParser(s.units)
    guard let fields = parser.parse() else { return nil }
    guard abs(Double(fields.year)) <= 1_000_000 else { return nil }  // MakeDay: kMinYear...kMaxYear
    let days = Double(daysFromCivil(year: fields.year, month: fields.month, day: fields.day))
    let time =
      Double(fields.hour) * 3_600_000 + Double(fields.minute) * 60_000 + Double(fields.second) * 1000
      + Double(fields.millisecond)
    var date = days * msPerDay + time
    if let offsetSeconds = fields.utcOffsetSeconds {
      date -= Double(offsetSeconds) * 1000
    } else {
      // DateCache::kMaxTimeBeforeUTCInMs: kMaxTimeInMs + 10 days
      guard date >= -8_640_000_864_000_000, date <= 8_640_000_864_000_000 else { return nil }
      date -= zone.localTZA(date, isUTC: false)
    }
    return timeClip(date)
  }

  /// `!Number.isNaN(Date.parse(s))`
  public static func isParsable(_ s: JSString, in zone: any JSTimeZone) -> Bool { parse(s, in: zone) != nil }

  /// ECMA-262 `TimeClip`: nil (NaN) outside +-8.64e15 ms, otherwise the integral time value (never -0).
  static func timeClip(_ time: Double) -> Double? {
    guard time.isFinite, abs(time) <= 8.64e15 else { return nil }
    return time.rounded(.towardZero) + 0
  }

  /// `Date.prototype.toISOString`: `YYYY-MM-DDTHH:mm:ss.sssZ`, UTC, proleptic Gregorian
  /// (years outside 0...9999 use the `±YYYYYY` form). `nil` is the `RangeError: Invalid time value` JS throws
  /// for NaN, infinities and time values beyond +-8.64e15.
  public static func toISOString(_ ms: Double) -> JSString? {
    guard let t = timeClip(ms) else { return nil }
    let fields = civilFields(ofLocalTime: t)
    if (0...9999).contains(fields.year) {
      // Every date a clock produces: fill the 24 digits in place (the general path below formats each field as a
      // String and concatenates them, which cost more than the whole timeline parse of a task).
      return JSString(
        units: [UInt16](unsafeUninitializedCapacity: 24) { buffer, count in
          func put(_ value: Int, at index: Int, width: Int) {
            var rest = value
            for offset in stride(from: width - 1, through: 0, by: -1) {
              buffer[index + offset] = UInt16(0x30 + rest % 10)
              rest /= 10
            }
          }
          put(fields.year, at: 0, width: 4)
          buffer[4] = 0x2D
          put(fields.month + 1, at: 5, width: 2)
          buffer[7] = 0x2D
          put(fields.day, at: 8, width: 2)
          buffer[10] = 0x54
          put(fields.hour, at: 11, width: 2)
          buffer[13] = 0x3A
          put(fields.minute, at: 14, width: 2)
          buffer[16] = 0x3A
          put(fields.second, at: 17, width: 2)
          buffer[19] = 0x2E
          put(fields.millisecond, at: 20, width: 3)
          buffer[23] = 0x5A
          count = 24
        })
    }
    return toISOStringGeneral(fields)
  }

  /// The `±YYYYYY` form, and the reference spelling every other date must match.
  static func toISOStringGeneral(_ fields: CivilFields) -> JSString {
    var out = ""
    if (0...9999).contains(fields.year) {
      out += pad(fields.year, 4)
    } else {
      out += (fields.year < 0 ? "-" : "+") + pad(abs(fields.year), 6)
    }
    out += "-" + pad(fields.month + 1, 2) + "-" + pad(fields.day, 2)
    out += "T" + pad(fields.hour, 2) + ":" + pad(fields.minute, 2) + ":" + pad(fields.second, 2)
    out += "." + pad(fields.millisecond, 3) + "Z"
    return JSString(out)
  }

  /// `new Date().toISOString()` for a real clock. Precondition: `ms` is a finite time value within
  /// +-8.64e15 (the RangeError case of `Date.prototype.toISOString` is unreachable for a real clock; use
  /// `toISOString(_:)` when it is not).
  public static func isoString(epochMilliseconds ms: Double) -> JSString {
    guard let text = toISOString(ms) else { preconditionFailure("not a time value: \(ms)") }
    return text
  }

  /// The reference's `localStamp(date)`: `pad(getFullYear(), 4)-pad(getMonth()+1)-pad(getDate())T
  /// pad(getHours()):pad(getMinutes())` using the local-time getters of `zone`
  /// (`Date.prototype.getFullYear` etc., which apply `LocalTime(t) = t + LocalTZA(t, true)`). Minute
  /// precision, zero-padded, so two stamps compare correctly as strings. An invalid time value gives
  /// `0NaN-NaN-NaNTNaN:NaN`, exactly what the JS prints.
  public static func localStamp(epochMilliseconds ms: Double, in zone: any JSTimeZone) -> JSString {
    guard let t = timeClip(ms) else { return "0NaN-NaN-NaNTNaN:NaN" }
    let fields = civilFields(ofLocalTime: t + zone.localTZA(t, isUTC: true))
    return JSString(pad(fields.year, 4) + "-" + pad(fields.month + 1, 2) + "-" + pad(fields.day, 2) + "T")
      + JSString(pad(fields.hour, 2) + ":" + pad(fields.minute, 2))
  }

  /// `String(n).padStart(width, '0')` for an integer.
  private static func pad(_ n: Int, _ width: Int) -> String {
    JSNumber.toString(Double(n)).padStart(width, "0").string
  }

  // MARK: calendar arithmetic (ECMA-262 21.4.1: Day, TimeWithinDay, YearFromTime, MonthFromTime, DateFromTime)

  struct CivilFields {
    var year: Int
    var month: Int  // 0...11
    var day: Int  // 1...31
    var hour: Int
    var minute: Int
    var second: Int
    var millisecond: Int
  }

  /// Splits a (local or UTC) time value into proleptic Gregorian fields.
  static func civilFields(ofLocalTime t: Double) -> CivilFields {
    let total = Int(t.rounded(.towardZero))
    var days = total / 86_400_000
    var inDay = total % 86_400_000
    if inDay < 0 {
      inDay += 86_400_000
      days -= 1
    }
    // civil_from_days (Howard Hinnant), shifted so that 0000-03-01 is day 0
    let z = days + 719_468
    let era = (z >= 0 ? z : z - 146_096) / 146_097
    let dayOfEra = z - era * 146_097
    let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
    let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
    let monthPrime = (5 * dayOfYear + 2) / 153
    let day = dayOfYear - (153 * monthPrime + 2) / 5 + 1
    let month = monthPrime < 10 ? monthPrime + 3 : monthPrime - 9  // 1...12
    let year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
    return CivilFields(
      year: year, month: month - 1, day: day, hour: inDay / 3_600_000, minute: inDay / 60_000 % 60,
      second: inDay / 1000 % 60, millisecond: inDay % 1000)
  }

  /// Days since 1970-01-01 of the given proleptic Gregorian date (`month` 0...11): ECMA-262 `MakeDay` for
  /// in-range arguments.
  static func daysFromCivil(year: Int, month: Int, day: Int) -> Int {
    let m = month + 1
    let y = m <= 2 ? year - 1 : year
    let era = (y >= 0 ? y : y - 399) / 400
    let yearOfEra = y - era * 400
    let dayOfYear = (153 * (m > 2 ? m - 3 : m + 9) + 2) / 5 + day - 1
    let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
    return era * 146_097 + dayOfEra - 719_468
  }
}

// MARK: - V8 DateParser port

/// Sentinel V8 uses for "no value yet" in the composers (`kNone = kMaxInt`).
private let none = Int(Int32.max)

private enum KeywordType {
  case invalid, monthName, timeZoneName, timeSeparator, amPm
}

/// V8 `DateParser::KeywordTable`: three-letter prefixes (lower case, zero padded) with type and value.
private let keywordTable: [(prefix: [UInt32], type: KeywordType, value: Int)] = [
  (Array("jan".unicodeScalars.map(\.value)), .monthName, 1),
  (Array("feb".unicodeScalars.map(\.value)), .monthName, 2),
  (Array("mar".unicodeScalars.map(\.value)), .monthName, 3),
  (Array("apr".unicodeScalars.map(\.value)), .monthName, 4),
  (Array("may".unicodeScalars.map(\.value)), .monthName, 5),
  (Array("jun".unicodeScalars.map(\.value)), .monthName, 6),
  (Array("jul".unicodeScalars.map(\.value)), .monthName, 7),
  (Array("aug".unicodeScalars.map(\.value)), .monthName, 8),
  (Array("sep".unicodeScalars.map(\.value)), .monthName, 9),
  (Array("oct".unicodeScalars.map(\.value)), .monthName, 10),
  (Array("nov".unicodeScalars.map(\.value)), .monthName, 11),
  (Array("dec".unicodeScalars.map(\.value)), .monthName, 12),
  ([0x61, 0x6D, 0], .amPm, 0),  // am
  ([0x70, 0x6D, 0], .amPm, 12),  // pm
  ([0x75, 0x74, 0], .timeZoneName, 0),  // ut
  (Array("utc".unicodeScalars.map(\.value)), .timeZoneName, 0),
  ([0x7A, 0, 0], .timeZoneName, 0),  // z
  (Array("gmt".unicodeScalars.map(\.value)), .timeZoneName, 0),
  (Array("cdt".unicodeScalars.map(\.value)), .timeZoneName, -5),
  (Array("cst".unicodeScalars.map(\.value)), .timeZoneName, -6),
  (Array("edt".unicodeScalars.map(\.value)), .timeZoneName, -4),
  (Array("est".unicodeScalars.map(\.value)), .timeZoneName, -5),
  (Array("mdt".unicodeScalars.map(\.value)), .timeZoneName, -6),
  (Array("mst".unicodeScalars.map(\.value)), .timeZoneName, -7),
  (Array("pdt".unicodeScalars.map(\.value)), .timeZoneName, -7),
  (Array("pst".unicodeScalars.map(\.value)), .timeZoneName, -8),
  ([0x74, 0, 0], .timeSeparator, 0),  // t
]

private enum DateToken {
  case invalid
  case unknown
  case whitespace
  case endOfInput
  case number(value: Int, length: Int)
  case symbol(UInt32)
  case keyword(KeywordType, value: Int, length: Int)

  var isEndOfInput: Bool { if case .endOfInput = self { true } else { false } }
  var isInvalid: Bool { if case .invalid = self { true } else { false } }
  var isWhitespace: Bool { if case .whitespace = self { true } else { false } }
  var isNumber: Bool { if case .number = self { true } else { false } }
  var isKeyword: Bool { if case .keyword = self { true } else { false } }
  var number: Int { if case .number(let v, _) = self { v } else { 0 } }
  var length: Int {
    switch self {
    case .number(_, let l), .keyword(_, _, let l): l
    default: 0
    }
  }
  func isSymbol(_ c: Character) -> Bool {
    if case .symbol(let s) = self { s == c.unicodeScalars.first?.value } else { false }
  }
  var isAsciiSign: Bool { isSymbol("+") || isSymbol("-") }
  /// `44 - symbol`: +1 for '+', -1 for '-'.
  var asciiSign: Int { if case .symbol(let s) = self { 44 - Int(s) } else { 0 } }
  func isKeywordType(_ t: KeywordType) -> Bool { if case .keyword(let k, _, _) = self { k == t } else { false } }
  var isKeywordZ: Bool { isKeywordType(.timeZoneName) && length == 1 }
  func isFixedLengthNumber(_ n: Int) -> Bool { isNumber && length == n }
}

/// `DateParser::InputReader` + `DateStringTokenizer`: one token of look-ahead.
private struct DateScanner {
  private let units: [UInt16]
  private var index = 0
  private var ch: UInt32 = 0
  private(set) var peek: DateToken = .endOfInput

  init(_ units: [UInt16]) {
    self.units = units
    advance()
    peek = scan()
  }

  private mutating func advance() {
    ch = index < units.count ? UInt32(units[index]) : 0
    index += 1
  }

  /// `Next()`: returns the look-ahead token and scans the following one.
  mutating func next() -> DateToken {
    let result = peek
    peek = scan()
    return result
  }

  mutating func skipSymbol(_ c: Character) -> Bool {
    if peek.isSymbol(c) {
      peek = scan()
      return true
    }
    return false
  }

  private static func isDigit(_ c: UInt32) -> Bool { c >= 0x30 && c <= 0x39 }
  /// The reader's white-space class. Measured against V8 (Node 26.8.1): it is the ECMAScript WhiteSpace +
  /// LineTerminator set MINUS U+2028 / U+2029, which the date parser treats as ordinary word characters.
  private static func isWhitespace(_ c: UInt32) -> Bool {
    c <= 0xFFFF && c != 0x2028 && c != 0x2029 && JSRegexClass.isSpace(UInt16(c))
  }

  private mutating func skip(_ c: UInt32) -> Bool {
    if ch == c {
      advance()
      return true
    }
    return false
  }

  /// `ReadUnsignedNumeral`: leading zeros skipped, at most 9 significant digits counted.
  private mutating func readUnsignedNumeral() -> Int {
    var n = 0
    var i = 0
    while ch == 0x30 { advance() }
    while DateScanner.isDigit(ch) {
      if i < 9 { n = n * 10 + Int(ch) - 0x30 }
      i += 1
      advance()
    }
    return n
  }

  private mutating func scan() -> DateToken {
    let start = index
    if ch == 0 { return .endOfInput }
    if DateScanner.isDigit(ch) {
      let n = readUnsignedNumeral()
      return .number(value: n, length: index - start)
    }
    for symbol in [0x3A, 0x2D, 0x2B, 0x2E, 0x29] as [UInt32] where skip(symbol) { return .symbol(symbol) }
    if ch >= 0x41 && !DateScanner.isWhitespace(ch) {
      var prefix: [UInt32] = [0, 0, 0]
      var length = 0
      while ch >= 0x41 && !DateScanner.isWhitespace(ch) {
        if length < 3 { prefix[length] = ch | 0x20 }
        advance()
        length += 1
      }
      for entry in keywordTable where entry.prefix == prefix && (length <= 3 || entry.type == .monthName) {
        return .keyword(entry.type, value: entry.value, length: length)
      }
      return .keyword(.invalid, value: 0, length: length)
    }
    if DateScanner.isWhitespace(ch) {
      advance()
      return .whitespace
    }
    if ch == 0x28 {  // '(': a parenthesized comment, nesting counted
      var balance = 0
      repeat {
        if ch == 0x29 {
          balance -= 1
        } else if ch == 0x28 {
          balance += 1
        }
        advance()
      } while balance > 0 && ch != 0
      return .unknown
    }
    advance()
    return .unknown
  }
}

private struct DayComposer {
  var comp = [0, 0, 0]
  var index = 0
  var namedMonth = none
  var isISODate = false

  var isEmpty: Bool { index == 0 }
  static func isMonth(_ x: Int) -> Bool { (1...12).contains(x) }
  static func isDay(_ x: Int) -> Bool { (1...31).contains(x) }

  mutating func add(_ n: Int) -> Bool {
    guard index < 3 else { return false }
    comp[index] = n
    index += 1
    return true
  }

  /// `DayComposer::Write`. Note V8 pads the unset components to 1 and thereby sets `index_` to 3 BEFORE the
  /// `index_ == 3` / `index_ == 1` tests below: those tests are on the padded count, which is what makes
  /// `Date.parse("12")` December 1st of year 2001 (day 1, "year" component 1).
  mutating func write() -> (year: Int, month: Int, day: Int)? {
    guard index >= 1 else { return nil }
    while index < 3 {
      comp[index] = 1
      index += 1
    }
    var year = 0
    var month = none
    var day = none
    if namedMonth == none {
      if isISODate || (index == 3 && !DayComposer.isDay(comp[0])) {
        year = comp[0]
        month = comp[1]
        day = comp[2]
      } else {
        month = comp[0]
        day = comp[1]
        if index == 3 { year = comp[2] }
      }
    } else {
      month = namedMonth
      if index == 1 {
        day = comp[0]
      } else if !DayComposer.isDay(comp[0]) {
        year = comp[0]
        day = comp[1]
      } else {
        day = comp[0]
        year = comp[1]
      }
    }
    if !isISODate {
      if (0...49).contains(year) {
        year += 2000
      } else if (50...99).contains(year) {
        year += 1900
      }
    }
    guard DayComposer.isMonth(month), DayComposer.isDay(day) else { return nil }
    return (year, month - 1, day)
  }
}

private struct TimeComposer {
  var comp = [0, 0, 0, 0]
  var index = 0
  var hourOffset = none

  var isEmpty: Bool { index == 0 }
  static func isMinute(_ x: Int) -> Bool { (0...59).contains(x) }
  static func isHour(_ x: Int) -> Bool { (0...23).contains(x) }
  static func isSecond(_ x: Int) -> Bool { (0...59).contains(x) }
  private static func isHour12(_ x: Int) -> Bool { (0...12).contains(x) }
  private static func isMillisecond(_ x: Int) -> Bool { (0...999).contains(x) }

  func isExpecting(_ n: Int) -> Bool {
    (index == 1 && TimeComposer.isMinute(n)) || (index == 2 && TimeComposer.isSecond(n))
      || (index == 3 && TimeComposer.isMillisecond(n))
  }

  @discardableResult
  mutating func add(_ n: Int) -> Bool {
    guard index < 4 else { return false }
    comp[index] = n
    index += 1
    return true
  }

  @discardableResult
  mutating func addFinal(_ n: Int) -> Bool {
    guard add(n) else { return false }
    while index < 4 {
      comp[index] = 0
      index += 1
    }
    return true
  }

  mutating func write() -> (hour: Int, minute: Int, second: Int, millisecond: Int)? {
    while index < 4 {
      comp[index] = 0
      index += 1
    }
    var hour = comp[0]
    let minute = comp[1]
    let second = comp[2]
    let millisecond = comp[3]
    if hourOffset != none {
      guard TimeComposer.isHour12(hour) else { return nil }
      hour %= 12
      hour += hourOffset
    }
    if !TimeComposer.isHour(hour) || !TimeComposer.isMinute(minute) || !TimeComposer.isSecond(second)
      || !TimeComposer.isMillisecond(millisecond)
    {
      // A 24th hour is allowed if minutes, seconds, and milliseconds are 0
      if hour != 24 || minute != 0 || second != 0 || millisecond != 0 { return nil }
    }
    return (hour, minute, second, millisecond)
  }
}

private struct TimeZoneComposer {
  var sign = none
  var hour = none
  var minute = none

  var isEmpty: Bool { hour == none }
  var isUTC: Bool { hour == 0 && minute == 0 }

  mutating func set(_ offsetInHours: Int) {
    sign = offsetInHours < 0 ? -1 : 1
    hour = offsetInHours * sign
    minute = 0
  }
  mutating func setSign(_ s: Int) { sign = s < 0 ? -1 : 1 }
  func isExpecting(_ n: Int) -> Bool { hour != none && minute == none && TimeComposer.isMinute(n) }

  /// `TimeZoneComposer::Write`: the offset in seconds, `.some(nil)` when there is no zone (local time),
  /// `nil` on failure. `hour * 3600U + minute * 60U` is unsigned 32-bit arithmetic in V8 and may wrap.
  mutating func write() -> Int?? {
    guard sign != none else { return .some(nil) }
    if hour == none { hour = 0 }
    if minute == none { minute = 0 }
    let totalSeconds = UInt32(truncatingIfNeeded: hour) &* 3600 &+ UInt32(truncatingIfNeeded: minute) &* 60
    guard totalSeconds <= UInt32(Int32.max) else { return nil }  // Smi::kMaxValue
    return .some(sign < 0 ? -Int(totalSeconds) : Int(totalSeconds))
  }
}

private struct V8DateParser {
  private var scanner: DateScanner
  private var day = DayComposer()
  private var time = TimeComposer()
  private var tz = TimeZoneComposer()

  struct Fields {
    var year: Int
    var month: Int
    var day: Int
    var hour: Int
    var minute: Int
    var second: Int
    var millisecond: Int
    /// nil: no zone designator (local time)
    var utcOffsetSeconds: Int?
  }

  init(_ units: [UInt16]) { scanner = DateScanner(units) }

  /// `DateParser::ReadMilliseconds`: the first three significant digits of the numeral, scaled.
  private static func milliseconds(of token: DateToken) -> Int {
    var number = token.number
    var length = token.length
    if length < 3 {
      if length == 1 {
        number *= 100
      } else if length == 2 {
        number *= 10
      }
    } else if length > 3 {
      if length > 9 { length = 9 }
      var factor = 1
      repeat {
        factor *= 10
        length -= 1
      } while length > 3
      number /= factor
    }
    return number
  }

  mutating func parse() -> Fields? {
    let unhandled = parseES5DateTime()
    if unhandled.isInvalid { return nil }
    var hasReadNumber = !day.isEmpty
    var token = unhandled
    while !token.isEndOfInput {
      if token.isNumber {
        hasReadNumber = true
        let n = token.number
        if scanner.skipSymbol(":") {
          if scanner.skipSymbol(":") {
            // n + "::"
            if !time.isEmpty { return nil }
            time.add(n)
            time.add(0)
          } else {
            // n + ":"
            if !time.add(n) { return nil }
            if scanner.peek.isSymbol(".") { _ = scanner.next() }
          }
        } else if scanner.skipSymbol(".") && time.isExpecting(n) {
          time.add(n)
          if !scanner.peek.isNumber { return nil }
          let ms = V8DateParser.milliseconds(of: scanner.next())
          if ms < 0 { return nil }
          time.addFinal(ms)
        } else if tz.isExpecting(n) {
          tz.minute = n
        } else if time.isExpecting(n) {
          time.addFinal(n)
          // Require end, white space, "Z", "+" or "-" immediately after finalizing time.
          let peek = scanner.peek
          if !peek.isEndOfInput && !peek.isWhitespace && !peek.isKeywordZ && !peek.isAsciiSign { return nil }
        } else {
          if !day.add(n) { return nil }
          _ = scanner.skipSymbol("-")
        }
      } else if case .keyword(let type, let value, _) = token {
        // Parse a "word" (sequence of chars >= 'A').
        if type == .amPm && !time.isEmpty {
          time.hourOffset = value
        } else if type == .monthName {
          day.namedMonth = value
          _ = scanner.skipSymbol("-")
        } else if type == .timeZoneName && hasReadNumber {
          tz.set(value)
        } else {
          // Garbage words are illegal if a number has been read.
          if hasReadNumber { return nil }
          // The first number has to be separated from garbage words by whitespace or other separators.
          if scanner.peek.isNumber { return nil }
        }
      } else if token.isAsciiSign && (tz.isUTC || !time.isEmpty) {
        // Parse UTC offset (only after UTC or time).
        tz.setSign(token.asciiSign)
        var n = 0
        var length = 0
        if scanner.peek.isNumber {
          let nextToken = scanner.next()
          length = nextToken.length
          n = nextToken.number
        }
        hasReadNumber = true
        if scanner.peek.isSymbol(":") {
          tz.hour = n
          tz.minute = none
        } else if length == 2 || length == 1 {
          // Handle time zones like GMT-8
          tz.hour = n
          tz.minute = 0
        } else if length == 4 || length == 3 {
          // Looks like the hhmm format
          tz.hour = n / 100
          tz.minute = n % 100
        } else {
          // No need to accept time zones like GMT-12345
          return nil
        }
      } else if (token.isAsciiSign || token.isSymbol(")")) && hasReadNumber {
        // Extra sign or ')' is illegal if a number has been read.
        return nil
      } else {
        // Ignore other characters and whitespace.
      }
      token = scanner.next()
    }
    guard let date = day.write(), let clock = time.write(), let offset = tz.write() else { return nil }
    return Fields(
      year: date.year, month: date.month, day: date.day, hour: clock.hour, minute: clock.minute,
      second: clock.second, millisecond: clock.millisecond, utcOffsetSeconds: offset)
  }

  /// `DateParser::ParseES5DateTime`: as far as the ES Date Time String Format goes; returns the first token
  /// it could not handle (`.endOfInput` when the whole string was ISO, `.invalid` when it is not a date).
  private mutating func parseES5DateTime() -> DateToken {
    // Parse mandatory date: [('-'|'+')yy]yyyy[':'MM[':'DD]]
    if scanner.peek.isAsciiSign {
      // Keep the sign token. We use it later to decide if the time-zone is local or not.
      let signToken = scanner.next()
      if !scanner.peek.isFixedLengthNumber(6) { return signToken }
      let sign = signToken.asciiSign
      let year = scanner.next().number
      if sign < 0 && year == 0 { return signToken }
      _ = day.add(sign * year)
    } else if scanner.peek.isFixedLengthNumber(4) {
      _ = day.add(scanner.next().number)
    } else {
      return scanner.next()
    }
    if scanner.skipSymbol("-") {
      if !scanner.peek.isFixedLengthNumber(2) || !DayComposer.isMonth(scanner.peek.number) { return scanner.next() }
      _ = day.add(scanner.next().number)
      if scanner.skipSymbol("-") {
        if !scanner.peek.isFixedLengthNumber(2) || !DayComposer.isDay(scanner.peek.number) { return scanner.next() }
        _ = day.add(scanner.next().number)
      }
    }
    // Check for optional time.
    if !scanner.peek.isKeywordType(.timeSeparator) {
      if !scanner.peek.isEndOfInput { return scanner.next() }
    } else {
      // ES5 Date Time String time part is present.
      _ = scanner.next()
      if !scanner.peek.isFixedLengthNumber(2) || !(0...24).contains(scanner.peek.number) { return .invalid }
      // Allow 24:00[:00[.000]], but no other time starting with 24.
      let hourIs24 = scanner.peek.number == 24
      time.add(scanner.next().number)
      if !scanner.skipSymbol(":") { return .invalid }
      if !scanner.peek.isFixedLengthNumber(2) || !TimeComposer.isMinute(scanner.peek.number)
        || (hourIs24 && scanner.peek.number > 0)
      {
        return .invalid
      }
      time.add(scanner.next().number)
      if scanner.skipSymbol(":") {
        if !scanner.peek.isFixedLengthNumber(2) || !TimeComposer.isSecond(scanner.peek.number)
          || (hourIs24 && scanner.peek.number > 0)
        {
          return .invalid
        }
        time.add(scanner.next().number)
        if scanner.skipSymbol(".") {
          if !scanner.peek.isNumber || (hourIs24 && scanner.peek.number > 0) { return .invalid }
          // Allow more or less than the mandated three digits.
          time.add(V8DateParser.milliseconds(of: scanner.next()))
        }
      }
      // Check for optional timezone designation: 'Z' | ('+'|'-')hh':'mm
      if scanner.peek.isKeywordZ {
        _ = scanner.next()
        tz.set(0)
      } else if scanner.peek.isSymbol("+") || scanner.peek.isSymbol("-") {
        tz.setSign(scanner.next().asciiSign)
        if scanner.peek.isFixedLengthNumber(4) {
          // hhmm extension syntax.
          let hourMinute = scanner.next().number
          let hour = hourMinute / 100
          let minute = hourMinute % 100
          if !TimeComposer.isHour(hour) || !TimeComposer.isMinute(minute) { return .invalid }
          tz.hour = hour
          tz.minute = minute
        } else {
          // hh:mm standard syntax.
          if !scanner.peek.isFixedLengthNumber(2) || !TimeComposer.isHour(scanner.peek.number) { return .invalid }
          tz.hour = scanner.next().number
          if !scanner.skipSymbol(":") { return .invalid }
          if !scanner.peek.isFixedLengthNumber(2) || !TimeComposer.isMinute(scanner.peek.number) { return .invalid }
          tz.minute = scanner.next().number
        }
      }
      if !scanner.peek.isEndOfInput { return .invalid }
    }
    // Successfully parsed ES5 Date Time String. "When the time zone offset is absent, date-only forms are
    // interpreted as a UTC time and date-time forms are interpreted as a local time."
    if tz.isEmpty && time.isEmpty { tz.set(0) }
    day.isISODate = true
    return .endOfInput
  }
}
