import Testing

@testable import GnomeModel

@MainActor
@Suite("The command table")
struct CommandTableTests {
  @Test func everyMenuShortcutCarriesCommandOrControl() {
    for command in AppCommand.all {
      guard let shortcut = command.spec.menuShortcut else { continue }
      #expect(!shortcut.modifiers.isDisjoint(with: [.command, .control]), "\(command)")
    }
  }

  @Test func shortcutsAndRouterKeysHaveExactlyOneOwner() {
    let shortcuts = AppCommand.all.compactMap(\.spec.menuShortcut)
    #expect(Set(shortcuts).count == shortcuts.count)
    let routerKeys = AppCommand.all.compactMap(\.spec.routerKey)
    #expect(Set(routerKeys).count == routerKeys.count)
  }

  @Test func surfacesAreDerivedFromTheTable() {
    #expect(AppCommand.menuItems(in: .file) == [.newIssue])
    #expect(AppCommand.menuItems(in: .issueStatus) == StatusID.allCases.map { AppCommand.setStatus($0) })
    #expect(AppCommand.command(for: .character("c")) == .newIssue)
    #expect(AppCommand.command(for: .escape) == .closeInspector)
    let adds = StatusID.allCases.map { AppCommand.addIssue(in: $0) }
    let hides = StatusID.allCases.map { AppCommand.hideColumn($0) }
    #expect(AppCommand.items(on: .columnHeader) == adds + hides)
    #expect(AppCommand.items(on: .hiddenPanel) == StatusID.allCases.map { AppCommand.showColumn($0) })
    #expect(AppCommand.items(on: .columnFooter) == [.showAllCompleted, .showRecentCompleted])
  }

  @Test func everyCommandIsInTheTableOnceAndTitledInBothLanguages() {
    #expect(Set(AppCommand.all).count == AppCommand.all.count)
    for command in AppCommand.all {
      for language in AppLanguage.allCases {
        #expect(!command.spec(in: language).title.isEmpty, "\(command) \(language)")
      }
    }
  }

  @Test func theViewMenuHoldsTheLayoutsThenAutomationsAndTheIssueMenuItsRows() {
    #expect(AppCommand.menuItems(in: .view) == [.setLayout(.board), .setLayout(.list), .showAutomations])
    #expect(AppCommand.menuItems(in: .issue) == [.changeStatus, .changePriority, .runWithAgent, .deleteIssue])
    #expect(AppCommand.menuItems(in: .issuePriority).count == 5)
    // the filter bar's commands: one per facet, then the whole clear
    #expect(
      AppCommand.items(on: .filterBar) == FilterFacet.allCases.map { AppCommand.clearFilter($0) } + [.clearFilters])
  }

  @Test func menuTitlesAreLocalizedPerLanguage() {
    #expect(AppCommand.newIssue.spec(in: .ja).title == L10n(.ja).newIssue)
    #expect(AppCommand.newIssue.spec(in: .en).title == L10n(.en).newIssue)
    #expect(AppCommand.addIssue(in: .todo).spec(in: .ja).title == "未着手にイシューを追加")
    #expect(AppCommand.addIssue(in: .todo).spec(in: .en).title == "Add issue to Todo")
    #expect(AppCommand.deleteIssue.spec.isDestructive)
  }

  @Test func theScaffoldWindowStartsEmptyAndDisablesIssueCommands() {
    let gnome = Gnome.placeholder()
    #expect(gnome.index.total == 0)
    #expect(gnome.inspector == nil)
    #expect(gnome.isEnabled(.newIssue))
    #expect(gnome.isEnabled(.focusSearch))
    #expect(!gnome.isEnabled(.deleteIssue))
    #expect(!gnome.isEnabled(.setStatus(.done)))
    #expect(!gnome.isEnabled(.closeInspector))
  }

  @Test func performingFocusSearchBumpsTheRequestToken() {
    let gnome = Gnome.placeholder()
    let before = gnome.searchFocusRequest
    gnome.perform(.focusSearch)
    #expect(gnome.searchFocusRequest == before + 1)
  }

  @Test func newIssueOpensOneSheetAtATime() {
    let gnome = Gnome.placeholder()
    gnome.perform(.addIssue(in: .inProgress))
    #expect(gnome.sheet != nil)
    #expect(!gnome.isEnabled(.newIssue))
    gnome.dismissSheet()
    #expect(gnome.sheet == nil)
  }
}
