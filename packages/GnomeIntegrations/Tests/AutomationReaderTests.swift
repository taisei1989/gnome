// The scheduler reader on temp directories (rule R6: never ~/.taskboard or ~/.claude), with a canned launchctl.

import Foundation
import Testing

@testable import GnomeIntegrations

@Suite("Automation reader")
struct AutomationReaderTests {
  private func reader(_ temp: TempDirectory, launchctl: @escaping AutomationReader.Launchctl = { _ in out(1) })
    -> AutomationReader
  {
    AutomationReader(
      directory: temp.file("automations"), home: temp.file("home"), uid: 501, launchctl: launchctl)
  }

  private static func manifest(_ id: String, extra: String = "") -> String {
    "{\"v\":1,\"id\":\"\(id)\",\"name\":\"Name \(id)\"\(extra)}"
  }

  @Test func aValidManifestResolvesPathsAndIgnoresUnknownFields() async throws {
    let temp = try TempDirectory()
    defer { temp.remove() }
    try temp.write(
      "automations/a.json",
      Self.manifest(
        "a",
        extra: """
          ,"description":"d","launchdLabel":"com.x.a","schedule":"every 10 min","future":{"x":1},
          "prompts":[{"label":"skill","role":"system","path":"~/skills/SKILL.md"},
                     {"label":"rel","role":"user","path":"prompts/p.md"},
                     {"label":"perm","role":"settings","path":"/abs/settings.json"}],
          "runs":"~/state/runs.jsonl","log":"log.txt","heartbeat":"~/state/meta.json"
          """))
    let snapshot = await reader(temp).snapshot()
    #expect(snapshot.broken.isEmpty)
    let manifest = try #require(snapshot.schedulers.first?.manifest)
    #expect(manifest.description == "d" && manifest.schedule == "every 10 min")
    #expect(
      manifest.prompts.map(\.path) == [
        temp.file("home/skills/SKILL.md"), temp.file("automations/prompts/p.md"), "/abs/settings.json",
      ])
    #expect(manifest.prompts.map(\.role) == [.system, .user, .settings])
    #expect(manifest.runs == temp.file("home/state/runs.jsonl"))
    #expect(manifest.log == temp.file("automations/log.txt"))
  }

  @Test func brokenManifestsAreListedAndTheOthersStillLoad() async throws {
    let temp = try TempDirectory()
    defer { temp.remove() }
    try temp.write("automations/ok.json", Self.manifest("ok"))
    try temp.write("automations/garbage.json", "{not json")
    try temp.write("automations/v2.json", "{\"v\":2,\"id\":\"x\",\"name\":\"x\"}")
    try temp.write("automations/noid.json", "{\"v\":1,\"name\":\"x\"}")
    try temp.write("automations/zdup.json", Self.manifest("ok"))
    try temp.write("automations/readme.txt", "ignored")
    let snapshot = await reader(temp).snapshot()
    #expect(snapshot.schedulers.map(\.manifest.id) == ["ok"])
    let reasons = Dictionary(
      uniqueKeysWithValues: snapshot.broken.map { (($0.file as NSString).lastPathComponent, $0.reason) })
    #expect(reasons["garbage.json"] == .notJSON)
    #expect(reasons["v2.json"] == .unsupportedVersion)
    #expect(reasons["noid.json"] == .missingField("id"))
    #expect(reasons["zdup.json"] == .duplicateID("ok"))
    #expect(reasons.count == 4)
  }

  @Test func aMissingDirectoryIsAnEmptyList() async throws {
    let temp = try TempDirectory()
    defer { temp.remove() }
    let snapshot = await reader(temp).snapshot()
    #expect(snapshot.schedulers.isEmpty && snapshot.broken.isEmpty)
  }

  @Test func schedulersAreSortedByName() async throws {
    let temp = try TempDirectory()
    defer { temp.remove() }
    try temp.write("automations/1.json", "{\"v\":1,\"id\":\"1\",\"name\":\"b\"}")
    try temp.write("automations/2.json", "{\"v\":1,\"id\":\"2\",\"name\":\"a\"}")
    #expect(await reader(temp).snapshot().schedulers.map(\.manifest.name) == ["a", "b"])
  }

  @Test func badRunLinesAreSkippedAndCounted() async throws {
    let temp = try TempDirectory()
    defer { temp.remove() }
    try temp.write("automations/a.json", Self.manifest("a", extra: ",\"runs\":\"runs.jsonl\""))
    let good =
      "{\"v\":1,\"at\":\"2026-12-01T10:31:40+09:00\",\"status\":\"ok\",\"trigger\":\"schedule\",\"summary\":\"s\",\"tasks\":[{\"id\":\"TB-13\",\"title\":\"t\",\"action\":\"updated\",\"source\":\"WG\"},{\"title\":\"no id\"}],\"skipped\":[\"x: y\"],\"costUsd\":1.13}"
    let failed =
      "{\"v\":1,\"at\":\"2026-12-01T11:00:00+09:00\",\"status\":\"failed\",\"summary\":\"s\",\"error\":\"boom\"}"
    try temp.write(
      "automations/runs.jsonl",
      [
        good, "not json", "{\"v\":2,\"at\":\"x\",\"status\":\"ok\",\"summary\":\"s\"}",
        "{\"v\":1,\"at\":\"x\",\"status\":\"weird\",\"summary\":\"s\"}", failed, "",
      ]
      .joined(separator: "\n"))
    let scheduler = try #require(await reader(temp).snapshot().schedulers.first)
    #expect(scheduler.unreadableRuns == 3)
    #expect(scheduler.runs.count == 2)
    let first = scheduler.runs[0]
    #expect(first.tasks == [AutomationTouch(id: "TB-13", title: "t", action: "updated", source: "WG")])
    #expect(first.skipped == ["x: y"] && first.costUsd == 1.13 && first.trigger == "schedule")
    #expect(scheduler.runs[1].status == .failed && scheduler.runs[1].error == "boom")
  }

  @Test func onlyTheLastFiveHundredLinesAreRead() async throws {
    let temp = try TempDirectory()
    defer { temp.remove() }
    try temp.write("automations/a.json", Self.manifest("a", extra: ",\"runs\":\"runs.jsonl\""))
    let lines = (0..<520).map {
      "{\"v\":1,\"at\":\"2026-12-01T10:\(String(format: "%02d", $0 % 60)):00+09:00\",\"status\":\"ok\",\"summary\":\"n\($0)\"}"
    }
    try temp.write("automations/runs.jsonl", lines.joined(separator: "\n") + "\n")
    let scheduler = try #require(await reader(temp).snapshot().schedulers.first)
    #expect(scheduler.runs.count == 500)
    #expect(scheduler.runs.first?.summary == "n20" && scheduler.runs.last?.summary == "n519")
  }

  @Test func logTailKeepsTheLastLines() async throws {
    let temp = try TempDirectory()
    defer { temp.remove() }
    try temp.write("log.txt", (0..<400).map { "line \($0)" }.joined(separator: "\n"))
    let tail = await reader(temp).logTail(of: temp.file("log.txt"))
    let lines = tail.split(separator: "\n")
    #expect(lines.count == 300 && lines.first == "line 100" && lines.last == "line 399")
    #expect(await reader(temp).logTail(of: temp.file("nope")) == "")
  }

  @Test func textIsCappedAndFlagged() async throws {
    let temp = try TempDirectory()
    defer { temp.remove() }
    try temp.write("big.md", String(repeating: "あ", count: 200_000))  // 600 KB
    try temp.write("small.md", "hello")
    let big = await reader(temp).text(of: temp.file("big.md"))
    #expect(big.outcome == .text && big.truncated && big.size == 600_000)
    #expect(big.text.utf8.count <= AutomationReader.textCap + 3)
    let small = await reader(temp).text(of: temp.file("small.md"))
    #expect(small.text == "hello" && !small.truncated)
    #expect(await reader(temp).text(of: temp.file("none.md")).outcome == .missing)
  }

  @Test func heartbeatAndPromptFilesReportTheirInfo() async throws {
    let temp = try TempDirectory()
    defer { temp.remove() }
    try temp.write("meta.json", "{}")
    try temp.write(
      "automations/a.json",
      Self.manifest(
        "a",
        extra:
          ",\"heartbeat\":\"\(temp.file("meta.json"))\",\"prompts\":[{\"label\":\"p\",\"role\":\"user\",\"path\":\"\(temp.file("meta.json"))\"},{\"label\":\"q\",\"role\":\"user\",\"path\":\"/no/such\"}]"
      ))
    let scheduler = try #require(await reader(temp).snapshot().schedulers.first)
    #expect(scheduler.heartbeat != nil)
    #expect(scheduler.promptFiles[0]?.size == 2 && scheduler.promptFiles[1] == nil)
  }

  // MARK: launchctl

  private static func out(_ code: Int32, _ stdout: String = "", _ stderr: String = "") -> ProcessRunner.Outcome {
    ProcessRunner.Outcome(code: code, stdout: stdout, stderr: stderr, timedOut: false)
  }

  private static let loadedText = """
    gui/501/com.x.a = {
    \tactive count = 0
    \tstate = not running
    \tendpoints = {
    \t\t"x" = {
    \t\t\tstate = active
    \t\t}
    \t}
    \tlast exit code = 0
    }
    """

  @Test func launchctlOutputIsParsed() {
    #expect(AutomationLaunchd.parse(Self.out(0, Self.loadedText)) == AutomationLaunchd(state: .loaded, lastExitCode: 0))
    let running = "gui/501/x = {\n\tstate = running\n\tpid = 4242\n\tlast exit code = (never exited)\n}"
    #expect(AutomationLaunchd.parse(Self.out(0, running)) == AutomationLaunchd(state: .running(pid: 4242)))
    let failedExit = "gui/501/x = {\n\tstate = not running\n\tlast exit code = 1\n}"
    #expect(AutomationLaunchd.parse(Self.out(0, failedExit)).lastExitCode == 1)
    #expect(AutomationLaunchd.parse(Self.out(113, "", "Could not find service \"x\" in domain")).state == .notLoaded)
    #expect(AutomationLaunchd.parse(Self.out(0, "Could not find service")).state == .notLoaded)
    #expect(AutomationLaunchd.parse(Self.out(0, "complete garbage \u{0}\n}}{{")).state == .unknown)
    #expect(AutomationLaunchd.parse(Self.out(0, "")).state == .unknown)
    let missing = ProcessRunner.Outcome(code: 127, stdout: "", stderr: "", timedOut: false, launchFailure: "ENOENT")
    #expect(AutomationLaunchd.parse(missing).state == .unknown)
    let slow = ProcessRunner.Outcome(code: 137, stdout: "", stderr: "", timedOut: true)
    #expect(AutomationLaunchd.parse(slow).state == .unknown)
  }

  @Test func theSnapshotAsksLaunchctlForTheServiceOfThisUser() async throws {
    let temp = try TempDirectory()
    defer { temp.remove() }
    try temp.write("automations/a.json", Self.manifest("a", extra: ",\"launchdLabel\":\"com.x.a\""))
    try temp.write("automations/b.json", Self.manifest("b"))
    let asked = Box()
    let snapshot = await reader(temp) { args in
      await asked.add(args)
      return Self.out(0, Self.loadedText)
    }.snapshot()
    #expect(await asked.all == [["print", "gui/501/com.x.a"]])
    #expect(snapshot.schedulers[0].launchd?.state == .loaded)
    #expect(snapshot.schedulers[1].launchd == nil)
  }
}

private actor Box {
  var all: [[String]] = []
  func add(_ args: [String]) { all.append(args) }
}
