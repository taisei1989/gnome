// The ENTIRE Xcode app target (apps/macos/Gnome). Everything else is in packages/.
//
// AppKit seam #3 of 3 (ADR 0002): app-global NSApp state lives here and only here. The shell MIRRORS model state
// into NSApp, it never decides anything:
//   preferences.theme       -> NSApp.appearance (nil | .darkAqua | .aqua). It covers every window, sheet, menu,
//                              alert and the web-auth sheet at once.
//   preferences.iconVariant -> NSApp.applicationIconImage (the bundle icon IS the dark variant; light overrides it)
//   attention.badge         -> NSApp.dockTile.badgeLabel
//   update == .readyToRelaunch -> NSApp.terminate (the update helper is waiting for this pid to exit, ADR 0003)
// plus lifecycle: keep running after the last window closes (a `Window`-only SwiftUI app would quit, and polling,
// the Dock badge and notice delivery must continue), and the Dock-reopen path.

import AppKit
import GnomeDesign
import GnomeModel
import GnomeUI
import Observation
import SwiftUI
import UserNotifications

@main
struct GnomeMain: App {
  @NSApplicationDelegateAdaptor(AppLifecycle.self) private var lifecycle

  var body: some Scene {
    GnomeScenes(gnome: lifecycle.gnome)
      .commands {
        // AppKit's default Quit (`NSApp.terminate`) is blocked while a modal sheet or confirmation dialog is attached
        // to a window. Dismiss any presented sheets first so Cmd+Q and the Quit menu always exit cleanly.
        CommandGroup(replacing: .appTermination) {
          Button("\(L10n.appName)を終了") { lifecycle.terminateApp() }
            .keyboardShortcut("q", modifiers: .command)
        }
      }
  }
}

final class AppLifecycle: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
  /// `GNOME_FIXTURE=1`: the inspect-only launch mode. The window runs on hand-made presentation values (the model's
  /// `Gnome.preview()`, the seed board frozen at a fixed minute): no store, no files, nothing is read or written.
  /// It exists so the real window can be launched and looked at before the store is wired; `make run-fixture`.
  static let usesFixture = ProcessInfo.processInfo.environment["GNOME_FIXTURE"] == "1"

  /// App lifetime, not window lifetime: closing the window keeps polling, badging and delivering notices.
  let gnome = AppLifecycle.makeModel()

  /// `GNOME_FIXTURE_OPEN=TB-5` (fixture mode only) opens that issue's inspector at launch, so the inspector can be
  /// looked at without clicking.
  private static func makeModel() -> Gnome {
    guard usesFixture else { return Gnome.live() }
    let gnome = Gnome.preview()
    if let issue = ProcessInfo.processInfo.environment["GNOME_FIXTURE_OPEN"] {
      gnome.open(IssueID(text: issue))
    }
    return gnome
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    gnome.start()
    mirror()
    // The minute-aligned clock repaints due marks; after sleep the minute is stale, so refresh on wake.
    NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
    ) { [gnome] _ in
      Task { @MainActor in gnome.clock.refresh() }
    }
    // In the foreground present nothing (the model only posts system notifications while the app is inactive);
    // a click just activates the app. The fixture mode never touches the notification centre.
    if !AppLifecycle.usesFixture { UNUserNotificationCenter.current().delegate = self }
  }

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification
  ) async -> UNNotificationPresentationOptions { [] }

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
  ) async {
    await MainActor.run { NSApp.activate() }
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

  /// Commit any active text edit (title / description) and wait for in-flight board writes before exiting.
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    commitActiveEditors()
    guard gnome.hasPendingWrites else { return .terminateNow }
    Task { @MainActor in
      await gnome.flushPendingWrites()
      sender.reply(toApplicationShouldTerminate: true)
    }
    return .terminateLater
  }

  /// Dock click after the window was closed. GnomeScenes hands the `openWindow(id: "main")` action to
  /// `reopenMain` once the main window has appeared at least once.
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !flag { GnomeScenes.reopenMain?() }
    return true
  }

  /// Applies the three NSApp mirrors now, and again whenever one of their inputs changes (Observation re-arming).
  private func mirror() {
    withObservationTracking {
      applyMirrors()
    } onChange: {
      // `onChange` runs on the mutating thread, before the new value is visible: hop, then read again.
      Task { @MainActor [weak self] in self?.mirror() }
    }
  }

  private func applyMirrors() {
    let preferences = gnome.preferences
    switch preferences.theme {
    case .system: NSApp.appearance = nil
    case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
    case .light: NSApp.appearance = NSAppearance(named: .aqua)
    }
    switch preferences.iconVariant {
    case .dark: NSApp.applicationIconImage = nil  // nil restores the bundle icon, which is the dark artwork
    case .light: NSApp.applicationIconImage = AppIconArtwork.image(.light)
    }
    NSApp.dockTile.badgeLabel = gnome.attention.badge
    // ADR 0003: the staged bundle's helper is waiting for THIS process to exit before it swaps the bundles. The model says
    // when it has been started (`.readyToRelaunch`); quitting is the one thing the shell does about it.
    if gnome.update == .readyToRelaunch { Task { @MainActor in self.terminateApp() } }
  }

  /// Commits active editors and dismisses any attached sheets / confirmation dialogs (including nested sheets) before
  /// terminating so AppKit never blocks Cmd+Q or relaunch and unsaved edits are flushed.
  func terminateApp() {
    commitActiveEditors()
    gnome.dismissSheet()
    gnome.cancelDelete()
    for window in NSApp.windows {
      while let sheet = window.attachedSheet {
        window.endSheet(sheet, returnCode: .cancel)
      }
    }
    NSApp.terminate(nil)
  }

  private func commitActiveEditors() {
    for window in NSApp.windows where window.firstResponder is NSText {
      window.makeFirstResponder(nil)
    }
  }
}
