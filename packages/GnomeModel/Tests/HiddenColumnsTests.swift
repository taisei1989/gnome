// Hidden columns (the Board's "Hidden columns" panel, the List's collapsed groups) and the layout switch: the preferences
// that persist them, the commands, the derived facts, and their strings. Replaces the fold-to-strip feature.

import Foundation
import TaskboardCore
import Testing

@testable import GnomeModel

@MainActor
@Suite("Hidden columns and layout")
struct HiddenColumnsTests {
  private let hiddenKey = "gnome-hidden-columns"
  private let layoutKey = "gnome-layout"

  private func preferences(_ defaults: UserDefaults) -> Preferences {
    Preferences(defaults: defaults, preferredLanguages: { ["ja-JP"] })
  }

  // MARK: Preferences

  @Test func canceledAndDuplicateAreHiddenUntilTheUserChooses() {
    let gnome = makeGnome()
    #expect(gnome.hiddenColumns == [.canceled, .duplicate])
    #expect(gnome.visibleStatuses == [.backlog, .todo, .inProgress, .inReview, .done])
    #expect(gnome.hiddenStatuses == [.canceled, .duplicate])
  }

  @Test func theFirstChoiceWritesTheWholeSetSoTheDefaultNoLongerApplies() {
    let defaults = freshDefaults()
    #expect(defaults.object(forKey: hiddenKey) == nil)
    let gnome = makeGnome(defaults: defaults)
    gnome.showColumn(.canceled)
    #expect(defaults.stringArray(forKey: hiddenKey) == ["duplicate"])
    #expect(makeGnome(defaults: defaults).hiddenColumns == [.duplicate])
    gnome.showColumn(.duplicate)
    #expect(defaults.stringArray(forKey: hiddenKey) == [], "showing everything is a choice too: it stays stored")
    #expect(makeGnome(defaults: defaults).hiddenColumns.isEmpty)
  }

  @Test func theHiddenSetSurvivesARestartAsStableStatusIDsInColumnOrder() {
    let defaults = freshDefaults()
    let gnome = makeGnome(defaults: defaults)
    gnome.hideColumn(.done)
    gnome.hideColumn(.inProgress)
    #expect(defaults.stringArray(forKey: hiddenKey) == ["in_progress", "done", "canceled", "duplicate"])
    let reopened = makeGnome(defaults: defaults)
    #expect(reopened.hiddenColumns == [.inProgress, .done, .canceled, .duplicate])
    reopened.showColumn(.inProgress)
    #expect(defaults.stringArray(forKey: hiddenKey) == ["done", "canceled", "duplicate"])
  }

  @Test func aValueThisBuildDoesNotKnowIsIgnoredAndDroppedOnTheNextWrite() {
    let defaults = freshDefaults()
    defaults.set(["done", "archived", "", "DONE", "todo"], forKey: hiddenKey)
    let prefs = preferences(defaults)
    #expect(prefs.hiddenColumns == [.done, .todo], "ids are exact and case-sensitive")
    prefs.setHidden(.backlog, true)
    #expect(defaults.stringArray(forKey: hiddenKey) == ["backlog", "todo", "done"])
  }

  @Test func aStoredValueOfTheWrongTypeReadsAsTheDefault() {
    let defaults = freshDefaults()
    defaults.set("done", forKey: hiddenKey)
    #expect(preferences(defaults).hiddenColumns == [.canceled, .duplicate])
    defaults.set([1, 2], forKey: hiddenKey)
    #expect(preferences(defaults).hiddenColumns == [.canceled, .duplicate])
  }

  @Test func theOldCollapsedColumnsKeyIsIgnored() {
    let defaults = freshDefaults()
    defaults.set(["done", "todo"], forKey: "gnome-collapsed-columns")
    #expect(preferences(defaults).hiddenColumns == [.canceled, .duplicate], "a folded column is not a hidden one")
    let gnome = makeGnome(defaults: defaults)
    gnome.hideColumn(.backlog)
    #expect(defaults.stringArray(forKey: "gnome-collapsed-columns") == ["done", "todo"], "and it is left as it was")
  }

  @Test func aRepeatedChangeWritesNothingNew() {
    let defaults = freshDefaults()
    let prefs = preferences(defaults)
    prefs.setHidden(.canceled, true)  // already hidden by default
    #expect(defaults.object(forKey: hiddenKey) == nil, "hiding a hidden column is not a change")
    prefs.setHidden(.todo, true)
    prefs.setHidden(.todo, true)
    #expect(defaults.stringArray(forKey: hiddenKey) == ["todo", "canceled", "duplicate"])
  }

  // MARK: Commands

  @Test func theCommandsHideAndShowAColumnAndOnlyWhenTheStateAllowsIt() {
    let gnome = makeGnome()
    #expect(gnome.isEnabled(.hideColumn(.done)) && !gnome.isEnabled(.showColumn(.done)))
    #expect(!gnome.isEnabled(.hideColumn(.canceled)) && gnome.isEnabled(.showColumn(.canceled)))
    gnome.perform(.hideColumn(.done))
    #expect(gnome.hiddenColumns == [.done, .canceled, .duplicate])
    #expect(!gnome.isEnabled(.hideColumn(.done)) && gnome.isEnabled(.showColumn(.done)))
    gnome.perform(.hideColumn(.done))  // disabled: a no-op, not a toggle
    #expect(gnome.hiddenColumns == [.done, .canceled, .duplicate])
    gnome.perform(.showColumn(.todo))  // not hidden: nothing
    #expect(gnome.hiddenColumns == [.done, .canceled, .duplicate])
    gnome.perform(.showColumn(.done))
    #expect(gnome.hiddenColumns == [.canceled, .duplicate])
  }

  @Test func theCommandsLiveOnTheirSurfacesWithLocalizedTitlesAndIcons() {
    #expect(AppCommand.hideColumn(.done).spec.surfaces == .columnHeader)
    #expect(AppCommand.showColumn(.done).spec.surfaces == .hiddenPanel)
    #expect(AppCommand.hideColumn(.done).spec.systemImage == "eye.slash")
    #expect(AppCommand.showColumn(.done).spec.systemImage == "eye")
    for command in [AppCommand.hideColumn(.todo), .showColumn(.todo)] {
      #expect(command.spec.menuShortcut == nil && command.spec.routerKey == nil && command.spec.placement == nil)
      #expect(AppCommand.all.filter { $0 == command }.count == 1, "\(command) is in the table once")
    }
    #expect(AppCommand.hideColumn(.done).spec(in: .ja).title == "完了の列を非表示")
    #expect(AppCommand.hideColumn(.inProgress).spec(in: .en).title == "Hide In Progress column")
    #expect(AppCommand.showColumn(.canceled).spec(in: .ja).title == "キャンセルの列を表示")
    #expect(AppCommand.showColumn(.duplicate).spec(in: .en).title == "Show Duplicate column")
    #expect(L10n(.ja).hiddenColumns == "非表示の列" && L10n(.en).hiddenColumns == "Hidden columns")
    #expect(L10n(.ja).hiddenColumnRow(.canceled, count: 3, isExpanded: false) == "キャンセル、3件、折りたたみ中")
    #expect(L10n(.en).hiddenColumnRow(.canceled, count: 1, isExpanded: true) == "Canceled, 1 issue, expanded")
    #expect(L10n(.en).listGroup(.todo, count: 2) == "Todo, 2 issues")
  }

  // MARK: Layout

  @Test func theBoardIsTheDefaultLayoutAndTheChoiceIsPersisted() {
    let defaults = freshDefaults()
    let gnome = makeGnome(defaults: defaults)
    #expect(gnome.layout == .board)
    #expect(defaults.object(forKey: layoutKey) == nil)
    gnome.perform(.setLayout(.list))
    #expect(gnome.layout == .list && defaults.string(forKey: layoutKey) == "list")
    #expect(makeGnome(defaults: defaults).layout == .list)
    gnome.perform(.setLayout(.board))
    #expect(defaults.string(forKey: layoutKey) == "board")
  }

  @Test func anUnknownStoredLayoutReadsAsTheBoardAndTheSameLayoutWritesNothing() {
    let defaults = freshDefaults()
    defaults.set("kanban", forKey: layoutKey)
    #expect(preferences(defaults).layout == .board)
    let gnome = makeGnome(defaults: defaults)
    gnome.setLayout(.board)
    #expect(defaults.string(forKey: layoutKey) == "kanban", "the same layout is not a change")
    #expect(gnome.isEnabled(.setLayout(.board)) && gnome.isEnabled(.setLayout(.list)))
  }

  @Test func theLayoutCommandsHaveTheirOwnFreeShortcutsInTheViewMenu() {
    let board = AppCommand.setLayout(.board).spec
    let list = AppCommand.setLayout(.list).spec
    #expect(board.menuShortcut == Shortcut("1", .command) && list.menuShortcut == Shortcut("2", .command))
    #expect(board.placement == .view && list.placement == .view)
    #expect(board.surfaces == [.menuBar, .toolbar] && list.surfaces == [.menuBar, .toolbar])
    #expect(board.systemImage == "rectangle.split.3x1" && list.systemImage == "list.bullet")
    #expect(
      AppCommand.setLayout(.board).spec(in: .ja).title == "ボード"
        && AppCommand.setLayout(.list).spec(in: .ja).title == "リスト")
    #expect(AppCommand.setLayout(.list).spec(in: .en).title == "List")
    #expect(L10n(.ja).layoutLabel == "レイアウト")
  }

  // MARK: The panel

  @Test func thePanelListsEveryHiddenStatusInColumnOrderWithItsCount() {
    let gnome = previewGnome(.withEveryStatus)
    let panel = gnome.hiddenPanel
    #expect(panel?.rows.map(\.status) == [.canceled, .duplicate])
    #expect(panel?.rows.map(\.count) == [2, 1])
    #expect(panel?.rows.allSatisfy { !$0.isExpanded && $0.cards.isEmpty } == true)
    gnome.hideColumn(.done)
    #expect(gnome.hiddenPanel?.rows.map(\.status) == [.done, .canceled, .duplicate])
    gnome.showColumn(.canceled)
    gnome.showColumn(.duplicate)
    gnome.showColumn(.done)
    #expect(gnome.hiddenPanel == nil, "nothing hidden, no panel")
  }

  @Test func aHiddenStatusWithNoIssuesStillHasARowAndIsADropTarget() {
    let gnome = previewGnome()  // the seed has no Canceled or Duplicate issue
    #expect(gnome.hiddenPanel?.rows.map(\.count) == [0, 0])
    #expect(gnome.drop([issue(4)], on: .canceled))
    #expect(gnome.hiddenPanel?.rows.map(\.count) == [1, 0], "the dropped issue moved there")
    #expect(gnome.index.card(issue(4))?.status == .canceled)
  }

  @Test func clickingARowListsItsIssuesAndClickingAgainCollapsesItInTransientState() {
    let gnome = previewGnome(.withEveryStatus)
    gnome.setHiddenRowExpanded(.canceled, true)
    let row = gnome.hiddenPanel?.rows.first { $0.status == .canceled }
    #expect(row?.isExpanded == true && row?.cards.map(\.idText) == ["TB-14", "TB-15"])
    #expect(gnome.hiddenPanel?.rows.first { $0.status == .duplicate }?.cards.isEmpty == true)
    gnome.setHiddenRowExpanded(.canceled, true)  // idempotent
    #expect(gnome.expandedHiddenRows == [.canceled])
    gnome.setHiddenRowExpanded(.canceled, false)
    #expect(gnome.expandedHiddenRows.isEmpty && gnome.hiddenPanel?.rows.allSatisfy { $0.cards.isEmpty } == true)
    // expansion is not persisted: a launch starts closed
    gnome.setHiddenRowExpanded(.duplicate, true)
    #expect(makeGnome().expandedHiddenRows.isEmpty)
  }

  @Test func showingAColumnClosesItsRowAndTheIssuesReturnToTheBoard() {
    let gnome = previewGnome(.withEveryStatus)
    gnome.setHiddenRowExpanded(.canceled, true)
    gnome.perform(.showColumn(.canceled))
    #expect(gnome.expandedHiddenRows.isEmpty)
    #expect(gnome.visibleStatuses.contains(.canceled))
    #expect(gnome.index.column(.canceled, matching: gnome.filter).cards.map(\.idText) == ["TB-14", "TB-15"])
  }

  @Test func hidingTouchesNoIssueAndNoCount() {
    var builder = TestBoard()
    builder.add("One", status: .done)
    builder.add("Two", status: .done)
    let gnome = makeGnome()
    deliver(gnome, builder.board)
    let before = gnome.index.column(.done, matching: gnome.filter)
    gnome.hideColumn(.done)
    #expect(gnome.index.column(.done, matching: gnome.filter) == before)
    #expect(gnome.hiddenPanel?.rows.first { $0.status == .done }?.count == before.count)
    #expect(before.count == 2)
  }

  @Test func thePanelCountsWhatTheFiltersLeaveAndHonoursTheStatusFacet() {
    let gnome = previewGnome(.withEveryStatus)
    gnome.setPriorityFilter(.low, selected: true)  // TB-15 is the only Low one among the hidden statuses
    #expect(gnome.hiddenPanel?.rows.map(\.count) == [1, 0])
    gnome.clearFilters()
    gnome.setStatusFilter(.duplicate, selected: true)
    #expect(gnome.hiddenPanel?.rows.map(\.status) == [.duplicate])
    gnome.setStatusFilter(.todo, selected: true)
    gnome.setStatusFilter(.duplicate, selected: false)
    #expect(gnome.hiddenPanel == nil, "the facet leaves no hidden status: no panel")
  }

  @Test func theDoneWindowAndItsFooterApplyToAHiddenDoneRow() {
    let gnome = previewGnome(.withOldCompletions)
    gnome.hideColumn(.done)
    gnome.setHiddenRowExpanded(.done, true)
    let row = gnome.hiddenPanel?.rows.first { $0.status == .done }
    #expect(row?.count == 5, "TB-6, TB-8 and the three old ones")
    #expect(row?.cards.map(\.idText) == ["TB-6", "TB-8"], "the window hides the three completed 8 or more days ago")
    #expect(row?.footer == .hidden(count: 3))
  }

  // MARK: The list

  @Test func theListGroupsFollowColumnOrderVisibleFirstWithHiddenOnesCollapsedAndEmptyOnesOmitted() {
    let gnome = previewGnome(.withEveryStatus)
    let groups = gnome.listGroups
    #expect(groups.map(\.status) == [.backlog, .todo, .inProgress, .inReview, .done, .canceled, .duplicate])
    #expect(groups.map(\.count) == [3, 3, 1, 1, 2, 2, 1])
    #expect(groups.map(\.isCollapsed) == [false, false, false, false, false, true, true])
    #expect(groups.map(\.isHidden) == [false, false, false, false, false, true, true])
    // a status with no issue has no group
    #expect(previewGnome().listGroups.map(\.status) == [.backlog, .todo, .inProgress, .done])
  }

  @Test func hiddenStatusesComeAfterTheVisibleOnesWhateverTheirColumnOrder() {
    let gnome = previewGnome(.withEveryStatus)
    gnome.hideColumn(.todo)
    #expect(gnome.listGroups.map(\.status) == [.backlog, .inProgress, .inReview, .done, .todo, .canceled, .duplicate])
    #expect(gnome.listGroups.first { $0.status == .todo }?.isCollapsed == true)
  }

  @Test func aGroupsDisclosureIsTransientAndFlipsItsDefault() {
    let gnome = previewGnome(.withEveryStatus)
    gnome.setListGroupCollapsed(.todo, true)
    #expect(gnome.isListGroupCollapsed(.todo))
    gnome.setListGroupCollapsed(.canceled, false)
    #expect(!gnome.isListGroupCollapsed(.canceled), "a hidden status's group can be opened")
    gnome.setListGroupCollapsed(.todo, true)  // idempotent
    #expect(gnome.listGroupOverrides == [.todo, .canceled])
    gnome.setListGroupCollapsed(.todo, false)
    #expect(gnome.listGroupOverrides == [.canceled])
    #expect(makeGnome().listGroupOverrides.isEmpty, "a launch starts at the defaults")
  }

  @Test func hidingOrShowingAColumnResetsItsGroupToTheNewDefault() {
    let gnome = previewGnome(.withEveryStatus)
    gnome.setListGroupCollapsed(.todo, true)
    gnome.hideColumn(.todo)
    #expect(gnome.isListGroupCollapsed(.todo), "hidden: collapsed by default")
    gnome.setListGroupCollapsed(.todo, false)
    gnome.showColumn(.todo)
    #expect(!gnome.isListGroupCollapsed(.todo), "shown again: open by default, the old override is gone")
    gnome.hideColumn(.todo)
    gnome.hideColumn(.todo)  // already hidden: keeps what the user did meanwhile
    gnome.setListGroupCollapsed(.todo, false)
    gnome.hideColumn(.todo)
    #expect(!gnome.isListGroupCollapsed(.todo))
  }

  @Test func theListUsesTheSameFiltersAndSearchAsTheBoard() {
    let gnome = previewGnome(.withEveryStatus)
    gnome.setPriorityFilter(.high, selected: true)
    #expect(gnome.listGroups.map(\.status) == [.todo, .inProgress, .inReview])
    #expect(gnome.listGroups.flatMap(\.cards).map(\.idText) == ["TB-7", "TB-5", "TB-13"])
    gnome.clearFilters()
    gnome.query = "スクロール"
    #expect(gnome.listGroups.flatMap(\.cards).map(\.idText) == ["TB-3", "TB-16"])
    gnome.query = ""
    gnome.setStatusFilter(.canceled, selected: true)
    #expect(gnome.listGroups.map(\.status) == [.canceled], "a hidden status can be filtered to")
  }

  @Test func theListsDoneGroupHonoursTheSevenDayWindowAndItsFooter() {
    let gnome = previewGnome(.withOldCompletions)
    let done = gnome.listGroups.first { $0.status == .done }
    #expect(done?.count == 5 && done?.cards.map(\.idText) == ["TB-6", "TB-8"])
    #expect(done?.footer == .hidden(count: 3))
    gnome.showAllCompleted()
    #expect(gnome.listGroups.first { $0.status == .done }?.cards.count == 5)
    #expect(gnome.listGroups.first { $0.status == .done }?.footer == .showingAll)
  }

  @Test func aGroupOfOnlyOldCompletionsStillHasItsHeaderAndFooter() {
    var board = PreviewBoard.seed
    board.cards.removeAll { $0.status == .done }
    board.cards.append(
      CardFacts(number: 10, title: "old", status: .done, completedAt: PreviewBoard.localInstant(11, 5)))
    let gnome = previewGnome(board)
    let done = gnome.listGroups.first { $0.status == .done }
    #expect(done?.count == 1 && done?.cards.isEmpty == true && done?.footer == .hidden(count: 1))
  }
}
