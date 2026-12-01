// Snapshots (rule A17) of the "Hidden columns" panel: collapsed rows, an expanded row, and the board with its panel.

import AppKit
import GnomeDesign
import GnomeModel
import SwiftUI
import Testing

@testable import GnomeUI

extension GnomeUISuite {
  @MainActor
  @Suite("Hidden columns panel")
  struct HiddenPanelSnapshots {
    private func panelShots(_ name: String, gnome: Gnome, height: Int = 360) -> [Snapshot.Shot] {
      guard let panel = gnome.hiddenPanel else { preconditionFailure("no hidden status") }
      return Snapshot.captureAll(name, size: CGSize(width: Int(Metric.hiddenPanelWidth) + 32, height: height)) {
        OnBoard(gnome) { HiddenColumnsPanel(panel: panel).frame(height: CGFloat(height - 32)) }
      }
    }

    @Test func collapsedRowsShowGlyphNameCountAndTheShowButton() {
      let gnome = Fixture.gnome(board: .withEveryStatus)
      #expect(gnome.hiddenPanel?.rows.map(\.status) == [.canceled, .duplicate])
      let shots = panelShots("hidden-panel", gnome: gnome, height: 200)
      Expect.rendered(shots, width: Int(Metric.hiddenPanelWidth) + 32, height: 200, minInk: 0.005)
    }

    @Test func anExpandedRowListsItsIssuesAsOneLineRows() {
      let gnome = Fixture.gnome(board: .withEveryStatus)
      gnome.setHiddenRowExpanded(.canceled, true)
      #expect(gnome.hiddenPanel?.rows.first?.cards.count == 2)
      let shots = panelShots("hidden-panel-expanded", gnome: gnome, height: 260)
      Expect.rendered(shots, width: Int(Metric.hiddenPanelWidth) + 32, height: 260, minInk: 0.005)
    }

    @Test func aDropOnARowShowsTheColumnDropLook() {
      let gnome = Fixture.gnome(board: .withEveryStatus)
      guard let row = gnome.hiddenPanel?.rows.first else { return }
      let shots = Snapshot.captureAll(
        "hidden-panel-row", size: CGSize(width: Int(Metric.hiddenPanelWidth) + 32, height: 120)
      ) {
        OnBoard(gnome) { HiddenStatusRow(row: row) }
      }
      Expect.rendered(shots, width: Int(Metric.hiddenPanelWidth) + 32, height: 120, minInk: 0.002)
    }

    @Test func theBoardDrawsItsPanelAfterTheVisibleColumns() {
      let gnome = Fixture.gnome(board: .withEveryStatus)
      gnome.perform(.hideColumn(.inReview))
      gnome.perform(.hideColumn(.done))
      gnome.setHiddenRowExpanded(.done, true)
      let shots = Snapshot.captureAll(
        "board-hidden-panel", modes: Snapshot.plainModes, size: CGSize(width: 1048, height: 640)
      ) {
        OnBoard(gnome, padding: 0) { BoardView() }.frame(width: 1048, height: 640)
      }
      Expect.rendered(shots, width: 1048, height: 640, minInk: 0.01)
    }
  }
}
