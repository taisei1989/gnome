internal import Foundation

/// One finding of one rule. `line` is 1-based; 0 means the finding has no line.
/// A `.note` is informational (a skipped check) and never fails the run.
struct Violation: Equatable, Sendable {
  enum Severity: Sendable {
    case error
    case note
  }

  let rule: String
  let path: String
  let line: Int
  let message: String
  var severity: Severity = .error

  static func note(rule: String, path: String, message: String) -> Violation {
    Violation(rule: rule, path: path, line: 0, message: message, severity: .note)
  }

  /// `path:line: [rule] message` (the `:line` part is dropped when there is no line).
  var rendered: String {
    switch severity {
    case .note: "note: \(message)"
    case .error: line > 0 ? "\(path):\(line): [\(rule)] \(message)" : "\(path): [\(rule)] \(message)"
    }
  }
}

/// A rule is a pure function of the repo context.
struct Rule: Sendable {
  let id: String
  let summary: String
  let check: @Sendable (RepoContext) throws -> [Violation]
}

/// Everything a rule may look at. Rules never reach for the real world on their own, so the self-test can
/// inject a hand-built graph, environment and git answer.
struct RepoContext: Sendable {
  let root: URL
  let graph: PackageGraph
  var layers: [String: Layer] = Layers.table
  var environment: [String: String] = ProcessInfo.processInfo.environment
  var changedFiles: @Sendable (_ root: URL, _ baseRef: String) throws -> [String] = GitProbe.changedFiles
}

/// A failure of the tool itself (not a finding about the repo).
struct ToolError: Error, CustomStringConvertible {
  let message: String

  init(_ message: String) {
    self.message = message
  }

  var description: String { message }
}

extension Array where Element == Violation {
  /// Stable report order: path, then line, then message.
  func sortedForReport() -> [Violation] {
    sorted { lhs, rhs in
      (lhs.path, lhs.line, lhs.message) < (rhs.path, rhs.line, rhs.message)
    }
  }
}
