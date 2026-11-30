internal import Foundation

/// A scanned `.swift` file; `path` is repo-relative.
struct SourceFile: Sendable {
  let path: String
  let scanned: ScannedSource
}

extension RepoContext {
  func fileURL(_ relativePath: String) -> URL {
    root.appending(path: relativePath)
  }

  func fileExists(_ relativePath: String) -> Bool {
    var isDirectory: ObjCBool = false
    let exists = FileManager.default.fileExists(
      atPath: fileURL(relativePath).path(percentEncoded: false), isDirectory: &isDirectory)
    return exists && !isDirectory.boolValue
  }

  func directoryExists(_ relativePath: String) -> Bool {
    var isDirectory: ObjCBool = false
    let exists = FileManager.default.fileExists(
      atPath: fileURL(relativePath).path(percentEncoded: false), isDirectory: &isDirectory)
    return exists && isDirectory.boolValue
  }

  func readData(_ relativePath: String) -> Data? {
    FileManager.default.contents(atPath: fileURL(relativePath).path(percentEncoded: false))
  }

  /// UTF-8 contents of a file, nil when it does not exist or is not UTF-8.
  func readText(_ relativePath: String) -> String? {
    guard let data = readData(relativePath) else { return nil }
    return String(data: data, encoding: .utf8)
  }

  /// Names (not paths) of the entries of a directory, sorted, hidden entries skipped.
  func listDirectory(_ relativePath: String) -> [String] {
    let path = fileURL(relativePath).path(percentEncoded: false)
    let names = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
    return names.filter { !$0.hasPrefix(".") }.sorted()
  }

  /// Repo-relative paths of every regular file below `relativePath` (recursive, sorted, hidden entries and
  /// `.build` skipped). Empty when the directory does not exist.
  func allFiles(below relativePath: String) -> [String] {
    let path = fileURL(relativePath).path(percentEncoded: false)
    let subpaths = (try? FileManager.default.subpathsOfDirectory(atPath: path)) ?? []
    return
      subpaths
      .filter { subpath in !subpath.split(separator: "/").contains { $0.hasPrefix(".") } }
      .map { "\(relativePath)/\($0)" }
      .filter { fileExists($0) }
      .sorted()
  }

  /// Scanned `.swift` files below a directory, sorted by path.
  func sourceFiles(below directory: String, skippingTestsDirectories: Bool = false) throws -> [SourceFile] {
    var files: [SourceFile] = []
    for path in allFiles(below: directory) where path.hasSuffix(".swift") {
      if skippingTestsDirectories && path.split(separator: "/").contains("Tests") { continue }
      guard let text = readText(path) else { throw ToolError("cannot read \(path) as UTF-8") }
      files.append(SourceFile(path: path, scanned: SourceScanner.scan(text)))
    }
    return files
  }

  /// The sources of a target. A non-test target ignores any `Tests` directory below its path.
  func sourceFiles(of target: GraphTarget) throws -> [SourceFile] {
    try sourceFiles(below: target.path, skippingTestsDirectories: !target.isTest)
  }
}

/// Reads the per-line markers a rule honours, from the comment view of one file:
/// - `repo-checks:allow <rule> - <reason>` (also an em or en dash) on the line of a finding or the line above;
/// - `SAFETY: <why>` (used by the `unsafe` rule only).
struct CommentDirectives {
  private let allowLines: Set<Int>
  private let safetyLines: Set<Int>
  /// 1-based lines whose allow marker for this rule has no reason; each one is a violation by itself.
  let reasonless: [Int]

  init(rule: String, comments: [String]) {
    var allow: Set<Int> = []
    var safety: Set<Int> = []
    var missing: [Int] = []
    for (offset, line) in comments.enumerated() {
      let number = offset + 1
      if let marker = Self.allowMarker(in: line), marker.rule == rule {
        if marker.hasReason { allow.insert(number) } else { missing.append(number) }
      }
      if Self.hasSafetyRationale(line) { safety.insert(number) }
    }
    allowLines = allow
    safetyLines = safety
    reasonless = missing
  }

  /// True when `line` is covered by a marker on the same line or the line above.
  func isSuppressed(line: Int, acceptingSafety: Bool) -> Bool {
    for candidate in [line, line - 1] {
      if allowLines.contains(candidate) { return true }
      if acceptingSafety && safetyLines.contains(candidate) { return true }
    }
    return false
  }

  private struct AllowMarker {
    let rule: String
    let hasReason: Bool
  }

  private static func allowMarker(in line: String) -> AllowMarker? {
    guard let range = line.range(of: "repo-checks:allow") else { return nil }
    let rest = line[range.upperBound...].drop { $0 == " " || $0 == "\t" }
    let rule = String(rest.prefix { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
    guard !rule.isEmpty else { return nil }
    var tail = rest.dropFirst(rule.count).drop { $0 == " " || $0 == "\t" }
    guard let dash = tail.first, dash == "-" || dash == "\u{2014}" || dash == "\u{2013}" else {
      return AllowMarker(rule: rule, hasReason: false)
    }
    tail = tail.dropFirst()
    return AllowMarker(rule: rule, hasReason: hasWords(tail))
  }

  private static func hasSafetyRationale(_ line: String) -> Bool {
    guard let range = line.range(of: "SAFETY:") else { return false }
    return hasWords(line[range.upperBound...])
  }

  /// Non-blank text once a closing `*/` is ignored.
  private static func hasWords(_ text: Substring) -> Bool {
    text.replacingOccurrences(of: "*/", with: "")
      .contains { !$0.isWhitespace }
  }
}
