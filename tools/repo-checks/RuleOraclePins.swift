internal import CryptoKit
internal import Foundation

// Rule `oracle-pins`: the frozen reference server and the golden transcripts are pinned by SHA-256 manifests.
// A change to either is an explicit reviewed operation, never a side effect.

enum Digest {
  static func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
}

struct ManifestEntry: Equatable {
  let hash: String
  let path: String
  /// 1-based line in the manifest.
  let line: Int
}

enum OraclePinsRule {
  static let snapshotManifest = "conformance/CONTRACT.sha256"
  static let goldensDirectory = "conformance/goldens"
  static let goldensManifest = "conformance/goldens/MANIFEST.sha256"

  static let advice =
    "changes to the published compatibility fixtures require review: "
    + "see conformance/README.md"

  /// `<64 hex>  <path>` lines; blank lines and `#` comments are ignored. `malformed` holds the line numbers
  /// that match neither.
  static func parseManifest(_ text: String) throws -> (entries: [ManifestEntry], malformed: [Int]) {
    let regex = try Rx.compile(#"^([0-9a-fA-F]{64})[ \t]+\*?(\S.*?)\s*$"#, as: (Substring, Substring, Substring).self)
    var entries: [ManifestEntry] = []
    var malformed: [Int] = []
    for (offset, line) in TextLines.split(text).enumerated() {
      if line.allSatisfy(\.isWhitespace) || line.drop(while: \.isWhitespace).hasPrefix("#") { continue }
      if let match = line.wholeMatch(of: regex) {
        entries.append(
          ManifestEntry(hash: match.output.1.lowercased(), path: String(match.output.2), line: offset + 1))
      } else {
        malformed.append(offset + 1)
      }
    }
    return (entries, malformed)
  }

  /// Verifies every entry of one manifest. `base` is the directory (repo-relative) its paths are relative to,
  /// empty for repo-relative paths.
  private static func verify(
    manifest: String, text: String, base: String, context: RepoContext
  ) throws -> (violations: [Violation], listed: Set<String>) {
    var violations: [Violation] = []
    var listed: Set<String> = []
    let parsed = try parseManifest(text)
    for line in parsed.malformed {
      violations.append(
        Violation(
          rule: "oracle-pins", path: manifest, line: line,
          message: "malformed manifest line (want `<64 hex>  <path>`); \(advice)"))
    }
    for entry in parsed.entries {
      listed.insert(entry.path)
      let components = entry.path.split(separator: "/", omittingEmptySubsequences: false)
      guard !entry.path.hasPrefix("/"), !components.contains("..") else {
        violations.append(
          Violation(
            rule: "oracle-pins", path: manifest, line: entry.line,
            message: "`\(entry.path)` must be a relative path inside the repository"))
        continue
      }
      let relative = base.isEmpty ? entry.path : "\(base)/\(entry.path)"
      guard let data = context.readData(relative) else {
        violations.append(
          Violation(
            rule: "oracle-pins", path: manifest, line: entry.line,
            message: "pinned file `\(relative)` is missing; \(advice)"))
        continue
      }
      if Digest.sha256Hex(data) != entry.hash {
        violations.append(
          Violation(
            rule: "oracle-pins", path: manifest, line: entry.line,
            message: "pinned file `\(relative)` does not match its SHA-256; \(advice)"))
      }
    }
    return (violations, listed)
  }

  static func check(_ context: RepoContext) throws -> [Violation] {
    var violations: [Violation] = []

    if let text = context.readText(snapshotManifest) {
      violations += try verify(manifest: snapshotManifest, text: text, base: "", context: context).violations
    } else {
      violations.append(
        .note(rule: "oracle-pins", path: snapshotManifest, message: "\(snapshotManifest) missing, skipped"))
    }

    if let text = context.readText(goldensManifest) {
      let result = try verify(manifest: goldensManifest, text: text, base: goldensDirectory, context: context)
      violations += result.violations
      let prefix = goldensDirectory + "/"
      for path in context.allFiles(below: goldensDirectory) where path != goldensManifest {
        let name = String(path.dropFirst(prefix.count))
        if !result.listed.contains(name) {
          violations.append(
            Violation(
              rule: "oracle-pins", path: path, line: 0,
              message: "golden `\(name)` is not listed in \(goldensManifest); \(advice)"))
        }
      }
    } else {
      violations.append(
        .note(rule: "oracle-pins", path: goldensManifest, message: "\(goldensManifest) missing, skipped"))
    }
    return violations
  }
}
