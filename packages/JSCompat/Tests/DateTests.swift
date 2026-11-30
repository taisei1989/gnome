import Foundation
import Testing

@testable import JSCompat

struct DateVectors: Decodable, Sendable {
  struct NullableDouble: Decodable, Sendable {
    let value: Double?
    init(from decoder: any Decoder) throws {
      let container = try decoder.singleValueContainer()
      value = container.decodeNil() ? nil : try container.decode(Double.self)
    }
  }
  struct Zone: Decodable, Sendable {
    let id: String
    let initialMs: Double
    let transitions: [[Double]]  // [utcMs, offsetMsAfter]
    let finalMs: Double
  }
  struct Parse: Decodable, Sendable {
    let `in`: VString
    let expect: [String: NullableDouble]
  }
  struct Iso: Decodable, Sendable {
    let n: String
    let out: String?
  }
  struct Stamp: Decodable, Sendable {
    let n: String
    let expect: [String: String]
  }

  let zones: [Zone]
  let parse: [Parse]
  let isoString: [Iso]
  let localStamp: [Stamp]

  /// The oracle's own offsets for one zone as a `JSTimeZone`: the UTC-to-offset function is a transition table
  /// scanned from Node, so the local-to-UTC direction under test is the library's (`JSUTCOffsetTimeZone`).
  func zone(_ id: String) -> any JSTimeZone {
    guard let zone = zones.first(where: { $0.id == id }) else { return JSFixedOffsetTimeZone(offsetMilliseconds: .nan) }
    let times = zone.transitions.map { $0[0] }
    let offsets = zone.transitions.map { $0[1] }
    let initial = zone.initialMs
    return JSUTCOffsetTimeZone { t in
      // last transition at or before t
      var low = 0
      var high = times.count
      while low < high {
        let mid = (low + high) / 2
        if times[mid] <= t { low = mid + 1 } else { high = mid }
      }
      return low == 0 ? initial : offsets[low - 1]
    }
  }
}

@Suite("JSDate")
struct DateTests {
  @Test func fixedZonesReportTheirOffset() {
    let tokyo = JSFixedOffsetTimeZone(offsetMilliseconds: 9 * 3_600_000)
    #expect(tokyo.localTZA(0, isUTC: true) == 32_400_000)
    #expect(JSFixedOffsetTimeZone.utc.localTZA(0, isUTC: false) == 0)
  }

  @Test func dateParseReturnsValuesNotJustValidity() {
    let utc: any JSTimeZone = .utc
    #expect(JSDate.parse("2026-01-01T00:00:00.000Z", in: utc) == 1_767_225_600_000)
    #expect(JSDate.parse("2026-02-30", in: utc) != nil)  // V8 rolls the day over, JavaScriptCore says NaN
    #expect(JSDate.parse("nope", in: utc) == nil)
  }

  @Test func zoneLessSpellingsAreLocalTime() {
    let tokyo = JSFixedOffsetTimeZone(offsetMilliseconds: 9 * 3_600_000)
    // fixture 43: date-time without offset is LOCAL, a bare date is UTC
    #expect(JSDate.parse("2026-02-01T00:00:00", in: tokyo) == 1_769_871_600_000)
    #expect(JSDate.parse("2026-02-01", in: tokyo) == 1_769_904_000_000)
  }

  @Test func localStampIsMinutePrecisionInTheZone() {
    let tokyo = JSFixedOffsetTimeZone(offsetMilliseconds: 9 * 3_600_000)
    #expect(JSDate.localStamp(epochMilliseconds: 1_767_225_600_000, in: tokyo) == "2026-01-01T09:00")
  }

  @Test func v8QuirksOfTheLegacyParser() {
    let utc: any JSTimeZone = .utc
    #expect(JSDate.parse("12", in: utc) == 1_007_164_800_000)  // 2001-12-01
    #expect(JSDate.parse("0", in: utc) == 946_684_800_000)  // 2000-01-01
    #expect(JSDate.parse("Jan 5", in: utc) == 978_652_800_000)  // 2001-01-05
    #expect(JSDate.parse("2026-01-01\u{0}garbage", in: utc) == 1_767_225_600_000)  // NUL ends the input
  }

  @Test func isoStringUsesTheExtendedYearForm() {
    #expect(JSDate.toISOString(0) == "1970-01-01T00:00:00.000Z")
    #expect(JSDate.toISOString(8.64e15) == "+275760-09-13T00:00:00.000Z")
    #expect(JSDate.toISOString(-8.64e15) == "-271821-04-20T00:00:00.000Z")
    #expect(JSDate.toISOString(8.64e15 + 1) == nil)  // RangeError
    #expect(JSDate.toISOString(.nan) == nil)
    #expect(JSDate.isoString(epochMilliseconds: 1_767_225_600_123) == "2026-01-01T00:00:00.123Z")
  }

  @Test func localTimeResolutionAroundDaylightSavingChanges() {
    // a minimal rule zone: UTC-8 until 2026-03-08T10:00Z, UTC-7 until 2026-11-01T09:00Z, then UTC-8 (US Pacific, 2026)
    let spring = 1_772_964_000_000.0  // 2026-03-08T10:00:00Z
    let fall = 1_793_523_600_000.0  // 2026-11-01T09:00:00Z
    let pacific = JSUTCOffsetTimeZone { t in t < spring ? -28_800_000 : (t < fall ? -25_200_000 : -28_800_000) }
    // the gap resolves FORWARD (offset before the transition): 02:30 -> 03:30 PDT = 10:30Z
    #expect(JSDate.parse("2026-03-08T02:30:00", in: pacific) == spring + 1_800_000)
    // the overlap resolves to the FIRST occurrence (daylight): 01:30 PDT = 08:30Z
    #expect(JSDate.parse("2026-11-01T01:30:00", in: pacific) == fall - 1_800_000)
    #expect(JSDate.localStamp(epochMilliseconds: fall - 1_800_000, in: pacific) == "2026-11-01T01:30")  // 08:30Z
    #expect(JSDate.localStamp(epochMilliseconds: fall + 1_800_000, in: pacific) == "2026-11-01T01:30")  // 09:30Z
  }
}

@Suite("JSDate vs the oracle")
struct DateVectorTests {
  static let vectors = Vectors.date
  static let zoneIds = ["UTC", "Asia/Tokyo", "America/New_York"]

  @Test func dateParseValuesMatchNodeInEveryZone() throws {
    let vectors = try Self.vectors.get()
    let zones = Dictionary(uniqueKeysWithValues: Self.zoneIds.map { ($0, vectors.zone($0)) })
    var perZone: [String: VectorRun] = Dictionary(
      uniqueKeysWithValues: Self.zoneIds.map { ($0, VectorRun("date/parse \($0)")) })
    for v in vectors.parse {
      for (id, want) in v.expect {
        guard let zone = zones[id] else { continue }
        let got = JSDate.parse(v.in.js, in: zone)
        perZone[id]?.check(
          got == want.value, "\(show(v.in.js)): got \(String(describing: got)), want \(String(describing: want.value))")
      }
    }
    for id in Self.zoneIds { perZone[id]?.finish() }
  }

  @Test func isValidityAgreesWithParseValues() throws {
    var run = VectorRun("date/isParsable")
    for v in try Self.vectors.get().parse {
      guard let want = v.expect["UTC"] else { continue }
      run.check(JSDate.isParsable(v.in.js, in: .utc) == (want.value != nil), "\(show(v.in.js))")
    }
    run.finish()
  }

  @Test func toISOStringMatchesNode() throws {
    var run = VectorRun("date/toISOString")
    for v in try Self.vectors.get().isoString {
      let ms = double(bits: v.n)
      let got = JSDate.toISOString(ms)
      run.check(
        got?.string == v.out, "\(shortBits(ms)): got \(String(describing: got)), want \(String(describing: v.out))")
    }
    run.finish()
  }

  @Test func localStampMatchesNodeInEveryZone() throws {
    let vectors = try Self.vectors.get()
    let zones = Dictionary(uniqueKeysWithValues: Self.zoneIds.map { ($0, vectors.zone($0)) })
    var perZone: [String: VectorRun] = Dictionary(
      uniqueKeysWithValues: Self.zoneIds.map { ($0, VectorRun("date/localStamp \($0)")) })
    for v in vectors.localStamp {
      let ms = double(bits: v.n)
      for (id, want) in v.expect {
        guard let zone = zones[id] else { continue }
        let got = JSDate.localStamp(epochMilliseconds: ms, in: zone)
        perZone[id]?.check(got.string == want, "\(shortBits(ms)): got \(got), want \(want)")
      }
    }
    for id in Self.zoneIds { perZone[id]?.finish() }
  }
}
