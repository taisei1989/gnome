import Foundation
import Testing

@testable import GnomeInstall

/// A live data directory with a seed board (one legacy-looking timestamp, two tasks, tags, a source), a stand-in
/// reference server (an argv outside the layout) and a stand-in gnome-mcp installed as the stable binary.
struct ShadowRig {
  let t = TempHome()
  let reference: [String]
  var live: String { t.home + "/.taskboard" }

  static let board =
    #"{"version":1,"nextNumber":3,"tasks":[{"id":"TB-1","title":"a","status":"todo","tags":["x","y"],"source":"gcal:1","createdAt":"2025-12-02T00:00:00.000Z"},{"id":"TB-2","title":"b","status":"done","tags":["y"],"source":null,"createdAt":"2025-12-03T00:00:00.000Z"}]}"#

  init(
    referenceQuirk: String = "", candidateQuirk: String = "", config: String = #"{"mcp":{"enabled":true}}"#
  ) throws {
    t.write(".taskboard/board.json", Self.board)
    t.write(".taskboard/notifications.json", "[]")
    t.write(".taskboard/config.json", config)
    reference = [t.script("reference", Fakes.server(toolsFile: t.toolsFile, quirk: referenceQuirk))]
    let candidate = t.script("candidate", Fakes.server(toolsFile: t.toolsFile, quirk: candidateQuirk))
    try Installer(layout: t.layout).install(binaryPath: candidate, version: .current)
  }

  /// Bytes and names of everything in the live directory (not `bin`, which is ours).
  func snapshot() -> [String: String] {
    var out: [String: String] = [:]
    for name in t.listing(".taskboard") where name != "bin" { out[name] = t.read(".taskboard/\(name)") ?? "<dir>" }
    return out
  }

  func shadow() async -> DoctorReport {
    await Doctor.shadow(layout: t.layout, liveDirectory: live, referenceServer: reference)
  }
}

@Suite("Doctor.shadow")
struct ShadowTests {
  @Test func identicalServersPassAndTheLiveDirectoryIsNeverWritten() async throws {
    let rig = try ShadowRig()
    let before = rig.snapshot()
    let mtime = try FileManager.default.attributesOfItem(atPath: rig.live + "/board.json")[.modificationDate] as? Date
    // a read-only live directory: any write by the shadow run would fail loudly
    for name in before.keys {
      try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: rig.live + "/" + name)
    }
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: rig.live)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: rig.live)
      for name in before.keys {
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: rig.live + "/" + name)
      }
    }

    let report = await rig.shadow()
    #expect(report.passed, "\(report.text)")
    // initialize, tools/list, list_tasks{}, get_task x2, status x4, tag x2 (x, y), source x1, overdue x2 = 14, then
    // the writes x8: add, update (existing id), update, complete, get (new id), get (missing id), notify, list_tasks
    #expect(report.check("shadow: replies")?.detail == "22 replies identical to the reference")
    #expect(report.check("shadow: files")?.ok == true)
    #expect(report.checks.count == 2)

    #expect(rig.snapshot() == before)
    #expect(
      try FileManager.default.attributesOfItem(atPath: rig.live + "/board.json")[.modificationDate] as? Date == mtime)
    #expect(!FileManager.default.fileExists(atPath: rig.live + "/board.lock"))
  }

  @Test func theServersRunOnTwoCopiesNotOnTheLiveFiles() async throws {
    // the stand-in servers append to whatever TASKBOARD_FILE names: the live board must not grow
    let rig = try ShadowRig()
    _ = await rig.shadow()
    #expect(rig.t.read(".taskboard/board.json") == ShadowRig.board)
    #expect(!rig.t.exists(".taskboard/.counter"))
  }

  @Test func aReplyThatDiffersIsAFailedCheckNamingTheRequest() async throws {
    let rig = try ShadowRig(candidateQuirk: "get_task_lower")
    let report = await rig.shadow()
    #expect(!report.passed)
    #expect(report.check("shadow: replies")?.ok == false)
    #expect(report.check("shadow: replies")?.detail.hasSuffix("replies differ") == true)
    let failing = report.failures.filter { $0.name.hasPrefix("shadow: reply ") }
    #expect(failing.count >= 2)  // TB-1 and TB-2 (and the one for the probe task)
    let one = try #require(failing.first { $0.name.contains("get_task TB-1") })
    #expect(one.detail.contains("task TB-1"))
    #expect(one.detail.contains("task tb-1"))
    #expect(report.check("shadow: files")?.ok == true)
  }

  @Test func aDifferingResultingFileIsAFailedCheckToo() async throws {
    let rig = try ShadowRig(candidateQuirk: "add_extra")
    let report = await rig.shadow()
    #expect(report.check("shadow: files")?.ok == false)
    let file = try #require(report.check("shadow: file board.json"))
    #expect(!file.ok)
    #expect(file.detail.contains("extra"))
    // the final `list_tasks {}` echoes the board, so exactly that reply (and no earlier one) differs as well
    let replies = report.failures.filter { $0.name.hasPrefix("shadow: reply ") }
    #expect(replies.map(\.name) == ["shadow: reply 21 (list_tasks {})"], "\(replies.map(\.name))")
  }

  @Test func theClockWindowRenamesBothServersRealTimestampsButNotSeededOnes() async throws {
    // each stand-in stamps `createdAt` / `updatedAt` with its own pid-based milliseconds: only the window makes them
    // equal, and the seed's 2025 timestamps are compared verbatim (identical here, so equal either way)
    let rig = try ShadowRig()
    let report = await rig.shadow()
    #expect(report.passed, "\(report.text)")
  }

  @Test func aMissingReferenceOrCandidateIsOneClearFailedCheck() async throws {
    let rig = try ShadowRig()
    let noReference = await Doctor.shadow(
      layout: rig.t.layout, liveDirectory: rig.live, referenceServer: ["/no/such/node", "/x/mcp-server.mjs"])
    #expect(noReference.checks.count == 1)
    #expect(noReference.check("shadow: reference server")?.ok == false)

    let empty = await Doctor.shadow(layout: rig.t.layout, liveDirectory: rig.live, referenceServer: [])
    #expect(empty.passed == false)

    let nothingInstalled = await Doctor.shadow(
      layout: InstallLayout.standard(home: rig.t.root + "/other-home"), liveDirectory: rig.live,
      referenceServer: rig.reference)
    #expect(nothingInstalled.check("shadow: gnome-mcp")?.ok == false)
  }

  @Test func aServerThatDiesMidRunIsADifferenceNotAHang() async throws {
    let rig = try ShadowRig()
    let dying = rig.t.script(
      "dying",
      #"""
      #!/bin/sh
      IFS= read -r line
      printf '{"jsonrpc":"2.0","id":1,"result":{"serverInfo":{"name":"taskboard","version":"0.2.0"}}}\n'
      exit 0
      """#)
    let started = Date()
    let report = await Doctor.shadow(layout: rig.t.layout, liveDirectory: rig.live, referenceServer: [dying])
    #expect(!report.passed)
    #expect(report.checks.contains { $0.detail.contains("reference") && !$0.ok })
    #expect(Date().timeIntervalSince(started) < 60)
  }

  @Test func withoutALiveBoardTheShadowStillRunsTheStaticAndWriteRequests() async throws {
    let rig = try ShadowRig()
    try FileManager.default.removeItem(atPath: rig.live + "/board.json")
    let report = await rig.shadow()
    #expect(report.passed, "\(report.text)")
    // initialize, tools/list, list_tasks{}, status x4, overdue x2 = 9, then the writes without an existing id: x7
    #expect(report.check("shadow: replies")?.detail == "16 replies identical to the reference")
  }

  // MARK: a shadow run that tests nothing must not pass (finding 6)

  @Test func aReferenceThatAnswersListTasksWithAnErrorFailsTheRunEvenIfBothServersAgree() async throws {
    // both stand-ins answer "Gnome MCP is off": the replies are identical, and worthless
    let rig = try ShadowRig()
    let off = rig.t.script("off", Fakes.server(toolsFile: rig.t.toolsFile, listTasksError: true))
    try Installer(layout: rig.t.layout).install(binaryPath: off, version: .current)
    let report = await Doctor.shadow(layout: rig.t.layout, liveDirectory: rig.live, referenceServer: [off])
    #expect(!report.passed)
    let check = try #require(report.check("shadow: reference list_tasks"))
    #expect(!check.ok)
    #expect(check.detail.contains("Gnome MCP is off"))
  }

  @Test func aReferenceThatReturnsNoNewIDFailsTheRun() async throws {
    let rig = try ShadowRig(referenceQuirk: "add_no_id", candidateQuirk: "add_no_id")
    let report = await rig.shadow()
    #expect(!report.passed)
    let check = try #require(report.check("shadow: reference add_task"))
    #expect(!check.ok)
    #expect(check.detail.contains("no new task id"))
  }

  @Test func aLiveConfigThatSwitchesMCPOffIsForcedOnForTheCopiesAndSaysSo() async throws {
    let config = #"{"mcp":{"enabled":false},"theme":"dark"}"#
    let rig = try ShadowRig(config: config)
    let report = await rig.shadow()
    #expect(report.passed, "\(report.text)")
    let note = try #require(report.check("shadow: config"))
    #expect(note.ok)
    #expect(note.detail.contains("mcp.enabled is false in the live config.json"))
    #expect(note.detail.contains("forced to true on the copies"))
    #expect(rig.t.read(".taskboard/config.json") == config, "the live file is never written")
  }

  @Test func anEnabledLiveConfigIsCopiedAsItIsAndNeedsNoNote() async throws {
    let rig = try ShadowRig()
    let report = await rig.shadow()
    #expect(report.check("shadow: config") == nil)
  }

  @Test func updateTaskRunsOnARealExistingIDAndIsCompared() async throws {
    let rig = try ShadowRig(candidateQuirk: "update_task_differs")
    let report = await rig.shadow()
    #expect(!report.passed)
    let differing = report.failures.filter { $0.name.hasPrefix("shadow: reply ") }.map(\.name)
    #expect(differing.contains { $0.hasSuffix("(update_task TB-1)") }, "\(differing)")
  }

  @Test func theErrorPathOfAMissingIDIsCompared() async throws {
    let rig = try ShadowRig(candidateQuirk: "missing_differs")
    let report = await rig.shadow()
    #expect(!report.passed)
    let differing = report.failures.filter { $0.name.hasPrefix("shadow: reply ") }.map(\.name)
    #expect(differing.count == 1 && differing[0].contains("get_task missing"), "\(differing)")
  }

  /// `notify` waits for the app: both servers get TASKBOARD_NOTIFY_WAIT_MS=300 (the stand-in answers with an error
  /// when it is anything else), and the queued-reply text is compared.
  /// Both servers queue a notice with a random id suffix (real `Math.random()`): the shadow comparison must not fail on
  /// letters that cannot agree, and still compares everything else about the file.
  @Test func randomNoticeIDSuffixesOfTwoLiveServersAreNotADifference() async throws {
    let rig = try ShadowRig()
    let report = await rig.shadow()
    #expect(report.passed, "\(report.text)")
    #expect(report.check("shadow: files")?.ok == true)
  }

  @Test func notifyRunsWithAShortWaitOnBothSidesAndItsReplyIsCompared() async throws {
    let ok = try ShadowRig()
    let passing = await ok.shadow()
    #expect(passing.passed, "\(passing.text)")
    let rig = try ShadowRig(candidateQuirk: "notify_other")
    let report = await rig.shadow()
    #expect(!report.passed)
    let differing = report.failures.filter { $0.name.hasPrefix("shadow: reply ") }.map(\.name)
    #expect(differing.count == 1 && differing[0].contains("notify"), "\(differing)")
  }
}
