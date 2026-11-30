// Rule `agents-files`: every package carries its own agent instructions and tests; `CLAUDE.md` is only ever a
// pointer to `AGENTS.md`, so there is one source of truth per directory. `apps/*` and the rest are exempt.

enum AgentsFilesRule {
  static let pointer = "@AGENTS.md"

  static func isPointer(_ content: String?) -> Bool {
    content == pointer || content == pointer + "\n"
  }

  static func check(_ context: RepoContext) throws -> [Violation] {
    var violations: [Violation] = []
    func report(_ path: String, _ message: String) {
      violations.append(Violation(rule: "agents-files", path: path, line: 0, message: message))
    }
    func checkPair(directory: String) {
      let prefix = directory.isEmpty ? "" : directory + "/"
      if !context.fileExists(prefix + "AGENTS.md") {
        report(prefix + "AGENTS.md", "missing: every \(directory.isEmpty ? "repository" : "package") needs AGENTS.md")
      }
      if !context.fileExists(prefix + "CLAUDE.md") {
        report(prefix + "CLAUDE.md", "missing: must contain exactly `\(pointer)`")
      } else if !isPointer(context.readText(prefix + "CLAUDE.md")) {
        report(prefix + "CLAUDE.md", "must be exactly the single line `\(pointer)` (AGENTS.md is the source of truth)")
      }
    }

    checkPair(directory: "")
    for name in context.listDirectory("packages") where context.directoryExists("packages/\(name)") {
      let directory = "packages/\(name)"
      checkPair(directory: directory)
      let tests = context.allFiles(below: "\(directory)/Tests").filter { $0.hasSuffix(".swift") }
      if tests.isEmpty {
        report("\(directory)/Tests", "needs a Tests directory with at least one .swift file")
      }
      let testTarget = "\(name)Tests"
      if context.graph.target(named: testTarget)?.kind != .test {
        report("Package.swift", "package \(name) needs a test target named \(testTarget)")
      }
    }
    return violations
  }
}
