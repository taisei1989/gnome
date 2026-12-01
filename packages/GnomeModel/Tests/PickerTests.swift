// The status and priority palettes: what opens them, the rows (glyph value, name, checkmark, digit), search by name in either
// language, digit picks, the highlight, and that a pick goes through the same intents as every other surface.

import Foundation
import Observation
import Synchronization
import TaskboardCore
import Testing

@testable import GnomeModel

@MainActor
@Suite("Pickers")
struct PickerTests {
  /// Three issues: TB-1 Todo / no priority, TB-2 In Progress / High, TB-3 Todo / Urgent.
  private func board() -> (Gnome, TestBoard) {
    var builder = TestBoard()
    builder.add("One")
    let two = builder.add("Two", status: .inProgress)
    let three = builder.add("Three")
    builder.update(two, .priority(.high))
    builder.update(three, .priority(.urgent))
    let gnome = makeGnome()
    deliver(gnome, builder.board)
    return (gnome, builder)
  }

  // MARK: Opening

  @Test func theCommandsOpenThePaletteForTheSelectionOrTheTarget() {
    let (gnome, _) = board()
    #expect(!gnome.isEnabled(.changeStatus) && !gnome.isEnabled(.changePriority), "nothing selected")
    #expect(gnome.isEnabled(.changeStatus, on: issue(1)), "a context menu names its card")
    gnome.open(issue(2))
    gnome.perform(.changeStatus)
    #expect(gnome.picker?.kind == .status && gnome.picker?.targets == [issue(2)])
    gnome.dismissPicker()
    gnome.perform(.changePriority, on: issue(1))
    #expect(gnome.picker?.kind == .priority && gnome.picker?.targets == [issue(1)])
  }

  @Test func thePaletteOpensOnceAndNeverOverASheetOrTheDeleteConfirmation() {
    let (gnome, _) = board()
    gnome.open(issue(1))
    gnome.perform(.changeStatus)
    #expect(!gnome.isEnabled(.changeStatus) && !gnome.isEnabled(.changePriority), "one palette at a time")
    gnome.perform(.changePriority)
    #expect(gnome.picker?.kind == .status)
    gnome.dismissPicker()
    gnome.presentNewIssue()
    #expect(!gnome.isEnabled(.changeStatus))
    gnome.presentPicker(.status, for: [issue(1)])
    #expect(gnome.picker == nil)
    gnome.dismissSheet()
    gnome.requestDelete(issue(1))
    gnome.presentPicker(.status, for: [issue(1)])
    #expect(gnome.picker == nil)
  }

  @Test func anIssueThatDoesNotExistOpensNothing() {
    let (gnome, _) = board()
    gnome.presentPicker(.status, for: [issue(99)])
    #expect(gnome.picker == nil)
    gnome.presentPicker(.status, for: [issue(99), issue(1)])
    #expect(gnome.picker?.targets == [issue(1)])
  }

  @Test func aSheetOrTheDeleteConfirmationOpeningClosesThePalette() {
    let (gnome, _) = board()
    gnome.presentPicker(.status, for: [issue(1)])
    gnome.presentNewIssue()
    #expect(gnome.picker == nil)
    gnome.dismissSheet()
    gnome.presentPicker(.priority, for: [issue(1)])
    gnome.requestDelete(issue(1))
    #expect(gnome.picker == nil)
  }

  @Test func theRouterKeysAreSAndPAndTheCommandsAreInTheIssueMenuAndTheContextMenu() {
    #expect(AppCommand.command(for: .character("s")) == .changeStatus)
    #expect(AppCommand.command(for: .character("p")) == .changePriority)
    for command in [AppCommand.changeStatus, .changePriority] {
      let spec = command.spec
      #expect(spec.menuShortcut == nil, "a bare key is the router's")
      #expect(spec.placement == .issue && spec.needsIssue)
      #expect(spec.surfaces == [.menuBar, .contextMenu])
    }
    #expect(AppCommand.changeStatus.spec(in: .ja).title == "ステータスを変更…")
    #expect(AppCommand.changeStatus.spec(in: .en).title == "Change status…")
    #expect(AppCommand.changePriority.spec(in: .ja).title == "優先度を変更…")
    #expect(AppCommand.changePriority.spec(in: .en).title == "Change priority…")
  }

  // MARK: Rows

  @Test func theStatusRowsAreTheSevenStatusesInColumnOrderWithDigitsOneToSeven() throws {
    let (gnome, _) = board()
    gnome.presentPicker(.status, for: [issue(1)])
    let facts = try #require(gnome.pickerFacts)
    #expect(facts.rows.map(\.value) == StatusID.allCases.map { PickerValue.status($0) })
    #expect(facts.rows.map(\.digit) == [1, 2, 3, 4, 5, 6, 7])
    #expect(facts.rows.map(\.label) == ["バックログ", "未着手", "進行中", "レビュー中", "完了", "キャンセル", "重複"])
    #expect(facts.placeholder == "ステータスを変更...")
    #expect(facts.search.isEmpty)
  }

  @Test func thePriorityRowsAreNoPriorityThenUrgentToLowWithDigitsZeroToFour() throws {
    let (gnome, _) = board()
    gnome.presentPicker(.priority, for: [issue(1)])
    let facts = try #require(gnome.pickerFacts)
    #expect(
      facts.rows.map(\.value) == [
        .priority(nil), .priority(.urgent), .priority(.high), .priority(.medium), .priority(.low),
      ])
    #expect(facts.rows.map(\.digit) == [0, 1, 2, 3, 4])
    #expect(facts.rows.map(\.label) == ["優先度なし", "緊急", "高", "中", "低"])
    #expect(facts.placeholder == "優先度を変更...")
    #expect(PriorityID.allCases.map(\.shortcutDigit) == [1, 2, 3, 4])
  }

  @Test func theCurrentValueIsCheckedAndTheHighlightStartsOnIt() throws {
    let (gnome, _) = board()
    gnome.presentPicker(.status, for: [issue(2)])
    var facts = try #require(gnome.pickerFacts)
    #expect(facts.rows.filter(\.isCurrent).map(\.value) == [.status(.inProgress)])
    #expect(facts.rows.filter(\.isHighlighted).map(\.value) == [.status(.inProgress)])
    gnome.dismissPicker()
    gnome.presentPicker(.priority, for: [issue(1)])  // no priority: the first row is current
    facts = try #require(gnome.pickerFacts)
    #expect(facts.rows.filter(\.isCurrent).map(\.value) == [.priority(nil)])
    gnome.dismissPicker()
    gnome.presentPicker(.priority, for: [issue(3)])
    facts = try #require(gnome.pickerFacts)
    #expect(facts.rows.filter(\.isCurrent).map(\.value) == [.priority(.urgent)])
    #expect(facts.rows.filter(\.isHighlighted).map(\.value) == [.priority(.urgent)])
  }

  @Test func manyTargetsCheckOnlyAValueEveryTargetHolds() throws {
    let (gnome, _) = board()
    gnome.presentPicker(.status, for: [issue(1), issue(3)])  // both Todo
    #expect(gnome.pickerFacts?.rows.filter(\.isCurrent).map(\.value) == [.status(.todo)])
    gnome.dismissPicker()
    gnome.presentPicker(.status, for: [issue(1), issue(2)])  // Todo and In Progress
    #expect(gnome.pickerFacts?.rows.filter(\.isCurrent).isEmpty == true)
  }

  @Test func eachRowHasAVoiceOverLabelWithItsNameDigitAndCurrentMark() throws {
    let (gnome, _) = board()
    gnome.presentPicker(.status, for: [issue(1)])
    let rows = try #require(gnome.pickerFacts?.rows)
    #expect(rows[1].accessibilityLabel == "未着手, 2、現在の値")
    #expect(rows[0].accessibilityLabel == "バックログ, 1")
    #expect(L10n(.en).pickerRow(label: "Todo", digit: 2, isCurrent: true) == "Todo, 2, current")
  }

  // MARK: Search

  @Test func typingFiltersRowsByNameInEitherLanguage() throws {
    let (gnome, _) = board()
    gnome.presentPicker(.status, for: [issue(1)])
    gnome.setPickerSearch("pro")
    #expect(gnome.pickerFacts?.rows.map(\.value) == [.status(.inProgress)], "English name, case-insensitive")
    gnome.setPickerSearch("進行")
    #expect(
      gnome.pickerFacts?.rows.map(\.value) == [.status(.inProgress)], "the Japanese name, whatever the UI language")
    gnome.setPickerSearch("  DO ")
    #expect(
      gnome.pickerFacts?.rows.map(\.value) == [.status(.todo), .status(.done)], "trimmed; Todo and Done both contain it"
    )
    gnome.setPickerSearch("zzz")
    #expect(gnome.pickerFacts?.rows.isEmpty == true)
    #expect(gnome.pickerFacts?.emptyText == "一致する項目がありません")
    gnome.setPickerSearch("")
    #expect(gnome.pickerFacts?.rows.count == 7)
  }

  @Test func thePrioritySearchFindsNoPriorityByEitherName() {
    let (gnome, _) = board()
    gnome.presentPicker(.priority, for: [issue(1)])
    gnome.setPickerSearch("no pri")
    #expect(gnome.pickerFacts?.rows.map(\.value) == [.priority(nil)])
    gnome.setPickerSearch("なし")
    #expect(gnome.pickerFacts?.rows.map(\.value) == [.priority(nil)])
    gnome.setPickerSearch("緊")
    #expect(gnome.pickerFacts?.rows.map(\.value) == [.priority(.urgent)])
    gnome.setPickerSearch("m")
    #expect(gnome.pickerFacts?.rows.map(\.value) == [.priority(.medium)])
  }

  @Test func searchingMovesTheHighlightToTheFirstMatchAndKeepsTheDigits() {
    let (gnome, _) = board()
    gnome.presentPicker(.status, for: [issue(2)])  // highlight on In Progress
    gnome.setPickerSearch("do")
    #expect(gnome.pickerFacts?.rows.filter(\.isHighlighted).map(\.value) == [.status(.todo)])
    #expect(gnome.pickerFacts?.rows.map(\.digit) == [2, 5], "a row keeps its own digit however few rows are shown")
  }

  // MARK: Keys: digits, arrows, return, escape

  @Test func aDigitPicksThatRowAtOnceAndClosesThePalette() {
    let (gnome, _) = board()
    gnome.presentPicker(.status, for: [issue(2)])
    #expect(gnome.pickByDigit(8) == false, "no row has it")
    #expect(gnome.picker != nil)
    #expect(gnome.pickByDigit(0) == false, "statuses start at 1")
    #expect(gnome.pickByDigit(5))
    #expect(gnome.picker == nil)
  }

  @Test func aDigitIsTheRowsOwnWhateverTheSearchSays() {
    let (gnome, _) = board()
    gnome.presentPicker(.priority, for: [issue(1)])
    gnome.setPickerSearch("zzz")
    #expect(gnome.pickerFacts?.rows.isEmpty == true)
    #expect(gnome.pickByDigit(2))
    #expect(gnome.picker == nil)
  }

  @Test func theArrowsMoveTheHighlightAndStopAtTheEnds() throws {
    let (gnome, _) = board()
    gnome.presentPicker(.status, for: [issue(1)])  // Todo is current: index 1
    func highlighted() -> PickerValue? { gnome.pickerFacts?.rows.first(where: \.isHighlighted)?.value }
    #expect(highlighted() == .status(.todo))
    gnome.movePickerHighlight(by: 1)
    #expect(highlighted() == .status(.inProgress))
    gnome.movePickerHighlight(by: -1)
    gnome.movePickerHighlight(by: -1)
    #expect(highlighted() == .status(.backlog))
    gnome.movePickerHighlight(by: -1)
    #expect(highlighted() == .status(.backlog), "up from the first row stays")
    for _ in 0..<20 { gnome.movePickerHighlight(by: 1) }
    #expect(highlighted() == .status(.duplicate), "down from the last row stays")
    // exactly one row is highlighted at any time
    #expect(try #require(gnome.pickerFacts).rows.filter(\.isHighlighted).count == 1)
  }

  @Test func returnPicksTheHighlightedRowOfWhatTheSearchLeaves() {
    let (gnome, _) = board()
    gnome.presentPicker(.status, for: [issue(1)])
    gnome.setPickerSearch("done")
    gnome.pickHighlighted()
    #expect(gnome.picker == nil)
    // nothing matches: Return picks nothing and the palette stays
    gnome.presentPicker(.status, for: [issue(2)])
    gnome.setPickerSearch("zzz")
    gnome.pickHighlighted()
    #expect(gnome.picker != nil)
  }

  @Test func theHighlightFollowsTheFilteredRowsWhenArrowedThroughThem() {
    let (gnome, _) = board()
    gnome.presentPicker(.status, for: [issue(1)])
    gnome.setPickerSearch("do")  // Todo, Done
    gnome.movePickerHighlight(by: 1)
    #expect(gnome.pickerFacts?.rows.filter(\.isHighlighted).map(\.value) == [.status(.done)])
    gnome.movePickerHighlight(by: 1)
    #expect(gnome.pickerFacts?.rows.filter(\.isHighlighted).map(\.value) == [.status(.done)])
  }

  @Test func escapeClosesThePaletteBeforeTheInspector() {
    let (gnome, _) = board()
    gnome.open(issue(1))
    gnome.perform(.changeStatus)
    #expect(gnome.isEnabled(.closeInspector))
    gnome.perform(.closeInspector)
    #expect(gnome.picker == nil && gnome.selection == issue(1), "the palette layer goes first")
    gnome.perform(.closeInspector)
    #expect(gnome.selection == nil)
  }

  @Test func searchHighlightAndMovesAreIdempotentNoOpsWhenClosed() {
    let (gnome, _) = board()
    gnome.setPickerSearch("x")
    gnome.movePickerHighlight(by: 1)
    gnome.pickHighlighted()
    gnome.pick(.status(.done))
    #expect(!gnome.pickByDigit(1))
    gnome.dismissPicker()
    #expect(gnome.picker == nil && gnome.pickerFacts == nil)
    #expect(gnome.index.card(issue(1))?.status == .todo)
    gnome.presentPicker(.status, for: [issue(1)])
    let fired = Mutex(false)
    withObservationTracking {
      _ = gnome.picker
    } onChange: {
      fired.withLock { $0 = true }
    }
    gnome.setPickerSearch("")  // unchanged
    #expect(!fired.withLock { $0 })
  }

  // MARK: Picking

  @Test func aStatusPickGoesThroughSetStatusAndAPriorityPickThroughSetPriority() {
    let gnome = previewGnome()
    gnome.presentPicker(.status, for: [issue(4)])  // TB-4 is Todo
    gnome.pick(.priority(.low))  // the wrong kind: ignored
    #expect(gnome.picker != nil && gnome.index.card(issue(4))?.priority == nil)
    gnome.pick(.status(.inProgress))
    #expect(gnome.picker == nil)
    #expect(gnome.index.card(issue(4))?.status == .inProgress)

    gnome.presentPicker(.priority, for: [issue(4)])
    gnome.pick(.priority(.low))
    #expect(gnome.picker == nil && gnome.index.card(issue(4))?.priority == .low)
    gnome.presentPicker(.priority, for: [issue(4)])
    gnome.pick(.priority(nil))
    #expect(gnome.index.card(issue(4))?.priority == nil)
  }

  @Test func aPickAppliesToEveryTarget() {
    let gnome = previewGnome()
    gnome.presentPicker(.priority, for: [issue(1), issue(2)])
    #expect(gnome.pickByDigit(1))
    #expect(gnome.index.card(issue(1))?.priority == .urgent && gnome.index.card(issue(2))?.priority == .urgent)
  }

  @Test func thePaletteClosesWhenItsLastTargetIsDeletedAndKeepsTheRest() {
    let (gnome, initial) = board()
    var builder = initial
    gnome.presentPicker(.status, for: [issue(1), issue(2)])
    builder.apply(.deleteTask(tbid(1).raw))
    deliver(gnome, builder.board)
    #expect(gnome.picker?.targets == [issue(2)])
    builder.apply(.deleteTask(tbid(2).raw))
    deliver(gnome, builder.board)
    #expect(gnome.picker == nil)
  }
}
