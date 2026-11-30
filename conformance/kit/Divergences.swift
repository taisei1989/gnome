// The registry of accepted divergences from the oracle (docs/DIVERGENCES.md is its prose; this file is what the
// comparator reads). `conformance/divergences.json` lists, per scenario, the ONE item that may differ:
//   - `replies`: the COMPLETE expected reply sequence of the Swift server for that scenario, written as an edit
//     of the golden: an integer is "the golden reply line with this index", a string is a literal line (as the
//     comparator sees it, after normalization);
//   - `replace`: `{"<golden reply index>": "<literal line>"}`, single golden replies swapped for a literal line. Unlike
//     `replies` it composes: a `replies` script of another entry of the same scenario resolves its integer `n` to the
//     replaced line, so two divergences can touch one scenario (D2 reorders scenario 01, D18 changes its `tools/list`);
//   - `files`: the expected content of a file after the run (transcript form: the final newline is `\n(EOF)`),
//     `<absent>` when the file must not exist.
// A registered divergence that stops diverging FAILS the comparison (stale registry), so the list stays true.
//
// MARK: Usage
//
//   let registry = DivergenceRegistry.standard                 // conformance/divergences.json
//   let problems = Verdict.compare(scenario, run, registry: registry)

public import Foundation

public struct DivergenceRegistry: Sendable {
  /// One element of a reply script.
  public enum Reply: Sendable, Hashable {
    /// The golden reply with this index (0-based, in the recorded order).
    case golden(Int)
    /// A literal reply line.
    case line(String)
  }

  public struct FileOverride: Sendable, Hashable {
    public let name: String
    /// The expected content in transcript form, normalized; `<absent>` = the file must not exist.
    public let expected: String
  }

  public struct Entry: Sendable, Hashable {
    /// `D1` ... as in docs/DIVERGENCES.md.
    public let id: String
    public let scenario: String
    public let summary: String
    /// nil = the replies are the golden's.
    public let replies: [Reply]?
    /// Golden reply index -> the literal line that replaces it (see the file header).
    public let replace: [Int: String]
    public let files: [FileOverride]
  }

  public let entries: [Entry]

  public init(entries: [Entry]) { self.entries = entries }

  public func entries(for scenario: String) -> [Entry] { entries.filter { $0.scenario == scenario } }

  /// Every distinct divergence id.
  public var ids: Set<String> { Set(entries.map(\.id)) }

  public static func load(from url: URL) throws -> DivergenceRegistry {
    let data = try Data(contentsOf: url)
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let list = root["divergences"] as? [[String: Any]]
    else { throw Scenario.LoadError(description: "\(url.path): expected {\"divergences\": [...]}") }
    let entries = list.map { item -> Entry in
      let replies = (item["replies"] as? [Any])?.compactMap { element -> Reply? in
        if let index = element as? Int { return .golden(index) }
        if let line = element as? String { return .line(line) }
        return nil
      }
      var replace: [Int: String] = [:]
      for (key, line) in item["replace"] as? [String: String] ?? [:] {
        if let index = Int(key) { replace[index] = line }
      }
      let files = (item["files"] as? [[String: Any]] ?? []).map {
        FileOverride(name: $0["name"] as? String ?? "", expected: $0["expected"] as? String ?? "<absent>")
      }
      return Entry(
        id: item["id"] as? String ?? "", scenario: item["scenario"] as? String ?? "",
        summary: item["summary"] as? String ?? "", replies: replies, replace: replace, files: files)
    }
    return DivergenceRegistry(entries: entries)
  }

  /// `conformance/divergences.json`, next to the goldens directory; empty when it does not exist.
  public static var standard: DivergenceRegistry {
    guard let goldens = Scenario.goldensDirectory() else { return DivergenceRegistry(entries: []) }
    let url = goldens.deletingLastPathComponent().appendingPathComponent("divergences.json")
    return (try? load(from: url)) ?? DivergenceRegistry(entries: [])
  }

  /// A starting point for a new registry entry: the reply script that turns `golden` into `got` (each line that
  /// equals a not yet used golden line is referenced by index, the rest is literal). Review it before registering.
  public static func draftScript(golden: [String], got: [String]) -> [Reply] {
    var used = Set<Int>()
    return got.map { line in
      if let index = golden.indices.first(where: { golden[$0] == line && !used.contains($0) }) {
        used.insert(index)
        return .golden(index)
      }
      return .line(line)
    }
  }
}
