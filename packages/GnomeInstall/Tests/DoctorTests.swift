import CryptoKit
import Foundation
import Testing

@testable import GnomeInstall

func hex(_ text: String) -> String {
  SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
}

/// A home with an installed stable binary (the fake server), a data directory and a Claude config whose
/// `taskboard` entry is `entry` (a JSON object text).
struct DoctorRig {
  let t = TempHome()
  let registry: AgentRegistry
  let golden = hex(TempHome.toolsResult)

  var layout: InstallLayout { t.layout }

  init(entry: ((TempHome) -> String)? = nil, server: String? = nil) throws {
    t.write(".taskboard/board.json", #"{"version":1,"nextNumber":1,"tasks":[]}"#)
    let script = t.script("gnome-mcp-src", server ?? Fakes.server(toolsFile: t.toolsFile))
    try Installer(layout: t.layout).install(binaryPath: script, version: .current)
    let taskboard = entry?(t) ?? #"{"type":"stdio","command":"\#(t.layout.stableBinary)","args":[],"env":{}}"#
    t.write(".claude.json", #"{"mcpServers":{"taskboard":\#(taskboard)}}"#)
    registry = AgentRegistry(home: t.home, targets: [.claudeCode(configDir: nil)], tools: AgentTools())
  }

  func run(golden override: String? = nil) async -> DoctorReport {
    await Doctor.run(layout: layout, registry: registry, goldenToolsSHA256: override ?? golden)
  }
}

extension DoctorReport {
  func check(_ name: String) -> Check? { checks.first { $0.name == name } }
}

@Suite("Doctor.run")
struct DoctorRunTests {
  @Test func everyCheckPassesForAHealthyInstall() async throws {
    let rig = try DoctorRig()
    let report = await rig.run()
    #expect(report.passed, "\(report.text)")
    let names = report.checks.map(\.name)
    #expect(
      names == [
        "stable binary", "data directory", "lock board.lock", "lock notifications.lock", "legacy mcp-server.mjs",
        "claude: registered", "claude: initialize", "claude: tools/list sha256", "claude: list_tasks",
      ])
    #expect(report.check("claude: registered")?.detail.hasPrefix("gnome-mcp: ") == true)
    #expect(report.check("claude: initialize")?.detail == #"serverInfo {"name":"taskboard","version":"0.2.0"}"#)
    #expect(report.check("claude: tools/list sha256")?.detail.contains("matches the golden") == true)
  }

  @Test func theExactConfiguredCommandLineIsWhatRuns() async throws {
    // the server insists on `--flag x` and FAKE_MODE=strict, exactly as the agent's entry spells them
    let rig = try DoctorRig(
      entry: { t in
        let strict = t.script("strict", Fakes.server(toolsFile: t.toolsFile, requireFlag: true))
        return #"{"type":"stdio","command":"\#(strict)","args":["--flag","x"],"env":{"FAKE_MODE":"strict"}}"#
      })
    let ok = await rig.run()
    #expect(ok.check("claude: initialize")?.ok == true, "\(ok.text)")
    #expect(ok.check("claude: list_tasks")?.ok == true)
    #expect(ok.check("claude: registered")?.detail.contains("custom command") == true)

    // drop the args and env from the entry: the same server now refuses to start, and doctor says so
    let strict = rig.t.script("strict", Fakes.server(toolsFile: rig.t.toolsFile, requireFlag: true))
    rig.t.write(
      ".claude.json", #"{"mcpServers":{"taskboard":{"type":"stdio","command":"\#(strict)","args":[],"env":{}}}}"#)
    let broken = await rig.run()
    #expect(!broken.passed)
    #expect(broken.check("claude: initialize")?.ok == false)
    #expect(broken.check("claude: initialize")?.detail.contains("wrong command line") == true)
    #expect(broken.check("claude: tools/list sha256")?.detail == "not run")
  }

  @Test func aToolsListThatDriftsFromTheGoldenFails() async throws {
    let rig = try DoctorRig()
    let report = await rig.run(golden: hex("some other tool surface"))
    #expect(report.check("claude: tools/list sha256")?.ok == false)
    #expect(
      report.check("claude: tools/list sha256")?.detail.contains("golden \(hex("some other tool surface"))") == true)
    #expect(report.check("claude: initialize")?.ok == true)
  }

  @Test func theWireVersionIsTheFrozenReferenceVersionNotTheProductVersion() async throws {
    let rig = try DoctorRig(
      entry: { t in
        let other = t.script("v1", Fakes.server(wireVersion: "1.0.0", toolsFile: t.toolsFile))
        return #"{"type":"stdio","command":"\#(other)","args":[],"env":{}}"#
      })
    let report = await rig.run()
    #expect(report.check("claude: initialize")?.ok == false)
    #expect(
      report.check("claude: initialize")?.detail
        == #"serverInfo is {"name":"taskboard","version":"1.0.0"}, expected {"name":"taskboard","version":"0.2.0"}"#)
  }

  @Test func aToolErrorFromListTasksIsAFailedCheckWithTheMessage() async throws {
    let rig = try DoctorRig(
      entry: { t in
        let off = t.script("off", Fakes.server(toolsFile: t.toolsFile, listTasksError: true))
        return #"{"type":"stdio","command":"\#(off)","args":[],"env":{}}"#
      })
    let report = await rig.run()
    #expect(report.check("claude: list_tasks")?.ok == false)
    #expect(report.check("claude: list_tasks")?.detail == "Gnome MCP is off")
    #expect(report.check("claude: tools/list sha256")?.ok == true)
  }

  @Test func aTargetWithNoEntryOrAMissingCommandFailsWithoutHanging() async throws {
    let rig = try DoctorRig()
    rig.t.write(".claude.json", #"{"mcpServers":{}}"#)
    let none = await rig.run()
    #expect(none.check("claude: registered")?.ok == false)
    #expect(none.check("claude: initialize") == nil)

    rig.t.write(".claude.json", #"{"mcpServers":{"taskboard":{"command":"/no/such/binary","args":[],"env":{}}}}"#)
    let missing = await rig.run()
    #expect(missing.check("claude: initialize")?.ok == false)
    #expect(missing.check("claude: initialize")?.detail.contains("/no/such/binary") == true)
  }

  @Test func theStableSymlinkMustResolveToAnExecutable() throws {
    let rig = try DoctorRig()
    #expect(Doctor.stableBinaryCheck(rig.layout).ok)
    #expect(Doctor.stableBinaryCheck(rig.layout).detail.contains("-> "))
    try FileManager.default.removeItem(atPath: rig.layout.versionsDirectory)  // dangling now
    #expect(Doctor.stableBinaryCheck(rig.layout).detail.contains("dangling"))
    try FileManager.default.removeItem(atPath: rig.layout.stableBinary)
    #expect(!Doctor.stableBinaryCheck(rig.layout).ok)
    #expect(Doctor.stableBinaryCheck(rig.layout).detail.contains("does not exist"))
  }

  @Test func theDataDirectoryMustExistAndBeWritable() throws {
    let rig = try DoctorRig()
    #expect(Doctor.dataDirectoryCheck(rig.layout).ok)
    let data = rig.layout.dataDirectory
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: data)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: data) }
    #expect(!Doctor.dataDirectoryCheck(rig.layout).ok)
    #expect(
      Doctor.dataDirectoryCheck(InstallLayout.standard(home: rig.t.root + "/nowhere")).detail.contains("does not exist")
    )
  }

  @Test func aLockDirectoryOlderThanTenSecondsIsStaleAndReportsItsAge() throws {
    let rig = try DoctorRig()
    let lock = rig.layout.dataDirectory + "/board.lock"
    #expect(Doctor.lockCheck(rig.layout, name: "board.lock").detail == "no lock")

    try FileManager.default.createDirectory(atPath: lock, withIntermediateDirectories: false)
    let created = Date()
    #expect(Doctor.lockCheck(rig.layout, name: "board.lock", now: created.addingTimeInterval(3)).ok)

    try FileManager.default.setAttributes([.modificationDate: created.addingTimeInterval(-42)], ofItemAtPath: lock)
    let stale = Doctor.lockCheck(rig.layout, name: "board.lock", now: created)
    #expect(!stale.ok)
    #expect(stale.detail.contains("42.0 s"), "\(stale.detail)")
    #expect(Doctor.lockCheck(rig.layout, name: "notifications.lock").ok)
  }

  @Test func aRecentlyRewrittenLegacyServerMeansTheOldArtifactAppIsRunning() throws {
    let rig = try DoctorRig()
    #expect(Doctor.legacyCheck(rig.layout).ok)  // not there at all
    let legacy = rig.t.write(".taskboard/mcp-server.mjs", "// legacy")
    let fresh = Doctor.legacyCheck(rig.layout)
    #expect(!fresh.ok)
    #expect(fresh.detail.contains("old artifact app"))
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-600)], ofItemAtPath: legacy)
    #expect(Doctor.legacyCheck(rig.layout).ok)
    #expect(Doctor.legacyCheck(rig.layout).detail.contains("10 min ago"))
  }

  @Test func doctorIsReadOnlyOnTheDataDirectory() async throws {
    let rig = try DoctorRig()
    rig.t.write(".taskboard/notifications.json", "[]")
    func snapshot() -> [String: String] {
      var out: [String: String] = [:]
      for name in rig.t.listing(".taskboard") where name != "bin" {
        out[name] = rig.t.read(".taskboard/\(name)") ?? "<dir>"
      }
      return out
    }
    let before = snapshot()
    _ = await rig.run()
    #expect(snapshot() == before)
  }

  @Test func codexOtherTablesAreComparedWithTheNewestBackup() async throws {
    let rig = try Rig()
    let registry = rig.registry
    let codex = AgentTarget.codex(home: rig.t.home)
    let narrowed = registry.restricting(to: [codex])
    let golden = hex(TempHome.toolsResult)

    let skipped = await Doctor.run(layout: rig.t.layout, registry: narrowed, goldenToolsSHA256: golden)
    #expect(skipped.check("codex: other tables")?.detail.hasPrefix("skipped") == true)

    try registry.register(codex, command: rig.stable)
    let healthy = await Doctor.run(layout: rig.t.layout, registry: narrowed, goldenToolsSHA256: golden)
    #expect(healthy.passed, "\(healthy.text)")
    #expect(healthy.check("codex: other tables")?.detail.hasPrefix("byte-identical to") == true)
    #expect(healthy.check("codex: registered")?.detail.hasPrefix("gnome-mcp: ") == true)

    // Codex itself (or the user) edits the file later, which it does all the time (trust levels, model): that is
    // reported, but it is not a failure of gnome-mcp, whose own edits are verified when they are made (finding 1)
    let path = rig.t.path(".codex/config.toml")
    let edited = try String(contentsOfFile: path, encoding: .utf8).replacingOccurrences(
      of: "model    =    \"o4-mini\"", with: "model = \"o5\"")
    try edited.write(toFile: path, atomically: true, encoding: .utf8)
    let later = await Doctor.run(layout: rig.t.layout, registry: narrowed, goldenToolsSHA256: golden)
    #expect(later.passed, "\(later.text)")
    #expect(later.check("codex: other tables")?.ok == true)
    #expect(later.check("codex: other tables")?.detail.contains("[profiles.fast] changed") == true)
    #expect(later.check("codex: initialize")?.ok == true)
  }

  /// Finding 5: `doctor --agent X` is about X. A stale lock or a recently rewritten legacy server (global checks) must
  /// not fail it; the global checks run once, without `--agent`.
  @Test func withAnAgentOnlyThatAgentsChecksRun() async throws {
    let rig = try DoctorRig()
    let lock = rig.layout.dataDirectory + "/board.lock"
    try FileManager.default.createDirectory(atPath: lock, withIntermediateDirectories: false)
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-42)], ofItemAtPath: lock)

    let everything = await Doctor.run(layout: rig.layout, registry: rig.registry, goldenToolsSHA256: rig.golden)
    #expect(!everything.passed)
    #expect(everything.check("lock board.lock")?.ok == false)

    let agentOnly = await Doctor.run(
      layout: rig.layout, registry: rig.registry, goldenToolsSHA256: rig.golden, includeGlobalChecks: false)
    #expect(
      agentOnly.checks.map(\.name) == [
        "claude: registered", "claude: initialize", "claude: tools/list sha256", "claude: list_tasks",
      ])
    #expect(agentOnly.passed, "\(agentOnly.text)")
  }

  @Test func theReportRendersAsTextAndAsJSON() throws {
    let report = DoctorReport(checks: [
      .init(name: "a", ok: true, detail: "fine"), .init(name: "b \"quoted\"", ok: false, detail: "broken\nline"),
    ])
    #expect(!report.passed)
    #expect(report.failures.map(\.name) == ["b \"quoted\""])
    #expect(report.text == "ok   a: fine\nFAIL b \"quoted\": broken\nline\ndoctor: 2 checks, 1 failed")
    let json = jsonObject(report.json)
    #expect(json["passed"] as? Bool == false)
    let checks = json["checks"] as? [[String: Any]]
    #expect(checks?.count == 2)
    #expect(checks?[1]["name"] as? String == "b \"quoted\"")
    #expect(checks?[1]["ok"] as? Bool == false)
    #expect(DoctorReport(checks: []).passed)
  }
}
