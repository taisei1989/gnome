// GnomeUI: scenes, commands, views. Depends on GnomeModel + GnomeDesign ONLY (Package.swift): it cannot reach the
// core, the store, the integrations or the file system (not a declared dependency: a build error, rule A1). Every
// value a view reads is a presentation value from GnomeModel (rule A20).
//
// Scene graph (the whole shell is SwiftUI scenes):
//
//   Window("Gnome", id: "main")           single instance (docs/spec/05 pitfall 17); the window closes, the app keeps running
//   `- MainWindow
//      NavigationSplitView -- sidebar: Sidebar (List .sidebar, Liquid Glass)
//                          `- detail:  HSplitView
//                                       BoardScreen (.searchable and toolbar items: Board|List, Filter) | InspectorHost
//                                       (while selected); BoardScreen shows FilterBar over BoardView or ListView
//      .sheet(item: gnome.sheet)  -> NewIssueSheetView | RunSheetView
//      .sheet(isPresented: gnome.picker) -> PaletteView (the status / priority palette)
//      .confirmationDialog        -> the ONE delete confirmation
//      ToastHost overlay, KeyboardRouter background, focusedSceneValue(\.boardWindow)
//   Settings                              一般 / 連携 / MCP (TabView, Form .grouped), Cmd , automatic
//   .commands                             GnomeCommands: DERIVED from AppCommand (Commands.swift)
//
// MARK: Usage (the entire Xcode app target, apps/macos/Gnome/GnomeMain.swift)
//
//   @main struct GnomeMain: App {
//     @NSApplicationDelegateAdaptor(AppLifecycle.self) private var lifecycle
//     var body: some Scene { GnomeScenes(gnome: lifecycle.gnome) }
//   }

internal import GnomeDesign
public import GnomeModel
public import SwiftUI

public struct GnomeScenes: Scene {
  let gnome: Gnome

  public init(gnome: Gnome) { self.gnome = gnome }

  /// `openWindow(id: "main")`, captured by `MainWindow` once the window has appeared at least once. The app
  /// delegate's Dock-reopen path (`applicationShouldHandleReopen`) calls it when no window is visible: a `Window`
  /// scene that was closed with Cmd W is not reopened by the system on a Dock click.
  public static var reopenMain: (@MainActor () -> Void)?

  public var body: some Scene {
    Window(L10n.appName, id: WindowID.main) {
      MainWindow().environment(gnome)
    }
    .defaultSize(Metric.windowDefault)
    .windowResizability(.contentMinSize)
    .windowToolbarStyle(.unified(showsTitle: false))
    .commands { GnomeCommands(gnome: gnome) }

    Settings {
      SettingsWindow().environment(gnome)
    }
  }
}

enum WindowID { static let main = "main" }

extension FocusedValues {
  /// Published by the main window while it is key (`true`); nil when Settings (or nothing) is key, which disables the
  /// board commands: menu items act on the key window, the native rule. A plain `Bool`, not a fresh struct per body
  /// pass: a toolbar re-reads the focused values on every update, and a value that never compares equal makes the
  /// window's toolbar and layout invalidate each other without end.
  @Entry var boardWindow: Bool?
}
