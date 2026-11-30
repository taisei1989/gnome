// The bare-key router (rules K1 to K4 of KeyboardRouter.swift) with synthetic key events in an offscreen window.

import AppKit
import GnomeModel
import SwiftUI
import Testing

@testable import GnomeUI

/// A borderless window that is "key" without the app being active, so the router's K1 guard can be exercised.
@MainActor
final class TestKeyWindow: NSWindow {
  var reportsKey = true
  override var canBecomeKey: Bool { true }
  override var isKeyWindow: Bool { reportsKey }
}

@MainActor
@Suite("KeyboardRouter")
struct KeyboardRouterTests {
  /// The router in a window with a plain content view and a text view next to it.
  @MainActor
  final class Rig {
    let window: TestKeyWindow
    let router = KeyboardRouter.RouterView()
    let plain = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
    let textView = NSTextView(frame: NSRect(x: 100, y: 0, width: 100, height: 100))
    var received: [RouterKey] = []
    var consume = true

    init() {
      _ = NSApplication.shared
      window = TestKeyWindow(
        contentRect: NSRect(x: -20000, y: -20000, width: 240, height: 120), styleMask: [.borderless],
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      let content = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 120))
      content.addSubview(plain)
      content.addSubview(textView)
      window.contentView = content
      router.perform = { [unowned self] key in
        received.append(key)
        return consume
      }
      content.addSubview(router)  // viewDidMoveToWindow installs the monitor
      _ = window.makeFirstResponder(plain)
    }

    func event(
      _ characters: String, keyCode: UInt16 = 0, modifiers: NSEvent.ModifierFlags = [], window: NSWindow? = nil
    ) -> NSEvent {
      guard
        let event = NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
          windowNumber: (window ?? self.window).windowNumber, context: nil, characters: characters,
          charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)
      else { preconditionFailure("could not make a key event") }
      return event
    }

    func escape(modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
      event("\u{1b}", keyCode: KeyboardRouter.RouterView.escapeKeyCode, modifiers: modifiers)
    }
  }

  @Test func aCharacterKeyOutsideATextViewIsConsumed() {
    let rig = Rig()
    #expect(rig.router.route(rig.event("c", keyCode: 8)) == nil)
    #expect(rig.router.route(rig.event("/", keyCode: 44)) == nil)
    #expect(rig.received == [.character("c"), .character("/")])
  }

  @Test func shiftIsAllowedForLayoutsWhereSlashNeedsIt() {
    let rig = Rig()
    #expect(rig.router.route(rig.event("/", keyCode: 44, modifiers: [.shift])) == nil)
    #expect(rig.received == [.character("/")])
  }

  @Test func k2AKeyInATextViewIsIgnored() {
    let rig = Rig()
    _ = rig.window.makeFirstResponder(rig.textView)
    #expect(rig.window.firstResponder === rig.textView)
    let event = rig.event("c", keyCode: 8)
    #expect(rig.router.route(event) === event, "typing a c is the text view's business")
    #expect(rig.received.isEmpty)
  }

  @Test func k3ModifierCombosAreIgnored() {
    let rig = Rig()
    for modifiers in [NSEvent.ModifierFlags.command, .control, .option, [.command, .shift]] {
      let event = rig.event("c", keyCode: 8, modifiers: modifiers)
      #expect(rig.router.route(event) === event, "\(modifiers)")
    }
    #expect(rig.received.isEmpty)
    let escapeWithCommand = rig.escape(modifiers: [.command])
    #expect(rig.router.route(escapeWithCommand) === escapeWithCommand)
    #expect(rig.received.isEmpty)
  }

  @Test func k4EscapePassesThroughUnlessConsumed() {
    let rig = Rig()
    rig.consume = false
    let passed = rig.escape()
    #expect(rig.router.route(passed) === passed, "nothing to close: the responder chain still gets Esc")
    rig.consume = true
    #expect(rig.router.route(rig.escape()) == nil, "the inspector closed")
    #expect(rig.received == [.escape, .escape])
  }

  @Test func k1AnotherWindowOrANonKeyWindowIsIgnored() {
    let rig = Rig()
    let other = TestKeyWindow(
      contentRect: NSRect(x: -20000, y: -20000, width: 50, height: 50), styleMask: [.borderless], backing: .buffered,
      defer: false)
    other.isReleasedWhenClosed = false
    let foreign = rig.event("c", keyCode: 8, window: other)
    #expect(rig.router.route(foreign) === foreign, "addressed to another window")
    rig.window.reportsKey = false
    let inactive = rig.event("c", keyCode: 8)
    #expect(rig.router.route(inactive) === inactive, "the window is not key")
    #expect(rig.received.isEmpty)
  }

  @Test func k1AWindowWithASheetIsIgnored() {
    let rig = Rig()
    let sheet = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 80, height: 60), styleMask: [.titled], backing: .buffered, defer: false)
    sheet.isReleasedWhenClosed = false
    rig.window.beginSheet(sheet) { _ in }
    #expect(rig.window.attachedSheet === sheet)
    let event = rig.event("c", keyCode: 8)
    #expect(rig.router.route(event) === event)
    #expect(rig.received.isEmpty)
    rig.window.endSheet(sheet)
  }

  @Test func theMonitorIsInstalledOnWindowAttachAndRemovedOnDetach() {
    let rig = Rig()
    #expect(rig.router.isMonitoring)
    // a real dispatch through NSApp reaches the local monitor and is consumed (nothing beeps)
    NSApp.sendEvent(rig.event("c", keyCode: 8))
    #expect(rig.received == [.character("c")])
    rig.router.removeFromSuperview()
    #expect(!rig.router.isMonitoring)
  }

  @Test func theMonitorDoesNotRetainTheView() {
    weak var weakRouter: KeyboardRouter.RouterView?
    autoreleasepool {
      let window = TestKeyWindow(
        contentRect: NSRect(x: -20000, y: -20000, width: 50, height: 50), styleMask: [.borderless], backing: .buffered,
        defer: false)
      window.isReleasedWhenClosed = false
      let content = NSView(frame: NSRect(x: 0, y: 0, width: 50, height: 50))
      window.contentView = content
      let router = KeyboardRouter.RouterView()
      content.addSubview(router)
      weakRouter = router
      #expect(router.isMonitoring)
      router.removeFromSuperview()
    }
    #expect(weakRouter == nil, "no retain cycle through the event monitor")
  }

  @Test func theRouterOfTheMainWindowDrivesTheCommandTable() {
    let gnome = Fixture.gnome()
    let host = Snapshot.WindowHost(
      content: MainWindow().environment(gnome), size: CGSize(width: 1280, height: 800), mode: .light)
    guard let frameView = host.window.contentView?.superview,
      let router = Snapshot.descendants(of: frameView, as: KeyboardRouter.RouterView.self).first
    else {
      Issue.record("MainWindow hosts no KeyboardRouter")
      return
    }
    #expect(router.isMonitoring)
    // `perform` is the one MainWindow installs: `c` opens the sheet, `/` asks for the search focus
    let focusRequests = gnome.searchFocusRequest
    #expect(router.perform?(.character("/")) == true)
    #expect(gnome.searchFocusRequest == focusRequests + 1)
    #expect(router.perform?(.escape) == false, "nothing selected: Esc is not consumed")
    #expect(router.perform?(.character("x")) == false, "a key the table does not know")
    #expect(router.perform?(.character("c")) == true)
    #expect(gnome.sheet != nil)
    #expect(router.perform?(.character("c")) == false, "a sheet is up: not enabled")
    // (Esc closing a selected issue is `AppCommand.closeInspector`, covered by the command-surface tests: toggling an
    // inspector inside a live offscreen window raises an AppKit constraint-pass exception on this machine.)
    host.close()
  }
}
