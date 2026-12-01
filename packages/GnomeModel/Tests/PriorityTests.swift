// Priority in the model: the presentation enum, the facts it reaches (cards, the inspector), the `setPriority` intent
// against a real store and on the fixture, the new-issue priority, and the wording of the app's strings (labels, not tags).

import Foundation
import JSCompat
import TaskboardCore
import TaskboardStore
import Testing

@testable import GnomeModel

@MainActor
@Suite("Priority")
struct PriorityTests {
  // MARK: The presentation enum

  @Test func priorityIDMirrorsTheCoreInTheSameOrderWithStableIDs() {
    #expect(PriorityID.allCases.map(\.core) == Priority.allCases)
    #expect(PriorityID.allCases.map(\.persistentID) == ["urgent", "high", "medium", "low"])
    #expect(PriorityID.allCases.map(\.label) == ["Urgent", "High", "Medium", "Low"])
    for priority in PriorityID.allCases {
      #expect(PriorityID(persistentID: priority.persistentID) == priority)
      #expect(PriorityID(priority.core) == priority)
    }
    #expect(PriorityID(persistentID: "none") == nil && PriorityID(persistentID: "Urgent") == nil)
    #expect(PriorityID.allCases.map(\.shortcutDigit) == [1, 2, 3, 4])
  }

  @Test func theNamesAreInBothLanguagesAndNilIsNoPriority() {
    let ja = L10n(.ja)
    let en = L10n(.en)
    #expect(
      ([nil] + PriorityID.allCases.map { Optional($0) }).map { ja.priority($0) } == ["優先度なし", "緊急", "高", "中", "低"])
    #expect(
      ([nil] + PriorityID.allCases.map { Optional($0) }).map { en.priority($0) } == [
        "No priority", "Urgent", "High", "Medium", "Low",
      ])
    #expect(ja.priorityLabel == "優先度" && en.priorityLabel == "Priority")
    #expect(ja.priorityAccessibility(.high) == "優先度 高" && en.priorityAccessibility(.high) == "Priority High")
  }

  @Test func theCommandsOfAPriorityAreInTheTableOncePerValueAndInTheirOwnSubmenu() {
    let values: [PriorityID?] = [nil] + PriorityID.allCases.map { Optional($0) }
    #expect(AppCommand.menuItems(in: .issuePriority) == values.map { AppCommand.setPriority($0) })
    for value in values {
      let spec = AppCommand.setPriority(value).spec
      #expect(spec.needsIssue && spec.surfaces == [.menuBar, .contextMenu, .inspector])
      #expect(spec.menuShortcut == nil && spec.routerKey == nil)
      #expect(AppCommand.all.filter { $0 == .setPriority(value) }.count == 1)
    }
    #expect(AppCommand.setPriority(.urgent).spec(in: .ja).title == "緊急")
    #expect(AppCommand.setPriority(nil).spec(in: .en).title == "No priority")
  }

  // MARK: Facts from a board

  @Test func cardsAndTheInspectorCarryThePriority() {
    var builder = TestBoard()
    let id = builder.add("Urgent thing")
    builder.add("Plain thing")
    builder.update(id, .priority(.urgent))
    let gnome = makeGnome()
    deliver(gnome, builder.board)
    #expect(gnome.index.card(issue(1))?.priority == .urgent)
    #expect(gnome.index.card(issue(2))?.priority == nil)
    gnome.open(issue(1))
    #expect(gnome.inspector?.priority == .urgent)
  }

  @Test func theCardsAccessibilityLabelSaysThePriorityAfterTheStatus() throws {
    let card = try #require(Gnome.preview().index.card(issue(3)))  // TB-3, Todo, Urgent, overdue
    #expect(card.priority == .urgent)
    let ja = Presentation.cardAccessibilityLabel(card, now: noon, language: .ja)
    #expect(ja.contains("TB-3, 未着手, 優先度 緊急, 期限切れ"), "\(ja)")
    let en = Presentation.cardAccessibilityLabel(card, now: noon, language: .en)
    #expect(en.contains("TB-3, Todo, Priority Urgent, Overdue"), "\(en)")
    let plain = try #require(Gnome.preview().index.card(issue(4)))
    #expect(!Presentation.cardAccessibilityLabel(plain, now: noon).contains("優先度"))
  }

  // MARK: The intent against a real store

  @Test func setPriorityWritesOneUpdateAndSamePriorityWritesNothing() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    let id = try await harness.seed("Prioritise me")
    try await harness.sync()
    let target = IssueID(text: id)
    #expect(harness.gnome.index.card(target)?.priority == nil)

    harness.gnome.setPriority(target, nil)  // already none: no write
    #expect(try await harness.task(id)?.priority == nil)
    let before = try await harness.task(id)?.updatedAt

    harness.gnome.setPriority(target, .high)
    var priority: Priority?
    for _ in 0..<2000 {
      priority = try await harness.task(id)?.priority
      if priority != nil { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(priority == .high)
    #expect(try await harness.task(id)?.updatedAt != before, "a priority change bumps updatedAt like any edit")
    // the model did not adopt the result: the card changes when the snapshot arrives
    #expect(harness.gnome.index.card(target)?.priority == nil)
    try await harness.sync()
    #expect(harness.gnome.index.card(target)?.priority == .high)

    let again = try await harness.task(id)?.updatedAt
    harness.gnome.setPriority(target, .high)  // same priority: no write, no updatedAt bump
    harness.gnome.setPriority(IssueID(text: "TB-404"), .low)  // unknown id: nothing
    try await Task.sleep(for: .milliseconds(100))
    #expect(try await harness.task(id)?.updatedAt == again)
  }

  @Test func clearingAPriorityRemovesIt() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    let id = try await harness.seed("Clear me")
    _ = try await harness.store.apply(.updateTask(JSString(id), .priority(.low)))
    try await harness.sync()
    #expect(harness.gnome.index.card(IssueID(text: id))?.priority == .low)
    harness.gnome.perform(.setPriority(nil), on: IssueID(text: id))
    var priority: Priority? = .low
    for _ in 0..<2000 {
      priority = try await harness.task(id)?.priority
      if priority == nil { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(priority == nil)
  }

  @Test func theCommandIsDisabledForTheCurrentPriority() {
    let gnome = previewGnome()
    #expect(!gnome.isEnabled(.setPriority(.urgent), on: issue(3)))
    #expect(gnome.isEnabled(.setPriority(.low), on: issue(3)))
    #expect(gnome.isEnabled(.setPriority(nil), on: issue(3)))
    #expect(!gnome.isEnabled(.setPriority(nil), on: issue(4)), "TB-4 has none")
    #expect(!gnome.isEnabled(.setPriority(.low)), "nothing selected")
  }

  @Test func theNewIssueSheetCarriesAPriorityAndCreateIssueWritesIt() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    harness.gnome.presentNewIssue(.backlog)
    guard case .newIssue(let state)? = harness.gnome.sheet else { Issue.record("no sheet"); return }
    #expect(state.priority == nil)
    state.priority = .medium
    harness.gnome.createIssue(title: "With priority", description: "", status: state.status, priority: state.priority)
    var created: BoardTask?
    for _ in 0..<2000 {
      created = try await harness.board().tasks.first { $0.title.value == "With priority" }
      if created != nil { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(created?.priority == .medium && created?.status == .backlog)
  }

  // MARK: The fixture

  @Test func setPriorityReMarksTheFixtureCardAndItsInspector() {
    let gnome = previewGnome()
    gnome.setPriority(issue(4), .high)
    #expect(gnome.index.card(issue(4))?.priority == .high)
    gnome.open(issue(4))
    #expect(gnome.inspector?.priority == .high)
    #expect(gnome.indexOrigin == .local)
    gnome.setPriority(issue(4), nil)
    #expect(gnome.index.card(issue(4))?.priority == nil && gnome.inspector?.priority == nil)
    gnome.setPriority(issue(999), .low)  // unknown: nothing
    #expect(gnome.index.card(issue(999)) == nil)
  }

  // MARK: Wording: labels, not tags

  @Test func everyTagStringOfTheAppSaysLabel() {
    let ja = L10n(.ja)
    let en = L10n(.en)
    #expect(ja.addLabel == "ラベルを追加" && en.addLabel == "Add label")
    #expect(ja.labelName == "ラベル" && en.labelName == "Label")
    #expect(ja.removeLabel("bug") == "bug を外す" && en.removeLabel("bug") == "Remove bug")
    #expect(ja.filterFacet(.label) == "ラベル" && en.filterFacet(.label) == "Labels")
    #expect(ja.clearFilter(.label) == "ラベルの絞り込みを解除" && en.clearFilter(.label) == "Clear label filter")
    #expect(ja.noLabels == "ラベルがありません" && en.noLabels == "No labels")
  }

  /// No Japanese or English string literal of the string table says "タグ" or "tag": the wire and the files keep `tags`
  /// (frozen), only what a person reads says label.
  @Test func theStringTableHasNoTagWording() throws {
    var url = URL(fileURLWithPath: #filePath)
    for _ in 0..<2 { url.deleteLastPathComponent() }  // .../packages/GnomeModel
    let source = try String(contentsOf: url.appending(path: "Sources/L10n.swift"), encoding: .utf8)
    for (number, line) in source.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      guard !trimmed.hasPrefix("//"), !trimmed.hasPrefix("///") else { continue }
      #expect(!line.contains("タグ"), "L10n.swift:\(number + 1) says タグ")
      if line.contains("ja:") || line.contains("en:") || line.contains("pick(") {
        #expect(
          line.range(of: #"\b[Tt]ags?\b"#, options: .regularExpression) == nil, "L10n.swift:\(number + 1) says tag")
      }
    }
  }

  // MARK: Created date text

  @Test func aRowsCreatedDateIsShortAndLocalAndAddsTheYearOnlyWhenItDiffers() {
    let today = LocalDay(year: 2026, month: 12, day: 1)!
    let nov30 = LocalDay(year: 2026, month: 11, day: 30)!
    let last = LocalDay(year: 2025, month: 11, day: 30)!
    #expect(Presentation.createdText(nov30, today: today, language: .ja) == "11月30日")
    #expect(Presentation.createdText(nov30, today: today, language: .en) == "Nov 30")
    #expect(Presentation.createdText(last, today: today, language: .ja) == "2025年11月30日")
    #expect(Presentation.createdText(last, today: today, language: .en) == "Nov 30, 2025")
    #expect(Presentation.dayText(LocalDay(year: 2026, month: 1, day: 5)!) == "2026/01/05")
    #expect(
      L10n(.ja).createdAccessibility("11月30日") == "作成 11月30日"
        && L10n(.en).createdAccessibility("Nov 30") == "Created Nov 30")
  }

  @Test func theFixtureCardsCarryTheirCreatedDay() {
    let gnome = previewGnome()
    #expect(gnome.index.card(issue(3))?.createdDay == LocalDay(year: 2026, month: 11, day: 26))
    #expect(
      gnome.index.card(issue(6))?.createdDay == LocalDay(year: 2026, month: 11, day: 27),
      "the default: the 作成 row's 11/27")
  }
}
