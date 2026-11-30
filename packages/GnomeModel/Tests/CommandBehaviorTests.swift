// The command table in action: enabled-ness, Esc layering, targets, and the sheet rules.

import JSCompat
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

  @Test func clearTagFilterIsEnabledOnlyWhileFiltered() {
    var builder = TestBoard()
    builder.add("One", tags: ["bug"])
    let gnome = makeGnome()
    deliver(gnome, builder.board)
    #expect(!gnome.isEnabled(.clearTagFilter))
    gnome.selectSidebar(gnome.index.sidebarTags[0].item)
    #expect(gnome.isEnabled(.clearTagFilter))
    #expect(gnome.sidebarSelection == gnome.index.sidebarTags[0].item)
    gnome.perform(.clearTagFilter)
    #expect(gnome.tagFilter == nil)
    #expect(gnome.sidebarSelection == .issues)
  }

  @Test func theRunVerbNeedsServicesAndAnIssue() {
    let (gnome, _) = gnomeWithBoard()
    gnome.perform(.runWithAgent, on: issue(1))  // no services: nothing opens
    #expect(gnome.sheet == nil)
  }

  struct SheetMissing: Error {}
}
