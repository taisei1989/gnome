// The palette inside the real main window: a sheet bound to `gnome.picker` (rule U3), which the bare-key router ignores
// while it is attached (K1), and which every close path of the model takes down.

import AppKit
import GnomeDesign
import GnomeModel
import SwiftUI
import Testing

@testable import GnomeUI

extension GnomeUISuite {
  @MainActor
  @Suite("Palette in the window")
  struct PaletteInTheWindow {
    private func host(_ gnome: Gnome) -> Snapshot.WindowHost {
      Snapshot.WindowHost(
        content: MainWindow().environment(gnome), size: CGSize(width: 1100, height: 700), mode: .light,
        wait: .fixed(0.6))
    }

    /// The sheet's own window drawn as the system draws it (its material, its corners), for a human to look at.
    @Test(.tags(.timing)) func theSheetWindowOfThePaletteIsDrawnBySystemChrome() {
      for mode in Snapshot.plainModes {
        let gnome = Fixture.gnome(open: "TB-4")
        let window = Snapshot.WindowHost(
          content: MainWindow().environment(gnome), size: CGSize(width: 1100, height: 700), mode: mode,
          wait: .fixed(0.6))
        defer { window.close() }
        gnome.perform(.changeStatus)
        window.settle(1.0)
        guard let sheet = window.window.attachedSheet, let frameView = sheet.contentView?.superview else {
          Issue.record("no attached sheet")
          return
        }
        let rep = Snapshot.bitmap(of: frameView)
        Snapshot.write(rep, name: "palette-sheet-window", mode: mode)
        #expect(rep.pixelsWide >= Int(Metric.paletteWidth), "the sheet is at least the palette's width")
      }
    }

    @Test(.tags(.timing)) func openingThePaletteAttachesASheetAndAPickClosesIt() {
      let gnome = Fixture.gnome(open: "TB-4")
      let window = host(gnome)
      defer { window.close() }
      #expect(window.window.attachedSheet == nil)
      gnome.perform(.changePriority)
      window.settle(1.0)
      #expect(window.window.attachedSheet != nil, "the palette is a sheet of the main window")
      gnome.pickByDigit(2)
      window.settle(1.0)
      #expect(window.window.attachedSheet == nil)
      #expect(gnome.index.card(Fixture.issue(4))?.priority == .high)
    }

    @Test(.tags(.timing)) func dismissingThePaletteFromTheModelClosesTheSheet() {
      let gnome = Fixture.gnome(open: "TB-4")
      let window = host(gnome)
      defer { window.close() }
      gnome.perform(.changeStatus)
      window.settle(1.0)
      #expect(window.window.attachedSheet != nil)
      gnome.dismissPicker()
      window.settle(1.0)
      #expect(window.window.attachedSheet == nil, "Escape and a click outside end in `dismissPicker`")
    }
  }
}
