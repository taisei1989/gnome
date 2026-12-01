// The registry of accepted divergences from the oracle (docs/DIVERGENCES.md is its prose; this file is what the
// comparator reads). `conformance/divergences.json` lists, per scenario, the ONE item that may differ:
//   - `replies`: the COMPLETE expected reply sequence of the Swift server for that scenario, written as an edit
//     of the golden: an integer is "the golden reply line with this index", a string is a literal line (as the
//     comparator sees it, after normalization);
//   - `replace`: `{"<golden reply index>": "<literal line>"}`, single golden replies swapped for a literal line. Unlike
//     `replies` it composes: a `replies` script of another entry of the same scenario resolves its integer `n` to the
//     replaced line, so two divergences can touch one scenario (D2 reorders scenario 01, D18 changes its `tools/list`);
//   - `files`: the expected content of a file after the run (transcript form: the final newline is `\n(EOF)`),
//     `<absent>` when the file must not exist;
//   - `rewrite`: scenario-independent text rewrites of the GOLDENS, for a divergence that touches (almost) every
//     scenario. The entry has `"scenario": "*"` and `"rewrite": [{"from": "<exact substring>", "to": "<replacement>"}]`
//     and nothing else. Every rewrite of the registry, in registry order, is applied to every golden reply line and
//     every golden file content (every occurrence, plain substring, no pattern) BEFORE anything else looks at the
//     golden: before normalization, and before `replies` / `replace` / `files` of the per-scenario entries resolve
//     (an integer in a `replies` script is the REWRITTEN golden line; the literal lines of `replace` and `replies`
//     are final, so they must already carry what the rewrites do: `scripts/gen-context-divergences.py` builds D18's
//     that way). Only the golden side is rewritten: the server's output is never touched. A rewrite that matches no
//     golden line of any scenario (or that maps a text to itself) is stale and FAILS (`unusedRewrites(in:)`, run by
//     the conformance tests), so a rewrite cannot outlive the sentence it rewrites. D19 (more statuses) and D20
//     (priority) are rewrites: the statuses sentence of `initialize` and the schema enums change in every scenario.
// A registered divergence that stops diverging FAILS the comparison (stale registry), so the list stays true.
//
// MARK: Usage
//
//   let registry = DivergenceRegistry.standard                 // conformance/divergences.json
//   let problems = Verdict.compare(scenario, run, registry: registry)

public import Foundation

public struct DivergenceRegistry: Sendable {
  /// The scenario name of an entry that applies to every scenario (`rewrite` entries only).
  public static let everyScenario = "*"

  /// One exact-substring rewrite of the golden side (every occurrence is replaced).
  public struct Rewrite: Sendable, Hashable {
    public let from: String
    public let to: String
    public init(from: String, to: String) {
      self.from = from
      self.to = to
    }
  }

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
    /// Only for `scenario == everyScenario`; applied in order, see the file header.
    public var rewrite: [Rewrite] = []
  }

  public let entries: [Entry]

  public init(entries: [Entry]) { self.entries = entries }

  public func entries(for scenario: String) -> [Entry] { entries.filter { $0.scenario == scenario } }

  /// Every rewrite of the registry (the `*` entries), in registry order, with the divergence it belongs to.
  public var rewrites: [(id: String, rewrite: Rewrite)] {
    entries.flatMap { entry in entry.rewrite.map { (entry.id, $0) } }
  }

  /// The golden text as the comparator reads it: every rewrite applied in order (see the file header).
  public func rewritten(_ text: String) -> String {
    rewrites.reduce(text) { $1.rewrite.apply(to: $0) }
  }

  /// The rewrites that do nothing to any golden text of `scenarios` (replies and expected files): stale, each as one
  /// problem line (empty = every rewrite earns its place). Rewrites apply in order, so a later one may match text
  /// an earlier one produced; a rewrite whose `from` equals its `to` never counts.
  public func unusedRewrites(in scenarios: [Scenario]) -> [String] {
    let all = rewrites
    var used = Set<Int>()
    for scenario in scenarios {
      let files = scenario.expectedFiles.values.compactMap { $0.map(Verdict.transcriptForm) }
      for text in scenario.expectedReplies + files {
        var current = text
        for (index, item) in all.enumerated() where item.rewrite.from != item.rewrite.to {
          let next = item.rewrite.apply(to: current)
          if next != current { used.insert(index) }
          current = next
        }
      }
    }
    return all.indices.filter { !used.contains($0) }.map { index in
      "\(all[index].id): rewrite \(index + 1) (`\(all[index].rewrite.from.prefix(80))`) changes no golden text (stale rewrite)"
    }
  }

  /// Every distinct divergence id.
  public var ids: Set<String> { Set(entries.map(\.id)) }

  public static func load(from url: URL) throws -> DivergenceRegistry {
    let data = try Data(contentsOf: url)
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let list = root["divergences"] as? [[String: Any]]
    else { throw Scenario.LoadError(description: "\(url.path): expected {\"divergences\": [...]}") }
    let entries = try list.map { item throws -> Entry in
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
      let rewrite = (item["rewrite"] as? [[String: String]] ?? []).map {
        Rewrite(from: $0["from"] ?? "", to: $0["to"] ?? "")
      }
      let id = item["id"] as? String ?? ""
      let scenario = item["scenario"] as? String ?? ""
      // A rewrite is global and a per-scenario entry never is: mixing them would hide what an entry does.
      if scenario == everyScenario, replies != nil || !replace.isEmpty || !files.isEmpty || rewrite.isEmpty {
        throw Scenario.LoadError(
          description: "\(id): an entry for every scenario (\"*\") holds `rewrite` and nothing else")
      }
      if scenario != everyScenario, !rewrite.isEmpty {
        throw Scenario.LoadError(description: "\(id): `rewrite` belongs to an entry whose scenario is \"*\"")
      }
      if rewrite.contains(where: { $0.from.isEmpty }) {
        throw Scenario.LoadError(description: "\(id): a rewrite needs a non-empty `from`")
      }
      return Entry(
        id: id, scenario: scenario, summary: item["summary"] as? String ?? "", replies: replies, replace: replace,
        files: files, rewrite: rewrite)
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

extension DivergenceRegistry.Rewrite {
  func apply(to text: String) -> String { text.replacingOccurrences(of: from, with: to) }
}
