// Snapshots (rule A17) of the board's content components: cards in every state, column header, column drop target,
// chip rows, the sidebar, the error state and the toast. Light, dark and dark Increase Contrast at 1x.

import AppKit
import GnomeDesign
import GnomeModel
import SwiftUI
import Testing

@testable import GnomeUI

extension GnomeUISuite {
  @MainActor
  @Suite("Board components")
  struct BoardSnapshots {
    private let gutter = 16

    /// A card (TB-3: overdue due, two links, two tags) in `gnome`, 232 wide in a 16 pt gutter.
    private func cardShots(
      _ name: String, number: Int = 3, height: Int = 160, gnome: Gnome = Fixture.gnome(),
      style: (selected: Bool, fresh: Bool, lifted: Bool)? = nil
    ) -> [Snapshot.Shot] {
      let card = Fixture.card(number, in: gnome)
      return Snapshot.captureAll(name, size: CGSize(width: 264, height: height)) {
        OnBoard(gnome) {
          if let style {
            Button {
            } label: {
              CardContent(card: card)
            }
            .buttonStyle(.card(selected: style.selected, fresh: style.fresh, lifted: style.lifted))
            .frame(width: Metric.columnMinWidth)
          } else {
            // An offscreen window is never key, and an inactive window draws a prominent button gray.
            CardView(card: card).frame(width: Metric.columnMinWidth).environment(\.controlActiveState, .key)
          }
        }
      }
    }

    @Test func cardRest() {
      let shots = cardShots("card-rest")
      Expect.rendered(shots, width: 264, height: 160)
      for shot in shots {
        Expect.pixel(shot, x: 4, y: 4, is: .bg, "board background")
        Expect.pixel(shot, x: 120, y: gutter + 4, is: .card, "card fill in the top padding")
        Expect.pixel(shot, x: 120, y: gutter, is: .border, "1 pt border")
        Expect.pixel(shot, x: gutter, y: 60, is: .border, "left border")
        // TB-3 is overdue (due 11/29 14:30 at 11/30 09:00): the due label is --danger.
        Expect.contains(
          shot, .danger, in: CGRect(x: 120, y: 20, width: 130, height: 24), tolerance: 0.12, "overdue due label")
        // two tag chips: bug (palette 4) and board (palette 6)
        Expect.containsSwatch(shot, index: PreviewBoardPalette.bug, in: CGRect(x: 20, y: 70, width: 120, height: 40))
      }
    }

    @Test func onlyTodoCardsOfferTheHandOffAtTheBottomLeadingCorner() {
      // The same card (TB-4, Todo) before and after it starts: accent fill only while it is Todo. A Backlog card is the
      // compact one (title and labels only) and has no button.
      let started = Fixture.gnome()
      started.setStatus(Fixture.issue(4), .inProgress)
      let corner = CGRect(x: 16, y: 70, width: 98, height: 86)
      for shot in cardShots("card-handoff-todo", number: 4, height: 160) {
        Expect.contains(shot, .accent, in: corner, tolerance: 0.06, "card-handoff-todo hand-off button")
      }
      for shot in cardShots("card-handoff-backlog", number: 1, height: 160) {
        let accent = Snapshot.resolve(GnomeColor.accent.nsColor, in: shot.mode)
        #expect(!shot.contains(accent, in: corner, tolerance: 0.06), "\(shot.mode): a Backlog card has no button")
      }
      for shot in cardShots("card-handoff-started", number: 4, height: 160, gnome: started) {
        let accent = Snapshot.resolve(GnomeColor.accent.nsColor, in: shot.mode)
        #expect(!shot.contains(accent, in: corner, tolerance: 0.06), "\(shot.mode): an In Progress card has no button")
      }
    }

    @Test func aBacklogCardShowsOnlyItsTitleAndLabelsAndIsShorterThanTheOthers() {
      // TB-1 is Backlog with a priority (Low), a due, a link and a label: all of that but the label stays off the card.
      let gnome = Fixture.gnome()
      let backlog = Fixture.card(1, in: gnome)
      #expect(backlog.status == .backlog && backlog.priority != nil && backlog.due != nil && !backlog.links.isEmpty)
      let shots = cardShots("card-backlog-compact", number: 1, height: 110)
      Expect.rendered(shots, width: 264, height: 110)
      for shot in shots {
        // the label chip's dot is there; the due's danger colour (TB-1's due is in the future, so check the link tile and
        // the id row instead): nothing but the title and the chip row, so the card ends right under the chips
        Expect.containsSwatch(
          shot, index: TagPalette.index(for: "design"), in: CGRect(x: 16, y: 16, width: 140, height: 90))
      }
      // the same issue as a Todo card is taller: it adds the id row, the due, the link and the hand-off button
      let compactHeight = Self.cardHeight(of: shots[0])
      let normal = Fixture.gnome()
      normal.setStatus(Fixture.issue(1), .todo)
      let tall = Self.cardHeight(of: cardShots("card-backlog-as-todo", number: 1, height: 220, gnome: normal)[0])
      #expect(tall > compactHeight + 50, "\(tall) vs \(compactHeight)")
      // a one-line title and one chip: 6 + 19 + 4 + 22 + 6 plus the borders
      let oneLine = Self.cardHeight(of: cardShots("card-backlog-one-line", number: 2, height: 96)[0])
      #expect(oneLine < 64, "a one-line Backlog card is \(oneLine) pt")
    }

    /// The height of the card in a 16 pt gutter: rows from the top border down to the last row that is not the board's.
    private static func cardHeight(of shot: Snapshot.Shot) -> Int {
      let bg = Snapshot.resolve(GnomeColor.bg.nsColor, in: shot.mode)
      var last = 16
      for y in 16..<shot.pixelsHigh where !shot.color(x: 40, y: y).isClose(to: bg, tolerance: 0.004) { last = y }
      return last - 16 + 1
    }

    @Test func aCardWithAPriorityLeadsItsIdRowWithTheGlyph() {
      // TB-3 (Urgent) and TB-7 (High): the glyph is the first thing of the id row (a 14 pt box after the 12 pt padding),
      // then a 6 pt gap and the id text. TB-4 has no priority: its id text starts at the padding.
      let idRow = CGRect(x: 28, y: 28, width: 40, height: 16)
      for (number, name) in [(3, "card-priority-urgent"), (7, "card-priority-high")] {
        for shot in cardShots(name, number: number, height: 130) {
          let card = Snapshot.resolve(GnomeColor.card.nsColor, in: shot.mode)
          func ink(_ rect: CGRect) -> Int {
            shot.pixels(in: rect).filter { !$0.isClose(to: card, tolerance: 0.1) }.count
          }
          #expect(ink(CGRect(x: 28, y: 28, width: 14, height: 14)) > 12, "\(name) \(shot.mode): the glyph is drawn")
          #expect(ink(CGRect(x: 43, y: 28, width: 4, height: 16)) == 0, "\(name) \(shot.mode): the gap before the id")
          #expect(ink(idRow) > 0)
        }
      }
      for shot in cardShots("card-priority-none", number: 4, height: 130) {
        let card = Snapshot.resolve(GnomeColor.card.nsColor, in: shot.mode)
        let first = shot.pixels(in: CGRect(x: 28, y: 28, width: 6, height: 16)).filter {
          !$0.isClose(to: card, tolerance: 0.1)
        }
        #expect(!first.isEmpty, "\(shot.mode): the id text starts at the padding when there is no priority")
      }
    }

    @Test func cardSelectedUsesTheAccentBorder() {
      let gnome = Fixture.gnome(open: "TB-3")
      let shots = cardShots("card-selected", gnome: gnome)
      Expect.rendered(shots, width: 264, height: 160)
      for shot in shots {
        Expect.pixel(shot, x: 120, y: gutter, is: .accent, "selected border")
        Expect.pixel(shot, x: gutter, y: 60, is: .accent, "selected left border")
        Expect.pixel(shot, x: 120, y: gutter + 4, is: .card, "fill unchanged")
      }
    }

    @Test func cardFreshHaloIsTwoPointsOutsideTheBorder() {
      let shots = cardShots("card-fresh", style: (false, true, false))
      Expect.rendered(shots, width: 264, height: 160)
      for shot in shots {
        Expect.pixel(shot, x: 120, y: gutter - 1, is: .accent, "halo, inner row")
        Expect.pixel(shot, x: 120, y: gutter - 2, is: .accent, "halo, outer row")
        Expect.pixel(shot, x: 120, y: gutter, is: .border, "border stays")
      }
    }

    @Test func cardLiftedIsDimmedTo40Percent() {
      let shots = cardShots("card-lifted", style: (false, false, true))
      Expect.rendered(shots, width: 264, height: 160)
      for shot in shots {
        let bg = Snapshot.resolve(GnomeColor.bg.nsColor, in: shot.mode)
        let card = Snapshot.resolve(GnomeColor.card.nsColor, in: shot.mode)
        let expected = Snapshot.SRGB(
          r: 0.4 * card.r + 0.6 * bg.r, g: 0.4 * card.g + 0.6 * bg.g, b: 0.4 * card.b + 0.6 * bg.b)
        #expect(shot.color(x: 120, y: gutter + 4).isClose(to: expected, tolerance: 0.02), "\(shot.mode): 0.4 opacity")
      }
    }

    @Test func cardsWithChecklistAgentAndLongTitle() {
      // TB-5: agent glyph, checklist 2/5, due 明日 10:00, three links; TB-6: checklist 3/3 (done glyph); TB-9: long title
      // that wraps and four tags (the last one truncates at 180 pt).
      let tb5 = cardShots("card-checklist-agent", number: 5, height: 190)
      Expect.rendered(tb5, width: 264, height: 190)
      let tb6 = cardShots("card-checklist-complete", number: 6, height: 110)
      Expect.rendered(tb6, width: 264, height: 110)
      let tb9 = cardShots("card-long-title", number: 9, height: 190)
      Expect.rendered(tb9, width: 264, height: 190)
      for shot in tb5 {
        // the due is tomorrow, not overdue: no danger pixel in the meta row
        let danger = Snapshot.resolve(GnomeColor.danger.nsColor, in: shot.mode)
        #expect(
          !shot.contains(danger, in: CGRect(x: 100, y: 20, width: 150, height: 24), tolerance: 0.05),
          "\(shot.mode): TB-5 is not overdue")
      }
    }

    @Test func columnHeadersShowGlyphNameCountAndPlus() {
      let gnome = Fixture.gnome()
      // the reference's four columns: the glyph rows below are checked by position
      let statuses: [StatusID] = [.backlog, .todo, .inProgress, .done]
      let shots = Snapshot.captureAll("column-headers", size: CGSize(width: 264, height: 4 * 36 + 32)) {
        OnBoard(gnome) {
          VStack(spacing: 0) {
            ForEach(statuses) { status in
              ColumnHeader(status: status, count: gnome.index.column(status, matching: gnome.filter).count)
                .frame(width: Metric.columnMinWidth)
            }
          }
        }
      }
      Expect.rendered(shots, width: 264, height: 4 * 36 + 32)
      for shot in shots {
        // In Progress (row 3) draws its glyph in --warn; Done (row 4) in the fixed accent fill.
        Expect.contains(
          shot, .warn, in: CGRect(x: 16, y: 16 + 72, width: 24, height: 36), tolerance: 0.1, "in-progress glyph")
        Expect.contains(
          shot, .accent, in: CGRect(x: 16, y: 16 + 108, width: 24, height: 36), tolerance: 0.1, "done glyph")
      }
    }

    @Test func columnDropTargetShowsTheCardHoverFillAndStrongBorder() {
      let gnome = Fixture.gnome()
      let card = Fixture.card(4, in: gnome)
      let rest = Snapshot.captureAll("column-rest", size: CGSize(width: 264, height: 200)) {
        OnBoard(gnome) { column(card, target: false, gnome: gnome) }
      }
      let over = Snapshot.captureAll("column-drop-target", size: CGSize(width: 264, height: 200)) {
        OnBoard(gnome) { column(card, target: true, gnome: gnome) }
      }
      Expect.rendered(rest, width: 264, height: 200)
      Expect.rendered(over, width: 264, height: 200)
      for shot in over {
        Expect.pixel(shot, x: 20, y: 20, is: .cardHover, "drop target fill")
        Expect.pixel(shot, x: 120, y: gutter, is: .borderStrong, "drop target border")
      }
      for shot in rest { Expect.pixel(shot, x: 20, y: 20, is: .bg, "no fill at rest") }
    }

    @ViewBuilder private func column(_ card: CardFacts, target: Bool, gnome: Gnome) -> some View {
      VStack(spacing: 0) {
        ColumnHeader(status: .todo, count: 1)
        CardView(card: card).padding(Metric.columnBodyPadding)
      }
      .frame(width: Metric.columnMinWidth, height: 168, alignment: .top)
      .columnSurface(isDropTarget: target)
    }

    @Test func fullColumnsRender() {
      let gnome = Fixture.gnome()
      for status in StatusID.allCases {
        let shots = Snapshot.captureAll(
          "column-\(status.label.lowercased().replacingOccurrences(of: " ", with: "-"))", modes: Snapshot.plainModes,
          size: CGSize(width: 264, height: 520)
        ) {
          OnBoard(gnome) { ColumnView(status: status).frame(width: Metric.columnMinWidth, height: 488) }
        }
        // the seed has no card in the statuses added later (D19): their columns are a header and an empty body
        let empty = gnome.index.column(status, matching: gnome.filter).cards.isEmpty
        Expect.rendered(shots, width: 264, height: 520, minInk: empty ? 0.003 : 0.01)
      }
    }

    @Test func chipRowsShowTagDotsFaviconsAndLetterTiles() {
      var board = PreviewBoard.seed
      board.favicons["github.com"] = Self.faviconPNG(0x24292f)
      let gnome = Gnome.preview(board)
      let shots = Snapshot.captureAll("chips", size: CGSize(width: 300, height: 120)) {
        OnBoard(gnome) {
          VStack(alignment: .leading, spacing: 10) {
            FlowLayout {
              ForEach(Fixture.card(9, in: gnome).tags, id: \.self) { tag in
                Chip {
                  TagDot(index: tag.paletteIndex)
                  Text(verbatim: tag.label).textRole(.chip)
                }
              }
            }
            .frame(width: 268)
            VStack(alignment: .leading, spacing: 2) {
              ForEach(Fixture.card(3, in: gnome).links, id: \.self) { CardLinkRow(link: $0) }
            }
            .frame(width: 268)
          }
        }
      }
      Expect.rendered(shots, width: 300, height: 120)
      for shot in shots {
        // the github.com favicon is the generated 0x24292f PNG, not the letter tile
        #expect(
          shot.contains(
            Snapshot.SRGB(hex: 0x24292f), in: CGRect(x: 16, y: 56, width: 140, height: 60), tolerance: 0.03),
          "\(shot.mode): favicon image drawn")
      }
    }

    @Test func sidebarShowsWorkspaceIssuesAndSettingsButNoLabelList() {
      let gnome = Fixture.gnome()
      let plain = Snapshot.captureAll("sidebar", size: CGSize(width: 232, height: 460)) { Sidebar().environment(gnome) }
      Expect.rendered(plain, width: 232, height: 460)
      for shot in plain {
        // labels are not listed here (the toolbar's Filter menu does that job): below the Issues row there is room and no
        // label dot, whatever labels the board has
        Expect.lacksSwatches(shot, in: CGRect(x: 0, y: 130, width: 232, height: 250))
      }
    }

    @Test func theSidebarOffersAnAvailableUpdateAboveSettings() {
      var board = PreviewBoard.seed
      board.update = .available(UpdateOfferFacts(version: "1.0.1", notes: "- fixed things", published: "2026-12-01"))
      let offered = Snapshot.captureAll("sidebar-update", size: CGSize(width: 232, height: 460)) {
        Sidebar().environment(Gnome.preview(board))
      }
      Expect.rendered(offered, width: 232, height: 460)
      let plain = Snapshot.captureAll(
        "sidebar-update-none", modes: Snapshot.plainModes, size: CGSize(width: 232, height: 460)
      ) {
        Sidebar().environment(Fixture.gnome())
      }
      for (shot, base) in zip(offered.filter { $0.mode != .darkHighContrast }, plain) {
        // the accent-coloured row sits in the footer, above the 設定 link; without an offer that area has no accent
        let footer = CGRect(x: 0, y: 360, width: 232, height: 100)
        Expect.contains(shot, .accent, in: footer, tolerance: 0.12, "the offer row")
        #expect(
          !base.contains(Snapshot.resolve(GnomeColor.accent.nsColor, in: base.mode), in: footer, tolerance: 0.12),
          "\(base.mode): no offer, no accent in the footer")
      }
    }

    @Test func fileAccessErrorIsAContentUnavailableView() {
      let shots = Snapshot.captureAll("board-error", size: CGSize(width: 600, height: 360)) {
        BoardUnavailable(reason: "Operation not permitted") {}.background(GnomeColor.bg.color)
      }
      Expect.rendered(shots, width: 600, height: 360, minInk: 0.002)
    }

    @Test func toastCapsuleOverTheBoard() {
      let gnome = Fixture.gnome()
      gnome.attention.show("T3 Code でスレッドを開始しました")
      let shots = Snapshot.captureAll(
        "toast-over-board", modes: Snapshot.plainModes, size: CGSize(width: 720, height: 360)
      ) {
        ZStack(alignment: .bottom) {
          BoardView().background(GnomeColor.bg.color)
          ToastHost()
        }
        .environment(gnome)
      }
      Expect.rendered(shots, width: 720, height: 360)
      #expect(gnome.attention.toast?.text == "T3 Code でスレッドを開始しました")
    }

    // MARK: Helpers

    /// A 16 x 16 solid favicon PNG.
    static func faviconPNG(_ hex: UInt32) -> Data {
      let color = NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
        blue: CGFloat(hex & 0xff) / 255, alpha: 1)
      let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
        color.setFill()
        rect.fill()
        return true
      }
      guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return Data() }
      return rep.representation(using: .png, properties: [:]) ?? Data()
    }
  }
}

/// The tag palette slots of the seed tags (`TagPalette.index(for:)`), so a test names the swatch it expects.
enum PreviewBoardPalette {
  @MainActor static var bug: Int { TagPalette.index(for: "bug") }
  @MainActor static var links: Int { TagPalette.index(for: "links") }
}
