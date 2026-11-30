// Columns folded into a strip: the preference that persists them, the four commands, and their strings.

import Foundation
import TaskboardCore
import Testing

@testable import GnomeModel

@MainActor
@Suite("Collapsed columns")
struct CollapsedColumnsTests {
  private let key = "gnome-collapsed-columns"

  private func preferences(_ defaults: UserDefaults) -> Preferences {
    Preferences(defaults: defaults, preferredLanguages: { ["ja-JP"] })
  }

  @Test func nothingIsCollapsedByDefault() {
    let gnome = makeGnome()
    #expect(gnome.collapsedColumns.isEmpty)
    for status in StatusID.allCases {
      #expect(gnome.isEnabled(.collapseColumn(status)) && !gnome.isEnabled(.expandColumn(status)), "\(status)")
    }
  }

  @Test func theCommandsFoldAndOpenAColumnAndOnlyWhenTheStateAllowsIt() {
    let gnome = makeGnome()
    gnome.perform(.collapseColumn(.done))
    #expect(gnome.collapsedColumns == [.done])
    #expect(!gnome.isEnabled(.collapseColumn(.done)) && gnome.isEnabled(.expandColumn(.done)))
    #expect(
      gnome.isEnabled(.collapseColumn(.todo)) && !gnome.isEnabled(.expandColumn(.todo)), "the others are unaffected")

    gnome.perform(.collapseColumn(.done))  // disabled: a no-op, not a toggle
    #expect(gnome.collapsedColumns == [.done])
    gnome.perform(.expandColumn(.todo))
    #expect(gnome.collapsedColumns == [.done])

    gnome.perform(.expandColumn(.done))
    #expect(gnome.collapsedColumns.isEmpty)
  }

  @Test func theFoldedSetSurvivesARestartAsStableStatusIDsInColumnOrder() {
    let defaults = freshDefaults()
    let gnome = makeGnome(defaults: defaults)
    gnome.collapseColumn(.done)
    gnome.collapseColumn(.inProgress)
    #expect(defaults.stringArray(forKey: key) == ["in_progress", "done"])

    let reopened = makeGnome(defaults: defaults)
    #expect(reopened.collapsedColumns == [.inProgress, .done])
    reopened.expandColumn(.inProgress)
    #expect(defaults.stringArray(forKey: key) == ["done"])
    #expect(makeGnome(defaults: defaults).collapsedColumns == [.done])
  }

  @Test func aValueThisBuildDoesNotKnowIsIgnoredAndDroppedOnTheNextWrite() {
    let defaults = freshDefaults()
    defaults.set(["done", "archived", "", "DONE", "todo"], forKey: key)
    let prefs = preferences(defaults)
    #expect(prefs.collapsedColumns == [.done, .todo], "ids are exact and case-sensitive")
    prefs.setCollapsed(.backlog, true)
    #expect(defaults.stringArray(forKey: key) == ["backlog", "todo", "done"])
  }

  @Test func aStoredValueOfTheWrongTypeReadsAsNothingCollapsed() {
    let defaults = freshDefaults()
    defaults.set("done", forKey: key)
    #expect(preferences(defaults).collapsedColumns.isEmpty)
    defaults.set([1, 2], forKey: key)
    #expect(preferences(defaults).collapsedColumns.isEmpty)
  }

  @Test func aRepeatedFoldWritesNothingNew() {
    let defaults = freshDefaults()
    let prefs = preferences(defaults)
    prefs.setCollapsed(.todo, false)
    #expect(defaults.object(forKey: key) == nil, "opening an open column is not a change")
    prefs.setCollapsed(.todo, true)
    prefs.setCollapsed(.todo, true)
    #expect(defaults.stringArray(forKey: key) == ["todo"])
  }

  @Test func foldingAColumnLeavesItsContentAndCountAlone() {
    var builder = TestBoard()
    builder.add("One", status: .done)
    builder.add("Two", status: .done)
    let gnome = makeGnome()
    deliver(gnome, builder.board)
    let before = gnome.index.column(.done, matching: gnome.filter)
    gnome.collapseColumn(.done)
    #expect(gnome.index.column(.done, matching: gnome.filter) == before)
    #expect(before.count == 2)
  }

  @Test func aCardDroppedOnAFoldedColumnStillMovesThere() {
    let gnome = Gnome.preview()
    gnome.collapseColumn(.done)
    #expect(gnome.drop([issue(1)], on: .done))
    #expect(gnome.index.card(issue(1))?.status == .done)
  }

  @Test func theCommandsLiveOnTheirSurfacesWithLocalizedTitles() {
    #expect(AppCommand.collapseColumn(.done).spec.surfaces == .columnHeader)
    #expect(AppCommand.expandColumn(.done).spec.surfaces == .columnHeader)
    #expect(AppCommand.showAllCompleted.spec.surfaces == .columnFooter)
    #expect(AppCommand.showRecentCompleted.spec.surfaces == .columnFooter)
    for command in [AppCommand.collapseColumn(.todo), .expandColumn(.todo), .showAllCompleted, .showRecentCompleted] {
      #expect(command.spec.menuShortcut == nil && command.spec.routerKey == nil && command.spec.placement == nil)
      #expect(AppCommand.all.filter { $0 == command }.count == 1, "\(command) is in the table once")
    }
    #expect(AppCommand.collapseColumn(.done).spec(in: .ja).title == "完了を折りたたむ")
    #expect(AppCommand.collapseColumn(.inProgress).spec(in: .en).title == "Collapse In Progress")
    #expect(AppCommand.expandColumn(.todo).spec(in: .ja).title == "未着手を展開")
    #expect(AppCommand.expandColumn(.todo).spec(in: .en).title == "Expand Todo")
    #expect(AppCommand.showAllCompleted.spec(in: .ja).title == "すべて表示")
    #expect(AppCommand.showAllCompleted.spec(in: .en).title == "Show all")
    #expect(AppCommand.showRecentCompleted.spec(in: .ja).title == "最近7日間のみ表示")
    #expect(AppCommand.showRecentCompleted.spec(in: .en).title == "Show last 7 days only")
  }

  @Test func theFooterAndStripStringsReadNaturallyInBothLanguages() {
    #expect(L10n(.ja).completedHidden(240) == "7日より前に完了した240件を非表示")
    #expect(L10n(.en).completedHidden(1) == "1 issue completed more than 7 days ago is hidden")
    #expect(L10n(.en).completedHidden(240) == "240 issues completed more than 7 days ago are hidden")
    #expect(L10n(.ja).collapsedColumn(.done, count: 240) == "完了、240件、折りたたみ中")
    #expect(L10n(.en).collapsedColumn(.done, count: 240) == "Done, 240 issues, collapsed")
    #expect(L10n(.en).collapsedColumn(.todo, count: 1) == "Todo, 1 issue, collapsed")
  }

  @Test func theStatusIDsRoundTripThroughTheirStableSpelling() {
    for status in StatusID.allCases { #expect(StatusID(persistentID: status.persistentID) == status) }
    #expect(StatusID.inProgress.persistentID == "in_progress")
    #expect(StatusID(persistentID: "inProgress") == nil)
  }
}
