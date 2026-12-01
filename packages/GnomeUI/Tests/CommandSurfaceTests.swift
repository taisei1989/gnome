import GnomeDesign
import GnomeModel
import SwiftUI
import Testing

@testable import GnomeUI

@MainActor
@Suite("GnomeUI command surfaces")
struct CommandSurfaceTests {
  @Test func tableShortcutsBecomeSwiftUIShortcuts() {
    for command in AppCommand.all {
      guard let shortcut = command.spec.menuShortcut else { continue }
      #expect(!shortcut.modifiers.eventModifiers.isEmpty, "\(command)")
    }
  }

  @Test func theShortcutMappingKeepsKeyAndModifiers() {
    let table = Shortcut("n", [.command, .shift])
    let mapped = KeyboardShortcut(table)
    #expect(mapped.key == KeyEquivalent("n"))
    #expect(mapped.modifiers == [.command, .shift])
    let control = KeyboardShortcut(Shortcut("s", [.control, .option]))
    #expect(control.modifiers == [.control, .option])
  }

  @Test func everyStatusAndPriorityHasItsOwnGlyph() {
    let statuses = StatusID.allCases.map(\.glyph)
    #expect(Set(statuses).count == StatusID.allCases.count, "seven statuses, seven glyphs")
    #expect(
      statuses == [
        .statusBacklog, .statusTodo, .statusInProgress, .statusInReview, .statusDone, .statusCanceled, .statusDuplicate,
      ])
    let priorities = ([nil] + PriorityID.allCases.map { Optional($0) }).map { PriorityID.glyph(of: $0) }
    #expect(Set(priorities).count == 5, "no priority and four priorities, five glyphs")
    #expect(priorities == [.priorityNone, .priorityUrgent, .priorityHigh, .priorityMedium, .priorityLow])
  }

  @Test func noMenuShortcutIsBareOrCommandDelete() {
    for command in AppCommand.all {
      guard let shortcut = command.spec.menuShortcut else { continue }
      #expect(
        shortcut.modifiers.contains(.command) || shortcut.modifiers.contains(.control), "\(command): bare menu key")
      #expect(
        !(shortcut.key == "\u{8}" || shortcut.key == "\u{7f}"), "\(command): command-delete means delete-to-line-start")
    }
  }

  @Test func theMenuBarIsDerivedFromTheTable() {
    let bar = MenuBarRows()
    #expect(bar.app == [.checkForUpdates])
    #expect(bar.file == [.newIssue])
    #expect(bar.edit == [.focusSearch])
    #expect(bar.issue == IssueMenuRows(surface: .menuBar))
    // every command with a menu placement is drawn by exactly one menu group
    let drawn = bar.app + bar.file + bar.edit + bar.view + bar.issue.all
    for command in AppCommand.all where command.spec.placement != nil {
      #expect(drawn.filter { $0 == command }.count == 1, "\(command)")
    }
    // and nothing is drawn that the table does not place
    for command in drawn { #expect(command.spec.placement != nil, "\(command)") }
  }

  @Test func theIssueMenuHasStatusAndPrioritySubmenusActionsAndTheDestructiveRowsLast() {
    let rows = IssueMenuRows(surface: .menuBar)
    #expect(rows.statuses == StatusID.allCases.map { AppCommand.setStatus($0) })
    #expect(rows.priorities == ([nil] + PriorityID.allCases.map { Optional($0) }).map { AppCommand.setPriority($0) })
    #expect(rows.actions == [.changeStatus, .changePriority, .runWithAgent])
    #expect(rows.destructive == [.deleteIssue])
    #expect(rows.all == rows.statuses + rows.priorities + rows.actions + rows.destructive)
  }

  @Test func theCardContextMenuReExposesExistingActionsOnly() {
    let rows = IssueMenuRows(surface: .contextMenu)
    #expect(Set(rows.all) == Set(AppCommand.items(on: .contextMenu)))
    // the same verbs as the Issue menu: a context menu adds no capability
    #expect(Set(rows.all) == Set(IssueMenuRows(surface: .menuBar).all))
    #expect(rows.destructive == [.deleteIssue])
  }

  @Test func toolbarAndColumnSurfacesComeFromTheTable() {
    #expect(AppCommand.items(on: .toolbar).contains(.newIssue))
    // the layout switch is the table's two View commands
    #expect(AppCommand.items(on: .toolbar).contains(.setLayout(.board)))
    #expect(AppCommand.items(on: .toolbar).contains(.setLayout(.list)))
    #expect(AppCommand.menuItems(in: .view).contains(.setLayout(.list)))
    // the "+" and the hide button of each header, and the show button of a hidden column's row
    let adds = StatusID.allCases.map { AppCommand.addIssue(in: $0) }
    let hides = StatusID.allCases.map { AppCommand.hideColumn($0) }
    #expect(AppCommand.items(on: .columnHeader) == adds + hides)
    #expect(AppCommand.items(on: .hiddenPanel) == StatusID.allCases.map { AppCommand.showColumn($0) })
    #expect(AppCommand.items(on: .columnFooter) == [.showAllCompleted, .showRecentCompleted])
    #expect(AppCommand.items(on: .filterBar).last == .clearFilters)
    #expect(AppCommand.items(on: .inspector).contains(.closeInspector))
    // the status picker of the inspector is the setStatus rows of the table
    #expect(
      AppCommand.items(on: .inspector).filter { if case .setStatus = $0 { true } else { false } }.count
        == StatusID.allCases.count)
  }

  @Test func commandsActOnTheTargetAndOnlyWhenEnabled() {
    let gnome = Fixture.gnome()
    #expect(!gnome.isEnabled(.deleteIssue), "nothing selected")
    #expect(!gnome.isEnabled(.closeInspector))
    gnome.perform(.setStatus(.done), on: Fixture.issue(1))
    #expect(
      gnome.index.card(Fixture.issue(1))?.status == .done, "a context-menu row acts on its card, not the selection")
    gnome.open(Fixture.issue(2))
    #expect(gnome.isEnabled(.deleteIssue))
    gnome.perform(.deleteIssue)
    #expect(gnome.deleteRequest == Fixture.issue(2), "Delete… only requests the one confirmation dialog")
    gnome.cancelDelete()
    #expect(gnome.deleteRequest == nil)
    gnome.perform(.newIssue)
    #expect(gnome.sheet != nil)
    #expect(!gnome.isEnabled(.newIssue), "a sheet is up")
  }

  @Test func theUpdateCommandsAreTheTablesAndTheirButtonsFollowEnabledness() {
    // the Gnome menu item and the Settings / sheet buttons are the same two table rows
    #expect(AppCommand.items(on: .update) == [.checkForUpdates, .installUpdate])
    #expect(AppCommand.checkForUpdates.spec.placement == .app)
    var board = PreviewBoard.seed
    board.update = .available(UpdateOfferFacts(version: "1.0.1", notes: "n", published: nil))
    let offered = Gnome.preview(board)
    #expect(offered.isEnabled(.installUpdate) && offered.isEnabled(.checkForUpdates))
    board.updateBlockedReason = L10n(.ja).updateBlockedDebug
    #expect(!Gnome.preview(board).isEnabled(.installUpdate), "an offer that cannot install here disables the button")
    board.update = .checking
    #expect(!Gnome.preview(board).isEnabled(.checkForUpdates), "a check is out")
  }

  @Test func theRouterKeysComeFromTheTable() {
    #expect(AppCommand.command(for: .character("c")) == .newIssue)
    #expect(AppCommand.command(for: .character("/")) == .focusSearch)
    #expect(AppCommand.command(for: .character("s")) == .changeStatus)
    #expect(AppCommand.command(for: .character("p")) == .changePriority)
    #expect(AppCommand.command(for: .escape) == .closeInspector)
    #expect(AppCommand.command(for: .character("x")) == nil)
  }
}
