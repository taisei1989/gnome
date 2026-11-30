import Testing

@testable import TaskboardParity

/// The comparator is itself part of the proof, so it has its own tests (it must never be able to
/// pass a wrong server): what it normalizes, and what it refuses to normalize.
@Suite("Normalizer")
struct NormalizerTests {
  /// freeze.cjs defaults: 2026-01-01T00:00:00.000Z, one second per clock read.
  static let frozen = ClockDomain(baseEpochMilliseconds: 1_767_225_600_000, stepMilliseconds: 1000)

  @Test func isoFormatterMatchesToISOString() {
    #expect(ClockDomain.iso(base: 1_767_225_600_000) == "2026-01-01T00:00:00.000Z")
    #expect(ClockDomain.iso(base: 1_767_225_661_007) == "2026-01-01T00:01:01.007Z")
  }

  @Test func isoParserIsTheInverseOfTheFormatter() {
    for ms in [0.0, 1_767_225_661_007, 951_782_400_000, 4_102_444_799_999, 1_709_164_800_000] {
      #expect(ClockDomain.epochMilliseconds(ofISO: ClockDomain.iso(base: ms)) == ms)
    }
    #expect(ClockDomain.epochMilliseconds(ofISO: "2026-01-01T00:00:00Z") == nil)
    #expect(ClockDomain.epochMilliseconds(ofISO: "2026-13-01T00:00:00.000Z") == nil)
    #expect(ClockDomain.epochMilliseconds(ofISO: "2026-01-01 00:00:00.000Z") == nil)
  }

  @Test func clockValuesAreRenamedByFirstAppearanceKeepingEqualityStructure() {
    var n = Normalizer(clock: Self.frozen)
    let out = n.normalize(
      #"{"createdAt":"2026-01-01T00:00:05.000Z","updatedAt":"2026-01-01T00:00:05.000Z","x":"2026-01-01T00:00:07.000Z"}"#
    )
    #expect(out == #"{"createdAt":"<T0>","updatedAt":"<T0>","x":"<T1>"}"#)
  }

  @Test func seedDataThatIsNotAClockValueIsNeverRewritten() {
    var n = Normalizer(clock: Self.frozen)
    let text = #"{"createdAt":"2025-12-02T00:00:00.000Z","due":"2026-01-10T17:00","at":"2026-01-03T00:00:00.000Z"}"#
    #expect(n.normalize(text) == text)
  }

  @Test func differentEqualityStructureIsNotHiddenByRenaming() {
    var a = Normalizer(clock: Self.frozen)
    var b = Normalizer(clock: Self.frozen)
    let sameTwice = a.normalize(#"["2026-01-01T00:00:01.000Z","2026-01-01T00:00:01.000Z"]"#)
    let twoValues = b.normalize(#"["2026-01-01T00:00:01.000Z","2026-01-01T00:00:02.000Z"]"#)
    #expect(sameTwice != twoValues)
  }

  @Test func noticeIDsKeepTheirRandomSuffix() {
    var n = Normalizer(clock: nil)
    #expect(n.normalize("n-lw3k9a2b-abc123") == "n-<NOW36>-abc123")
    #expect(n.normalize("n-<NOW36>-abc123") == "n-<NOW36>-abc123")  // already scrubbed by drive.mjs
  }

  // MARK: the window variant (two servers on the real clock)

  /// A run that started at 2026-06-01T12:00:00.000Z and ended 5 s later.
  static let window = ClockDomain(
    windowStartEpochMilliseconds: 1_780_315_200_000, endEpochMilliseconds: 1_780_315_205_000)

  @Test func windowInstantsAreRenamedAndOlderSeedDataIsKeptVerbatim() {
    var n = Normalizer(clock: Self.window)
    let text =
      #"{"createdAt":"2026-06-01T12:00:01.123Z","updatedAt":"2026-06-01T12:00:01.123Z","seed":"2026-05-01T09:00:00.000Z","later":"2026-06-01T12:00:02.456Z"}"#
    #expect(
      n.normalize(text)
        == #"{"createdAt":"<T0>","updatedAt":"<T0>","seed":"2026-05-01T09:00:00.000Z","later":"<T1>"}"#)
  }

  @Test func theWindowIsClosedAndWidenedByTheMargin() {
    var n = Normalizer(clock: Self.window)
    // start - 2 min .. end + 2 min are inside; one millisecond further out is not.
    #expect(n.normalize("2026-06-01T11:58:00.000Z") == "<T0>")
    #expect(n.normalize("2026-06-01T12:02:05.000Z") == "<T1>")
    #expect(n.normalize("2026-06-01T11:57:59.999Z") == "2026-06-01T11:57:59.999Z")
    #expect(n.normalize("2026-06-01T12:02:05.001Z") == "2026-06-01T12:02:05.001Z")
  }

  @Test func twoRunsOnTheRealClockMeetInTheMiddle() {
    var reference = Normalizer(clock: Self.window)
    var candidate = Normalizer(clock: Self.window)
    let a = reference.normalize(#"{"createdAt":"2026-06-01T12:00:01.100Z","updatedAt":"2026-06-01T12:00:01.100Z"}"#)
    let b = candidate.normalize(#"{"createdAt":"2026-06-01T12:00:03.900Z","updatedAt":"2026-06-01T12:00:03.900Z"}"#)
    #expect(a == b)
    // ... but a server that reads the clock twice (two different instants) is still a difference.
    var other = Normalizer(clock: Self.window)
    let c = other.normalize(#"{"createdAt":"2026-06-01T12:00:03.900Z","updatedAt":"2026-06-01T12:00:03.901Z"}"#)
    #expect(a != c)
  }

  // MARK: notice ids between two LIVE servers (doctor --shadow)

  @Test func theSeededSuffixOfANoticeIDIsStillComparedByDefault() {
    var a = Normalizer(clock: nil)
    var b = Normalizer(clock: nil)
    #expect(a.normalize("n-abcdefgh-aaaaaa") == "n-<NOW36>-aaaaaa")
    #expect(b.normalize("n-abcdefgi-bbbbbb") == "n-<NOW36>-bbbbbb")
  }

  /// Two live servers draw their suffixes from `Math.random()`: they cannot agree, so the whole id is renamed by first
  /// appearance ...
  @Test func livePeersNoticeSuffixesAreRenamedByFirstAppearance() {
    var reference = Normalizer(clock: nil, renamesNoticeSuffixes: true)
    var candidate = Normalizer(clock: nil, renamesNoticeSuffixes: true)
    let a = reference.normalize(#"[{"id":"n-abcdefgh-aaaaaa","message":"m"},{"id":"n-abcdefgh-cccccc"}]"#)
    let b = candidate.normalize(#"[{"id":"n-abcdefgi-bbbbbb","message":"m"},{"id":"n-abcdefgi-dddddd"}]"#)
    #expect(a == #"[{"id":"n-<NOW36>-<R0>","message":"m"},{"id":"n-<NOW36>-<R1>"}]"#)
    #expect(a == b)
  }

  /// ... which must not hide a real difference: the same id in two places on one side and two ids on the other, other
  /// text around the id, and the message itself are all still compared.
  @Test func renamingNoticeSuffixesCannotHideADifferentEqualityStructureOrOtherText() {
    var reference = Normalizer(clock: nil, renamesNoticeSuffixes: true)
    var same = Normalizer(clock: nil, renamesNoticeSuffixes: true)
    var different = Normalizer(clock: nil, renamesNoticeSuffixes: true)
    let a = reference.normalize("n-abcdefgh-aaaaaa n-abcdefgh-aaaaaa")
    let b = same.normalize("n-abcdefgi-bbbbbb n-abcdefgi-bbbbbb")
    let c = different.normalize("n-abcdefgi-bbbbbb n-abcdefgi-dddddd")
    #expect(a == b)
    #expect(a != c)
    var m1 = Normalizer(clock: nil, renamesNoticeSuffixes: true)
    var m2 = Normalizer(clock: nil, renamesNoticeSuffixes: true)
    #expect(
      m1.normalize(#"{"id":"n-abcdefgh-aaaaaa","message":"one"}"#)
        != m2.normalize(#"{"id":"n-abcdefgh-aaaaaa","message":"two"}"#))
    // a word that only looks like an id (wrong lengths) is left alone
    var plain = Normalizer(clock: nil, renamesNoticeSuffixes: true)
    #expect(plain.normalize("n-abc-aaaaaa and n-abcdefgh-aaaa") == "n-abc-aaaaaa and n-abcdefgh-aaaa")
  }
}
