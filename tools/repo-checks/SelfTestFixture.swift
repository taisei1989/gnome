internal import Foundation

/// A complete, rule-abiding repository in memory: the target graph of the real manifest plus the files every
/// rule looks at. A self-test case starts from `Fixture.clean()`, plants one violation and runs one rule.
struct Fixture {
  var files: [String: String] = [:]
  var targets: [GraphTarget] = []
  var layers: [String: Layer] = Layers.table
  var environment: [String: String] = [:]
  var changedFiles: [String] = []

  mutating func write(_ path: String, _ content: String) {
    files[path] = content
  }

  mutating func append(_ path: String, _ content: String) {
    files[path] = (files[path] ?? "") + content
  }

  mutating func remove(_ path: String) {
    files[path] = nil
  }

  mutating func removeTarget(_ name: String) {
    targets.removeAll { $0.name == name }
  }

  mutating func addDependency(_ dependency: GraphDependency, to name: String) {
    targets = targets.map { target in
      target.name == name
        ? GraphTarget(
          name: target.name, kind: target.kind, path: target.path, dependencies: target.dependencies + [dependency])
        : target
    }
  }

  /// Materialises the files in a temporary directory and runs one rule against them.
  func run(rule id: String) throws -> [Violation] {
    guard let rule = Rules.rule(id: id) else { throw ToolError("self-test names an unknown rule `\(id)`") }
    let root = FileManager.default.temporaryDirectory.appending(
      path: "repo-checks-selftest-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    for (path, content) in files {
      let url = root.appending(path: path)
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(content.utf8).write(to: url)
    }
    let changed = changedFiles
    let context = RepoContext(
      root: root, graph: PackageGraph(targets: targets), layers: layers, environment: environment,
      changedFiles: { _, _ in changed })
    return try rule.check(context).sortedForReport()
  }

  // MARK: - The clean repository

  static let packages = [
    "CPinnedHTTPS",
    "JSCompat", "TaskboardCore", "TaskboardStore", "TaskboardMCP", "TaskboardParity", "GnomeIntegrations",
    "GnomeInstall", "GnomeSessions", "GnomeDesign", "GnomeModel", "GnomeUI",
  ]

  static let referencePath = "conformance/wire-version.txt"
  static let snapshotPath = "conformance/CONTRACT.sha256"
  static let goldensManifestPath = "conformance/goldens/MANIFEST.sha256"
  static let pbxprojPath = "apps/macos/Gnome.xcodeproj/project.pbxproj"
  static let xcconfigPath = "apps/macos/Config/Base.xcconfig"

  private static func target(
    _ name: String, _ kind: TargetKind, _ path: String, _ dependencies: [GraphDependency]
  ) -> GraphTarget {
    GraphTarget(name: name, kind: kind, path: path, dependencies: dependencies)
  }

  /// The graph of the real manifest (kept in step by the `layers` clean case: the table accepts it).
  static func cleanTargets() -> [GraphTarget] {
    func tests(_ module: String, _ dependencies: [String]) -> GraphTarget {
      target("\(module)Tests", .test, "packages/\(module)/Tests", dependencies.map { .target($0) })
    }
    return [
      target("JSCompat", .regular, "packages/JSCompat/Sources", [.product("WebURL")]),
      target(
        "TaskboardCore", .regular, "packages/TaskboardCore/Sources",
        [.target("JSCompat"), .product("OrderedCollections")]),
      target(
        "TaskboardStore", .regular, "packages/TaskboardStore/Sources",
        [.target("TaskboardCore"), .target("JSCompat")]),
      target(
        "TaskboardMCP", .regular, "packages/TaskboardMCP/Sources",
        [.target("TaskboardStore"), .target("TaskboardCore"), .target("JSCompat")]),
      target("CPinnedHTTPS", .regular, "packages/CPinnedHTTPS/Sources", []),
      target(
        "GnomeIntegrations", .regular, "packages/GnomeIntegrations/Sources",
        [.target("TaskboardStore"), .target("TaskboardCore"), .target("JSCompat"), .target("CPinnedHTTPS")]),
      target("TaskboardParity", .regular, "packages/TaskboardParity/Sources", []),
      target(
        "GnomeInstall", .regular, "packages/GnomeInstall/Sources", [.target("JSCompat"), .target("TaskboardParity")]),
      target(
        "GnomeSessions", .regular, "packages/GnomeSessions/Sources",
        [.target("TaskboardStore"), .target("TaskboardCore"), .target("JSCompat")]),
      target("GnomeDesign", .regular, "packages/GnomeDesign/Sources", []),
      target(
        "GnomeModel", .regular, "packages/GnomeModel/Sources",
        [
          .target("TaskboardCore"), .target("TaskboardStore"), .target("GnomeIntegrations"),
          .target("GnomeInstall"), .target("JSCompat"),
        ]),
      target("GnomeUI", .regular, "packages/GnomeUI/Sources", [.target("GnomeModel"), .target("GnomeDesign")]),
      target(
        "MCPCommand", .regular, "apps/mcp/Sources/MCPCommand",
        [
          .target("TaskboardMCP"), .target("TaskboardStore"), .target("GnomeInstall"), .target("GnomeSessions"),
          .target("JSCompat"),
        ]),
      target("gnome-mcp", .executable, "apps/mcp/Sources/gnome-mcp", [.target("MCPCommand")]),
      target(
        "ConformanceKit", .regular, "conformance/kit",
        [
          .target("TaskboardMCP"), .target("TaskboardStore"), .target("TaskboardCore"), .target("TaskboardParity"),
          .target("JSCompat"),
        ]),
      target(
        "taskboard-testhost", .executable, "conformance/testhost",
        [
          .target("ConformanceKit"), .target("TaskboardMCP"), .target("TaskboardStore"),
          .target("GnomeIntegrations"),
        ]),
      target("repo-checks", .executable, "tools/repo-checks", []),
      tests("JSCompat", ["JSCompat"]),
      tests("TaskboardCore", ["TaskboardCore", "JSCompat"]),
      tests("TaskboardStore", ["TaskboardStore", "TaskboardCore", "JSCompat"]),
      tests("TaskboardMCP", ["TaskboardMCP", "ConformanceKit", "TaskboardStore", "TaskboardCore", "JSCompat"]),
      tests("CPinnedHTTPS", ["CPinnedHTTPS"]),
      tests("GnomeIntegrations", ["GnomeIntegrations", "TaskboardCore", "JSCompat"]),
      tests("TaskboardParity", ["TaskboardParity"]),
      tests("GnomeInstall", ["GnomeInstall"]),
      tests("GnomeSessions", ["GnomeSessions", "TaskboardStore", "TaskboardCore", "JSCompat"]),
      tests("GnomeDesign", ["GnomeDesign"]),
      tests("GnomeModel", ["GnomeModel", "TaskboardCore", "JSCompat"]),
      tests("GnomeUI", ["GnomeUI", "GnomeModel", "GnomeDesign"]),
      target(
        "MCPCommandTests", .test, "apps/mcp/Tests/MCPCommandTests", [.target("MCPCommand"), .target("GnomeInstall")]),
    ]
  }

  static let commandsSource = """
    public enum BoardCommand: Equatable {
      case addTask(title: String)
      case updateTask(id: Int)
      case completeTask(id: Int)
      case addComment(id: Int, text: String)
      case toggleChecklistItem(id: Int, line: Int, expectedText: String)
      case deleteTask(id: Int)
      case recordRun(id: Int)
      case setLinkMeta(id: Int)
      case resetLinkMeta(id: Int)
    }

    """

  static let modelSource = """
    public enum Status: String, CaseIterable {
      case backlog = "backlog"
      case todo = "todo"
      case inProgress = "in_progress"
      case done = "done"
    }

    """

  static let toolSpecsSource = """
    internal import JSCompat
    internal import TaskboardCore

    enum ToolSpecs {
      static let wireVersion: JSString = "0.2.0"
      static let supported: [BoardCommand] = [.addTask(title: "t"), .updateTask(id: 1), .completeTask(id: 1)]
    }

    """

  static let mcpVersionSource = """
    public struct MCPVersion {
      public let semver: (Int, Int, Int)
      public static let current = MCPVersion(semver: (0, 2, 0))
    }

    """

  static func clean() -> Fixture {
    var fixture = Fixture()
    fixture.targets = cleanTargets()

    fixture.write("AGENTS.md", "# Agents\n")
    fixture.write("CLAUDE.md", "@AGENTS.md\n")
    for package in packages {
      fixture.write("packages/\(package)/AGENTS.md", "# \(package)\n")
      fixture.write("packages/\(package)/CLAUDE.md", "@AGENTS.md\n")
    }

    for target in fixture.targets {
      if target.isTest {
        var lines = ["import Testing", "import Foundation"]
        lines += target.targetDependencies.map { "@testable import \(GraphTarget.moduleName(of: $0))" }
        lines.append("struct \(target.moduleName)Marker {}")
        fixture.write("\(target.path)/\(target.name).swift", lines.joined(separator: "\n") + "\n")
      } else {
        let layer = Layers.table[target.name] ?? Layer()
        var modules = layer.system.union(layer.thirdParty)
        modules.formUnion(layer.dependencies.map(GraphTarget.moduleName(of:)))
        var lines = modules.sorted().map { "internal import \($0)" }
        lines.append("enum \(target.moduleName)Marker {}")
        let file = target.kind == .executable ? "main.swift" : "\(target.name).swift"
        fixture.write("\(target.path)/\(file)", lines.joined(separator: "\n") + "\n")
      }
    }
    fixture.write("packages/TaskboardCore/Sources/Model.swift", modelSource)
    fixture.write("packages/TaskboardCore/Sources/Commands.swift", commandsSource)
    fixture.write("packages/TaskboardMCP/Sources/ToolSpecs.swift", toolSpecsSource)
    fixture.write("packages/GnomeInstall/Sources/MCPVersion.swift", mcpVersionSource)

    // Oracle: reference server and goldens, each pinned by a manifest.
    fixture.write(referencePath, "0.2.0\n")
    fixture.write(
      snapshotPath,
      Digest.sha256Hex(Data("0.2.0\n".utf8)) + "  \(referencePath)\n")
    let goldens = ["01-a.out.jsonl": "{\"a\":1}\n", "02-b.transcript.txt": "transcript\n"]
    var manifest = ""
    for name in goldens.keys.sorted() {
      let content = goldens[name] ?? ""
      fixture.write("conformance/goldens/\(name)", content)
      manifest += Digest.sha256Hex(Data(content.utf8)) + "  \(name)\n"
    }
    fixture.write(goldensManifestPath, manifest)

    fixture.write(
      pbxprojPath,
      "// !$*UTF8*$!\n{\n  MARKETING_VERSION = 0.2.0;\n  MARKETING_VERSION = 0.2.0;\n}\n")
    fixture.write(xcconfigPath, "// build settings\nMARKETING_VERSION = 0.2.0\nCURRENT_PROJECT_VERSION = 1\n")
    return fixture
  }
}
