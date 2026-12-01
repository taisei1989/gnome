// Snapshots (rule A17) of the status and priority palettes.

import AppKit
import GnomeDesign
import GnomeModel
import SwiftUI
import Testing

@testable import GnomeUI

extension GnomeUISuite {
  @MainActor
  @Suite("Palettes")
  struct PaletteSnapshots {
    private func palette(_ name: String, gnome: Gnome, height: Int) -> [Snapshot.Shot] {
      Snapshot.captureAll(name, size: CGSize(width: Int(Metric.paletteWidth) + 32, height: height)) {
        PaletteView().environment(gnome).padding(16).background(Color(nsColor: .windowBackgroundColor))
      }
    }

    @Test func theStatusPaletteListsSevenRowsWithTheCurrentOneChecked() {
      let gnome = Fixture.gnome(open: "TB-1")
      gnome.perform(.changeStatus)
      #expect(gnome.pickerFacts?.rows.count == 7)
      let shots = palette("palette-status", gnome: gnome, height: 330)
      Expect.rendered(shots, width: Int(Metric.paletteWidth) + 32, height: 330, minInk: 0.005)
    }

    @Test func thePriorityPaletteListsFiveRows() {
      let gnome = Fixture.gnome(open: "TB-3")
      gnome.perform(.changePriority)
      #expect(gnome.pickerFacts?.rows.count == 5)
      let shots = palette("palette-priority", gnome: gnome, height: 250)
      Expect.rendered(shots, width: Int(Metric.paletteWidth) + 32, height: 250, minInk: 0.005)
    }

    @Test func searchingNarrowsTheRowsAndANoMatchSaysSo() {
      let gnome = Fixture.gnome(open: "TB-4")
      gnome.perform(.changeStatus)
      gnome.setPickerSearch("in")
      #expect(gnome.pickerFacts?.rows.map(\.label).count == 2)
      let narrowed = palette("palette-status-search", gnome: gnome, height: 160)
      Expect.rendered(narrowed, width: Int(Metric.paletteWidth) + 32, height: 160, minInk: 0.005)
      gnome.setPickerSearch("zzz")
      let none = palette("palette-status-empty", gnome: gnome, height: 130)
      Expect.rendered(none, width: Int(Metric.paletteWidth) + 32, height: 130, minInk: 0.002)
    }
  }
}

extension GnomeUISuite {
  /// The palette's keys, typed into a live offscreen window: the search field has focus, arrows move the highlight, a digit
  /// picks its row, Return picks the highlighted one.
  @MainActor
  @Suite("Palette keys")
  struct PaletteKeys {
    @MainActor
    private final class KeyHost {
      let window: TestKeyWindow
      let hosting: NSHostingView<AnyView>

      init(gnome: Gnome) {
        _ = NSApplication.shared
        hosting = NSHostingView(rootView: AnyView(PaletteView().environment(gnome).frame(width: 320, height: 360)))
        hosting.frame = CGRect(x: 0, y: 0, width: 320, height: 360)
        window = TestKeyWindow(
          contentRect: CGRect(x: -30_000, y: -30_000, width: 320, height: 360), styleMask: [.borderless],
          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderFrontRegardless()
        settle(0.5)
      }

      func settle(_ seconds: TimeInterval = 0.2) {
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
      }

      func press(_ characters: String, keyCode: UInt16) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
          guard
            let event = NSEvent.keyEvent(
              with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
              windowNumber: window.windowNumber, context: nil, characters: characters,
              charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)
          else { preconditionFailure("could not make a key event") }
          window.sendEvent(event)
        }
        settle()
      }

      func close() { window.orderOut(nil) }
    }

    @Test(.tags(.timing)) func theSearchFieldTakesFocusWhenThePaletteOpens() {
      let gnome = Fixture.gnome(open: "TB-4")
      gnome.perform(.changeStatus)
      let host = KeyHost(gnome: gnome)
      defer { host.close() }
      #expect(host.window.firstResponder is NSText, "the search field's editor is first responder")
    }

    @Test(.tags(.timing)) func downArrowMovesTheHighlightAndReturnPicks() {
      let gnome = Fixture.gnome(open: "TB-4")  // Todo: the highlight starts on it (row 2)
      gnome.perform(.changeStatus)
      let host = KeyHost(gnome: gnome)
      defer { host.close() }
      #expect(gnome.pickerFacts?.rows.firstIndex(where: \.isHighlighted) == 1)
      host.press(String(UnicodeScalar(NSDownArrowFunctionKey)!), keyCode: 125)
      #expect(gnome.pickerFacts?.rows.firstIndex(where: \.isHighlighted) == 2, "down moved it to In Progress")
      host.press("\r", keyCode: 36)
      #expect(gnome.picker == nil)
      #expect(gnome.index.card(Fixture.issue(4))?.status == .inProgress)
    }

    @Test(.tags(.timing)) func typingFiltersTheRowsAndAnArrowWorksOnWhatIsLeft() {
      let gnome = Fixture.gnome(open: "TB-4")
      gnome.perform(.changeStatus)
      let host = KeyHost(gnome: gnome)
      defer { host.close() }
      host.press("d", keyCode: 2)
      #expect(gnome.picker?.search == "d", "a letter is text")
      // "d" is in Todo, Done, Canceled and Duplicate (the English names count too)
      let expected: [PickerValue] = [.status(.todo), .status(.done), .status(.canceled), .status(.duplicate)]
      #expect(gnome.pickerFacts?.rows.map(\.value) == expected)
      host.press(String(UnicodeScalar(NSUpArrowFunctionKey)!), keyCode: 126)
      #expect(gnome.pickerFacts?.rows.map(\.value) == expected, "an arrow moves the highlight, never the rows")
    }

    @Test(.tags(.timing)) func aDigitPicksItsRowWithoutTypingIt() {
      let gnome = Fixture.gnome(open: "TB-4")
      gnome.perform(.changeStatus)
      let host = KeyHost(gnome: gnome)
      defer { host.close() }
      host.press("5", keyCode: 23)
      #expect(gnome.picker == nil)
      #expect(gnome.index.card(Fixture.issue(4))?.status == .done, "5 is Done")
    }
  }
}
