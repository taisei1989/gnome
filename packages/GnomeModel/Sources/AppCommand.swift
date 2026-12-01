// THE command table (ADR 0002 synthesis graft 1): the product's verb list as data.
//
// A closed `AppCommand` enum + one exhaustive `spec` (title, system image, menu shortcut, bare router key, menu
// placement, surfaces) + one `Gnome.isEnabled(_:on:)` and one `Gnome.perform(_:on:)`. GnomeUI DERIVES from it, it
// never re-lists: the menu bar (`GnomeCommands`), context menus, toolbar items, column "+" buttons and keyboard
// shortcuts are all built by iterating `AppCommand.all` (Commands.swift: `CommandButton`). Adding a verb means adding
// a case here; the compiler then forces a `spec`, an `isEnabled` and a `perform` branch, and the surfaces follow.
// `Gnome`'s intent methods (`setStatus`, `presentRun`, ...) stay the implementations behind `perform`.
//
// Targets: a command that acts on an issue (`setStatus`, `runWithAgent`, `deleteIssue`) takes an explicit target
// (a card's context menu) or, with none, the SELECTED issue (menu bar, inspector footer).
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
//   // the one implementation
//   gnome.perform(.setStatus(.done), on: card.id)
//   // tests
//   #expect(gnome.isEnabled(.deleteIssue, on: nil) == false)                // nothing selected

nonisolated public enum AppCommand: Hashable, Sendable {
  /// File > New issue (Cmd N), toolbar button, bare `c`: opens the sheet with the default status (Todo).
  case newIssue
  /// A column's "+": the same sheet with that column's status.
  case addIssue(in: StatusID)
  /// A column header's chevron: folds the column into a strip that keeps its glyph, count and name.
  case collapseColumn(StatusID)
  /// The strip's chevron, and a click anywhere on the strip: opens the column again.
  case expandColumn(StatusID)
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
  /// The toolbar chip's x.
  case clearTagFilter
  /// Gnome > アップデートを確認…, and Settings > 一般 > アップデート (ADR 0003). A no-op while a check or an install runs.
  case checkForUpdates
  /// 「アップデートして再起動」: the Settings button and the release-notes sheet. Enabled only for an `.available` offer on a
  /// bundle that can install it; the sidebar row only opens the sheet that holds this button.
  case installUpdate
  /// View > 定期実行 (Cmd Option A), the toolbar button and the sidebar footer button: the large 定期実行 sheet.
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
    /// A column's header, and the strip a folded column becomes: its "+" and its fold chevron.
    public static let columnHeader = Surfaces(rawValue: 1 << 3)
    public static let inspector = Surfaces(rawValue: 1 << 4)
    /// The Settings pane and the update sheet: buttons, not menu rows.
    public static let update = Surfaces(rawValue: 1 << 5)
    /// The row at the end of a column body (the Done column's hidden count).
    public static let columnFooter = Surfaces(rawValue: 1 << 6)
    /// The button next to 設定 at the foot of the sidebar.
    public static let sidebarFooter = Surfaces(rawValue: 1 << 7)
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
    case .collapseColumn(let status):
      CommandSpec(title: l10n.collapseColumn(status), systemImage: "chevron.down", surfaces: .columnHeader)
    case .expandColumn(let status):
      CommandSpec(title: l10n.expandColumn(status), systemImage: "chevron.right", surfaces: .columnHeader)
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
    case .clearTagFilter:
      CommandSpec(title: l10n.clearTagFilter, systemImage: "xmark", surfaces: .toolbar)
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
        surfaces: [.menuBar, .toolbar, .sidebarFooter])
    }
  }

  /// Default-language spec (for language-independent metadata such as placement, surfaces, and shortcuts).
  public var spec: CommandSpec { spec(in: .ja) }

  /// Every command value, in menu order. The one list the surfaces iterate.
  public static var all: [AppCommand] {
    [.newIssue]
      + StatusID.allCases.map { AppCommand.addIssue(in: $0) }
      + StatusID.allCases.map { AppCommand.collapseColumn($0) }
      + StatusID.allCases.map { AppCommand.expandColumn($0) }
      + [.showAllCompleted, .showRecentCompleted]
      + [.focusSearch, .closeInspector]
      + StatusID.allCases.map { AppCommand.setStatus($0) }
      + [.runWithAgent, .deleteIssue, .clearTagFilter, .checkForUpdates, .installUpdate, .showAutomations]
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
    case .collapseColumn(let status): return !collapsedColumns.contains(status)
    case .expandColumn(let status): return collapsedColumns.contains(status)
    case .showAllCompleted: return !showsAllCompleted
    case .showRecentCompleted: return showsAllCompleted
    case .focusSearch: return true
    case .closeInspector: return selection != nil || sheet != nil || deleteRequest != nil
    case .setStatus(let status): return issue.map { $0.status != status } ?? false
    case .runWithAgent: return issue != nil && sheet == nil
    case .deleteIssue: return issue != nil
    case .clearTagFilter: return tagFilter != nil
    case .checkForUpdates: return canCheck
    case .installUpdate: return canInstall
    case .showAutomations: return sheet == nil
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
    case .collapseColumn(let status): collapseColumn(status)
    case .expandColumn(let status): expandColumn(status)
    case .showAllCompleted: showAllCompleted()
    case .showRecentCompleted: showRecentCompleted()
    case .focusSearch: requestSearchFocus()
    case .closeInspector: dismissTopLayer()
    case .setStatus(let status): if let issue { setStatus(issue, status) }
    case .runWithAgent: if let issue { presentRun(issue) }
    case .deleteIssue: if let issue { requestDelete(issue) }
    case .clearTagFilter: clearTagFilter()
    case .checkForUpdates: checkForUpdates(userInitiated: true)
    case .installUpdate: installUpdate()
    case .showAutomations: presentAutomations()
    }
  }
}
