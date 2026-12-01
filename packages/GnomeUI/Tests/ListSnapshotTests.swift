// Snapshots (rule A17) of the List layout: a row (rest, selected, no priority, many labels, narrow), a group header, and the
// whole list with its hidden groups collapsed. Light, dark and dark Increase Contrast at 1x.

import AppKit
import GnomeDesign
import GnomeModel
import SwiftUI
import Testing

@testable import GnomeUI

extension GnomeUISuite {
  @MainActor
  @Suite("List layout")
  struct ListSnapshots {
    private let gutter = 16

    private func listGnome(board: PreviewBoard = .withEveryStatus, open id: String? = nil) -> Gnome {
      let gnome = Fixture.gnome(open: id, board: board)
      gnome.perform(.setLayout(.list))
      return gnome
    }

    private func rowShots(
      _ name: String, number: Int, width: Int = 720, selected: Bool = false, gnome: Gnome? = nil
    ) -> [Snapshot.Shot] {
      let gnome = gnome ?? Fixture.gnome(board: .withEveryStatus)
      let card = Fixture.card(number, in: gnome)
      return Snapshot.captureAll(name, size: CGSize(width: width, height: 2 * gutter + Int(Metric.listRowHeight))) {
        OnBoard(gnome) { ListRow(card: card, selected: selected).environment(\.controlActiveState, .key) }
      }
    }

    @Test func aRowShowsPriorityStatusTitleChipsDueAndCreatedDate() {
      // TB-3: Urgent, Todo, two labels, an overdue due (11/29 14:30), created 11/26.
      let shots = rowShots("list-row", number: 3)
      Expect.rendered(shots, width: 720, height: 2 * gutter + Int(Metric.listRowHeight), minInk: 0.01)
      for shot in shots {
        // the overdue due is --danger, the label dots are palette swatches
        Expect.contains(
          shot, .danger, in: CGRect(x: 420, y: 16, width: 280, height: 32), tolerance: 0.12, "overdue due")
        Expect.containsSwatch(
          shot, index: TagPalette.index(for: "bug"), in: CGRect(x: 300, y: 16, width: 360, height: 32))
        // the row at rest has the board's background; the created date column is right aligned at the row's edge
        Expect.pixel(shot, x: 4, y: 32, is: .bg, "gutter")
        Expect.pixel(shot, x: 400, y: gutter + 1, is: .bg, "no border at rest")
      }
    }

    @Test func theSelectedRowHasTheCardsAccentBorder() {
      let shots = rowShots("list-row-selected", number: 3, selected: true)
      for shot in shots {
        Expect.pixel(shot, x: 300, y: gutter, is: .accent, "selected border, top")
        Expect.pixel(shot, x: 300, y: gutter + Int(Metric.listRowHeight) - 1, is: .accent, "selected border, bottom")
        Expect.pixel(shot, x: 300, y: gutter + 3, is: .card, "selected fill")
      }
    }

    @Test func aRowWithNoPriorityDrawsTheDimmedDashesAndManyLabelsCollapseToAPlusN() {
      // TB-9 (Backlog, no priority) has four labels: three chips then +1.
      let shots = rowShots("list-row-many-labels", number: 9)
      Expect.rendered(shots, width: 720, height: 2 * gutter + Int(Metric.listRowHeight), minInk: 0.01)
      let gnome = Fixture.gnome(board: .withEveryStatus)
      #expect(Fixture.card(9, in: gnome).tags.count == 4 && Fixture.card(9, in: gnome).priority == nil)
    }

    @Test func aNarrowRowDropsTheChipsBeforeTheTitleIsCut() {
      let wide = rowShots("list-row-wide-tb7", number: 7, width: 720)
      let narrow = rowShots("list-row-narrow-tb7", number: 7, width: 330)
      Expect.rendered(narrow, width: 330, height: 2 * gutter + Int(Metric.listRowHeight), minInk: 0.005)
      for (shot, full) in zip(narrow, wide) {
        // the `links` label chip of TB-7 (palette swatch) is on the wide row and gone from the narrow one
        let swatch = TagPalette.index(for: "links")
        Expect.containsSwatch(full, index: swatch, in: CGRect(x: 0, y: 16, width: 720, height: 32))
        let swatches: [UInt32] = [0xe5484d, 0xf76b15, 0xf2c94c, 0x30a46c, 0x12a594, 0x3e63dd, 0x8e4ec6, 0xd6409f]
        #expect(
          !shot.contains(
            Snapshot.SRGB(hex: swatches[swatch]), in: CGRect(x: 0, y: 16, width: 330, height: 32), tolerance: 0.04),
          "\(shot.mode): no chip on the narrow row")
      }
    }

    @Test func aGroupHeaderShowsDisclosureGlyphNameCountAndPlus() {
      let gnome = listGnome()
      let groups = gnome.listGroups
      let shots = Snapshot.captureAll("list-group-headers", size: CGSize(width: 520, height: 2 * gutter + 3 * 36)) {
        OnBoard(gnome) {
          VStack(spacing: 0) {
            ForEach(groups.filter { [.inProgress, .done, .canceled].contains($0.status) }) {
              ListGroupHeader(group: $0)
            }
          }
        }
      }
      Expect.rendered(shots, width: 520, height: 2 * gutter + 3 * 36, minInk: 0.005)
      for shot in shots {
        Expect.contains(
          shot, .warn, in: CGRect(x: 16, y: 16, width: 60, height: 36), tolerance: 0.1, "In Progress glyph")
        Expect.contains(shot, .accent, in: CGRect(x: 16, y: 52, width: 60, height: 36), tolerance: 0.1, "Done glyph")
      }
    }

    @Test func theWholeListGroupsByStatusAndKeepsHiddenStatusesCollapsedAtTheEnd() {
      let gnome = listGnome(board: .withOldCompletions)
      let groups = gnome.listGroups
      // visible groups in column order, then the hidden ones; Canceled and Duplicate have no issue here, so no group
      #expect(groups.map(\.status) == [.backlog, .todo, .inProgress, .done])
      let shots = Snapshot.captureAll("list-view", modes: Snapshot.plainModes, size: CGSize(width: 900, height: 700)) {
        OnBoard(gnome, padding: 0) { ListView() }.frame(width: 900, height: 700)
      }
      Expect.rendered(shots, width: 900, height: 700, minInk: 0.01)

      let every = listGnome()
      #expect(
        every.listGroups.map(\.status) == [.backlog, .todo, .inProgress, .inReview, .done, .canceled, .duplicate])
      #expect(every.listGroups.suffix(2).allSatisfy { $0.isCollapsed }, "the hidden statuses start collapsed")
      let full = Snapshot.captureAll(
        "list-view-every-status", modes: Snapshot.plainModes, size: CGSize(width: 900, height: 700)
      ) {
        OnBoard(every, padding: 0) { ListView() }.frame(width: 900, height: 700)
      }
      Expect.rendered(full, width: 900, height: 700, minInk: 0.01)
    }

    @Test func aCollapsedGroupDrawsOnlyItsHeader() {
      let gnome = listGnome()
      let todoRows = gnome.listGroups.first { $0.status == .todo }?.cards.count ?? 0
      #expect(todoRows == 3)
      gnome.setListGroupCollapsed(.todo, true)
      let collapsed = Snapshot.captureAll(
        "list-view-todo-collapsed", modes: Snapshot.plainModes, size: CGSize(width: 900, height: 700)
      ) {
        OnBoard(gnome, padding: 0) { ListView() }.frame(width: 900, height: 700)
      }
      Expect.rendered(collapsed, width: 900, height: 700, minInk: 0.01)
    }
  }
}
