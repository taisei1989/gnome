import Foundation
import Testing

@testable import GnomeInstall

// Fake `claude` / `codex` executables and a temp home for every test (rule R6, N3): the real configs and CLIs are
// never touched. A registration goes through the agent's own CLI (N1) and is idempotent (N2).
@Suite("AgentRegistry discovery and status")
struct RegistryStatusTests {
  @Test func discoverFindsEveryConfigInCutOverOrder() throws {
    let rig = try Rig()
    rig.t.write(".claude_empty/placeholder", "not a profile: no .claude.json inside")
    rig.t.write(".claude_zzz/.claude.json", "{}")
    let registry = AgentRegistry.discover(home: rig.t.home, tools: AgentTools())
    #expect(
      registry.targets == [
        .codex(home: rig.t.home), .claudeCode(configDir: rig.personal),
        .claudeCode(configDir: rig.t.home + "/.claude_zzz"),
        .claudeCode(configDir: nil),
      ])
    #expect(
      registry.targets.map(\.key) == ["codex", "claude:\(rig.personal)", "claude:\(rig.t.home)/.claude_zzz", "claude"])
    #expect(AgentRegistry.discover(home: rig.t.root + "/empty-home", tools: AgentTools()).targets.isEmpty)
  }

  @Test func statusIsReadOnlyAndNeverSpawnsAnything() throws {
    let rig = try Rig()
    let registry = rig.registry.restricting(to: rig.registry.targets)
    let before = rig.t.read(".claude.json")
    let node = ServerEntry(command: rig.node, args: [rig.mjs], env: [:])
    #expect(try registry.status(.claudeCode(configDir: nil)) == .legacyNode(node))
    #expect(try registry.status(.claudeCode(configDir: rig.personal)) == .legacyNode(node))
    #expect(try registry.status(.codex(home: rig.t.home)) == .legacyNode(node))
    #expect(rig.t.read(".claude.json") == before)
    #expect(rig.t.cliLog.isEmpty)
  }

  @Test func claudeStatusClassifiesEveryShape() throws {
    let t = TempHome()
    let registry = AgentRegistry(home: t.home, targets: [], tools: AgentTools())
    let stable = t.layout.stableBinary
    func status(_ servers: String?) throws -> RegistrationStatus {
      t.write(".claude.json", servers.map { #"{"mcpServers":\#($0),"other":1}"# } ?? #"{"numStartups":1}"#)
      return try registry.status(.claudeCode(configDir: nil))
    }
    #expect(try status(nil) == .notRegistered)
    #expect(try status("{}") == .notRegistered)
    #expect(try status(#"{"a":{"command":"x"}}"#) == .notRegistered)
    #expect(
      try status(#"{"taskboard":{"type":"stdio","command":"\#(stable)","args":[],"env":{}}}"#)
        == .native(ServerEntry(command: stable)))
    #expect(
      try status(#"{"taskboard":{"command":"/usr/local/bin/node","args":["/x/mcp-server.mjs"]}}"#)
        == .legacyNode(ServerEntry(command: "/usr/local/bin/node", args: ["/x/mcp-server.mjs"])))
    #expect(
      try status(#"{"taskboard":{"command":"/opt/wrap","args":["/x/mcp-server.mjs"]}}"#)
        == .legacyNode(ServerEntry(command: "/opt/wrap", args: ["/x/mcp-server.mjs"])))
    #expect(
      try status(#"{"taskboard":{"command":"/opt/custom","args":["-v"],"env":{"K":"V"}}}"#)
        == .other(ServerEntry(command: "/opt/custom", args: ["-v"], env: ["K": "V"])))
    if case .other = try status(#"{"taskboard":{"type":"http","url":"https://example.com/mcp"}}"#) {
    } else {
      Issue.record("an http entry is neither the node server nor gnome-mcp")
    }
    // a missing config file is "not registered", an unparseable one is an error naming the file
    try FileManager.default.removeItem(atPath: t.path(".claude.json"))
    #expect(try registry.status(.claudeCode(configDir: nil)) == .notRegistered)
    t.write(".claude.json", "{ not json")
    #expect(throws: InstallError.self) { try registry.status(.claudeCode(configDir: nil)) }
  }

  @Test func codexStatusReadsOnlyTheTaskboardTable() throws {
    let t = TempHome()
    let registry = AgentRegistry(home: t.home, targets: [], tools: AgentTools())
    let target = AgentTarget.codex(home: t.home)
    #expect(try registry.status(target) == .notRegistered)
    t.write(".codex/config.toml", "model = \"o3\"\n")
    #expect(try registry.status(target) == .notRegistered)

    // garbage in OTHER tables never makes status fail
    let stable = t.layout.stableBinary
    t.write(
      ".codex/config.toml",
      """
      [broken
      key = = =
      [mcp_servers.taskboard]
      command = '\(stable)'   # literal string
      args = []
      env = { A = "1", B = '2' }
      [tail]
      x = {{{
      """)
    #expect(try registry.status(target) == .native(ServerEntry(command: stable, args: [], env: ["A": "1", "B": "2"])))

    t.write(
      ".codex/config.toml",
      """
      [mcp_servers.taskboard]
      command = "/h/.local/bin/node"
      args = [
        "/h/.taskboard/mcp-server.mjs",  # trailing comma and a comment
      ]

      [mcp_servers.taskboard.env]
      TASKBOARD_FILE = "/x/board.json"
      """)
    #expect(
      try registry.status(target)
        == .legacyNode(
          ServerEntry(
            command: "/h/.local/bin/node", args: ["/h/.taskboard/mcp-server.mjs"],
            env: ["TASKBOARD_FILE": "/x/board.json"])
        ))

    // the taskboard table itself being unparseable is an error that names the file
    t.write(".codex/config.toml", "[mcp_servers.taskboard]\ncommand = \"unterminated\n")
    #expect(throws: InstallError.self) { try registry.status(target) }
  }

  @Test func agentSpecsResolve() throws {
    let rig = try Rig()
    let registry = rig.registry
    #expect(try registry.resolve(agent: "all") == registry.targets)
    #expect(try registry.resolve(agent: "claude") == [.claudeCode(configDir: nil)])
    #expect(try registry.resolve(agent: "codex") == [.codex(home: rig.t.home)])
    #expect(try registry.resolve(agent: "claude:/x/profile") == [.claudeCode(configDir: "/x/profile")])
    #expect(try registry.resolve(agent: "claude:~/.claude_personal") == [.claudeCode(configDir: rig.personal)])
    #expect(throws: InstallError.unknownAgent("gemini")) { try registry.resolve(agent: "gemini") }
    #expect(throws: InstallError.unknownAgent("claude:")) { try registry.resolve(agent: "claude:") }
  }
}

@Suite("AgentRegistry plans (--dry-run)")
struct RegistryPlanTests {
  @Test func allThreeAgentsPrintExactlyTheCommandsOfMigrationMd() throws {
    let rig = try Rig()
    let stable = rig.stable
    let json = #"'{"type":"stdio","command":"\#(stable)","args":[],"env":{}}'"#
    var lines: [String] = []
    for target in rig.registry.targets {
      lines += rig.registry.registrationPlan(for: target, command: stable).lines
    }
    #expect(
      lines == [
        // Codex: edited in place, no `codex mcp` call (it rewrites the whole file)
        "# codex: no `codex mcp` call (it rewrites the whole file); gnome-mcp replaces only the [mcp_servers.taskboard] table of \(rig.t.home)/.codex/config.toml in place with:",
        "# [mcp_servers.taskboard]",
        "# command = \"\(stable)\"",
        // Claude Code, personal profile
        "CLAUDE_CONFIG_DIR=\(rig.personal) claude mcp remove taskboard -s user",
        "CLAUDE_CONFIG_DIR=\(rig.personal) claude mcp add-json -s user taskboard \(json)",
        // Claude Code, default profile
        "claude mcp remove taskboard -s user",
        "claude mcp add-json -s user taskboard \(json)",
      ])
    // a plan only prints: nothing was spawned, nothing was written
    #expect(rig.t.cliLog.isEmpty)
    #expect(rig.taskboardCommand() == rig.node)
  }

  @Test func displayQuotingFollowsTheShell() {
    #expect(CommandPlan.quote("plain-word_1.2/x:y=z@w%+,") == "plain-word_1.2/x:y=z@w%+,")
    #expect(CommandPlan.quote("has space") == "'has space'")
    #expect(CommandPlan.quote("it's") == #"'it'\''s'"#)
    #expect(CommandPlan.quote("") == "''")
    #expect(CommandPlan.quote(#"{"a":1}"#) == #"'{"a":1}'"#)
  }

  @Test func theStableJSONHasExactlyTheDocumentedKeyOrder() {
    #expect(
      AgentRegistry.registrationJSON("/h/.taskboard/bin/gnome-mcp")
        == #"{"type":"stdio","command":"/h/.taskboard/bin/gnome-mcp","args":[],"env":{}}"#)
  }

  @Test func restorePlansComeFromTheRecordedEntryAndNeedARecord() throws {
    let rig = try Rig()
    let codex = AgentTarget.codex(home: rig.t.home)
    #expect(throws: InstallError.nothingRecorded(agent: "codex")) { try rig.registry.restorePlan(for: codex) }
    try rig.registry.register(codex, command: rig.stable)
    #expect(
      try rig.registry.restorePlan(for: codex).lines == [
        "# codex: no `codex mcp` call; gnome-mcp puts the original [mcp_servers.taskboard] table of \(rig.t.home)/.codex/config.toml back byte for byte:",
        "# [mcp_servers.taskboard]  # the legacy entry",
        "# command = \"\(rig.node)\"",
        "# args = [\"\(rig.mjs)\"]",
      ])
    try rig.registry.register(.claudeCode(configDir: rig.personal), command: rig.stable)
    let plan = try rig.registry.restorePlan(for: .claudeCode(configDir: rig.personal))
    #expect(plan.lines.count == 2)
    #expect(plan.lines[0] == "CLAUDE_CONFIG_DIR=\(rig.personal) claude mcp remove taskboard -s user")
    #expect(plan.lines[1].hasPrefix("CLAUDE_CONFIG_DIR=\(rig.personal) claude mcp add-json -s user taskboard '{"))
    #expect(plan.lines[1].contains(rig.node))
  }
}

@Suite("AgentRegistry register / restore")
struct RegistryRegisterTests {
  @Test func claudeDefaultGoesThroughItsOwnCLIBacksUpAndVerifies() throws {
    let rig = try Rig()
    let original = rig.t.read(".claude.json")
    let others = rig.otherServers()
    let outcome = try rig.registry.register(.claudeCode(configDir: nil), command: rig.stable)

    // the argv, exactly as MIGRATION.md has it (the default profile runs with CLAUDE_CONFIG_DIR unset)
    #expect(
      rig.t.cliLog == [
        "unset|mcp remove taskboard -s user",
        #"unset|mcp add-json -s user taskboard {"type":"stdio","command":"\#(rig.stable)","args":[],"env":{}}"#,
      ])
    // verified: native, every other server entry the same (the fake also rewrote an unrelated key)
    #expect(try rig.registry.status(.claudeCode(configDir: nil)) == .native(ServerEntry(command: rig.stable)))
    #expect(rig.otherServers() == others)
    #expect(jsonObject(rig.t.read(".claude.json"))["numStartups"] as? Int != 3)

    // the byte backup, taken first, 0600
    guard case .changed(let backup?) = outcome else {
      Issue.record("expected .changed with a backup, got \(outcome)")
      return
    }
    #expect(backup.hasPrefix(rig.t.layout.backupsDirectory + "/"))
    #expect(backup.hasSuffix("/claude.json"))
    #expect(try String(contentsOfFile: backup, encoding: .utf8) == original)
    #expect(rig.t.permissions(backup) == 0o600)

    // the previous (node) entry is recorded for `unregister --restore`
    let recorded = rig.registrations()["claude"] as? [String: Any]
    #expect(recorded?["command"] as? String == rig.node)
    #expect(recorded?["args"] as? [String] == [rig.mjs])
  }

  @Test func registerIsIdempotent() throws {
    let rig = try Rig()
    let target = AgentTarget.claudeCode(configDir: nil)
    try rig.registry.register(target, command: rig.stable)
    let log = rig.t.cliLog
    let backups = rig.t.listing(".taskboard/bin/backups")
    let config = rig.t.read(".claude.json")
    #expect(try rig.registry.register(target, command: rig.stable) == .unchanged)
    #expect(rig.t.cliLog == log)
    #expect(rig.t.listing(".taskboard/bin/backups") == backups)
    #expect(rig.t.read(".claude.json") == config)
  }

  @Test func aClaudeProfileRunsWithItsOwnConfigDirAndLeavesTheOthersAlone() throws {
    let rig = try Rig()
    let defaultConfig = rig.t.read(".claude.json")
    try rig.registry.register(.claudeCode(configDir: rig.personal), command: rig.stable)
    #expect(rig.t.cliLog.count == 2)
    #expect(rig.t.cliLog.allSatisfy { $0.hasPrefix("\(rig.personal)|mcp ") })
    #expect(rig.taskboardCommand(".claude_personal/.claude.json") == rig.stable)
    #expect(rig.t.read(".claude.json") == defaultConfig)
    #expect(rig.t.listing(".taskboard/bin/backups").count == 1)
    let backup = rig.t.listing(".taskboard/bin/backups")[0]
    #expect(rig.t.listing(".taskboard/bin/backups/\(backup)") == ["claude_personal.json"])
    #expect(rig.registrations().keys.sorted() == ["claude:\(rig.personal)"])
  }

  @Test func aStrayConfigDirInTheCallersEnvironmentCannotRedirectTheDefaultProfile() throws {
    // the default target clears CLAUDE_CONFIG_DIR for its child, whatever the caller's shell has; a profile sets it.
    // (Pure function of an injected environment: no process-wide setenv in a parallel test run.)
    let inherited = ["CLAUDE_CONFIG_DIR": "/definitely/not/here", "HOME": "/real/home", "PATH": "/usr/bin"]
    let cleared = Spawner.environment(
      overrides: ["HOME": "/temp/home"], removing: ["CLAUDE_CONFIG_DIR"], base: inherited)
    #expect(cleared == ["HOME": "/temp/home", "PATH": "/usr/bin"])
    let pinned = Spawner.environment(
      overrides: ["HOME": "/temp/home", "CLAUDE_CONFIG_DIR": "/temp/home/.claude_personal"], base: inherited)
    #expect(pinned["CLAUDE_CONFIG_DIR"] == "/temp/home/.claude_personal")
    #expect(pinned["HOME"] == "/temp/home")
    // and the fake CLI saw an unset CLAUDE_CONFIG_DIR for the default profile (the log field before `|`)
    let rig = try Rig()
    try rig.registry.register(.claudeCode(configDir: nil), command: rig.stable)
    #expect(rig.t.cliLog.allSatisfy { $0.hasPrefix("unset|") })
  }

  /// N1: the REAL `codex mcp add|remove` re-serializes the whole config (the fake one does the same), so gnome-mcp
  /// edits `config.toml` itself: only the byte range of `[mcp_servers.taskboard]` changes, every other byte is the same.
  @Test func codexIsEditedInPlaceAndEveryOtherByteStaysIdentical() throws {
    let rig = try Rig()
    let before = try #require(rig.t.read(".codex/config.toml"))
    let outcome = try rig.registry.register(.codex(home: rig.t.home), command: rig.stable)

    #expect(rig.t.cliLog.isEmpty, "gnome-mcp must not run `codex mcp`: \(rig.t.cliLog)")
    let expected = rig.codexConfig(replacing: "[mcp_servers.taskboard]\ncommand = \"\(rig.stable)\"\n\n")
    #expect(rig.t.read(".codex/config.toml") == expected)
    #expect(before.contains("# comment before docs"))
    #expect(try rig.registry.status(.codex(home: rig.t.home)) == .native(ServerEntry(command: rig.stable)))
    guard case .changed(let backup?) = outcome else {
      Issue.record("expected a backup")
      return
    }
    #expect(backup.hasSuffix("/codex-config.toml"))
    #expect(try String(contentsOfFile: backup, encoding: .utf8) == before)
    #expect(rig.t.permissions(backup) == 0o600)
    // idempotent: nothing is touched the second time
    #expect(try rig.registry.register(.codex(home: rig.t.home), command: rig.stable) == .unchanged)
    #expect(rig.t.read(".codex/config.toml") == expected)
    #expect(rig.t.cliLog.isEmpty)
  }

  @Test func codexRestoreGivesBackTheExactOriginalBytesOfTheTable() throws {
    let rig = try Rig()
    let before = try #require(rig.t.read(".codex/config.toml"))
    let codex = AgentTarget.codex(home: rig.t.home)
    try rig.registry.register(codex, command: rig.stable)
    guard case .changed = try rig.registry.restorePrevious(codex) else {
      Issue.record("expected .changed")
      return
    }
    #expect(rig.t.read(".codex/config.toml") == before)  // comments, inline tables, `30`, unknown keys, spacing
    #expect(rig.t.cliLog.isEmpty)
    #expect(rig.registrations().isEmpty)
    #expect(throws: InstallError.nothingRecorded(agent: "codex")) { try rig.registry.restorePrevious(codex) }
  }

  /// Registering then restoring is byte-exact for every shape the table can have, and a registration changes nothing
  /// outside the table: the expected text is spelled out for each.
  @Test(
    arguments: [
      // the table in the middle
      (
        "a = 1\n\n[mcp_servers.taskboard]\ncommand = \"/h/node\"\nargs = [\"/m\"]\n\n[x]\ny = 2\n",
        "a = 1\n\n[mcp_servers.taskboard]\ncommand = \"STABLE\"\n\n[x]\ny = 2\n"
      ),
      // a sub-table goes with it
      (
        "[mcp_servers.taskboard]\ncommand = \"/h/node\"\n\n[mcp_servers.taskboard.env]\nA = \"1\"\n\n[x]\ny = 2\n",
        "[mcp_servers.taskboard]\ncommand = \"STABLE\"\n\n[x]\ny = 2\n"
      ),
      // a sub-table somewhere else in the file
      (
        "[mcp_servers.taskboard]\ncommand = \"/h/node\"\n\n[x]\ny = 2\n\n[mcp_servers.taskboard.env]\nA = \"1\"\n",
        "[mcp_servers.taskboard]\ncommand = \"STABLE\"\n\n[x]\ny = 2\n\n"
      ),
      // the table is last and the file has no final newline
      ("a = 1\n[mcp_servers.taskboard]\ncommand = \"/h/node\"", "a = 1\n[mcp_servers.taskboard]\ncommand = \"STABLE\""),
      // no table: appended at the end after a blank line
      ("a = 1\n", "a = 1\n\n[mcp_servers.taskboard]\ncommand = \"STABLE\"\n"),
      ("a = 1", "a = 1\n\n[mcp_servers.taskboard]\ncommand = \"STABLE\"\n"),
      ("", "[mcp_servers.taskboard]\ncommand = \"STABLE\"\n"),
    ] as [(String, String)])
  func codexEditsEveryShapeInPlaceAndRestoresItExactly(original: String, expectedAfter: String) throws {
    let rig = try Rig()
    let codex = AgentTarget.codex(home: rig.t.home)
    rig.t.write(".codex/config.toml", original)
    try rig.registry.register(codex, command: rig.stable)
    #expect(rig.t.read(".codex/config.toml") == expectedAfter.replacingOccurrences(of: "STABLE", with: rig.stable))
    #expect(try rig.registry.status(codex) == .native(ServerEntry(command: rig.stable)))
    try rig.registry.restorePrevious(codex)
    #expect(rig.t.read(".codex/config.toml") == original)
    #expect(rig.t.cliLog.isEmpty)
  }

  @Test func codexWithoutACodexHomeIsAnErrorAndNothingIsCreated() throws {
    let rig = try Rig()
    try FileManager.default.removeItem(atPath: rig.t.path(".codex"))
    #expect(throws: InstallError.self) { try rig.registry.register(.codex(home: rig.t.home), command: rig.stable) }
    #expect(!rig.t.exists(".codex"))
    #expect(rig.registrations().isEmpty)
  }

  @Test func aCodexConfigThatDoesNotExistIsCreatedAndRemovedAgain() throws {
    let rig = try Rig()
    let codex = AgentTarget.codex(home: rig.t.home)
    try FileManager.default.removeItem(atPath: rig.t.path(".codex/config.toml"))
    let outcome = try rig.registry.register(codex, command: rig.stable)
    #expect(outcome == .changed(backup: nil))
    #expect(rig.t.read(".codex/config.toml") == "[mcp_servers.taskboard]\ncommand = \"\(rig.stable)\"\n")
    try rig.registry.restorePrevious(codex)
    #expect(!rig.t.exists(".codex/config.toml"))
  }

  /// The config of someone who keeps dotfiles in a repo: `config.toml` is a symlink. The edit goes to the target,
  /// the link stays a link, and the file keeps its mode.
  @Test func aSymlinkedCodexConfigIsEditedThroughTheLinkAndKeepsItsMode() throws {
    let rig = try Rig()
    let codex = AgentTarget.codex(home: rig.t.home)
    let original = try #require(rig.t.read(".codex/config.toml"))
    let real = rig.t.write("dotfiles/codex.toml", original, mode: 0o640)
    let link = rig.t.path(".codex/config.toml")
    try FileManager.default.removeItem(atPath: link)
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real)

    try rig.registry.register(codex, command: rig.stable)
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link) == real)
    #expect(
      rig.t.read("dotfiles/codex.toml")
        == rig.codexConfig(replacing: "[mcp_servers.taskboard]\ncommand = \"\(rig.stable)\"\n\n"))
    #expect(rig.t.permissions("dotfiles/codex.toml") == 0o640)
    #expect(rig.t.listing("dotfiles") == ["codex.toml"], "no temp file is left behind")
    #expect(rig.t.listing(".codex") == ["config.toml"])

    try rig.registry.restorePrevious(codex)
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link) == real)
    #expect(rig.t.read("dotfiles/codex.toml") == original)
    #expect(rig.t.permissions("dotfiles/codex.toml") == 0o640)
  }

  /// A taskboard server defined as dotted keys or an inline table cannot be edited without a real TOML writer: refuse,
  /// leave the file alone, and say what to do. (Appending a table would make the file invalid: a duplicate key.)
  @Test(
    arguments: [
      "[mcp_servers]\ntaskboard = { command = \"/h/node\" }\n", "mcp_servers.taskboard.command = \"/h/node\"\n",
      "mcp_servers = { taskboard = { command = \"/h/node\" } }\n", "[[mcp_servers.taskboard]]\ncommand = \"/h/node\"\n",
    ])
  func aCodexTaskboardEntryInAnUneditableFormIsRefusedAndTheFileIsUntouched(config: String) throws {
    let rig = try Rig()
    rig.t.write(".codex/config.toml", config)
    #expect(throws: InstallError.self) { try rig.registry.register(.codex(home: rig.t.home), command: rig.stable) }
    #expect(rig.t.read(".codex/config.toml") == config)
    #expect(rig.t.cliLog.isEmpty)
    #expect(rig.registrations().isEmpty)
  }

  /// A Claude `remove` that succeeds followed by an `add-json` that fails leaves the agent WITHOUT the server. The CLI
  /// refuses to overwrite (`already exists`), so remove-then-add stays; the previous entry goes straight back.
  @Test func aFailedAddThatCannotBeUndoneNamesTheExactManualCommand() throws {
    let rig = try Rig(claudeMode: .failAddAlways)
    let target = AgentTarget.claudeCode(configDir: nil)
    do {
      try rig.registry.register(target, command: rig.stable)
      Issue.record("the add should have failed")
    } catch let error as InstallError {
      guard case .commandFailed(_, let detail) = error else {
        Issue.record("wrong error: \(error)")
        return
      }
      let previous = #"{"type":"stdio","command":"\#(rig.node)","args":["\#(rig.mjs)"],"env":{}}"#
      #expect(detail.contains("could NOT be put back"), "\(detail)")
      #expect(detail.contains("claude mcp add-json -s user taskboard '\(previous)'"), "\(detail)")
      #expect(detail.contains("/backups/"))
    }
    // remove, the failed add, and the immediate retry of the recorded previous entry
    #expect(
      rig.t.cliLog.map { $0.split(separator: " ").prefix(2).joined(separator: " ") }
        == ["unset|mcp remove", "unset|mcp add-json", "unset|mcp add-json"])
  }

  /// `remove` failing on an entry that exists means nothing was changed: stop before `add` (no second CLI call, no
  /// message about an entry that could not be put back).
  @Test func aRemoveThatFailsOnAnExistingEntryStopsBeforeTheAdd() throws {
    let rig = try Rig(claudeMode: .failRemove)
    let target = AgentTarget.claudeCode(configDir: nil)
    let before = rig.t.read(".claude.json")
    do {
      try rig.registry.register(target, command: rig.stable)
      Issue.record("the remove should have failed")
    } catch let error as InstallError {
      guard case .commandFailed(let command, let detail) = error else {
        Issue.record("wrong error: \(error)")
        return
      }
      #expect(command.contains("claude mcp remove taskboard -s user"))
      #expect(detail.contains("boom: cannot lock config"))
      #expect(!detail.contains("NOT"), "\(detail)")
    }
    #expect(rig.t.cliLog == ["unset|mcp remove taskboard -s user"])
    #expect(rig.t.read(".claude.json") == before)
  }

  @Test func aCLIThatChangesAnotherServerFailsVerification() throws {
    let rig = try Rig(claudeMode: .clobberOtherServer)
    do {
      try rig.registry.register(.claudeCode(configDir: nil), command: rig.stable)
      Issue.record("the verification should have failed")
    } catch let error as InstallError {
      guard case .registrationVerificationFailed(_, let differences, let backup) = error else {
        Issue.record("wrong error: \(error)")
        return
      }
      #expect(differences == ["MCP server `other` changed"])
      #expect(backup != nil)
    }
  }

  @Test func anUnknownEntryIsNeverOverwrittenWithoutForce() throws {
    let rig = try Rig()
    let custom = #"{"type":"stdio","command":"/opt/custom-server","args":["-v"],"env":{"K":"V"}}"#
    rig.t.write(".claude.json", Rig.claudeConfig(node: rig.node, mjs: rig.mjs, taskboardEntry: custom))
    let target = AgentTarget.claudeCode(configDir: nil)
    #expect(throws: InstallError.refusesToOverwrite(agent: "claude", entry: "/opt/custom-server -v")) {
      try rig.registry.register(target, command: rig.stable)
    }
    #expect(rig.t.cliLog.isEmpty)
    #expect(rig.taskboardCommand() == "/opt/custom-server")

    try rig.registry.register(target, command: rig.stable, force: true)
    #expect(rig.taskboardCommand() == rig.stable)
    // and the original goes back on request
    try rig.registry.restorePrevious(target)
    #expect(rig.taskboardCommand() == "/opt/custom-server")
    #expect((rig.servers()["taskboard"] as? [String: Any])?["env"] as? [String: String] == ["K": "V"])
  }

  @Test func aRegistrationNeedsAnInstalledBinaryAndAnAgentCLI() throws {
    let rig = try Rig()
    let target = AgentTarget.claudeCode(configDir: nil)
    #expect(throws: InstallError.notInstalled("/not/installed/gnome-mcp")) {
      try rig.registry.register(target, command: "/not/installed/gnome-mcp")
    }
    let noCLI = rig.registry.restricting(to: rig.registry.targets)
    let withoutTools = AgentRegistry(
      home: rig.t.home, targets: noCLI.targets, tools: AgentTools(claude: nil, codex: nil))
    #expect(throws: InstallError.agentCLINotFound("claude")) { try withoutTools.register(target, command: rig.stable) }
    #expect(rig.t.cliLog.isEmpty)
    #expect(rig.taskboardCommand() == rig.node)
    // Codex needs no CLI at all: its config is edited in place (N1)
    try withoutTools.register(.codex(home: rig.t.home), command: rig.stable)
    #expect(try withoutTools.status(.codex(home: rig.t.home)) == .native(ServerEntry(command: rig.stable)))
  }

  @Test func aFailedAddPutsThePreviousEntryBack() throws {
    let rig = try Rig(claudeMode: .failAddOnce)
    let target = AgentTarget.claudeCode(configDir: nil)
    do {
      try rig.registry.register(target, command: rig.stable)
      Issue.record("the add should have failed")
    } catch let error as InstallError {
      guard case .commandFailed(let command, let detail) = error else {
        Issue.record("wrong error: \(error)")
        return
      }
      #expect(command.contains("claude mcp add-json -s user taskboard"))
      #expect(detail.contains("boom: cannot write config"))
      #expect(detail.contains("previous entry was put back"))
    }
    // the agent is where it started: node + mcp-server.mjs
    #expect(try rig.registry.status(target) == .legacyNode(ServerEntry(command: rig.node, args: [rig.mjs])))
    // and a second attempt works
    try rig.registry.register(target, command: rig.stable)
    #expect(rig.taskboardCommand() == rig.stable)
  }

  @Test func theOriginalEntryIsRecordedOnceEvenIfAnotherRegistrationFollows() throws {
    let rig = try Rig()
    let target = AgentTarget.claudeCode(configDir: nil)
    try rig.registry.register(target, command: rig.stable)
    // a long-running session clobbers the config back to ANOTHER node entry
    rig.t.write(
      ".claude.json",
      Rig.claudeConfig(
        node: rig.node, mjs: rig.mjs,
        taskboardEntry: #"{"type":"stdio","command":"\#(rig.node)","args":["/elsewhere/mcp-server.mjs"],"env":{}}"#))
    try rig.registry.register(target, command: rig.stable)
    #expect(rig.taskboardCommand() == rig.stable)
    try rig.registry.restorePrevious(target)
    #expect(rig.taskboardArgs() == [rig.mjs])  // the ORIGINAL, not the clobbered one
  }

  @Test func restoreBringsBackTheRecordedNodeEntryThroughTheSameCLIsAndClearsTheRecord() throws {
    let rig = try Rig()
    let claude = AgentTarget.claudeCode(configDir: nil)
    let codex = AgentTarget.codex(home: rig.t.home)
    let originalOthers = rig.otherServers()
    try rig.registry.register(claude, command: rig.stable)
    try rig.registry.register(codex, command: rig.stable)
    let log = rig.t.cliLog.count

    guard case .changed = try rig.registry.restorePrevious(claude) else {
      Issue.record("expected .changed")
      return
    }
    #expect(try rig.registry.status(claude) == .legacyNode(ServerEntry(command: rig.node, args: [rig.mjs])))
    #expect(rig.otherServers() == originalOthers)
    let restoreCalls = Array(rig.t.cliLog.dropFirst(log))
    #expect(restoreCalls.count == 2)
    #expect(restoreCalls[0] == "unset|mcp remove taskboard -s user")
    #expect(restoreCalls[1].hasPrefix("unset|mcp add-json -s user taskboard {"))
    #expect(restoreCalls[1].contains("\"command\":\"\(rig.node)\""))

    _ = try rig.registry.restorePrevious(codex)
    #expect(try rig.registry.status(codex) == .legacyNode(ServerEntry(command: rig.node, args: [rig.mjs])))
    #expect(rig.t.cliLog.count == log + 2, "only the two Claude calls: Codex is edited in place")
    #expect(rig.registrations().isEmpty)

    // nothing recorded any more: a clear error, and no CLI call
    let calls = rig.t.cliLog.count
    #expect(throws: InstallError.nothingRecorded(agent: "claude")) { try rig.registry.restorePrevious(claude) }
    #expect(rig.t.cliLog.count == calls)
  }

  @Test func restoreOfAnAgentThatHadNoEntryRemovesOurs() throws {
    let rig = try Rig()
    rig.t.write(
      ".claude.json",
      #"{"numStartups":1,"mcpServers":{"other":{"type":"stdio","command":"/bin/other","args":[],"env":{}}}}"#)
    let target = AgentTarget.claudeCode(configDir: nil)
    #expect(try rig.registry.status(target) == .notRegistered)
    try rig.registry.register(target, command: rig.stable)
    #expect(rig.taskboardCommand() == rig.stable)
    #expect(rig.registrations().keys.contains("claude"))
    #expect(rig.registrations()["claude"] is NSNull)

    try rig.registry.restorePrevious(target)
    #expect(try rig.registry.status(target) == .notRegistered)
    #expect(rig.servers().keys.sorted() == ["other"])
    #expect(rig.registrations().isEmpty)
  }

  @Test func restoreIsIdempotentWhenTheEntryAlreadyIsTheRecordedOne() throws {
    let rig = try Rig()
    let target = AgentTarget.codex(home: rig.t.home)
    try rig.registry.register(target, command: rig.stable)
    // a clobber (or the user) already put the node entry back
    rig.t.write(".codex/config.toml", Rig.codexConfig(node: rig.node, mjs: rig.mjs))
    let calls = rig.t.cliLog.count
    #expect(try rig.registry.restorePrevious(target) == .unchanged)
    #expect(rig.t.cliLog.count == calls)
    #expect(rig.registrations().isEmpty)
  }

  @Test func registerWorksWhenTheConfigFileDoesNotExistYet() throws {
    let rig = try Rig(withPersonal: false)
    let fresh = rig.t.home + "/.claude_fresh"
    let target = AgentTarget.claudeCode(configDir: fresh)
    try FileManager.default.createDirectory(atPath: fresh, withIntermediateDirectories: true)
    #expect(try rig.registry.status(target) == .notRegistered)
    let outcome = try rig.registry.register(target, command: rig.stable)
    #expect(outcome == .changed(backup: nil))  // nothing to back up
    #expect(rig.taskboardCommand(".claude_fresh/.claude.json") == rig.stable)
  }
}
