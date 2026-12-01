// The surfaces of the command table (ADR 0002 synthesis graft 1). `AppCommand` (GnomeModel) is the one table: its
// `spec` carries the title, shortcut, menu placement and surfaces; everything here ITERATES it. Menu bar items, context
// menu items, toolbar items, column "+" buttons and keyboard shortcuts are all `CommandButton`s or routes built from
// `AppCommand.all`; no view hand-writes `Button { gnome.x() }` plus `.keyboardShortcut` for a command in the table
// (rule U5). A new verb is a new `AppCommand` case; the surfaces pick it up from its `spec`.
//
// Only STANDARD modifier shortcuts are bound as menu key equivalents (the spec asserts it); bare keys (`c`, `/`, Esc)
// belong to KeyboardRouter, because a modifier-less menu key equivalent would steal typing from text fields. There is
// deliberately no Cmd Delete for Delete: it is "delete to line start" inside the inspector's text views.
//
// MARK: Usage
//
//   ForEach(AppCommand.menuItems(in: .file), id: \.self) { CommandButton(gnome: gnome, command: $0) }
//   CommandButton(gnome: gnome, command: .addIssue(in: status)).labelStyle(.iconOnly).buttonStyle(.icon)
//   IssueMenuItems(gnome: gnome, target: card.id, surface: .contextMenu)     // context menu of a card

import GnomeDesign
import GnomeModel
import SwiftUI

/// One button for any command; title, image, shortcut, destructive role and enabled-ness all come from the table.
struct CommandButton: View {
  let gnome: Gnome
  let command: AppCommand
  /// The issue the command acts on; nil = the selected issue.
  var target: IssueID?
  /// Replaces the table title where a surface wears a verbatim reference label (the inspector footer).
  var title: String?
  /// A reference glyph drawn as the icon (the inspector footer's agent mark).
  var glyph: GnomeGlyph?
  /// False on surfaces that must not also bind the menu's key equivalent (the toolbar button).
  var bindsShortcut = true
  /// Menu items are unavailable unless the board window is key.
  var isAvailable = true
  /// Return confirms (a sheet's primary button) instead of the table's key equivalent.
  var isDefaultAction = false

  var body: some View {
    let spec = command.spec(in: gnome.language)
    Button(role: spec.isDestructive ? .destructive : nil) {
      gnome.perform(command, on: target)
    } label: {
      label(spec)
    }
    .keyboardShortcut(
      isDefaultAction ? .defaultAction : (bindsShortcut ? spec.menuShortcut.map { KeyboardShortcut($0) } : nil)
    )
    .disabled(!isAvailable || !gnome.isEnabled(command, on: target))
  }

  @ViewBuilder private func label(_ spec: CommandSpec) -> some View {
    let text = title ?? spec.title
    if let glyph {
      Label {
        Text(verbatim: text)
      } icon: {
        glyph.image(size: Metric.glyphAgent).foregroundStyle(GnomeColor.accent.color)
      }
    } else if case .setStatus(let status) = command {
      // A menu item shows a status glyph, as the reference's select did (Label icon: Image only in native menus).
      Label {
        Text(verbatim: text)
      } icon: {
        status.glyph.menuImage
      }
    } else if let image = spec.systemImage {
      Label(text, systemImage: image)
    } else {
      Text(verbatim: text)
    }
  }
}

/// The rows of the Issue menu and of a card's context menu, grouped exactly as the surfaces draw them: the `ステータス`
/// submenu, the other non-destructive commands, a divider, the destructive ones. One value, so the views and the tests
/// read the same derivation of `AppCommand.items(on:)`.
struct IssueMenuRows: Equatable {
  let statuses: [AppCommand]
  let actions: [AppCommand]
  let destructive: [AppCommand]

  init(surface: CommandSpec.Surfaces) {
    let items = AppCommand.items(on: surface)
    statuses = items.filter { $0.spec.placement == .issueStatus }
    actions = items.filter { $0.spec.placement == .issue && !$0.spec.isDestructive }
    destructive = items.filter { $0.spec.placement == .issue && $0.spec.isDestructive }
  }

  /// Every command a surface draws, in drawing order.
  var all: [AppCommand] { statuses + actions + destructive }
}

/// The Issue menu's contents and a card's context menu, from the same table rows. `surface` filters which rows a
/// surface shows; `target` nil = the selected issue.
struct IssueMenuItems: View {
  let gnome: Gnome
  var target: IssueID?
  let surface: CommandSpec.Surfaces
  var isAvailable = true

  var body: some View {
    let rows = IssueMenuRows(surface: surface)
    Menu(gnome.l10n.statusMenu) {
      ForEach(rows.statuses, id: \.self) { command in
        CommandButton(gnome: gnome, command: command, target: target, bindsShortcut: false, isAvailable: isAvailable)
      }
    }
    .disabled(!isAvailable)
    ForEach(rows.actions, id: \.self) { command in
      CommandButton(gnome: gnome, command: command, target: target, isAvailable: isAvailable)
    }
    Divider()
    ForEach(rows.destructive, id: \.self) { command in
      CommandButton(gnome: gnome, command: command, target: target, isAvailable: isAvailable)
    }
  }
}

/// What the menu bar draws, derived from the table: File and Edit rows by placement, the Issue menu by surface.
struct MenuBarRows: Equatable {
  let app = AppCommand.menuItems(in: .app)
  let file = AppCommand.menuItems(in: .file)
  let edit = AppCommand.menuItems(in: .edit)
  let view = AppCommand.menuItems(in: .view)
  let issue = IssueMenuRows(surface: .menuBar)
}

/// The menu bar. File > New issue, Edit > Search issues, View > sidebar (system), Edit > text editing (system) and the
/// Issue menu are all derived; nothing here names a verb. Items act on the key window: they are unavailable unless the
/// board window is key (Settings has its own, system, menus).
struct GnomeCommands: Commands {
  let gnome: Gnome
  @FocusedValue(\.boardWindow) private var boardWindow

  var body: some Commands {
    let rows = MenuBarRows()
    // The Gnome menu: アップデートを確認… acts on the app, so it stays available when Settings is key.
    CommandGroup(after: .appInfo) {
      ForEach(rows.app, id: \.self) { command in
        CommandButton(gnome: gnome, command: command)
      }
    }
    CommandGroup(replacing: .newItem) {
      ForEach(rows.file, id: \.self) { command in
        CommandButton(gnome: gnome, command: command, isAvailable: boardWindow != nil)
      }
    }
    CommandGroup(after: .pasteboard) {
      Divider()
      ForEach(rows.edit, id: \.self) { command in
        CommandButton(gnome: gnome, command: command, isAvailable: boardWindow != nil)
      }
    }
    SidebarCommands()
    // View > 定期実行: derived like the rest; it opens Settings on the 定期実行 tab.
    CommandGroup(after: .sidebar) {
      ForEach(rows.view, id: \.self) { command in
        CommandButton(gnome: gnome, command: command, isAvailable: boardWindow != nil)
      }
    }
    TextEditingCommands()
    // NEW menu; every item re-exposes an existing action (docs/spec/05 section 2.3)
    CommandMenu(gnome.l10n.issueMenu) {
      IssueMenuItems(gnome: gnome, surface: .menuBar, isAvailable: boardWindow != nil)
    }
  }
}

extension KeyboardShortcut {
  /// A table `Shortcut` as SwiftUI's (command or control always present: asserted in GnomeModelTests).
  init(_ shortcut: Shortcut) {
    self.init(KeyEquivalent(shortcut.key), modifiers: shortcut.modifiers.eventModifiers)
  }
}

extension Shortcut.Modifiers {
  var eventModifiers: EventModifiers {
    var result: EventModifiers = []
    if contains(.command) { result.insert(.command) }
    if contains(.control) { result.insert(.control) }
    if contains(.option) { result.insert(.option) }
    if contains(.shift) { result.insert(.shift) }
    return result
  }
}

extension StatusID {
  /// Which reference glyph draws a status (GnomeDesign knows no domain, so the mapping lives here). In Review,
  /// Canceled and Duplicate have no glyph of their own yet: they borrow the nearest reference one.
  var glyph: GnomeGlyph {
    switch self {
    case .backlog, .canceled, .duplicate: .statusBacklog
    case .todo: .statusTodo
    case .inProgress, .inReview: .statusInProgress
    case .done: .statusDone
    }
  }

  /// The reference's `.si` colour classes: Backlog and Todo secondary, In Progress warn; Done has fixed fills (its glyph
  /// is not a template, so the tint never reaches it). The three added statuses follow the glyph they borrow.
  var glyphTint: Color {
    switch self {
    case .backlog, .todo, .canceled, .duplicate: GnomeColor.secondary.color
    case .inProgress, .inReview: GnomeColor.warn.color
    case .done: GnomeColor.text.color
    }
  }

  /// The status icon in its 14 pt box, in the reference colour.
  var glyphView: some View { glyph.image(size: Metric.glyphStatus).foregroundStyle(glyphTint) }
}
