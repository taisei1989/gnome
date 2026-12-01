// THE command table (ADR 0002 synthesis graft 1): the product's verb list as data.
//
// A closed `AppCommand` enum + one exhaustive `spec` (title, system image, menu shortcut, bare router key, menu
// placement, surfaces) + one `Gnome.isEnabled(_:on:)` and one `Gnome.perform(_:on:)`. GnomeUI DERIVES from it, it
// never re-lists: the menu bar (`GnomeCommands`), context menus, toolbar items, column "+" buttons and keyboard
// shortcuts are all built by iterating `AppCommand.all` (Commands.swift: `CommandButton`). Adding a verb means adding
// a case here; the compiler then forces a `spec`, an `isEnabled` and a `perform` branch, and the surfaces follow.
// `Gnome`'s intent methods (`setStatus`, `presentRun`, ...) stay the implementations behind `perform`.
//
// Targets: a command that acts on an issue (`setStatus`, `setPriority`, `changeStatus`, `runWithAgent`, `deleteIssue`)
// takes an explicit target (a card's context menu) or, with none, the SELECTED issue (menu bar, inspector footer).
//
// Keys have exactly one owner (docs/adr/0002-ui-map.md section 4): a `menuShortcut` is a menu key equivalent and
// needs a command or control modifier (a bare menu shortcut would steal typing; rule A8); a `routerKey` is a bare key
// handled by GnomeUI's KeyboardRouter only while no text view has focus.
//
// MARK: Usage
//
//   // GnomeUI (derived, never hand-listed)
//   ForEach(AppCommand.menuItems(in: .file)) { CommandButton(command: $0) }
//   CommandButton(command: .setStatus(.done), target: card.id)              // context menu row
//   CommandButton(command: .hideColumn(.canceled)).labelStyle(.iconOnly)    // a column header's eye.slash
//   // the one implementation
//   gnome.perform(.setStatus(.done), on: card.id)
//   // tests
//   #expect(gnome.isEnabled(.deleteIssue, on: nil) == false)                // nothing selected

nonisolated public enum AppCommand: Hashable, Sendable {
  /// File > New issue (Cmd N), toolbar button, bare `c`: opens the sheet with the default status (Todo).
  case newIssue
  /// A column's "+": the same sheet with that column's status.
  case addIssue(in: StatusID)
  /// A column header's eye.slash: the column leaves the board for the "Hidden columns" panel (and the list's group collapses).
  /// Persisted (`Preferences.hiddenColumns`).
  case hideColumn(StatusID)
  /// A hidden column's row in the panel: the column comes back.
  case showColumn(StatusID)
  /// The Done column footer's "すべて表示": lists every completed issue, not only the last 7 days'.
  case showAllCompleted
  /// The same footer when everything is shown: back to the last 7 days.
  case showRecentCompleted
  /// Edit > Search issues (Cmd F), bare `/`.
  case focusSearch
  /// The inspector's x, Esc (router, or `.onExitCommand` inside the inspector), a click on the blank board. Esc is layered:
  /// an open sheet, then the delete confirmation, then the inspector (`Gnome.dismissTopLayer`).
  case closeInspector
  /// Issue > Status, card context menu, the inspector's status picker, drag, VoiceOver actions.
  case setStatus(StatusID)
  /// Issue > エージェントに任せる…, card context menu, card button (Backlog and Todo), inspector footer.
  case runWithAgent
  /// Issue > Delete…, card context menu, inspector footer: only REQUESTS the (one) confirmation dialog.
  case deleteIssue
  /// View > Board / List (Cmd 1, Cmd 2) and the toolbar's segmented control. Persisted (`Preferences.layout`).
  case setLayout(BoardLayout)
  /// Issue menu, card context menu, bare `s`: opens the status palette for the issue.
  case changeStatus
  /// Issue menu, card context menu, bare `p`: opens the priority palette for the issue.
  case changePriority
  /// Issue > 優先度, card context menu, the inspector's priority row, the palette rows: sets (nil clears) the priority.
  case setPriority(PriorityID?)
  /// A filter chip's x: clears that facet.
  case clearFilter(FilterFacet)
  /// The filter bar's trailing "クリア": clears every facet.
  case clearFilters
  /// Gnome > アップデートを確認…, and Settings > 一般 > アップデート (ADR 0003). A no-op while a check or an install runs.
  case checkForUpdates
  /// 「アップデートして再起動」: the Settings button and the release-notes sheet. Enabled only for an `.available` offer on a
  /// bundle that can install it; the sidebar row only opens the sheet that holds this button.
  case installUpdate
  /// View > 定期実行 (Cmd Option A): opens Settings on the 定期実行 tab.
  case showAutomations
}

nonisolated public struct Shortcut: Hashable, Sendable {
  public struct Modifiers: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let command = Modifiers(rawValue: 1 << 0)
    public static let control = Modifiers(rawValue: 1 << 1)
    public static let option = Modifiers(rawValue: 1 << 2)
    public static let shift = Modifiers(rawValue: 1 << 3)
  }

  public let key: Character
  public let modifiers: Modifiers
  public init(_ key: Character, _ modifiers: Modifiers) {
    self.key = key
    self.modifiers = modifiers
  }
}

/// A key the window-scoped KeyboardRouter handles while NO text view is first responder.
nonisolated public enum RouterKey: Hashable, Sendable {
  case character(Character)
  case escape
}

nonisolated public struct CommandSpec: Sendable {
  /// Where in the menu bar the command appears; nil = not in the menu bar.
  public enum Placement: Hashable, Sendable {
    case file, edit
    /// The Issue menu itself.
    case issue
    /// The "ステータス" submenu of the Issue menu.
    case issueStatus
    /// The "優先度" submenu of the Issue menu.
    case issuePriority
    /// The application menu (Gnome), after "About".
    case app
    /// The View menu, after the sidebar items.
    case view
  }

  public struct Surfaces: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let menuBar = Surfaces(rawValue: 1 << 0)
    public static let contextMenu = Surfaces(rawValue: 1 << 1)
    public static let toolbar = Surfaces(rawValue: 1 << 2)
    /// A column's header (and a list group's): its "+" and its hide button.
    public static let columnHeader = Surfaces(rawValue: 1 << 3)
    public static let inspector = Surfaces(rawValue: 1 << 4)
    /// The Settings pane and the update sheet: buttons, not menu rows.
    public static let update = Surfaces(rawValue: 1 << 5)
    /// The row at the end of a column body (the Done column's hidden count).
    public static let columnFooter = Surfaces(rawValue: 1 << 6)
    /// A row of the "Hidden columns" panel: its "show" button.
    public static let hiddenPanel = Surfaces(rawValue: 1 << 7)
    /// The active-filter bar: a chip's x and the trailing clear.
    public static let filterBar = Surfaces(rawValue: 1 << 8)
  }

  /// From `L10n`, verbatim.
  public let title: String
  /// An SF Symbol name for surfaces that show one; nil = none.
  public let systemImage: String?
  /// Menu key equivalent: ALWAYS carries command or control (rule A8, asserted by a test).
  public let menuShortcut: Shortcut?
  /// A bare key owned by the KeyboardRouter (rule A8).
  public let routerKey: RouterKey?
  public let placement: Placement?
  public let surfaces: Surfaces
  public let isDestructive: Bool
  /// True: acts on an issue (an explicit target, else the selection).
  public let needsIssue: Bool

  init(
    title: String, systemImage: String? = nil, menuShortcut: Shortcut? = nil, routerKey: RouterKey? = nil,
    placement: Placement? = nil, surfaces: Surfaces = [], isDestructive: Bool = false, needsIssue: Bool = false
  ) {
    self.title = title
    self.systemImage = systemImage
    self.menuShortcut = menuShortcut
    self.routerKey = routerKey
    self.placement = placement
    self.surfaces = surfaces
    self.isDestructive = isDestructive
    self.needsIssue = needsIssue
  }
}

extension AppCommand {
  /// THE table, localized for `language`. Exhaustive: a new case does not compile until it has a row.
  public func spec(in language: AppLanguage) -> CommandSpec {
    let l10n = L10n(language)
    return switch self {
    case .newIssue:
      CommandSpec(
        title: l10n.newIssue, systemImage: "plus", menuShortcut: Shortcut("n", .command), routerKey: .character("c"),
        placement: .file, surfaces: [.menuBar, .toolbar])
    case .addIssue(let status):
      CommandSpec(title: l10n.addToColumn(status), systemImage: "plus", surfaces: .columnHeader)
    case .hideColumn(let status):
      CommandSpec(title: l10n.hideColumn(status), systemImage: "eye.slash", surfaces: .columnHeader)
    case .showColumn(let status):
      CommandSpec(title: l10n.showColumn(status), systemImage: "eye", surfaces: .hiddenPanel)
    case .showAllCompleted:
      CommandSpec(title: l10n.showAllCompleted, surfaces: .columnFooter)
    case .showRecentCompleted:
      CommandSpec(title: l10n.showRecentCompleted, surfaces: .columnFooter)
    case .focusSearch:
      CommandSpec(
        title: l10n.searchPrompt, systemImage: "magnifyingglass", menuShortcut: Shortcut("f", .command),
        routerKey: .character("/"), placement: .edit, surfaces: .menuBar)
    case .closeInspector:
      CommandSpec(title: l10n.close, systemImage: "xmark", routerKey: .escape, surfaces: .inspector)
    case .setStatus(let status):
      CommandSpec(
        title: l10n.status(status), placement: .issueStatus, surfaces: [.menuBar, .contextMenu, .inspector],
        needsIssue: true)
    case .runWithAgent:
      CommandSpec(
        title: l10n.runWithAgentMenu, placement: .issue, surfaces: [.menuBar, .contextMenu, .inspector],
        needsIssue: true)
    case .deleteIssue:
      CommandSpec(
        title: l10n.deleteMenu, placement: .issue, surfaces: [.menuBar, .contextMenu, .inspector],
        isDestructive: true, needsIssue: true)
    case .setLayout(let layout):
      CommandSpec(
        title: l10n.layout(layout), systemImage: layout == .board ? "rectangle.split.3x1" : "list.bullet",
        menuShortcut: Shortcut(layout == .board ? "1" : "2", .command), placement: .view,
        surfaces: [.menuBar, .toolbar])
    case .changeStatus:
      CommandSpec(
        title: l10n.changeStatusMenu, routerKey: .character("s"), placement: .issue,
        surfaces: [.menuBar, .contextMenu], needsIssue: true)
    case .changePriority:
      CommandSpec(
        title: l10n.changePriorityMenu, routerKey: .character("p"), placement: .issue,
        surfaces: [.menuBar, .contextMenu], needsIssue: true)
    case .setPriority(let priority):
      CommandSpec(
        title: l10n.priority(priority), placement: .issuePriority, surfaces: [.menuBar, .contextMenu, .inspector],
        needsIssue: true)
    case .clearFilter(let facet):
      CommandSpec(title: l10n.clearFilter(facet), systemImage: "xmark", surfaces: .filterBar)
    case .clearFilters:
      CommandSpec(title: l10n.clearFilters, surfaces: .filterBar)
    case .checkForUpdates:
      CommandSpec(
        title: l10n.checkForUpdatesMenu, systemImage: "arrow.triangle.2.circlepath", placement: .app,
        surfaces: [.menuBar, .update])
    case .installUpdate:
      CommandSpec(title: l10n.installUpdate, systemImage: "arrow.down.circle", surfaces: .update)
    case .showAutomations:
      CommandSpec(
        title: l10n.automations, systemImage: "clock.arrow.2.circlepath",
        menuShortcut: Shortcut("a", [.command, .option]), placement: .view,
        surfaces: .menuBar)
    }
  }

  /// Default-language spec (for language-independent metadata such as placement, surfaces, and shortcuts).
  public var spec: CommandSpec { spec(in: .ja) }

  /// Every command value, in menu order. The one list the surfaces iterate.
  public static var all: [AppCommand] {
    [.newIssue]
      + StatusID.allCases.map { AppCommand.addIssue(in: $0) }
      + StatusID.allCases.map { AppCommand.hideColumn($0) }
      + StatusID.allCases.map { AppCommand.showColumn($0) }
      + [.showAllCompleted, .showRecentCompleted]
      + [.focusSearch, .closeInspector]
      + BoardLayout.allCases.map { AppCommand.setLayout($0) }
      + [.changeStatus, .changePriority]
      + StatusID.allCases.map { AppCommand.setStatus($0) }
      + ([nil] + PriorityID.allCases.map { Optional($0) }).map { AppCommand.setPriority($0) }
      + [.runWithAgent, .deleteIssue]
      + FilterFacet.allCases.map { AppCommand.clearFilter($0) }
      + [.clearFilters, .checkForUpdates, .installUpdate, .showAutomations]
  }

  public static func menuItems(in placement: CommandSpec.Placement) -> [AppCommand] {
    all.filter { $0.spec.placement == placement }
  }

  public static func items(on surface: CommandSpec.Surfaces) -> [AppCommand] {
    all.filter { $0.spec.surfaces.contains(surface) }
  }

  /// The command a bare key triggers (KeyboardRouter), if any.
  public static func command(for key: RouterKey) -> AppCommand? {
    all.first { $0.spec.routerKey == key }
  }
}

extension Gnome {
  /// The one enabled-ness rule for every surface. `target` nil = the selected issue.
  public func isEnabled(_ command: AppCommand, on target: IssueID? = nil) -> Bool {
    // Looked up only by the commands that act on an issue. A surface observes exactly what its command reads, so the
    // toolbar's and the columns' "new issue" buttons must not depend on the selection: they would be re-evaluated on
    // every switch from one issue to another.
    var issue: CardFacts? { (target ?? selection).flatMap { index.card($0) } }
    switch command {
    case .newIssue, .addIssue: return sheet == nil
    case .hideColumn(let status): return !hiddenColumns.contains(status)
    case .showColumn(let status): return hiddenColumns.contains(status)
    case .showAllCompleted: return !showsAllCompleted
    case .showRecentCompleted: return showsAllCompleted
    case .focusSearch: return true
    case .closeInspector: return selection != nil || sheet != nil || deleteRequest != nil
    case .setLayout: return true
    case .changeStatus, .changePriority: return issue != nil && sheet == nil && deleteRequest == nil && picker == nil
    case .setStatus(let status): return issue.map { $0.status != status } ?? false
    case .setPriority(let priority): return issue.map { $0.priority != priority } ?? false
    case .runWithAgent: return issue != nil && sheet == nil
    case .deleteIssue: return issue != nil
    case .clearFilter(let facet): return filterSelection.isActive(facet)
    case .clearFilters: return filterSelection.isActive
    case .checkForUpdates: return canCheck
    case .installUpdate: return canInstall
    case .showAutomations: return true
    }
  }

  /// The one dispatcher: every surface calls this, which calls the intent methods (the implementations).
  /// A disabled command is a no-op. `target` nil = the selected issue.
  public func perform(_ command: AppCommand, on target: IssueID? = nil) {
    guard isEnabled(command, on: target) else { return }
    let issue = target ?? selection
    switch command {
    case .newIssue: presentNewIssue(.default)
    case .addIssue(let status): presentNewIssue(status)
    case .hideColumn(let status): hideColumn(status)
    case .showColumn(let status): showColumn(status)
    case .showAllCompleted: showAllCompleted()
    case .showRecentCompleted: showRecentCompleted()
    case .focusSearch: requestSearchFocus()
    case .closeInspector: dismissTopLayer()
    case .setLayout(let layout): setLayout(layout)
    case .changeStatus: if let issue { presentPicker(.status, for: [issue]) }
    case .changePriority: if let issue { presentPicker(.priority, for: [issue]) }
    case .setStatus(let status): if let issue { setStatus(issue, status) }
    case .setPriority(let priority): if let issue { setPriority(issue, priority) }
    case .runWithAgent: if let issue { presentRun(issue) }
    case .deleteIssue: if let issue { requestDelete(issue) }
    case .clearFilter(let facet): clearFilter(facet)
    case .clearFilters: clearFilters()
    case .checkForUpdates: checkForUpdates(userInitiated: true)
    case .installUpdate: installUpdate()
    case .showAutomations: showAutomations()
    }
  }
}
