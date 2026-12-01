internal import Foundation

/// One section per rule: planted violations that must be reported, and clean variants (comments, strings,
/// exempt targets, the escape hatch) that must not.
enum RuleCases {
  static func all() -> [SelfTestCase] {
    imports() + layers() + banned() + mcpCommands() + unsafe() + singleSource() + oraclePins() + pbxproj()
      + versionSync() + agentsFiles() + AppLayerCases.all()
  }

  private static let core = "packages/TaskboardCore/Sources"
  private static let mcp = "packages/TaskboardMCP/Sources"

  // MARK: imports

  private static func imports() -> [SelfTestCase] {
    [
      Check.fails(
        "imports", "a transitive import (WebURL through JSCompat) is rejected",
        expect: [
          Expect(
            "`WebURL` is not a direct dependency of target TaskboardCore", path: "\(core)/Planted.swift", line: 2)
        ]
      ) { $0.write("\(core)/Planted.swift", "// header\ninternal import WebURL\n") },
      Check.fails(
        "imports", "Foundation in the Foundation-free JSCompat is rejected",
        expect: [Expect("`Foundation` is not a direct dependency of target JSCompat", line: 1)]
      ) { $0.write("packages/JSCompat/Sources/Planted.swift", "internal import Foundation\n") },
      Check.fails(
        "imports", "a test target importing a module it does not depend on is rejected",
        expect: [Expect("`TaskboardCore` is not a direct dependency of target JSCompatTests", line: 1)]
      ) { $0.write("packages/JSCompat/Tests/Planted.swift", "@testable import TaskboardCore\n") },
      Check.fails(
        "imports", "MCPCommand may not import TaskboardCore (a dependency of a dependency)",
        expect: [Expect("`TaskboardCore` is not a direct dependency of target MCPCommand")]
      ) { $0.write("apps/mcp/Sources/MCPCommand/Planted.swift", "public import TaskboardCore\n") },
      Check.fails(
        "imports", "an import after a semicolon is still an import",
        expect: [Expect("`Darwin` is not a direct dependency of target TaskboardCore")]
      ) { $0.write("\(core)/Planted.swift", "let a = 1; import Darwin\n") },
      Check.clean("imports", "imports in comments and strings never count") {
        $0.write(
          "packages/JSCompat/Sources/Quiet.swift",
          "// import Foundation\nlet s = \"import Darwin\"\n/* import AppKit */\nlet m = \"\"\"\nimport Foundation\n\"\"\"\n"
        )
      },
      Check.clean("imports", "tests may import Testing, Foundation, Synchronization and their direct dependencies") {
        $0.write(
          "packages/JSCompat/Tests/Extra.swift",
          "import Testing\nimport Synchronization\n@testable internal import JSCompat\n")
      },
      Check.unit("imports", "import statements are parsed in every spelling") {
        let source = [
          "import Foundation", "@testable import Foo", "public import Bar", "internal import typealias Baz.Qux",
          "@_exported import Quux.Sub", "@preconcurrency import Legacy", "@_spi(Testing) public import Spi",
          "import A; import B", "// import Commented", "let s = \"import InString\"", "importantly()",
        ].joined(separator: "\n")
        let found = try ImportParser.imports(inCodeLines: SourceScanner.scan(source).code)
        return Check.expect(
          found.map(\.module), ["Foundation", "Foo", "Bar", "Baz", "Quux", "Legacy", "Spi", "A", "B"], "modules")
      },
    ]
  }

  // MARK: layers

  private static func layers() -> [SelfTestCase] {
    [
      Check.fails(
        "layers", "a target missing from the table is rejected",
        expect: [Expect("declare layer for target Mystery in tools/repo-checks/Layers.swift")]
      ) {
        $0.targets.append(
          GraphTarget(name: "Mystery", kind: .regular, path: "packages/Mystery/Sources", dependencies: []))
      },
      Check.fails(
        "layers", "a dependency edge the table does not list is rejected",
        expect: [Expect("target TaskboardCore depends on TaskboardStore")]
      ) { $0.addDependency(.target("TaskboardStore"), to: "TaskboardCore") },
      Check.fails(
        "layers", "a third-party product the table does not list is rejected",
        expect: [Expect("third-party product Collections")]
      ) { $0.addDependency(.product("Collections"), to: "JSCompat") },
      Check.fails(
        "layers", "a table entry for a target that is gone is stale",
        expect: [Expect("layer entry `GnomeInstall`", path: "tools/repo-checks/Layers.swift")]
      ) {
        $0.removeTarget("GnomeInstall")
        $0.removeTarget("GnomeInstallTests")
      },
      Check.fails(
        "layers", "import WebURL outside JSCompat is rejected even when the manifest allows it",
        expect: [
          Expect("target TaskboardCore depends on third-party product WebURL"),
          Expect("`import WebURL` may appear only under target JSCompat", path: "\(core)/Planted.swift", line: 1),
        ]
      ) {
        $0.addDependency(.product("WebURL"), to: "TaskboardCore")
        $0.write("\(core)/Planted.swift", "internal import WebURL\n")
      },
      Check.fails(
        "layers", "a test target importing a third-party module is rejected",
        expect: [Expect("`import OrderedCollections` may appear only under target TaskboardCore")]
      ) {
        $0.addDependency(.product("OrderedCollections"), to: "TaskboardCoreTests")
        $0.write("packages/TaskboardCore/Tests/Planted.swift", "import OrderedCollections\n")
      },
      Check.clean("layers", "OrderedCollections in TaskboardCore and WebURL in JSCompat are fine") {
        $0.write("\(core)/Extra.swift", "internal import OrderedCollections\n")
        $0.write("packages/JSCompat/Sources/Extra.swift", "internal import WebURL\n")
      },
    ]
  }

  // MARK: banned

  private static func banned() -> [SelfTestCase] {
    let jsCompat = "packages/JSCompat/Sources"
    let integrations = "packages/GnomeIntegrations/Sources"
    let command = "apps/mcp/Sources/MCPCommand"
    return [
      Check.fails(
        "banned", "Foundation text, JSON and URL APIs are banned in wire modules",
        expect: [
          Expect("`.lowercased(` is banned here: wire text is JSString", path: "\(jsCompat)/Planted.swift", line: 1),
          Expect("`JSONDecoder` is banned here", line: 2),
          Expect("`trimmingCharacters` is banned here", line: 3),
        ]
      ) {
        $0.write(
          "\(jsCompat)/Planted.swift",
          "let a = text.lowercased()\nlet b = JSONDecoder()\nlet c = x.trimmingCharacters(in: .whitespaces)\n")
      },
      Check.clean("banned", "wire APIs in comments, strings, non-wire modules and tests are fine") {
        $0.write(
          "\(jsCompat)/Quiet.swift", "// x.lowercased()\nlet s = \"x.lowercased()\"\n/* JSONDecoder() */\n")
        $0.write("packages/GnomeInstall/Sources/Free.swift", "let a = text.lowercased()\n")
        $0.write("packages/JSCompat/Tests/Free.swift", "let a = text.lowercased()\n")
      },
      Check.fails(
        "banned", "file mutation is banned outside the store and the installer",
        expect: [
          Expect(
            "`FileManager.default.createDirectory` is banned here", path: "\(integrations)/Planted.swift", line: 1),
          Expect("`.write(to:` is banned here", path: "\(integrations)/Planted.swift", line: 2),
          Expect("`mkdir(` is banned here", path: "\(command)/Planted.swift", line: 1),
        ]
      ) {
        $0.write(
          "\(integrations)/Planted.swift",
          "try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)\ntry data.write(to: url)\n"
        )
        $0.write("\(command)/Planted.swift", "let r = mkdir(path, 0o755)\n")
      },
      Check.fails(
        "banned", "qualified calls are matched too (word boundaries are classic, not Unicode)",
        expect: [Expect("`unlink(` is banned here", path: "\(command)/Planted.swift", line: 1)]
      ) { $0.write("\(command)/Planted.swift", "let r = Darwin.unlink(path)\n") },
      Check.clean("banned", "file mutation is allowed in the store, the installer and dev tooling") {
        for directory in [
          "packages/TaskboardStore/Sources", "packages/GnomeInstall/Sources", "conformance/kit",
          "conformance/testhost", "tools/repo-checks",
        ] {
          $0.write("\(directory)/Extra.swift", "let r = mkdir(path, 0o755)\ntry data.write(to: url)\n")
        }
      },
      Check.fails(
        "banned", "shell paths are banned where processes are spawned",
        expect: [
          Expect("`\"/bin/sh\"` is banned here: spawn with explicit argv", path: "\(command)/Planted.swift", line: 1),
          Expect("`\"/bin/zsh\"` is banned here", path: "\(integrations)/Planted.swift", line: 1),
        ]
      ) {
        $0.write("\(command)/Planted.swift", "let sh = \"/bin/sh\"\n")
        $0.write("\(integrations)/Planted.swift", "let z = \"/bin/zsh\"\n")
      },
      Check.clean("banned", "shell paths in comments, other modules and /usr/bin/env are fine") {
        $0.write("\(command)/Quiet.swift", "// \"/bin/bash\"\nlet env = \"/usr/bin/env\"\n")
        $0.write("conformance/kit/Quiet.swift", "let sh = \"/bin/sh\"\n")
      },
      Check.fails(
        "banned", "Process() and posix_spawn are banned in the store, the MCP layer and MCPCommand",
        expect: [
          Expect("`Process()` is banned here", path: "packages/TaskboardStore/Sources/Planted.swift", line: 1),
          Expect("`posix_spawn` is banned here", path: "\(command)/Planted.swift", line: 1),
        ]
      ) {
        $0.write("packages/TaskboardStore/Sources/Planted.swift", "let p = Process()\n")
        $0.write("\(command)/Planted.swift", "posix_spawn(&pid, path, nil, nil, argv, envp)\n")
      },
      Check.clean("banned", "Process() is fine in GnomeIntegrations and ConformanceKit") {
        $0.write("\(integrations)/Extra.swift", "let p = Process()\n")
        $0.write("conformance/kit/Extra.swift", "let p = Process()\n")
      },
      Check.clean("banned", "escape hatch: marker on the same line") {
        $0.write(
          "\(jsCompat)/Planted.swift", "let a = text.lowercased() // repo-checks:allow banned - ASCII by construction\n"
        )
      },
      Check.clean("banned", "escape hatch: marker on the line above, with an em dash") {
        $0.write(
          "\(jsCompat)/Planted.swift",
          "// repo-checks:allow banned \u{2014} documented in ADR 0001\nlet a = text.lowercased()\n")
      },
      Check.clean("banned", "escape hatch: marker in a block comment") {
        $0.write("\(jsCompat)/Planted.swift", "/* repo-checks:allow banned - reason */ let a = text.lowercased()\n")
      },
      Check.fails(
        "banned", "escape hatch: a marker two lines above does not reach",
        expect: [Expect("`.lowercased(` is banned here", line: 3)]
      ) {
        $0.write("\(jsCompat)/Planted.swift", "// repo-checks:allow banned - reason\n\nlet a = text.lowercased()\n")
      },
      Check.fails(
        "banned", "escape hatch: a marker without a reason is itself a violation and does not suppress",
        expect: [
          Expect("`repo-checks:allow banned` needs a reason", line: 1),
          Expect("`.lowercased(` is banned here", line: 1),
        ]
      ) { $0.write("\(jsCompat)/Planted.swift", "let a = text.lowercased() // repo-checks:allow banned\n") },
      Check.fails(
        "banned", "escape hatch: a dash with nothing after it is no reason",
        expect: [
          Expect("`repo-checks:allow banned` needs a reason", line: 1),
          Expect("`.lowercased(` is banned here", line: 2),
        ]
      ) { $0.write("\(jsCompat)/Planted.swift", "// repo-checks:allow banned -\nlet a = text.lowercased()\n") },
      Check.fails(
        "banned", "escape hatch: a marker for another rule does not suppress",
        expect: [Expect("`.lowercased(` is banned here", line: 1)]
      ) {
        $0.write("\(jsCompat)/Planted.swift", "let a = text.lowercased() // repo-checks:allow unsafe - not this rule\n")
      },
      Check.fails(
        "banned", "escape hatch: a marker inside a string literal does not suppress",
        expect: [Expect("`.lowercased(` is banned here", line: 1)]
      ) {
        $0.write("\(jsCompat)/Planted.swift", "let a = text.lowercased() + \"repo-checks:allow banned - nope\"\n")
      },
    ]
  }

  // MARK: mcp-commands

  private static func mcpCommands() -> [SelfTestCase] {
    let tricky = """
      public enum BoardCommand {
        case addTask(
          title: String,
          note: String
        ), updateTask
        case completeTask(id: Int)
        indirect case addComment(id: Int, text: String)
        case deleteTask, recordRun
        case setLinkMeta(id: Int)
        case resetLinkMeta(id: Int)  // case commented

        public enum Kind { case other, wire }

        var kind: Kind {
          switch self {
          case .addTask: return .wire
          default: return .other
          }
        }
      }

      """
    return [
      Check.fails(
        "mcp-commands", "TaskboardMCP constructing a command the reference does not expose is rejected",
        expect: [
          Expect(
            "TaskboardMCP may construct only addTask/updateTask/completeTask; the reference exposes no "
              + "`deleteTask` over MCP (ADR 0001, synthesis graft)",
            path: "\(mcp)/Planted.swift", line: 2),
          Expect("`resetLinkMeta`", line: 5),
        ]
      ) {
        $0.write(
          "\(mcp)/Planted.swift",
          "let a = BoardCommand.addTask(title: \"t\")\nlet b = BoardCommand.deleteTask(id: 1)\n"
            + "// recordRun is documented here\nlet c = \"setLinkMeta\"\nlet d = BoardCommand.resetLinkMeta(id: 1)\n")
      },
      Check.clean("mcp-commands", "mentions in comments and strings, and the allowed commands, are fine") {
        $0.write(
          "\(mcp)/Quiet.swift",
          "// recordRun, deleteTask\nlet s = \"setLinkMeta\"\nlet a = BoardCommand.completeTask(id: 1)\n")
      },
      Check.fails(
        "mcp-commands", "a missing Commands.swift fails instead of passing silently",
        expect: [Expect("cannot find", path: "packages/TaskboardCore/Sources/Commands.swift")]
      ) { $0.remove("\(core)/Commands.swift") },
      Check.fails(
        "mcp-commands", "a Commands.swift without BoardCommand fails",
        expect: [Expect("cannot find `enum BoardCommand`")]
      ) { $0.write("\(core)/Commands.swift", "public enum Other { case a }\n") },
      Check.fails(
        "mcp-commands", "an allowed command that BoardCommand no longer declares is stale",
        expect: [Expect("agent-facing command `completeTask` is not a case of BoardCommand")]
      ) {
        $0.write(
          "\(core)/Commands.swift",
          "public enum BoardCommand {\n  case addTask(title: String)\n  case updateTask(id: Int)\n  case deleteTask(id: Int)\n}\n"
        )
      },
      Check.clean("mcp-commands", "multi-line, comma-separated and indirect cases are parsed; nested types are not") {
        $0.write("\(core)/Commands.swift", tricky)
      },
      Check.unit("mcp-commands", "BoardCommand case names come from the enum body only") {
        let names = try BoardCommandParser.caseNames(inCodeLines: SourceScanner.scan(tricky).code)
        return Check.expect(
          names ?? [],
          [
            "addTask", "updateTask", "completeTask", "addComment", "deleteTask", "recordRun", "setLinkMeta",
            "resetLinkMeta",
          ], "case names")
      },
    ]
  }

  // MARK: unsafe

  private static func unsafe() -> [SelfTestCase] {
    let planted =
      [
        "if !flag { }",  // 1 clean
        "let c = a != b",  // 2 clean
        "let s = \"hello!\"",  // 3 clean
        "let t = x?.y",  // 4 clean
        "let u = a!.b",  // 5
        "let v = f()!",  // 6
        "let w = dict[\"k\"]!",  // 7
        "let z = x!= y",  // 8 clean
        "let q = try! load()",  // 9
        "let r = value as! Int",  // 10
        "final class Box: @unchecked Sendable {}",  // 11
        "nonisolated(unsafe) var global = 0",  // 12
        "// SAFETY: the key is inserted two lines above",  // 13
        "let covered = dict[\"k\"]!",  // 14 covered by the line above
        "let same = a!.b // SAFETY: checked by the guard above",  // 15
        "let allowed = a! // repo-checks:allow unsafe - bridging",  // 16
        "let gap = 1",  // 17 (keeps the allow marker of line 16 away from line 18)
        "let bare = a! // SAFETY:",  // 18 no rationale
        "let interpolated = \"value \\(a!)\"",  // 19
      ].joined(separator: "\n") + "\n"
    return [
      Check.fails(
        "unsafe", "every unsafe construct is flagged, lookalikes and justified ones are not",
        expect: [
          Expect("force unwrap", line: 5), Expect("force unwrap", line: 6), Expect("force unwrap", line: 7),
          Expect("`try!`", line: 9), Expect("`as!`", line: 10), Expect("`@unchecked Sendable`", line: 11),
          Expect("`nonisolated(unsafe)`", line: 12), Expect("force unwrap", line: 18),
          Expect("force unwrap", line: 19),
        ]
      ) { $0.write("\(core)/Planted.swift", planted) },
      Check.fails(
        "unsafe", "the tool's own sources are checked too",
        expect: [Expect("`try!`", path: "tools/repo-checks/Planted.swift", line: 1)]
      ) { $0.write("tools/repo-checks/Planted.swift", "let a = try! f()\n") },
      Check.fails(
        "unsafe", "a marker without a reason is itself a violation and does not suppress",
        expect: [
          Expect("`repo-checks:allow unsafe` needs a reason", line: 1),
          Expect("force unwrap", line: 1),
        ]
      ) { $0.write("\(core)/Planted.swift", "let a = b!.c // repo-checks:allow unsafe\n") },
      Check.clean("unsafe", "SAFETY and allow markers, strings, comments and test targets are fine") {
        $0.write(
          "\(core)/Quiet.swift",
          "// SAFETY: lock held\nlet a = b!.c\nlet c = d!.e // SAFETY: just set\n"
            + "let s = \"a!.b try! as! @unchecked Sendable\"\n// let x = y!\n"
            + "/* repo-checks:allow unsafe - reason */ let z = y!\n")
        $0.write("packages/TaskboardCore/Tests/Free.swift", "let a = b!.c\nlet d = try! e()\n")
      },
      Check.unit("unsafe", "force unwrap detection on lookalikes") {
        let table: [(String, Bool)] = [
          ("if !flag { }", false), ("let c = a != b", false), ("let t = x?.y", false), ("let z = x!= y", false),
          ("if a !== b", false), ("a!==b", false), ("foo(!x)", false), ("let ok = !a && !b", false),
          ("let q = try! f()", false), ("x = y as! Int", false), ("let u = a!.b", true), ("let v = f()!", true),
          ("let w = dict[\"k\"]!", true), ("let n = a!", true), ("let p = (x)!", true), ("a[0]!.c", true),
          ("a! = b", true), ("var v: Foo!", true),
        ]
        for (source, expected) in table
        where UnsafeRule.containsForceUnwrap(SourceScanner.scan(source).code.first ?? "") != expected {
          return "`\(source)`: expected force unwrap \(expected)"
        }
        // Strings are blanked before the check, so `"hello!"` and `print("wow!")` are never seen.
        for source in ["let s = \"hello!\"", "print(\"wow!\")"]
        where UnsafeRule.containsForceUnwrap(SourceScanner.scan(source).code.first ?? "") {
          return "`\(source)` must not count"
        }
        return nil
      },
    ]
  }

  // MARK: single-source

  private static func singleSource() -> [SelfTestCase] {
    [
      Check.fails(
        "single-source", "status literals outside Model.swift are rejected, partial literals are not",
        expect: [
          Expect(
            "status literal \"done\" outside packages/TaskboardCore/Sources/Model.swift (R7",
            path: "packages/TaskboardStore/Sources/Planted.swift", line: 1),
          Expect("\"in_progress\"", line: 2),
          Expect("\"todo\"", line: 5),
          Expect("\"in_review\"", line: 6),
          Expect("\"canceled\"", line: 7),
          Expect("\"duplicate\"", line: 8),
        ]
      ) {
        $0.write(
          "packages/TaskboardStore/Sources/Planted.swift",
          "let a = \"done\"\nlet b = \"in_progress\"\nlet c = \"all done\"\n// let d = \"backlog\"\n"
            + "let e = \"todo\" // comment\n"
            + "let f = \"in_review\"\nlet g = \"canceled\"\nlet h = [\"duplicate\"]\nlet i = \"duplicated\"\n")
      },
      Check.clean("single-source", "Model.swift, tests and this tool may spell the literals") {
        $0.write("packages/TaskboardStore/Tests/Free.swift", "let a = \"done\"\n")
        $0.write("tools/repo-checks/Free.swift", "let a = \"backlog\"\n")
      },
    ]
  }

  // MARK: oracle-pins

  private static func oraclePins() -> [SelfTestCase] {
    let advice = "changes to the published compatibility fixtures require review"
    return [
      Check.fails(
        "oracle-pins", "a reference file that no longer matches its pin is rejected",
        expect: [
          Expect("does not match its SHA-256; \(advice)", path: Fixture.snapshotPath, line: 1)
        ]
      ) { $0.write(Fixture.referencePath, "tampered\n") },
      Check.fails(
        "oracle-pins", "a pinned reference file that is missing is rejected",
        expect: [Expect("pinned file `conformance/wire-version.txt` is missing", path: Fixture.snapshotPath)]
      ) { $0.remove(Fixture.referencePath) },
      Check.fails(
        "oracle-pins", "a golden that no longer matches its pin is rejected",
        expect: [
          Expect("`conformance/goldens/01-a.out.jsonl` does not match", path: Fixture.goldensManifestPath, line: 1)
        ]
      ) { $0.write("conformance/goldens/01-a.out.jsonl", "{\"a\":2}\n") },
      Check.fails(
        "oracle-pins", "a pinned golden that is missing is rejected",
        expect: [Expect("`conformance/goldens/02-b.transcript.txt` is missing", path: Fixture.goldensManifestPath)]
      ) { $0.remove("conformance/goldens/02-b.transcript.txt") },
      Check.fails(
        "oracle-pins", "a golden that is not listed in the manifest is rejected",
        expect: [Expect("golden `99-new.jsonl` is not listed", path: "conformance/goldens/99-new.jsonl")]
      ) { $0.write("conformance/goldens/99-new.jsonl", "{}\n") },
      Check.fails(
        "oracle-pins", "a malformed manifest line is rejected",
        expect: [Expect("malformed manifest line", path: Fixture.snapshotPath, line: 2)]
      ) { $0.append(Fixture.snapshotPath, "garbage line\n") },
      Check.fails(
        "oracle-pins", "a manifest path that leaves the repository is rejected",
        expect: [Expect("must be a relative path inside the repository", path: Fixture.snapshotPath, line: 2)]
      ) { $0.append(Fixture.snapshotPath, String(repeating: "a", count: 64) + "  ../escape\n") },
      Check.clean(
        "oracle-pins", "absent manifests are a note, not a failure",
        notes: [
          "\(Fixture.snapshotPath) missing, skipped", "\(Fixture.goldensManifestPath) missing, skipped",
        ]
      ) {
        $0.remove(Fixture.snapshotPath)
        $0.remove(Fixture.goldensManifestPath)
      },
    ]
  }

  // MARK: pbxproj

  private static func pbxproj() -> [SelfTestCase] {
    let changed = ["README.md", Fixture.pbxprojPath]
    return [
      Check.fails(
        "pbxproj", "a changed pbxproj without the xcodeproj label is rejected",
        expect: [Expect("label the pull request `xcodeproj`", path: Fixture.pbxprojPath)]
      ) {
        $0.environment = ["REPO_CHECKS_BASE_REF": "origin/main", "REPO_CHECKS_PR_LABELS": "docs, xcodeproj-ish"]
        $0.changedFiles = changed
      },
      Check.clean("pbxproj", "the xcodeproj label allows the change (among other labels, with spaces)") {
        $0.environment = ["REPO_CHECKS_BASE_REF": "origin/main", "REPO_CHECKS_PR_LABELS": "docs, xcodeproj"]
        $0.changedFiles = changed
      },
      Check.clean("pbxproj", "without REPO_CHECKS_BASE_REF the rule is skipped") {
        $0.changedFiles = changed
      },
      Check.clean("pbxproj", "a diff without a pbxproj passes") {
        $0.environment = ["REPO_CHECKS_BASE_REF": "origin/main"]
        $0.changedFiles = ["README.md", "Package.swift"]
      },
    ]
  }

  // MARK: version-sync

  private static func versionSync() -> [SelfTestCase] {
    [
      Check.fails(
        "version-sync", "a wire version that differs from the reference server is rejected",
        expect: [Expect("wireVersion \"0.3.0\" differs from the reference server VERSION '0.2.0'")]
      ) { $0.write("\(mcp)/ToolSpecs.swift", Fixture.toolSpecsSource.replacingFirst("0.2.0", with: "0.3.0")) },
      Check.fails(
        "version-sync", "a missing ToolSpecs.swift is rejected",
        expect: [Expect("cannot find `static let wireVersion", path: "\(mcp)/ToolSpecs.swift")]
      ) { $0.remove("\(mcp)/ToolSpecs.swift") },
      Check.fails(
        "version-sync", "a reference server without VERSION is rejected",
        expect: [Expect("cannot read the wire version", path: Fixture.referencePath)]
      ) { $0.write(Fixture.referencePath, "// const VERSION = '0.2.0'\n") },
      Check.fails(
        "version-sync", "a MARKETING_VERSION that differs from MCPVersion.current is rejected",
        expect: [
          Expect("MARKETING_VERSION 0.3.0 differs from MCPVersion.current 0.2.0", path: Fixture.pbxprojPath, line: 4)
        ]
      ) {
        $0.write(
          Fixture.pbxprojPath, "// !$*UTF8*$!\n{\n  MARKETING_VERSION = 0.2.0;\n  MARKETING_VERSION = 0.3.0;\n}\n")
      },
      Check.fails(
        "version-sync", "a pbxproj without a readable MCPVersion.current is rejected",
        expect: [Expect("cannot find the `semver: (a, b, c)` literal")]
      ) { $0.remove("packages/GnomeInstall/Sources/MCPVersion.swift") },
      Check.clean("version-sync", "quoted MARKETING_VERSIONs are handled") {
        $0.write(Fixture.referencePath, "0.2.0\n")
        $0.write(Fixture.pbxprojPath, "{\n  MARKETING_VERSION = \"0.2.0\";\n}\n")
        // The snapshot pin is a different rule's business; only the versions matter here.
      },
      Check.clean(
        "version-sync", "without an Xcode project the product version check is skipped with a note",
        notes: ["apps/macos has no Xcode project yet"]
      ) {
        $0.remove(Fixture.pbxprojPath)
        $0.remove(Fixture.xcconfigPath)
      },
    ]
  }

  // MARK: agents-files

  private static func agentsFiles() -> [SelfTestCase] {
    [
      Check.fails(
        "agents-files", "a root CLAUDE.md that is more than the pointer is rejected",
        expect: [Expect("must be exactly the single line `@AGENTS.md`", path: "CLAUDE.md")]
      ) { $0.write("CLAUDE.md", "@AGENTS.md\nextra\n") },
      Check.fails(
        "agents-files", "a missing root AGENTS.md is rejected",
        expect: [Expect("missing", path: "AGENTS.md")]
      ) { $0.remove("AGENTS.md") },
      Check.fails(
        "agents-files", "a package without AGENTS.md is rejected",
        expect: [Expect("missing", path: "packages/JSCompat/AGENTS.md")]
      ) { $0.remove("packages/JSCompat/AGENTS.md") },
      Check.fails(
        "agents-files", "a package CLAUDE.md that is not the pointer is rejected",
        expect: [Expect("must be exactly", path: "packages/TaskboardCore/CLAUDE.md")]
      ) { $0.write("packages/TaskboardCore/CLAUDE.md", "# copy of AGENTS\n") },
      Check.fails(
        "agents-files", "a package without a CLAUDE.md is rejected",
        expect: [Expect("missing", path: "packages/TaskboardStore/CLAUDE.md")]
      ) { $0.remove("packages/TaskboardStore/CLAUDE.md") },
      Check.fails(
        "agents-files", "a package without Swift tests is rejected",
        expect: [Expect("needs a Tests directory", path: "packages/GnomeInstall/Tests")]
      ) { $0.remove("packages/GnomeInstall/Tests/GnomeInstallTests.swift") },
      Check.fails(
        "agents-files", "a package without a matching test target is rejected",
        expect: [Expect("needs a test target named GnomeInstallTests", path: "Package.swift")]
      ) { $0.removeTarget("GnomeInstallTests") },
      Check.clean("agents-files", "the pointer without a trailing newline is fine; apps are exempt") {
        $0.write("CLAUDE.md", "@AGENTS.md")
        $0.write("apps/mcp/Sources/MCPCommand/NoAgents.swift", "let a = 1\n")
      },
    ]
  }
}

extension String {
  /// The first occurrence of `target` replaced.
  fileprivate func replacingFirst(_ target: String, with replacement: String) -> String {
    guard let range = range(of: target) else { return self }
    return replacingCharacters(in: range, with: replacement)
  }
}
