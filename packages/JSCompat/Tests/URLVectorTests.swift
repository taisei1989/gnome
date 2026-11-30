import Foundation
import Testing

@testable import JSCompat

/// The seed vectors in Vectors/url-seed.json come from the Node 26.8.1 oracle. `webURLDelta` tags the
/// inputs on which WebURL 0.4.2 differs; the patch table in JSURL.swift must list exactly those.
struct URLVector: Decodable, Sendable, CustomTestStringConvertible {
  let input: String
  let href: String?
  let webURLDelta: String?
  var testDescription: String { input.debugDescription }
}

struct URLVectorFile: Decodable {
  let seed: Bool
  let webURLDeltaIds: [String]
  let cases: [URLVector]
}

func loadVectors() -> URLVectorFile {
  guard let url = Bundle.module.url(forResource: "url-seed", withExtension: "json", subdirectory: "Vectors"),
    let data = try? Data(contentsOf: url),
    let file = try? JSONDecoder().decode(URLVectorFile.self, from: data)
  else { return URLVectorFile(seed: true, webURLDeltaIds: [], cases: []) }
  return file
}

/// `url.json`: `new URL(input.trim())` for a URL zoo (harness matrix, seed vectors, a seeded fuzz).
struct URLZooVectors: Decodable, Sendable {
  struct Fields: Decodable, Sendable {
    let href: String
    let `protocol`: String
    let hostname: String
    let pathname: String
    let search: String
  }
  struct Case: Decodable, Sendable {
    let `in`: VString
    let url: Fields?
  }
  struct Drift: Decodable, Sendable {
    let cp: UInt32
    let `in`: String
    let href: String
    let hostname: String
  }
  struct BidiFields: Decodable, Sendable {
    let href: String
    let hostname: String
  }
  struct Bidi: Decodable, Sendable {
    let `in`: VString
    let url: BidiFields?
  }
  let cases: [Case]
  let idnaDrift: [Drift]
  let idnaBidi: [Bidi]
}

@Suite("JSURL vs the oracle")
struct URLVectorTests {
  static let vectors = loadVectors()

  @Test func seedVectorsAreLoaded() {
    #expect(Self.vectors.cases.count >= 127)
  }

  @Test func patchTableMatchesTheVectorTags() {
    // The seed file tags the inputs of the patches known when it was written; the table must agree both ways.
    let known = Set(JSURL.Delta.allCases.map(\.rawValue))
    #expect(Set(Self.vectors.webURLDeltaIds).isSubset(of: known))
    for delta in JSURL.Delta.allCases where Self.vectors.webURLDeltaIds.contains(delta.rawValue) {
      let tagged = Set(Self.vectors.cases.filter { $0.webURLDelta == delta.rawValue }.map(\.input))
      #expect(tagged == Set(delta.requiredVectorInputs), "\(delta.rawValue): \(delta.reason)")
    }
    for case let tag? in Self.vectors.cases.map(\.webURLDelta) {
      #expect(known.contains(tag), "seed vector tagged with an unknown delta \(tag)")
    }
  }

  /// Rule J4, computed: with a patch switched off, the zoo must contain a vector that fails (the patch is pinned),
  /// and the inputs the table names as its evidence must be among the failures and must pass with it on.
  @Test func everyPatchIsRequiredByAVectorOfTheZoo() throws {
    let zoo = try Vectors.url.get().cases
    for delta in JSURL.Delta.allCases {
      var failingWithout: Set<String> = []
      for v in zoo {
        let trimmed = v.in.js.trim()
        if !Self.agrees(JSURL(trimmed, disabling: [delta]), v.url) { failingWithout.insert(show(v.in.js)) }
      }
      #expect(!failingWithout.isEmpty, "\(delta.rawValue): no vector needs this patch (\(delta.reason))")
      for input in delta.requiredVectorInputs {
        let vector = zoo.first { $0.in.js == JSString(input) }
        #expect(vector != nil, "\(delta.rawValue): evidence input \(input.debugDescription) is not in url.json")
        guard let vector else { continue }
        let trimmed = vector.in.js.trim()
        #expect(
          Self.agrees(JSURL(trimmed), vector.url),
          "\(delta.rawValue): evidence \(input.debugDescription) fails with the patch on")
        #expect(
          !Self.agrees(JSURL(trimmed, disabling: [delta]), vector.url),
          "\(delta.rawValue): evidence \(input.debugDescription) passes without the patch")
      }
    }
  }

  static func agrees(_ got: JSURL?, _ want: URLZooVectors.Fields?) -> Bool {
    guard let want else { return got == nil }
    guard let got else { return false }
    return got.href.string == want.href && got.scheme.string == want.protocol && got.hostname.string == want.hostname
      && got.pathname.string == want.pathname && got.search.string == want.search
  }

  @Test(arguments: vectors.cases)
  func seedHrefMatchesNode(_ vector: URLVector) {
    let trimmed = JSString(vector.input).trim()
    let href = JSURL(trimmed).flatMap { url in
      url.scheme == "http:" || url.scheme == "https:" ? url.href.string : nil
    }
    #expect(href == vector.href)
  }

  @Test func zooMatchesNode() throws {
    var run = VectorRun("url/zoo")
    for v in try Vectors.url.get().cases {
      let trimmed = v.in.js.trim()
      let got = JSURL(trimmed)
      guard let want = v.url else {
        run.check(got == nil, "\(show(v.in.js)): parsed as \(got?.href.string ?? ""), the oracle rejects")
        continue
      }
      guard let got else {
        run.check(false, "\(show(v.in.js)): rejected, the oracle gives \(want.href)")
        continue
      }
      run.check(
        Self.agrees(got, want),
        "\(show(v.in.js)):\n    got  \(got.href.string) | \(got.scheme.string) | \(got.hostname.string) | \(got.pathname.string) | \(got.search.string)\n    want \(want.href) | \(want.protocol) | \(want.hostname) | \(want.pathname) | \(want.search)"
      )
      // linkKind() re-parses the stored href: the serialization must be a fixed point
      run.check(JSURL(got.href)?.href == got.href, "\(show(v.in.js)): href is not a fixed point")
    }
    run.finish()
  }

  /// DIVERGENCE PROPOSAL D10 (see the JSCompat report): WebURL 0.4.2 carries the UTS46 tables of Unicode 13, Node
  /// 26.8.1 (ada) those of Unicode 17. An exhaustive scan found 15,222 scalar values (132 ranges: scripts and
  /// letters added in Unicode 14-17, Georgian capitals, default-ignorables) in which `https://a<c>b.com/` is
  /// valid at the oracle and invalid here, and U+1E9E, which both accept but map differently. These are the range
  /// ends. They are expected to diverge: if WebURL is upgraded and one of them starts to match, this test fails
  /// and the divergence entry must shrink.
  @Test func idnaTableDriftIsStillExpectedDivergent() throws {
    let zoo = try Vectors.url.get()
    var stale: [String] = []
    for v in zoo.idnaDrift {
      let got = JSURL(JSString(v.in).trim())
      if got?.href.string == v.href { stale.append("U+\(String(v.cp, radix: 16, uppercase: true))") }
    }
    print(
      "VECTORS url/idna-drift (expected divergent): \(zoo.idnaDrift.count - stale.count)/\(zoo.idnaDrift.count) diverge"
    )
    #expect(stale.isEmpty, "no longer divergent, shrink divergence D10: \(stale)")
  }

  /// The same proposal's second half: ada accepts a Bidi-rule violation WebURL (correctly per UTS46) rejects.
  @Test func bidiRuleIsStillExpectedDivergent() throws {
    let zoo = try Vectors.url.get()
    let diverging = zoo.idnaBidi.filter { v in
      JSURL(v.in.js.trim())?.href.string != v.url?.href
    }
    #expect(!diverging.isEmpty, "WebURL now agrees with ada on every Bidi sample, shrink divergence D10")
  }
}
