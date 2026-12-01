// The command table in action: enabled-ness, Esc layering, targets, and the sheet rules.

import JSCompat
import Observation
import Synchronization
import TaskboardCore
import Testing

@testable import GnomeModel

@MainActor
@Suite("Commands and Esc")
struct CommandBehaviorTests {
  private func gnomeWithBoard() -> (Gnome, TestBoard) {
    var builder = TestBoard()
    builder.add("One")
    builder.add("Two", status: .done)
    let gnome = makeGnome()
    deliver(gnome, builder.board)
    return (gnome, builder)
  }

  @Test func escapeClosesTheTopLayerFirst() {
    let (gnome, _) = gnomeWithBoard()
    gnome.open(issue(1))
    gnome.presentNewIssue()
    gnome.requestDelete(issue(1))
    #expect(AppCommand.command(for: .escape) == .closeInspector)
    #expect(gnome.isEnabled(.closeInspector))

    // 1: the sheet (the reference closes the overlay first)
    gnome.perform(.closeInspector)
    #expect(gnome.sheet == nil && gnome.deleteRequest == issue(1) && gnome.selection == issue(1))
    // 2: the delete confirmation
    gnome.perform(.closeInspector)
    #expect(gnome.deleteRequest == nil && gnome.selection == issue(1))
    // 3: the inspector
    gnome.perform(.closeInspector)
    #expect(gnome.selection == nil && gnome.inspector == nil)
    // nothing left: Esc is not consumed
    #expect(!gnome.isEnabled(.closeInspector))
    gnome.perform(.closeInspector)
    #expect(gnome.selection == nil)
  }

  @Test func escapeLeavesTheFiltersAlone() {
    let (gnome, _) = gnomeWithBoard()
    gnome.query = "one"
    gnome.open(issue(1))
    gnome.perform(.closeInspector)
    #expect(gnome.query == "one")
  }

  @Test func issueCommandsActOnAnExplicitTargetOrTheSelection() {
    let (gnome, _) = gnomeWithBoard()
    #expect(!gnome.isEnabled(.deleteIssue))  // nothing selected, no target
    #expect(gnome.isEnabled(.deleteIssue, on: issue(1)))  // a card's context menu
    #expect(!gnome.isEnabled(.deleteIssue, on: issue(9)))  // an id that does not resolve
    gnome.open(issue(2))
    #expect(gnome.isEnabled(.deleteIssue))
    gnome.perform(.deleteIssue)
    #expect(gnome.deleteRequest == issue(2))
    gnome.perform(.deleteIssue, on: issue(1))
    #expect(gnome.deleteRequest == issue(1))
  }

  @Test func theStatusCommandsAreDisabledForTheCurrentStatus() {
    let (gnome, _) = gnomeWithBoard()
    #expect(!gnome.isEnabled(.setStatus(.todo), on: issue(1)))
    #expect(gnome.isEnabled(.setStatus(.done), on: issue(1)))
    #expect(!gnome.isEnabled(.setStatus(.done), on: issue(2)))
  }

  @Test func theNewIssueSheetTakesTheColumnStatusAndOnlyOneSheetOpens() throws {
    let (gnome, _) = gnomeWithBoard()
    gnome.perform(.addIssue(in: .inProgress))
    guard case .newIssue(let state)? = gnome.sheet else { throw SheetMissing() }
    #expect(state.status == .inProgress)
    let first = gnome.sheet?.id
    gnome.perform(.newIssue)  // disabled while a sheet is up
    #expect(gnome.sheet?.id == first)
    #expect(!gnome.isEnabled(.runWithAgent, on: issue(1)))
    gnome.dismissSheet()
    gnome.perform(.newIssue)
    guard case .newIssue(let again)? = gnome.sheet else { throw SheetMissing() }
    #expect(again.status == .todo)
  }

  @Test func theClearFilterCommandsAreEnabledOnlyWhileTheirFacetIsActive() {
    var builder = TestBoard()
    builder.add("One", tags: ["bug"])
    let gnome = makeGnome()
    deliver(gnome, builder.board)
    #expect(!gnome.isEnabled(.clearFilters))
    for facet in FilterFacet.allCases { #expect(!gnome.isEnabled(.clearFilter(facet)), "\(facet)") }
    gnome.setLabelFilter(gnome.index.labelOptions[0].key, selected: true)
    #expect(gnome.isEnabled(.clearFilters))
    #expect(gnome.isEnabled(.clearFilter(.label)) && !gnome.isEnabled(.clearFilter(.status)))
    gnome.perform(.clearFilter(.status))  // disabled: a no-op
    #expect(gnome.filterSelection.isActive(.label))
    gnome.perform(.clearFilter(.label))
    #expect(!gnome.filterSelection.isActive && !gnome.isEnabled(.clearFilters))
  }

  @Test func theRunVerbNeedsServicesAndAnIssue() {
    let (gnome, _) = gnomeWithBoard()
    gnome.perform(.runWithAgent, on: issue(1))  // no services: nothing opens
    #expect(gnome.sheet == nil)
  }

  // MARK: What a surface observes

  /// True when reading `read` and then running `change` notifies the observer.
  private func observes(_ gnome: Gnome, read: @escaping @MainActor () -> Void, change: () -> Void) -> Bool {
    let fired = Mutex(false)
    withObservationTracking {
      read()
    } onChange: {
      fired.withLock { $0 = true }
    }
    change()
    return fired.withLock { $0 }
  }

  @Test func theCommandsThatDoNotActOnAnIssueDoNotObserveTheSelection() {
    let (gnome, _) = gnomeWithBoard()
    gnome.open(issue(1))
    // The toolbar's and the columns' "new issue" buttons re-run when something they read changes: a card switch must
    // not be one of those things.
    for command in [
      AppCommand.newIssue, .addIssue(in: .done), .focusSearch, .clearFilters, .hideColumn(.done), .showColumn(.done),
      .setLayout(.list),
    ] {
      let fired = observes(gnome, read: { _ = gnome.isEnabled(command) }, change: { gnome.open(issue(2)) })
      #expect(!fired, "\(command) must not depend on the selection")
      gnome.open(issue(1))
    }
    // the ones that act on the selected issue do
    for command in [
      AppCommand.setStatus(.done), .setPriority(.high), .changeStatus, .changePriority, .runWithAgent, .deleteIssue,
      .closeInspector,
    ] {
      let fired = observes(gnome, read: { _ = gnome.isEnabled(command) }, change: { gnome.open(issue(2)) })
      #expect(fired, "\(command) acts on the selected issue")
      gnome.open(issue(1))
    }
    // and an explicit target never reads the selection
    let targeted = observes(
      gnome, read: { _ = gnome.isEnabled(.deleteIssue, on: issue(1)) }, change: { gnome.open(issue(2)) })
    #expect(!targeted)
  }

  @Test func theInspectorIsOpenExactlyWhenTheSelectionResolves() {
    let (gnome, _) = gnomeWithBoard()
    #expect(!gnome.isInspectorOpen && gnome.inspector == nil)
    gnome.open(issue(1))
    #expect(gnome.isInspectorOpen && gnome.inspector != nil)
    gnome.open(issue(2))
    #expect(gnome.isInspectorOpen && gnome.inspector != nil)
    gnome.open(issue(99))  // not on the board (yet)
    #expect(!gnome.isInspectorOpen && gnome.inspector == nil)
    gnome.closeInspector()
    #expect(!gnome.isInspectorOpen)

    // the fixture model answers the same way
    let fixture = Gnome.preview()
    #expect(!fixture.isInspectorOpen)
    fixture.open(issue(1))
    #expect(fixture.isInspectorOpen && fixture.inspector != nil)
    fixture.open(issue(999))
    #expect(!fixture.isInspectorOpen && fixture.inspector == nil)
  }

  struct SheetMissing: Error {}
}
