import Testing

@testable import JSCompat

/// `toISOString` fills its 24 digits in place for years 0000-9999 and formats field by field otherwise.
@Suite("JSDate.toISOString fast path")
struct DateISOStringPathTests {
  static func general(_ ms: Double) -> JSString? {
    guard let t = JSDate.timeClip(ms) else { return nil }
    return JSDate.toISOStringGeneral(JSDate.civilFields(ofLocalTime: t))
  }

  @Test func agreesWithTheFieldByFieldFormatter() {
    var rng = JSONDifferentialTests.Random(state: 31)
    var samples: [Double] = [
      0, -1, 1, 0.5, -0.5, 999, 1000, 86_399_999, 86_400_000, -86_400_000, 951_782_400_000, 1_764_500_000_000,
      // year 0000 / 9999 and the edges around them
      -62_167_219_200_000, -62_167_219_200_001, -62_167_219_199_999, 253_402_300_799_999, 253_402_300_800_000,
      253_402_300_799_998.5, 8.64e15, -8.64e15, 8.64e15 + 1, .nan, .infinity,
    ]
    for _ in 0..<20_000 {
      let magnitude = [1e3, 1e6, 1e9, 1e11, 1e12, 3e12, 2.6e14, 8.64e15][rng.next(8)]
      samples.append((Double(rng.next(2_000_000)) / 1_000_000 * 2 - 1) * magnitude)
    }
    for ms in samples {
      let fast = JSDate.toISOString(ms)
      let reference = Self.general(ms)
      #expect(fast == reference, "\(ms): \(String(describing: fast)) vs \(String(describing: reference))")
    }
    #expect(JSDate.toISOString(0)?.string == "1970-01-01T00:00:00.000Z")
    #expect(JSDate.toISOString(253_402_300_799_999)?.string == "9999-12-31T23:59:59.999Z")
    #expect(JSDate.toISOString(253_402_300_800_000)?.string == "+010000-01-01T00:00:00.000Z")
    #expect(JSDate.toISOString(-62_167_219_200_000)?.string == "0000-01-01T00:00:00.000Z")
    #expect(JSDate.toISOString(-62_167_219_200_001)?.string == "-000001-12-31T23:59:59.999Z")
  }
}
