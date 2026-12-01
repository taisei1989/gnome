// Snapshots (rule A17) of the active-filter bar and the custom-range popover; the Filter menu itself is a system menu (its
// items are checked as values: `FilterFacts` in the model tests, the toolbar button in the main-window snapshots).

import AppKit
import GnomeDesign
import GnomeModel
import SwiftUI
import Testing

@testable import GnomeUI

extension GnomeUISuite {
  @MainActor
  @Suite("Filter")
  struct FilterSnapshots {
    private func filtered() -> Gnome {
      let gnome = Fixture.gnome(board: .withEveryStatus)
      gnome.setStatusFilter(.todo, selected: true)
      gnome.setStatusFilter(.inProgress, selected: true)
      gnome.setPriorityFilter(.urgent, selected: true)
      if let label = gnome.index.labelOptions.first { gnome.setLabelFilter(label.key, selected: true) }
      gnome.setCreatedPreset(.pastWeek)
      return gnome
    }

    @Test func theBarShowsOneChipPerActiveFacetAndAClearButton() {
      let gnome = filtered()
      #expect(gnome.filterFacts.chips.map(\.facet) == [.status, .priority, .label, .created])
      let shots = Snapshot.captureAll("filter-bar", size: CGSize(width: 900, height: 60)) {
        OnBoard(gnome, padding: 0) { FilterBar() }
      }
      Expect.rendered(shots, width: 900, height: 60, minInk: 0.005)
    }

    @Test func aCustomRangeChipAndANarrowBarWrap() {
      let gnome = filtered()
      gnome.setCreatedRange(from: LocalDay(year: 2026, month: 11, day: 1), to: LocalDay(year: 2026, month: 11, day: 30))
      let narrow = Snapshot.captureAll("filter-bar-narrow", size: CGSize(width: 420, height: 100)) {
        OnBoard(gnome, padding: 0) { FilterBar() }
      }
      Expect.rendered(narrow, width: 420, height: 100, minInk: 0.005)
    }

    @Test func theCustomRangePopoverHasTwoDateFieldsAndApplyCancel() {
      let gnome = filtered()
      gnome.setCreatedRange(from: LocalDay(year: 2026, month: 11, day: 1), to: nil)
      let facts = gnome.filterFacts
      let shots = Snapshot.captureAll("filter-custom-range", size: CGSize(width: 320, height: 150)) {
        OnBoard(gnome, padding: 0) {
          CustomRangeEditor(facts: facts, clock: gnome.clock, isPresented: .constant(true))
        }
      }
      Expect.rendered(shots, width: 320, height: 150, minInk: 0.005)
    }
  }
}
