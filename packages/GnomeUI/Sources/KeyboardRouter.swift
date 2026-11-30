// AppKit seam #2 of 3: bare-key shortcuts and the "not editing" Escape (rule A8: the ONLY place; the keys come from
// the command table: `AppCommand.command(for:)`).
//
// Why not SwiftUI: `.keyboardShortcut("c", modifiers: [])` is a menu key equivalent and is processed BEFORE the first
// responder's keyDown, so it would eat every "c" typed into a text field. `.onKeyPress` needs SwiftUI focus inside the
// view, which a mouse user without Full Keyboard Access usually does not have after clicking a card. The reference rule
// is simple (act only when the target is not a text input, no modifier is held and no overlay is open) and a
// window-scoped local event monitor states exactly that.
//
// Rules (each a UI test):
//   K1 only keyDown events addressed to THIS view's window, while it is key and has no attached sheet;
//   K2 never when the first responder is an NSText (NSTextView, any field editor: the search field included), so
//      typing, IME composition and the search field's own Esc are untouched;
//   K3 character keys only without Cmd/Ctrl/Opt (Shift allowed for layouts where "/" needs it);
//   K4 Escape returns the event unless `perform` consumed it (close the inspector).
//
// MARK: Usage
//
//   .background(KeyboardRouter { key in               // true = consumed
//     guard let command = AppCommand.command(for: key), gnome.isEnabled(command) else { return false }
//     gnome.perform(command); return true })

import AppKit
import GnomeModel
import SwiftUI

struct KeyboardRouter: NSViewRepresentable {
  /// Receives the router key; returns true when it was consumed.
  let perform: (RouterKey) -> Bool

  func makeNSView(context: Context) -> RouterView {
    let view = RouterView()
    view.perform = perform
    return view
  }

  func updateNSView(_ view: RouterView, context: Context) { view.perform = perform }

  final class RouterView: NSView {
    var perform: ((RouterKey) -> Bool)?
    private var monitor: Any?

    override var acceptsFirstResponder: Bool { false }

    /// The monitor lives exactly as long as the view is in a window: installed here, removed when the view leaves
    /// the window (or the window changes) and in `deinit`. The handler holds the view weakly, so the monitor (which
    /// AppKit retains) never keeps a closed window's view alive.
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      removeMonitor()
      guard window != nil else { return }
      monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
        self?.route(event) ?? event
      }
    }

    isolated deinit { removeMonitor() }

    private func removeMonitor() {
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
    }

    /// True while a monitor is installed (the tests assert install / remove on window changes).
    var isMonitoring: Bool { monitor != nil }

    /// Returns nil when consumed (K1 to K4), the event untouched otherwise.
    func route(_ event: NSEvent) -> NSEvent? {
      guard event.type == .keyDown, let window, event.window === window, window.isKeyWindow,
        window.attachedSheet == nil, !(window.firstResponder is NSText)
      else { return event }  // K1, K2
      // K3: Shift is allowed (a layout where "/" needs it); Command, Control and Option are menu shortcuts' business.
      guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return event }
      let key: RouterKey
      if event.keyCode == Self.escapeKeyCode {
        key = .escape
      } else if let character = event.charactersIgnoringModifiers?.first {
        key = .character(character)
      } else {
        return event
      }
      return perform?(key) == true ? nil : event  // K4: Escape returns the event unless `perform` consumed it
    }

    static let escapeKeyCode: UInt16 = 53
  }
}
