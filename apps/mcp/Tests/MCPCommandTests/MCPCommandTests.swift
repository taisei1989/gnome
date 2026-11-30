import CryptoKit
import Foundation
import GnomeInstall
import Testing

@testable import MCPCommand

/// The repository root, from this file's own path (`apps/mcp/Tests/MCPCommandTests/MCPCommandTests.swift`).
private let repositoryRoot = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().deletingLastPathComponent().path

/// The built `gnome-mcp` next to the test bundle (the products directory), when this run built it.
private final class BundleToken {}

private let builtBinary: String? = {
  var directories = [Bundle(for: BundleToken.self).bundleURL.deletingLastPathComponent()]
  directories += Bundle.allBundles.filter { $0.bundlePath.hasSuffix(".xctest") }.map {
    $0.bundleURL.deletingLastPathComponent()
  }
  for directory in directories {
    let candidate = directory.appendingPathComponent("gnome-mcp").path
    if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
  }
  return nil
}()

@Suite("gnome-mcp command line")
struct MCPCommandTests {
  @Test func versionVerbPrintsTheProductVersionNotTheWireVersion() async {
    let admin = AdminHome()
    #expect(await admin.run(["--version"]) == 0)
    #expect(admin.capture.stdout == [MCPVersion.current.description])
    #expect(admin.capture.stdout != ["0.2.0"])
    #expect(admin.capture.stderr.isEmpty)
    // spelled the other ways, and nothing else accepted after it
    #expect(await admin.run(["-v"]) == 0)
    #expect(await admin.run(["--version", "now"]) == 2)
  }

  /// The version the app and the binary share is stated once in the xcconfig (`make release` bumps it with `MCPVersion.current`;
  /// repo-checks `version-sync` asserts the same).
  @Test func theProductVersionIsTheXcconfigMarketingVersion() throws {
    let text = try String(contentsOfFile: repositoryRoot + "/apps/macos/Config/Base.xcconfig", encoding: .utf8)
    let line = try #require(text.split(separator: "\n").first { $0.hasPrefix("MARKETING_VERSION") })
    let declared = line.split(separator: "=").last.map { $0.trimmingCharacters(in: .whitespaces) }
    #expect(MCPVersion.current.description == declared)
  }

  @Test func anUnknownVerbPrintsTheUsageOnStderrAndExitsTwo() async {
    let admin = AdminHome()
    #expect(await admin.run(["frobnicate"]) == 2)
    #expect(admin.capture.stdout.isEmpty)
    #expect(admin.capture.stderr.first == "gnome-mcp: unknown command 'frobnicate'")
    #expect(admin.capture.stderr.joined(separator: "\n").contains("usage: gnome-mcp"))
    #expect(admin.cliLog.isEmpty)
  }

  @Test func anUnknownFlagOrAMalformedUseIsAUsageErrorForEveryVerb() async {
    let admin = AdminHome()
    for arguments in [
      ["install", "--bogus"], ["register", "--dry-run", "--bogus"], ["register", "--agent"], ["register", "extra"],
      ["register", "--dry-run=yes"], ["unregister"], ["unregister", "--agent", "codex"],
      ["doctor", "--shadow", "--agent", "codex"],
      ["rollback", "--to"], ["rollback", "--to=a", "--oops"], ["doctor", "--jsno"],
    ] {
      #expect(await admin.run(arguments) == 2, "\(arguments)")
    }
    #expect(admin.capture.stderr.contains("gnome-mcp: unknown option '--bogus'"))
    #expect(admin.capture.stderr.contains("gnome-mcp: --agent needs a value"))
    #expect(admin.capture.stderr.contains("gnome-mcp: unexpected argument 'extra'"))
    #expect(admin.cliLog.isEmpty)
  }

  @Test func helpPrintsTheUsageAndExitsZero() async {
    let admin = AdminHome()
    #expect(await admin.run(["--help"]) == 0)
    #expect(admin.capture.stdout.joined(separator: "\n").contains("gnome-mcp register"))
  }

  @Test func optionsAcceptBothSpellingsOfAValue() throws {
    let spaced = try AdminVerbs.parse(["--agent", "codex", "--dry-run"], flags: ["--dry-run"], valued: ["--agent"])
    let equals = try AdminVerbs.parse(["--agent=claude:/x y", "--dry-run"], flags: ["--dry-run"], valued: ["--agent"])
    #expect(spaced.values == ["--agent": "codex"] && spaced.flags == ["--dry-run"])
    #expect(equals.values == ["--agent": "claude:/x y"])
    #expect(throws: UsageError.self) {
      try AdminVerbs.parse(["--agent", "--dry-run"], flags: ["--dry-run"], valued: ["--agent"])
    }
  }

  @Test func theHomeIsGnomeHomeThenHomeAndNeverGuessed() {
    func home(_ environment: [String: String]) -> String? {
      AdminContext.process(executable: "gnome-mcp", environment: environment).home
    }
    #expect(home(["GNOME_HOME": "/g", "HOME": "/h"]) == "/g")
    #expect(home(["HOME": "/h"]) == "/h")
    #expect(home(["GNOME_HOME": "", "HOME": "/h"]) == "/h")
    #expect(home([:]) == nil)
  }

  @Test func withoutAHomeEveryVerbThatNeedsOneFailsInsteadOfGuessing() async {
    let admin = AdminHome()
    var context = admin.context()
    context.home = nil
    for arguments in [["install"], ["register"], ["unregister", "--restore"], ["doctor"], ["rollback"]] {
      #expect(await admin.run(arguments, context: context) == 1, "\(arguments)")
    }
    #expect(admin.capture.stderr.allSatisfy { $0.hasPrefix("gnome-mcp: neither GNOME_HOME nor HOME") })
  }

  /// Agents spawn `gnome-mcp` with no arguments: that path is the stdio server and parses no flags.
  @Test(.enabled(if: builtBinary != nil, "the gnome-mcp executable was not built in this run"))
  func noArgumentsRunsTheServerAndNeverParsesFlags() throws {
    let binary = try #require(builtBinary)
    let admin = AdminHome()
    let process = Process()
    process.executableURL = URL(fileURLWithPath: binary)
    process.environment = ["HOME": admin.home, "TASKBOARD_FILE": admin.home + "/board.json"]
    let input = Pipe(), output = Pipe()
    process.standardInput = input
    process.standardOutput = output
    process.standardError = Pipe()
    try process.run()
    input.fileHandleForWriting.write(
      Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#.utf8 + [0x0A]))
    try input.fileHandleForWriting.close()
    let reply = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    #expect(reply.contains(#""serverInfo":{"name":"taskboard","version":"0.2.0"}"#), "\(reply)")
    #expect(process.terminationStatus == 0)
  }

  @Test(.enabled(if: builtBinary != nil, "the gnome-mcp executable was not built in this run"))
  func theBuiltBinaryReportsItsVersionAndRejectsUnknownVerbsWithExitTwo() throws {
    let binary = try #require(builtBinary)
    func run(_ arguments: [String]) throws -> (status: Int32, out: String, err: String) {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: binary)
      process.arguments = arguments
      process.environment = ["HOME": NSTemporaryDirectory()]
      let out = Pipe(), err = Pipe()
      process.standardOutput = out
      process.standardError = err
      try process.run()
      let o = out.fileHandleForReading.readDataToEndOfFile(), e = err.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      return (process.terminationStatus, String(decoding: o, as: UTF8.self), String(decoding: e, as: UTF8.self))
    }
    let version = try run(["--version"])
    #expect(version.status == 0 && version.out == MCPVersion.current.description + "\n")
    let unknown = try run(["nope"])
    #expect(unknown.status == 2 && unknown.err.contains("usage: gnome-mcp"))
  }
}

@Suite("gnome-mcp constants")
struct ConstantsTests {
  /// The `tools/list` reply of golden 01: its `result`, as the oracle wrote it (compact JSON.stringify).
  private func goldenToolsReply() throws -> String {
    let path = repositoryRoot + "/conformance/goldens/01-initialize-and-protocol.out.jsonl"
    let text = try String(contentsOfFile: path, encoding: .utf8)
    return try #require(
      text.split(separator: "\n").first { $0.contains(#""result":{"tools":[{"name":"list_tasks""#) }.map(String.init))
  }

  @Test func theGoldenDigestConstantIsRecomputedFromTheGoldenFile() throws {
    let line = try goldenToolsReply()
    let marker = try #require(line.range(of: #""result":"#))
    let result = String(line[marker.upperBound...].dropLast())  // up to the closing brace of the envelope
    let direct = SHA256.hash(data: Data(result.utf8)).map { String(format: "%02x", $0) }.joined()
    #expect(AdminVerbs.goldenToolsListSHA256 == direct)
    // and doctor's own canonicalization (parse + compact stringify) lands on the same bytes
    #expect(ToolsListDigest.sha256(ofReplyLine: line) == AdminVerbs.goldenToolsListSHA256)
  }

  @Test func theDoctorsWireVersionIsTheReferencesVersion() throws {
    let version = try String(contentsOfFile: repositoryRoot + "/conformance/wire-version.txt", encoding: .utf8)
    #expect(version.trimmingCharacters(in: .whitespacesAndNewlines) == Doctor.wireServerVersion)
    #expect(Doctor.wireServerName == "taskboard")
  }
}

@Suite("gnome-mcp register / unregister / doctor")
struct AdminVerbTests {
  /// The commands of MIGRATION.md Phase 3, with `<home>` filled in: Codex, Claude personal, Claude default.
  func expectedCommands(_ admin: AdminHome) -> [String] {
    let json = #"'{"type":"stdio","command":"\#(admin.stable)","args":[],"env":{}}'"#
    return [
      // Codex is edited in place: the real `codex mcp add|remove` rewrites the whole config.toml
      "# codex: no `codex mcp` call (it rewrites the whole file); gnome-mcp replaces only the [mcp_servers.taskboard] table of \(admin.home)/.codex/config.toml in place with:",
      "# [mcp_servers.taskboard]",
      "# command = \"\(admin.stable)\"",
      "CLAUDE_CONFIG_DIR=\(admin.personal) claude mcp remove taskboard -s user",
      "CLAUDE_CONFIG_DIR=\(admin.personal) claude mcp add-json -s user taskboard \(json)",
      "claude mcp remove taskboard -s user",
      "claude mcp add-json -s user taskboard \(json)",
    ]
  }

  @Test func dryRunForAllAgentsPrintsExactlyTheCommandsOfMigrationMd() async throws {
    let admin = AdminHome()
    admin.populate()
    let before = [
      admin.read(".claude.json"), admin.read(".claude_personal/.claude.json"), admin.read(".codex/config.toml"),
    ]

    #expect(await admin.run(["register", "--agent", "all", "--dry-run"]) == 0)
    #expect(admin.capture.stdout == expectedCommands(admin))
    #expect(admin.capture.stderr.count == 3)
    #expect(admin.capture.stderr.allSatisfy { $0.hasPrefix("# ") })
    // a dry run spawns nothing and writes nothing
    #expect(admin.cliLog.isEmpty)
    #expect(
      before == [
        admin.read(".claude.json"), admin.read(".claude_personal/.claude.json"), admin.read(".codex/config.toml"),
      ])
    #expect(!FileManager.default.fileExists(atPath: admin.home + "/.taskboard/bin/install-state.json"))

    // ... and they are the commands the migration document shows (continuation lines joined, <home> substituted)
    var document = try String(contentsOfFile: repositoryRoot + "/docs/MIGRATION.md", encoding: .utf8)
    document = document.replacing(try Regex(#"\\\n#\s+"#), with: "")
    for line in admin.capture.stdout {
      #expect(
        document.contains(line.replacingOccurrences(of: admin.home, with: "<home>")), "not in MIGRATION.md: \(line)")
    }
  }

  /// `scripts/migrate.sh` derives its agent list from this verb, so a profile `register --agent all` would touch can
  /// never be left behind on the Node server.
  @Test func theAgentsVerbListsEveryDiscoveredTargetInCutOverOrderAndWritesNothing() async throws {
    let admin = AdminHome()
    admin.populate()
    admin.write(".claude_demo/.claude.json", "{}")
    admin.write(".claude_work/notes.txt", "a profile directory without a config is not an agent")
    let before = [
      admin.read(".claude.json"), admin.read(".claude_personal/.claude.json"), admin.read(".claude_demo/.claude.json"),
      admin.read(".codex/config.toml"),
    ]

    #expect(await admin.run(["agents"]) == 0)
    #expect(
      admin.capture.stdout == ["codex", "claude:\(admin.home)/.claude_demo", "claude:\(admin.personal)", "claude"])
    #expect(admin.capture.stderr.isEmpty)

    // every printed key is what `--agent` accepts, and resolves to the target `all` yields at that position
    let registry = AgentRegistry.discover(home: admin.home, tools: nil)
    #expect(admin.capture.stdout.count == registry.targets.count)
    for (key, target) in zip(admin.capture.stdout, registry.targets) {
      #expect(target.key == key)
      #expect(try registry.resolve(agent: key) == [target], "\(key)")
    }

    // read-only: no spawn, no config touched, no install state
    #expect(admin.cliLog.isEmpty)
    #expect(
      before == [
        admin.read(".claude.json"), admin.read(".claude_personal/.claude.json"),
        admin.read(".claude_demo/.claude.json"),
        admin.read(".codex/config.toml"),
      ])
    #expect(!FileManager.default.fileExists(atPath: admin.home + "/.taskboard/bin/install-state.json"))

    // takes no arguments; nothing found prints nothing and exits 1
    #expect(await admin.run(["agents", "--agent", "codex"]) == 2)
    let empty = AdminHome()
    #expect(await empty.run(["agents"]) == 1)
    #expect(empty.capture.stdout.isEmpty)
    #expect(empty.capture.stderr.contains { $0.contains("no agent configuration found") })
  }

  @Test func dryRunForOneAgentAndTheDefaultAgentIsAll() async throws {
    let admin = AdminHome()
    admin.populate()
    #expect(await admin.run(["register", "--agent", "codex", "--dry-run"]) == 0)
    #expect(admin.capture.stdout == Array(expectedCommands(admin).prefix(3)))
    #expect(await admin.run(["register", "--agent=claude:\(admin.personal)", "--dry-run"]) == 0)
    #expect(Array(admin.capture.stdout.suffix(2)) == Array(expectedCommands(admin)[3...4]))
    let count = admin.capture.stdout.count
    #expect(await admin.run(["register", "--dry-run"]) == 0)
    #expect(Array(admin.capture.stdout.dropFirst(count)) == expectedCommands(admin))
  }

  @Test func registerWritesThroughTheCLIsAndASecondRunIsUnchanged() async throws {
    let admin = AdminHome()
    admin.populate()
    #expect(await admin.run(["register", "--agent", "all"]) == 0)
    #expect(
      admin.capture.stdout.map { String($0.prefix(while: { $0 != "(" })) } == [
        "codex: registered ", "claude:\(admin.personal): registered ", "claude: registered ",
      ])
    #expect(
      admin.cliLog.count == 4, "two Claude profiles, remove + add each; Codex is edited in place: \(admin.cliLog)")
    #expect(admin.taskboardCommand() == admin.stable)
    #expect(admin.taskboardCommand(".claude_personal/.claude.json") == admin.stable)
    #expect(admin.read(".codex/config.toml")?.contains("command = \"\(admin.stable)\"") == true)
    #expect(admin.serverNames() == ["other", "taskboard"])

    let calls = admin.cliLog.count
    let printed = admin.capture.stdout.count
    #expect(await admin.run(["register", "--agent", "all"]) == 0)
    #expect(
      Array(admin.capture.stdout.dropFirst(printed)) == [
        "codex: unchanged", "claude:\(admin.personal): unchanged", "claude: unchanged",
      ])
    #expect(admin.cliLog.count == calls)  // N2: a second run touches nothing
    // and a dry run of an already registered agent has nothing to print on stdout
    let lines = admin.capture.stdout.count
    #expect(await admin.run(["register", "--dry-run"]) == 0)
    #expect(admin.capture.stdout.count == lines)
    #expect(admin.capture.stderr.last == "# claude: unchanged (already \(admin.stable))")
  }

  @Test func registerStopsAtTheFirstFailureAndSaysWhy() async {
    let admin = AdminHome()
    admin.populate()
    try? FileManager.default.removeItem(atPath: admin.stable)  // not installed
    #expect(await admin.run(["register", "--agent", "all"]) == 1)
    #expect(admin.capture.stderr.contains { $0.contains("is not an installed gnome-mcp") })
    #expect(admin.cliLog.isEmpty)
    #expect(admin.capture.stdout.isEmpty)
  }

  @Test func registerWithNoAgentConfigsAnywhereIsAFailureThatSaysSo() async {
    let admin = AdminHome()
    #expect(await admin.run(["register", "--agent", "all"]) == 1)
    #expect(admin.capture.stderr.contains { $0.contains("no agent configuration found") })
  }

  @Test func unregisterRestoresTheRecordedNodeEntries() async throws {
    let admin = AdminHome()
    admin.populate()
    #expect(await admin.run(["register", "--agent", "all"]) == 0)

    let calls = admin.cliLog.count
    #expect(await admin.run(["unregister", "--restore", "--agent", "all", "--dry-run"]) == 0)
    #expect(admin.cliLog.count == calls)
    #expect(admin.capture.stdout.contains("# command = \"\(admin.node)\""))
    #expect(admin.capture.stdout.contains("# args = [\"\(admin.mjs)\"]"))

    #expect(await admin.run(["unregister", "--restore", "--agent", "all"]) == 0)
    #expect(admin.taskboardCommand() == admin.node)
    #expect(admin.serverNames() == ["other", "taskboard"])
    #expect(admin.read(".codex/config.toml")?.contains("command = \"\(admin.node)\"") == true)
    // nothing is recorded any more: `all` skips quietly, an explicit agent is an error
    #expect(await admin.run(["unregister", "--restore", "--agent", "all"]) == 0)
    #expect(await admin.run(["unregister", "--restore", "--agent", "codex"]) == 1)
  }

  @Test func doctorNarrowsToOneAgentAndRendersJSON() async throws {
    let admin = AdminHome()
    admin.populate()
    // fails: the node server the entry points at is not there
    #expect(await admin.run(["doctor", "--agent", "codex", "--json"]) == 1)
    let report = try #require(
      JSONSerialization.jsonObject(with: Data(admin.capture.stdout.joined(separator: "\n").utf8)) as? [String: Any])
    #expect(report["passed"] as? Bool == false)
    let names = (report["checks"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
    // with --agent only that agent's checks run: the machine-wide ones (stable binary, locks, ...) run once without it
    #expect(names.first == "codex: registered")
    #expect(names.allSatisfy { $0.hasPrefix("codex:") }, "\(names)")
    #expect(admin.cliLog.isEmpty)  // doctor never goes through the agents' CLIs
  }

  @Test func doctorWithoutAnAgentRunsTheMachineWideChecksToo() async throws {
    let admin = AdminHome()
    admin.populate()
    _ = await admin.run(["doctor"])
    let text = admin.capture.stdout.joined(separator: "\n")
    #expect(text.contains("stable binary:"))
    #expect(text.contains("lock board.lock:"))
    #expect(text.contains("codex: registered:"))
  }

  /// Finding 7: `rollback --to ..` used to point the symlink at itself.
  @Test(arguments: ["..", "../versions", "ABCDEF012345", "0123456789a"])
  func rollbackToAnythingButAnInstalledTwelveDigitHexVersionFailsAndChangesNothing(version: String) async {
    let admin = AdminHome()
    admin.populate()
    let before = try? FileManager.default.destinationOfSymbolicLink(atPath: admin.stable)
    #expect(await admin.run(["rollback", "--to", version]) == 1)
    #expect(admin.capture.stderr == ["gnome-mcp: no installed version \(version) under versions/"])
    #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: admin.stable)) == before)
  }

  /// Finding 3 at the command line: `install --if-newer` is what the app does on launch.
  @Test func installIfNewerSaysWhyItLeftTheInstalledBuildAloneAndARollbackPinsIt() async throws {
    let admin = AdminHome()
    let (a, b) = (admin.fakeGnomeMCP(build: 1), admin.fakeGnomeMCP(build: 2))
    #expect(await admin.run(["install", "--binary", a]) == 0)
    // the same version, other bytes: not newer, the verified build stays
    let link = try FileManager.default.destinationOfSymbolicLink(atPath: admin.stable)
    #expect(await admin.run(["install", "--if-newer", "--binary", b]) == 0)
    #expect(
      admin.capture.stdout.last
        == "unchanged: version \(MCPVersion.current) is installed and this build is not newer (--if-newer)")
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: admin.stable) == link)

    // an explicit install, then a rollback: the launch-time install must not undo the rollback
    #expect(await admin.run(["install", "--binary", b]) == 0)
    #expect(await admin.run(["rollback"]) == 0)
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: admin.stable) == link)
    #expect(await admin.run(["install", "--if-newer", "--binary", b]) == 0)
    #expect(
      admin.capture.stdout.last
        == "skipped: rolled back to version \(MCPVersion.current) (--if-newer); run `gnome-mcp install` without it to leave the rollback"
    )
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: admin.stable) == link)
    // an explicit install ends the rollback
    #expect(await admin.run(["install", "--binary", b]) == 0)
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: admin.stable) != link)
  }

  @Test func rollbackWithNothingToRollBackToFailsClearly() async {
    let admin = AdminHome()
    #expect(await admin.run(["rollback"]) == 1)
    #expect(
      admin.capture.stderr == ["gnome-mcp: nothing to roll back to: install-state.json records no previous version"])
  }

  /// install -> rollback end to end with the real binary, when this run built it.
  @Test(.enabled(if: builtBinary != nil, "the gnome-mcp executable was not built in this run"))
  func installVerifiesTheBinaryByRunningItAndIsIdempotent() async throws {
    let binary = try #require(builtBinary)
    let admin = AdminHome()
    admin.write(".taskboard/board.json", #"{"version":1,"nextNumber":1,"tasks":[]}"#)
    #expect(await admin.run(["install", "--binary", binary]) == 0)
    #expect(admin.capture.stdout.last?.hasPrefix("installed gnome-mcp \(MCPVersion.current) (") == true)
    #expect(FileManager.default.isExecutableFile(atPath: admin.stable))
    #expect(await admin.run(["install", "--binary", binary]) == 0)
    #expect(admin.capture.stdout.last == "unchanged: \(admin.stable) already runs this build")
    #expect(await admin.run(["install", "--binary", binary, "--if-newer"]) == 0)
    // the installed copy is the one agents run: it speaks the frozen wire version
    #expect(await admin.run(["rollback"]) == 1)  // only one version so far
    #expect(admin.read(".taskboard/board.json") == #"{"version":1,"nextNumber":1,"tasks":[]}"#)
  }
}

@Suite("scripts/migrate.sh")
struct MigrateScriptTests {
  private func script() throws -> String {
    try String(contentsOfFile: repositoryRoot + "/scripts/migrate.sh", encoding: .utf8)
  }

  /// Finding 8: the agent list is one array; the prompt, the loop and the failure report derive from it.
  @Test func theAgentListIsOneArrayAndNothingSpellsItsLength() throws {
    let text = try script()
    #expect(text.components(separatedBy: "agents=(").count == 2, "one definition of the list")
    #expect(!text.lowercased().contains("three"))
    #expect(text.contains("${#agents[@]}"))
    #expect(text.contains("for agent in \"${agents[@]}\""))
  }

  /// Finding 2/5: a failing step reports what was migrated and the rollback command; the global doctor runs once, before
  /// the per-agent ones.
  @Test func aFailingStepNamesTheMigratedAgentsAndTheRollbackCommand() throws {
    let text = try script()
    #expect(text.contains("set -Eeuo pipefail"))
    #expect(text.contains("trap on_error ERR"))
    #expect(text.contains("unregister --restore --agent $agent"))
    #expect(text.contains("migrated+=(\"$agent\")"))
    let global = try #require(text.range(of: "\"$bin\" doctor\n"))
    let loop = try #require(text.range(of: "for agent in \"${agents[@]}\""))
    #expect(global.lowerBound < loop.lowerBound)
    #expect(text.contains("\"$bin\" doctor --agent \"$agent\""))
  }
}
