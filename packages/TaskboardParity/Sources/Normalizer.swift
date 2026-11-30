// The comparator's normalization, and NOTHING else (see conformance/README.md, "Comparator"):
//   1. Clock alpha-renaming: every value the clock domain produced is replaced by `<T k>` in order of
//      first appearance. Equality and ordering structure is preserved (createdAt == updatedAt on add,
//      bumps, sort order), but the NUMBER of clock reads per operation is not compared.
//   2. Notice ids: the `Date.now()` part of `n-<time36>-<rand36>` is replaced by `<NOW36>` (it is the
//      real clock in the reference too; the goldens already hold it scrubbed that way). Opt-in for two LIVE servers
//      (`doctor --shadow`), whose `Math.random()` suffixes cannot agree: the suffix is alpha-renamed by first
//      appearance (`<R0>`, `<R1>`), so which ids are equal is still compared, only the random letters are not.
// Everything else must match byte for byte, or be a registered divergence (docs/DIVERGENCES.md).
//
// This file deliberately does not use JSCompat: the checker must not depend on the code under test.
//
// MARK: Usage
//
//   var n = Normalizer(clock: ClockDomain(baseEpochMilliseconds: freeze.base, stepMilliseconds: freeze.step))
//   let expected = expectedReplies.map { n.normalize($0) }     // one Normalizer per side and per scenario,
//   var m = Normalizer(clock: domain)                          // fed in transcript order (replies first,
//   let actual = actualReplies.map { m.normalize($0) }         // then the final files)

public struct Normalizer {
  private let clock: ClockDomain?
  private let tickValues: Set<String>
  private let renamesNoticeSuffixes: Bool
  private var clockNames: [String: Int] = [:]
  private var noticeSuffixNames: [String: Int] = [:]

  /// `clock == nil` for scenarios recorded with the real clock (no clock renaming possible).
  /// `renamesNoticeSuffixes` is for two live servers, never for the seeded goldens (there the suffix is compared).
  public init(clock: ClockDomain?, renamesNoticeSuffixes: Bool = false) {
    self.clock = clock
    self.renamesNoticeSuffixes = renamesNoticeSuffixes
    tickValues = clock?.isoStrings() ?? []
  }

  /// Rewrites `text`; call in transcript order so first-appearance numbering lines up on both sides.
  public mutating func normalize(_ text: String) -> String {
    let clockless = renamingClockValues(in: text)
    return renamesNoticeSuffixes ? renamingNoticeSuffixes(in: clockless) : renamingNoticeIDs(in: clockless)
  }

  private func isClockValue(_ value: String) -> Bool {
    tickValues.contains(value) || (clock?.windowContains(value) ?? false)
  }

  private mutating func renamingClockValues(in text: String) -> String {
    guard !tickValues.isEmpty || (clock?.isWindow ?? false) else { return text }
    // ISO instants in toISOString form: 24 characters, `YYYY-MM-DDTHH:MM:SS.mmmZ`.
    guard let pattern = try? Regex(#"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z"#) else { return text }
    var out = ""
    var cursor = text.startIndex
    for match in text.matches(of: pattern) {
      out += text[cursor..<match.range.lowerBound]
      let value = String(text[match.range])
      if isClockValue(value) {
        let k = clockNames[value] ?? clockNames.count
        clockNames[value] = k
        out += "<T\(k)>"
      } else {
        out += value
      }
      cursor = match.range.upperBound
    }
    return out + text[cursor...]
  }

  /// `n-<8 base36>-<5-6 base36>` -> `n-<NOW36>-<same suffix>`: the time part is the real `Date.now()`
  /// (differs per run, in the reference too); the suffix comes from the seeded LCG, so it stays
  /// in the text and still checks `Math.random().toString(36)` parity (stricter than renaming the
  /// whole id). Same rewrite as drive.mjs's `scrubNow36`, so recorded and live text meet in the middle.
  private func renamingNoticeIDs(in text: String) -> String {
    guard let pattern = try? Regex(#"\bn-[0-9a-z]{8}-(?=[0-9a-z]{5,6}\b)"#) else { return text }
    return text.replacing(pattern, with: "n-<NOW36>-")
  }

  /// Live servers: `n-<8 base36>-<5-6 base36>` -> `n-<NOW36>-<R k>`, k by first appearance of the whole id.
  private mutating func renamingNoticeSuffixes(in text: String) -> String {
    guard let pattern = try? Regex(#"\bn-[0-9a-z]{8}-[0-9a-z]{5,6}\b"#) else { return text }
    var out = ""
    var cursor = text.startIndex
    for match in text.matches(of: pattern) {
      out += text[cursor..<match.range.lowerBound]
      let id = String(text[match.range])
      let k = noticeSuffixNames[id] ?? noticeSuffixNames.count
      noticeSuffixNames[id] = k
      out += "n-<NOW36>-<R\(k)>"
      cursor = match.range.upperBound
    }
    return out + text[cursor...]
  }
}
