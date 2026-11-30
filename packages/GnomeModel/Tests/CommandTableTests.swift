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
    #expect(AppCommand.items(on: .columnHeader) == StatusID.allCases.map { AppCommand.addIssue(in: $0) })
  }

  @Test func menuTitlesAreTheVerbatimStrings() {
    #expect(AppCommand.newIssue.spec.title == L10n.newIssue)
    #expect(AppCommand.addIssue(in: .todo).spec.title == "Todoにissueを追加")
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
