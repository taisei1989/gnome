import Testing

@testable import JSCompat

/// `JSDate.parse` answers the `toISOString` spelling itself; everything else goes to the general V8 port. The
/// vectors in `DateTests` pin the combination against Node, this pins the two paths to each other on shape-near
/// input (every field at and past its boundary, then corrupted text).
@Suite("JSDate canonical fast path")
struct DateCanonicalPathTests {
  static let zones: [any JSTimeZone] = [
    .utc, JSFixedOffsetTimeZone(offsetMilliseconds: 9 * 3_600_000),
    JSFixedOffsetTimeZone(offsetMilliseconds: -5 * 3_600_000),
  ]

  static func text(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int, _ ms: Int)
    -> String
  {
    func pad(_ n: Int, _ width: Int) -> String {
      String(repeating: "0", count: max(0, width - String(n).count)) + String(n)
    }
    let date = "\(pad(year, 4))-\(pad(month, 2))-\(pad(day, 2))"
    return date + "T\(pad(hour, 2)):\(pad(minute, 2)):\(pad(second, 2)).\(pad(ms, 3))Z"
  }

  /// Compares the fast answer with the general parser's wherever the fast path answers; returns whether it did.
  @discardableResult
  static func check(_ units: [UInt16], _ note: @autoclosure () -> String) -> Bool {
    guard let fast = JSDate.parseCanonicalISO(units) else { return false }
    for zone in zones {
      let general = JSDate.parseGeneral(JSString(units: units), in: zone)
      #expect(general?.bitPattern == fast.bitPattern, "\(note()): fast \(fast) general \(String(describing: general))")
    }
    return true
  }

  @Test func everyFieldBoundaryAgrees() {
    var answered = 0
    for year in [0, 1, 99, 100, 1969, 1970, 1999, 2000, 2024, 2026, 9999] {
      for month in 0...13 {
        for day in [0, 1, 28, 29, 30, 31, 32] {
          let units = Array(Self.text(year, month, day, 12, 30, 45, 678).utf16)
          let expected = (1...12).contains(month) && (1...31).contains(day)
          #expect(Self.check(units, "\(year)-\(month)-\(day)") == expected)
          if expected { answered += 1 }
        }
      }
    }
    for hour in [0, 1, 12, 23, 24, 25, 99] {
      for minute in [0, 1, 59, 60, 99] {
        for second in [0, 1, 59, 60, 99] {
          for ms in [0, 1, 999] {
            let units = Array(Self.text(2026, 2, 3, hour, minute, second, ms).utf16)
            let expected = hour <= 23 && minute <= 59 && second <= 59
            #expect(Self.check(units, "\(hour):\(minute):\(second).\(ms)") == expected)
          }
        }
      }
    }
    #expect(answered > 500)
  }

  @Test func corruptedCanonicalTextAgrees() {
    var rng = JSONDifferentialTests.Random(state: 21)
    let base = Array("2026-01-02T03:04:05.678Z".utf16)
    let pool: [UInt16] = Array("0123456789TZtz-:.+ xA".utf16) + [0xFF, 0x00, 0xFF10]
    var answered = 0
    for round in 0..<20_000 {
      var units = base
      for _ in 0..<(1 + rng.next(3)) {
        switch rng.next(4) {
        case 0: units[rng.next(units.count)] = rng.pick(pool)
        case 1: units.insert(rng.pick(pool), at: rng.next(units.count + 1))
        case 2: if units.count > 1 { units.remove(at: rng.next(units.count)) }
        default: units[rng.next(units.count)] = 0x30 + UInt16(rng.next(10))
        }
      }
      if Self.check(units, "round \(round): \(String(decoding: units, as: UTF16.self))") { answered += 1 }
    }
    #expect(answered > 1000)
  }

  @Test func theFastPathIsExactlyTheShape() {
    for text in [
      "2026-01-02T03:04:05.678Z", "2026-01-02t03:04:05.678Z", "2026-01-02T03:04:05.678z", "2026-01-02T03:04:05.67Z",
      "2026-01-02T03:04:05.6789Z", "2026-01-02T03:04:05Z", "2026-01-02T03:04:05.678", "2026-01-02 03:04:05.678Z",
      "2026-01-02T03:04:05.678+00:00", "+002026-01-02T03:04:05.678Z", "2026-01-02", "", "2026-01-02T24:00:00.000Z",
    ] {
      let fast = JSDate.parseCanonicalISO(Array(text.utf16))
      #expect((fast != nil) == (text == "2026-01-02T03:04:05.678Z"), "\(text)")
      let combined = JSDate.parse(JSString(text), in: .utc)
      #expect(combined?.bitPattern == JSDate.parseGeneral(JSString(text), in: .utc)?.bitPattern, "\(text)")
    }
    #expect(JSDate.parseCanonicalISO(Array("1970-01-01T00:00:00.000Z".utf16)) == 0)
    #expect(JSDate.parseCanonicalISO(Array("2026-01-02T03:04:05.678Z".utf16)) == 1_767_323_045_678)
  }
}
