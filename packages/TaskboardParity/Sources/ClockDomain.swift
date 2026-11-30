// The set of instants a comparison treats as "this run's clock", so they can be alpha-renamed (see
// Normalizer). Two shapes, one type:
//   - ticks:  `base + n * step`, the FROZEN clock of the conformance harness (freeze.cjs);
//   - window: every instant inside one interval, for two servers that both read the REAL clock (`doctor --shadow`).
//
// This file deliberately does not use JSCompat: the checker must not depend on the code under test.

/// The set of instants the clock can have produced, in exact `toISOString()` form
/// (`YYYY-MM-DDTHH:MM:SS.mmmZ`).
///
/// `init(baseEpochMilliseconds:stepMilliseconds:)`: `base + n * step` for `0 <= n < maxTicks`. Seed data that
/// merely looks like a timestamp (hand-written fixtures such as `2026-01-03T00:00:00.000Z`) is outside the set and
/// is compared verbatim. A fixture that happens to coincide with an early tick would be renamed too; the harness
/// avoids that by keeping seeded history older than the clock base (see s10.mjs), and a collision shows up as a
/// mismatch, never as a silent pass.
///
/// `init(windowStart:end:margin:)`: every instant in `[start - margin, end + margin]`. Two servers on the real
/// clock never agree on the millisecond, so the instants one run produced are renamed by first appearance and
/// older seeded data (outside the window) is still compared verbatim.
public struct ClockDomain: Sendable, Hashable {
  private enum Shape: Sendable, Hashable {
    case ticks(base: Double, step: Double, maxTicks: Int)
    case window(lower: Double, upper: Double)
  }

  private let shape: Shape

  public init(baseEpochMilliseconds: Double, stepMilliseconds: Double, maxTicks: Int = 4096) {
    shape = .ticks(base: baseEpochMilliseconds, step: stepMilliseconds, maxTicks: maxTicks)
  }

  /// A window of real time: `start` and `end` are the run's own bounds (epoch milliseconds), `margin` widens both
  /// (default two minutes, for clock skew between the two processes and slow starts).
  public init(
    windowStartEpochMilliseconds start: Double, endEpochMilliseconds end: Double, marginMilliseconds: Double = 120_000
  ) {
    shape = .window(lower: start - marginMilliseconds, upper: end + marginMilliseconds)
  }

  /// Every ISO string a ticking clock can produce, for set membership. Empty for a window.
  func isoStrings() -> Set<String> {
    guard case .ticks(let base, let step, let maxTicks) = shape else { return [] }
    var all = Set<String>()
    for tick in 0..<maxTicks {
      all.insert(Self.iso(base: base + Double(tick) * step))
    }
    return all
  }

  /// True when `value` (a 24-character `toISOString` form) lies inside a window domain. Always false for ticks.
  func windowContains(_ value: String) -> Bool {
    guard case .window(let lower, let upper) = shape, let ms = Self.epochMilliseconds(ofISO: value) else {
      return false
    }
    return ms >= lower && ms <= upper
  }

  var isWindow: Bool {
    if case .window = shape { return true }
    return false
  }

  /// `Date.prototype.toISOString` for years 0000-9999 (independent of JSCompat on purpose).
  public static func iso(base ms: Double) -> String {
    let total = Int64(ms)
    var days = total / 86_400_000
    var rem = total % 86_400_000
    if rem < 0 {
      rem += 86_400_000
      days -= 1
    }
    // civil-from-days (Howard Hinnant)
    let z = days + 719_468
    let era = (z >= 0 ? z : z - 146_096) / 146_097
    let doe = z - era * 146_097
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
    let mp = (5 * doy + 2) / 153
    let day = doy - (153 * mp + 2) / 5 + 1
    let month = mp < 10 ? mp + 3 : mp - 9
    let year = yoe + era * 400 + (month <= 2 ? 1 : 0)
    let hour = rem / 3_600_000
    let minute = rem % 3_600_000 / 60_000
    let second = rem % 60_000 / 1000
    let milli = rem % 1000
    func pad(_ v: Int64, _ width: Int) -> String {
      let s = String(v)
      return String(repeating: "0", count: max(0, width - s.count)) + s
    }
    return
      "\(pad(year, 4))-\(pad(month, 2))-\(pad(day, 2))T\(pad(hour, 2)):\(pad(minute, 2)):\(pad(second, 2)).\(pad(milli, 3))Z"
  }

  /// The inverse of `iso(base:)` for the exact `YYYY-MM-DDTHH:MM:SS.mmmZ` form; nil for anything else.
  public static func epochMilliseconds(ofISO text: String) -> Double? {
    let u = Array(text.utf8)
    guard u.count == 24, u[4] == 0x2D, u[7] == 0x2D, u[10] == 0x54, u[13] == 0x3A, u[16] == 0x3A, u[19] == 0x2E,
      u[23] == 0x5A
    else { return nil }
    func number(_ range: Range<Int>) -> Int64? {
      var value: Int64 = 0
      for index in range {
        guard u[index] >= 0x30, u[index] <= 0x39 else { return nil }
        value = value * 10 + Int64(u[index] - 0x30)
      }
      return value
    }
    guard let year = number(0..<4), let month = number(5..<7), let day = number(8..<10), let hour = number(11..<13),
      let minute = number(14..<16), let second = number(17..<19), let milli = number(20..<23),
      (1...12).contains(month), (1...31).contains(day), hour < 24, minute < 60, second < 60
    else { return nil }
    // days-from-civil (Howard Hinnant)
    let y = month <= 2 ? year - 1 : year
    let era = (y >= 0 ? y : y - 399) / 400
    let yoe = y - era * 400
    let mp = month > 2 ? month - 3 : month + 9
    let doy = (153 * mp + 2) / 5 + day - 1
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
    let days = era * 146_097 + doe - 719_468
    return Double(days * 86_400_000 + hour * 3_600_000 + minute * 60_000 + second * 1000 + milli)
  }
}
