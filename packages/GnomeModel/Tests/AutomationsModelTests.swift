// 定期実行: the model over manifests and run records in a sandbox (rule R6: never ~/.taskboard or ~/.claude), the touches
// index, the card timeline merge and the chip's selection.

import Foundation
import JSCompat
import TaskboardCore
import TaskboardStore
import Testing

@testable import GnomeIntegrations
@testable import GnomeModel

@MainActor
@Suite("Automations model")
struct AutomationsModelTests {
  private static let manifest = """
    {"v":1,"id":"meeting","name":"会議 → タスク","description":"議事録から担当をカードにする。","launchdLabel":"com.x.meeting",
     "schedule":"10分ごと","prompts":[
       {"label":"skill","role":"system","path":"prompts/skill.md"},
       {"label":"判断役","role":"user","path":"prompts/judge.md"},
       {"label":"権限","role":"settings","path":"prompts/settings.json"},
       {"label":"ない","role":"user","path":"prompts/missing.md"}],
     "runs":"runs.jsonl","log":"run.log","heartbeat":"meta.json"}
    """

  private static func record(
    _ at: String, status: String = "ok", summary: String = "s", tasks: String = "[]", extra: String = ""
  ) -> String {
    "{\"v\":1,\"at\":\"\(at)\",\"status\":\"\(status)\",\"summary\":\"\(summary)\",\"tasks\":\(tasks)\(extra)}"
  }

  private func write(_ harness: Harness, _ name: String, _ text: String) throws {
    let path = harness.box.directory + "/automations/" + name
    try FileManager.default.createDirectory(
      atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try text.write(toFile: path, atomically: true, encoding: .utf8)
  }

  private func fill(_ harness: Harness, runs: [String]) throws {
    try write(harness, "meeting.json", Self.manifest)
    try write(harness, "runs.jsonl", runs.joined(separator: "\n") + "\n")
    try write(harness, "run.log", (1...5).map { "log \($0)" }.joined(separator: "\n"))
    try write(harness, "meta.json", "{}")
    try write(harness, "prompts/skill.md", "# skill\n**not markdown**")
    try write(harness, "prompts/judge.md", "judge")
    try write(harness, "prompts/settings.json", "{}")
  }

  /// The model already read once when the harness activated its window (before the files existed): wait for the read
  /// that sees them.
  private func loaded(
    _ harness: Harness, until ready: @MainActor (AutomationsFacts) -> Bool = { !$0.schedulers.isEmpty }
  ) async -> AutomationsFacts {
    harness.gnome.automations.refresh()
    _ = await eventually { ready(harness.gnome.automationsFacts) }
    return harness.gnome.automationsFacts
  }

  @Test func theListAndTheHeaderComeFromTheManifest() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    try fill(
      harness,
      runs: [
        Self.record(
          "2026-12-01T10:31:40+09:00",
          tasks: "[{\"id\":\"TB-1\",\"title\":\"古い題\",\"action\":\"updated\",\"source\":\"WG\"}]"),
        Self.record("2026-12-01T11:00:00+09:00", status: "failed", extra: ",\"error\":\"boom\""),
      ])
    let facts = await loaded(harness)
    #expect(facts.schedulers.map(\.name) == ["会議 → タスク"])
    let row = try #require(facts.schedulers.first)
    #expect(row.schedule == "10分ごと" && row.lastActivity == "12/1 11:00" && row.tone == .bad && row.isSelected)
    let detail = try #require(facts.detail)
    #expect(detail.launchdLine == "未読み込み" && detail.launchdTone == .warn)
    #expect(detail.heartbeatLine?.hasPrefix("最後の確認 ") == true)
    #expect(detail.description == "議事録から担当をカードにする。")
  }

  @Test func runsAreNewestFirstGroupedByDayWithBadges() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    let two = "[{\"id\":\"TB-1\",\"action\":\"added\"},{\"id\":\"TB-2\",\"title\":\"二\",\"action\":\"updated\"}]"
    try fill(
      harness,
      runs: [
        Self.record("2026-11-30T09:00:00+09:00", tasks: two, extra: ",\"skipped\":[\"a: b\"],\"costUsd\":1.1"),
        Self.record("2026-12-01T10:31:40+09:00"),
        Self.record("2026-12-01T11:00:00+09:00", status: "failed", extra: ",\"error\":\"boom\""),
        "garbage",
      ])
    let detail = try #require(await loaded(harness).detail)
    #expect(detail.days.map(\.title) == ["12/1", "11/30"])
    #expect(detail.days[0].runs.map(\.time) == ["11:00", "10:31"])
    #expect(detail.days[0].runs.map(\.badge) == ["失敗", "登録なし"])
    #expect(detail.days[0].runs[0].error == "boom" && detail.days[0].runs[0].isFailure)
    let old = detail.days[1].runs[0]
    #expect(old.badge == "追加 1 · 更新 1" && old.skippedLabel == "見送り 1件" && old.skipped == ["a: b"])
    #expect(old.cost == "$1.10")
    #expect(detail.unreadableNote == "読み取れない行が 1 件あります")
  }

  @Test func aChipShowsTheCurrentTitleAndIsDisabledOffTheBoard() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    let id = try await harness.seed("今の題")
    try await harness.sync()
    try fill(
      harness,
      runs: [
        Self.record(
          "2026-12-01T10:31:40+09:00",
          tasks:
            "[{\"id\":\"\(id)\",\"title\":\"古い題\",\"action\":\"updated\"},{\"id\":\"TB-99\",\"title\":\"消えた\",\"action\":\"completed\"}]"
        )
      ])
    let chips = try #require(await loaded(harness).detail?.days.first?.runs.first?.tasks)
    #expect(chips[0].label == "\(id) 今の題 · 更新" && chips[0].issue == IssueID(text: id))
    #expect(chips[1].label == "TB-99 消えた · 完了" && chips[1].issue == nil)
    #expect(chips[1].help == "ボードにありません")
  }

  @Test func chipSelectionSelectsTheCardAndLeavesTheSheetAlone() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    let id = try await harness.seed("カード")
    try await harness.sync()
    harness.gnome.perform(.showAutomations)
    harness.gnome.presentNewIssue()
    let sheet = harness.gnome.sheet?.id
    #expect(sheet != nil)
    harness.gnome.openFromAutomations(IssueID(text: id))
    #expect(harness.gnome.sheet?.id == sheet, "the chip never dismisses a sheet")
    #expect(harness.gnome.selection == IssueID(text: id))
    #expect(harness.gnome.settingsTab == .automations, "Settings stays on its tab")
  }

  @Test func theCommandSetsTheSettingsTabAndAsksForTheWindow() {
    let gnome = Gnome.placeholder()
    #expect(gnome.settingsTab == .general)
    let before = gnome.settingsRequest
    #expect(gnome.isEnabled(.showAutomations))
    gnome.perform(.showAutomations)
    #expect(gnome.settingsTab == .automations)
    #expect(gnome.settingsRequest == before + 1)
    #expect(gnome.sheet == nil)
    gnome.selectSettingsTab(.mcp)
    #expect(gnome.settingsTab == .mcp)
    #expect(gnome.settingsRequest == before + 1, "choosing a tab by hand does not open the window")
    #expect(AppCommand.showAutomations.spec.menuShortcut == Shortcut("a", [.command, .option]))
    #expect(AppCommand.showAutomations.spec.placement == .view)
    #expect(AppCommand.showAutomations.spec.surfaces == .menuBar)
  }

  @Test func promptsAreGroupedByRoleAndLoadedLazily() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    try fill(harness, runs: [])
    let model = harness.gnome.automations
    var detail = try #require(await loaded(harness).detail)
    #expect(detail.promptGroups.map(\.title) == ["システムプロンプト", "ユーザープロンプト", "権限"])
    #expect(detail.promptGroups[1].entries.map(\.label) == ["判断役", "ない"])
    #expect(detail.promptGroups[1].entries[1].isMissing)
    #expect(detail.promptText.isLoading, "nothing is read until the prompts tab is open")
    model.selectTab(.prompts)
    #expect(await eventually { !harness.gnome.automationsFacts.detail!.promptText.isLoading })
    detail = try #require(harness.gnome.automationsFacts.detail)
    #expect(detail.selectedPrompt?.label == "skill")
    #expect(detail.promptText.text == "# skill\n**not markdown**")
    let judge = harness.box.directory + "/automations/prompts/judge.md"
    model.selectPrompt(path: judge)
    #expect(await eventually { harness.gnome.automationsFacts.detail?.promptText.text == "judge" })
    model.selectPrompt(path: harness.box.directory + "/automations/prompts/missing.md")
    #expect(await eventually { harness.gnome.automationsFacts.detail?.promptText.message == "ファイルが見つかりません" })
  }

  @Test func theLogTabLoadsTheTail() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    try fill(harness, runs: [])
    _ = await loaded(harness)
    harness.gnome.automations.selectTab(.log)
    #expect(await eventually { harness.gnome.automationsFacts.detail?.log.text == "log 1\nlog 2\nlog 3\nlog 4\nlog 5" })
    #expect(harness.gnome.automationsFacts.tab == .log)
  }

  @Test func aTimelineRowOpensTheRunItNames() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    try fill(harness, runs: [Self.record("2026-12-01T10:31:40+09:00"), Self.record("2026-12-01T11:00:00+09:00")])
    _ = await loaded(harness)
    harness.gnome.automations.selectTab(.log)
    let before = harness.gnome.settingsRequest
    harness.gnome.showAutomations(scheduler: "meeting", run: "2026-12-01T10:31:40+09:00")
    #expect(harness.gnome.settingsTab == .automations && harness.gnome.settingsRequest == before + 1)
    let facts = harness.gnome.automationsFacts
    #expect(facts.tab == .runs)
    let runs = facts.detail?.days.flatMap(\.runs) ?? []
    #expect(runs.map(\.isHighlighted) == [false, true])
    harness.gnome.automations.select("meeting")  // choosing the scheduler again clears the highlight
    #expect(harness.gnome.automationsFacts.detail?.days.flatMap(\.runs).contains { $0.isHighlighted } == false)
  }

  @Test func theSheetWithNoManifestsIsEmptyAndNamesTheDirectory() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    try write(harness, "broken.json", "{")
    let facts = await loaded(harness) { !$0.broken.isEmpty }
    #expect(facts.schedulers.isEmpty && facts.detail == nil)
    #expect(facts.directory == harness.box.directory + "/automations")
    #expect(facts.broken.map(\.reason) == ["JSON として読めません"])
  }

  // MARK: The card timeline

  @Test func everyTouchBecomesAReadOnlyRowMergedInTimeOrder() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    let id = try await harness.seed("カード")
    let board = try await harness.board()
    _ = try await harness.store.apply(.addComment(JSString(id), body: "コメント"))
    _ = board
    try await harness.sync()
    let touch = { (at: String, action: String) in
      "[{\"id\":\"\(id)\",\"action\":\"\(action)\",\"source\":\"WG定例\"}]".replacingOccurrences(of: "\n", with: "")
    }
    try fill(
      harness,
      runs: [
        Self.record("2020-01-02T03:04:00+09:00", tasks: touch("", "added")),
        Self.record("2099-12-01T10:31:40+09:00", tasks: touch("", "updated")),
      ])
    _ = await loaded(harness)
    harness.gnome.open(IssueID(text: id))
    let timeline = try #require(harness.gnome.inspector?.timeline)
    let kinds = timeline.map { row -> String in
      switch row {
      case .created: "created"
      case .comment: "comment"
      case .automation(_, _, let label, _, _, _): label
      default: "other"
      }
    }
    #expect(kinds == ["created", "会議 → タスク が追加", "comment", "会議 → タスク が更新"])
    guard case .automation(_, let time, _, let source, let scheduler, let run) = timeline[3] else {
      Issue.record("no automation row")
      return
    }
    #expect(time == "12/1 10:31" && source == "WG定例" && scheduler == "meeting")
    #expect(run == "2099-12-01T10:31:40+09:00")
    #expect(Set(timeline.map(\.id)).count == timeline.count)
  }

  @Test func aCardNoRunTouchedHasNoSchedulerRows() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    let id = try await harness.seed("カード")
    try await harness.sync()
    try fill(
      harness, runs: [Self.record("2026-12-01T10:31:40+09:00", tasks: "[{\"id\":\"TB-77\",\"action\":\"updated\"}]")])
    _ = await loaded(harness)
    harness.gnome.open(IssueID(text: id))
    #expect(harness.gnome.inspector?.timeline.count == 1)
    #expect(harness.gnome.automations.touches(of: "TB-77").count == 1)
  }
}
