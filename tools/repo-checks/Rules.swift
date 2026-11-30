/// Every rule, in report order. Each one is a pure function of `RepoContext`.
enum Rules {
  static let all: [Rule] = [
    Rule(
      id: "imports",
      summary: "a target imports only itself, its direct dependencies and the system modules its layer allows",
      check: ImportsRule.check),
    Rule(
      id: "layers",
      summary: "targets, dependency edges and third-party products match the table in Layers.swift",
      check: LayersRule.check),
    Rule(
      id: "banned",
      summary:
        "per-target banned APIs (wire text, file mutation, shells, Process; the app layer: tasks, literals, chrome, keys, motion, secrets)",
      check: BannedRule.check),
    Rule(
      id: "mcp-commands",
      summary: "TaskboardMCP builds only the agent-facing BoardCommand cases",
      check: MCPCommandsRule.check),
    Rule(
      id: "unsafe",
      summary: "@unchecked Sendable, nonisolated(unsafe), try!, as! and force unwrap need a SAFETY comment",
      check: UnsafeRule.check),
    Rule(
      id: "single-source",
      summary: "status literals exist only in TaskboardCore's Model.swift (R7)",
      check: SingleSourceRule.check),
    Rule(
      id: "oracle-pins",
      summary: "the contract fixtures and conformance/goldens match their SHA-256 manifests",
      check: OraclePinsRule.check),
    Rule(
      id: "pbxproj",
      summary: "a changed *.pbxproj needs the `xcodeproj` label (REPO_CHECKS_BASE_REF, REPO_CHECKS_PR_LABELS)",
      check: PbxprojRule.check),
    Rule(
      id: "version-sync",
      summary:
        "wire version matches the reference server; MARKETING_VERSION (Base.xcconfig) matches MCPVersion.current",
      check: VersionSyncRule.check),
    Rule(
      id: "agents-files",
      summary: "AGENTS.md/CLAUDE.md pointers, Tests directory and test target for every package",
      check: AgentsFilesRule.check),
  ]

  static func rule(id: String) -> Rule? {
    all.first { $0.id == id }
  }
}
