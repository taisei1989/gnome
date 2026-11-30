import Testing

@testable import JSCompat

/// `JSURL.alreadyNormalizedHTTP` claims a family of http(s) URLs that parse and serialize to themselves. Every claim
/// is checked against the real parser (`JSURL`, which the Node vectors pin): on the oracle zoo, on generated members
/// of the family, and on random mutations of those.
@Suite("JSURL already-normalized fast path")
struct JSURLCanonicalTests {
  /// What the full parser makes of `input`, in the shape the fast path answers with.
  static func parsed(_ input: JSString) -> (href: JSString, hostname: JSString)? {
    guard let url = JSURL(input), url.scheme == "http:" || url.scheme == "https:" else { return nil }
    return (url.href, url.hostname.toLowerCase())
  }

  /// Fails when the fast path answers differently from the full parser; returns whether it answered.
  @discardableResult
  static func check(_ input: JSString, _ note: @autoclosure () -> String = "") -> Bool {
    guard let fast = JSURL.alreadyNormalizedHTTP(input) else { return false }
    guard let full = parsed(input) else {
      Issue.record("fast path accepted \(input.string.debugDescription) which the parser rejects \(note())")
      return true
    }
    #expect(fast.href == full.href, "href of \(input.string.debugDescription) \(note())")
    #expect(fast.href == input, "href is the input \(input.string.debugDescription)")
    #expect(fast.hostname == full.hostname, "hostname of \(input.string.debugDescription) \(note())")
    return true
  }

  @Test func theOracleZooAgrees() throws {
    var accepted = 0
    for vector in try Vectors.url.get().cases {
      let trimmed = vector.in.js.trim()
      guard let fast = JSURL.alreadyNormalizedHTTP(trimmed) else { continue }
      accepted += 1
      guard let fields = vector.url else {
        Issue.record("accepted \(show(trimmed)) but Node rejects it")
        continue
      }
      #expect(fields.protocol == "http:" || fields.protocol == "https:", "\(show(trimmed))")
      #expect(fast.href.string == fields.href, "\(show(trimmed))")
      #expect(fast.hostname.string == fields.hostname, "\(show(trimmed))")
    }
    #expect(accepted > 20, "the zoo has barely any member of the family (\(accepted))")
  }

  static let labelChars = Array("abcdefghijklmnopqrstuvwxyz0123456789-")
  static let pathChars = Array("abcXYZ019-._~")
  static let queryChars = Array("abcXYZ019-._~/=&+,:;@")

  static func generated(_ rng: inout JSONDifferentialTests.Random) -> String {
    var host = ""
    for index in 0..<(1 + rng.next(4)) {
      if index > 0 { host += "." }
      var label = String((0..<(1 + rng.next(12))).map { _ in rng.pick(labelChars) })
      if rng.next(6) == 0 { label = "xn" + label }  // sometimes near the A-label prefix
      host += label
    }
    host += "." + String((0..<(2 + rng.next(4))).map { _ in rng.pick(Array("abcdefghijklmnopqrstuvwxyz")) })
    var url = (rng.next(2) == 0 ? "https://" : "http://") + host
    for _ in 0..<rng.next(5) { url += "/" + String((0..<rng.next(8)).map { _ in rng.pick(pathChars) }) }
    if !url.hasSuffix("/") && !url.dropFirst(8).contains("/") { url += "/" }
    if rng.next(3) == 0 { url += "?" + String((0..<(1 + rng.next(14))).map { _ in rng.pick(queryChars) }) }
    if rng.next(4) == 0 { url += "#" + String((0..<(1 + rng.next(10))).map { _ in rng.pick(queryChars) }) }
    return url
  }

  @Test func generatedMembersAreAcceptedAndAgree() {
    var rng = JSONDifferentialTests.Random(state: 41)
    var accepted = 0
    for round in 0..<6000 {
      let url = Self.generated(&rng)
      if Self.check(JSString(url), "round \(round)") { accepted += 1 }
    }
    #expect(accepted > 3000, "only \(accepted) of 6000 generated URLs were accepted")
  }

  @Test func mutationsNeverFoolIt() {
    var rng = JSONDifferentialTests.Random(state: 42)
    let pool = Array("abcXYZ019-._~/=&+,:;@%^\\ \"'`<>{}|#?![]()*$\t\u{7F}é日").map { UInt16($0.utf16.first ?? 0) }
    var accepted = 0
    var rejected = 0
    for round in 0..<40_000 {
      var units = Array(Self.generated(&rng).utf16)
      for _ in 0..<(1 + rng.next(3)) {
        switch rng.next(3) {
        case 0: units[rng.next(units.count)] = rng.pick(pool)
        case 1: units.insert(rng.pick(pool), at: rng.next(units.count + 1))
        default: if units.count > 1 { units.remove(at: rng.next(units.count)) }
        }
      }
      if Self.check(JSString(units: units), "round \(round)") { accepted += 1 } else { rejected += 1 }
    }
    #expect(accepted > 2000 && rejected > 2000, "accepted \(accepted), rejected \(rejected)")
  }

  @Test func theBoundariesOfTheFamily() {
    let accepted = [
      "https://example.com/", "http://example.com/a/b-c_d.e~f", "https://a.b.c.example.com/x?y=z&w#frag",
      "https://github.com/acme/taskboard/issues/12", "http://localhost/", "https://a/", "https://1.example.com/",
      "https://a-b.example.com/", "https://example.com/a..b/.c/d.", "https://example.com//double//slash",
    ]
    for text in accepted {
      #expect(Self.check(JSString(text)), "\(text) should be in the family")
      #expect(JSURL.alreadyNormalizedHTTP(JSString(text)) != nil, "\(text)")
    }
    let declined = [
      "", "https://", "https://example.com", "HTTPS://example.com/", "https://Example.com/",
      "https://example.com:8080/",
      "https://user@example.com/", "https://example.com/a b", "https://example.com/a%20b", "https://example.com/a^b",
      "https://example.com/a?", "https://example.com/a#", "https://example.com/a?b#", "https://example.com/a?b'c",
      "https://example.com/./a", "https://example.com/a/../b", "https://example.com/..", "https://example.com/a/.",
      "https://example.com/%2e%2e/a", "https://example.com/a\\b", "https://example.com/a?b?c",
      "https://example.com/a#b#c",
      "https://exam_ple.com/", "https://-a.com/", "https://a-.com/", "https://a--b.com/", "https://xn--a.com/",
      "https://a..com/", "https://.a.com/", "https://a.com./", "https://1.2.3.4/", "https://example.123/",
      "https://[::1]/",
      "ftp://example.com/", "https:/example.com/", "https//example.com/", "http:example.com/", "https://é.com/",
      "https://example.com/é", " https://example.com/", "https://example.com/ ", "https://example.com/\u{7F}",
      "https://" + String(repeating: "a", count: 64) + ".com/", "javascript:alert(1)", "https://example.com/a|b",
    ]
    for text in declined { #expect(JSURL.alreadyNormalizedHTTP(JSString(text)) == nil, "\(text.debugDescription)") }
  }
}
