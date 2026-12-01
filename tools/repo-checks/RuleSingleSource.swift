// Rule `single-source`: the seven status names (the reference's four and the three Gnome added, D19) exist as string
// literals in exactly one place, the file that defines `Status`. Everything else derives them from `Status.allCases`.

enum SingleSourceRule {
  static let statusFile = "packages/TaskboardCore/Sources/Model.swift"
  static let pattern = #""(backlog|todo|in_progress|in_review|done|canceled|duplicate)""#

  /// This tool names the status literals in its own rule and fixtures, so it is the one non-test target the
  /// rule does not scan.
  static let exemptTargets: Set<String> = ["repo-checks"]

  static func check(_ context: RepoContext) throws -> [Violation] {
    let regex = try Rx.compile(pattern, as: (Substring, Substring).self)
    var violations: [Violation] = []
    for target in context.graph.targets
    where (target.kind == .regular || target.kind == .executable) && !exemptTargets.contains(target.name) {
      for file in try context.sourceFiles(of: target) where file.path != statusFile {
        for (offset, line) in file.scanned.text.enumerated() {
          for match in line.matches(of: regex) {
            violations.append(
              Violation(
                rule: "single-source", path: file.path, line: offset + 1,
                message:
                  "status literal \(match.output.0) outside \(statusFile) (R7: Status is the single source of "
                  + "truth; derive status names from Status.allCases)"))
          }
        }
      }
    }
    return violations
  }
}
