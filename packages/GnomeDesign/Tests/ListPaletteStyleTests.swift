import AppKit
import SwiftUI
import Testing

@testable import GnomeDesign

// A17 for the components the Linear-style board added: the List row, the palette row, the compact Backlog card, the
// disclosure and checkmark symbols, the filter chip and the menu dot. PNGs land in <repo>/.build/ui-snapshots/design/.

private let looks: [SnapshotLook] = [.light, .dark]

private func blend(_ top: RGBA, over bottom: RGBA, alpha: Double) -> RGBA {
  func mix(_ a: Int, _ b: Int) -> Int { Int((Double(a) * alpha + Double(b) * (1 - alpha)).rounded()) }
  return RGBA(red: mix(top.red, bottom.red), green: mix(top.green, bottom.green), blue: mix(top.blue, bottom.blue))
}

@MainActor
struct ListPaletteStyleTests {
  // MARK: List row

  private struct ListRows: View {
    var body: some View {
      VStack(spacing: 10) {
        ForEach(
          [
            ("rest", false, nil as ForcedInteraction?, true), ("hover", false, .hover, true),
            ("pressed", false, .pressed, true), ("selected", true, nil, true), ("selected+hover", true, .hover, true),
            ("disabled", false, nil, false),
          ],
          id: \.0
        ) { item in
          Button {
          } label: {
            HStack(spacing: 8) {
              GnomeGlyph.statusTodo.image(size: Metric.glyphStatus)
              Text(verbatim: "List row (\(item.0))").textRole(.body).lineLimit(1)
              Spacer(minLength: 0)
              Text(verbatim: "Nov 30").textRole(.meta).foregroundStyle(GnomeColor.tertiary.color)
            }
          }
          .buttonStyle(.listRow(selected: item.1)).environment(\.gnomeForcedInteraction, item.2).disabled(!item.3)
        }
      }
      .frame(width: 360)
    }
  }

  @Test(arguments: looks)
  func listRowStates(look: SnapshotLook) throws {
    let rep = try #require(Snapshots.render("list-row", look: look, width: 392, height: 280) { ListRows() })
    // six rows of 32 pt (Metric.listRowHeight), 10 pt apart
    func top(_ i: Int) -> Int { 16 + i * 42 }
    func fill(_ i: Int) -> RGBA? { rep.rgba(x: 16 + 180, y: top(i) + 4) }
    let bg = look.expected(.bg)
    #expect(fill(0)?.isClose(to: bg) == true, "rest is transparent")
    #expect(fill(1)?.isClose(to: look.expected(.cardHover)) == true, "hover \(String(describing: fill(1)))")
    #expect(fill(2)?.isClose(to: look.expected(.cardHover)) == true, "pressed")
    #expect(fill(3)?.isClose(to: look.expected(.card)) == true, "selected: the card fill")
    #expect(fill(4)?.isClose(to: look.expected(.cardHover)) == true, "selected + hover: hover fill")
    // the selected row carries the accent border at its left edge, hover or not; the rest do not
    func edge(_ i: Int) -> RGBA? { rep.rgba(x: 16, y: top(i) + 16) }
    #expect(edge(3)?.isClose(to: look.expected(.accent)) == true, "selected border")
    #expect(edge(4)?.isClose(to: look.expected(.accent)) == true, "selected border beats hover")
    #expect(edge(0)?.isClose(to: bg) == true, "no border at rest")
    #expect(edge(1)?.isClose(to: look.expected(.cardHover)) == true, "hover fills to the edge and draws no border")
    // full width and exactly the list row height
    #expect(rep.rgba(x: 16 + 358, y: top(1) + 4)?.isClose(to: look.expected(.cardHover)) == true, "full width")
    #expect(rep.rgba(x: 16 + 180, y: top(1) + Int(Metric.listRowHeight) + 2)?.isClose(to: bg) == true, "32 pt tall")
    // disabled: half opacity, and no hover
    #expect(fill(5)?.isClose(to: bg) == true)
  }

  // MARK: Palette row

  private struct PaletteRows: View {
    var body: some View {
      VStack(spacing: 4) {
        ForEach(
          [
            ("rest", false, nil as ForcedInteraction?, true), ("highlighted", true, nil, true),
            ("pressed", false, .pressed, true), ("disabled", true, nil, false),
          ],
          id: \.0
        ) { item in
          Button {
          } label: {
            HStack(spacing: 8) {
              GnomeGlyph.statusInProgress.image(size: Metric.glyphStatus)
              Text(verbatim: "Palette row (\(item.0))").textRole(.body)
              Spacer(minLength: 0)
              Text(verbatim: "3").textRole(.mono).foregroundStyle(GnomeColor.tertiary.color)
            }
          }
          .buttonStyle(.paletteRow(highlighted: item.1)).environment(\.gnomeForcedInteraction, item.2)
          .disabled(!item.3)
        }
      }
      .frame(width: Metric.paletteWidth - 12)
    }
  }

  @Test(arguments: looks)
  func paletteRowStates(look: SnapshotLook) throws {
    let rep = try #require(Snapshots.render("palette-row", look: look, width: 312, height: 170) { PaletteRows() })
    func fill(_ i: Int) -> RGBA? { rep.rgba(x: 16 + 120, y: 16 + i * 36 + 4) }
    let bg = look.expected(.bg)
    let lit = blend(look.expected(.accent), over: bg, alpha: Metric.paletteHighlightOpacity)
    #expect(fill(0)?.isClose(to: bg) == true, "rest")
    #expect(fill(1)?.isClose(to: lit, tolerance: 3) == true, "highlighted \(String(describing: fill(1))) vs \(lit)")
    #expect(fill(2)?.isClose(to: lit, tolerance: 3) == true, "pressed")
    #expect(fill(3)?.isClose(to: bg) == true, "disabled shows no highlight")
    // a row is `paletteRowHeight` tall and 4 pt apart from the next
    #expect(
      rep.rgba(x: 16 + 120, y: 16 + 36 + Int(Metric.paletteRowHeight) + 1)?.isClose(to: bg) == true, "32 pt tall")
  }

  // MARK: Compact Backlog card

  private struct CardPair: View {
    var body: some View {
      HStack(alignment: .top, spacing: 12) {
        ForEach([true, false], id: \.self) { compact in
          Button {
          } label: {
            Text(verbatim: "One line title").textRole(.cardTitle).foregroundStyle(GnomeColor.text.color)
          }
          .buttonStyle(.card(selected: false, fresh: false, lifted: false, compact: compact))
          .frame(width: 140)
        }
      }
    }
  }

  @Test(arguments: looks)
  func theCompactCardIsShorterByTheDifferenceOfItsPaddings(look: SnapshotLook) throws {
    let rep = try #require(Snapshots.render("card-compact", look: look, width: 320, height: 90) { CardPair() })
    func height(column x: Int) -> Int {
      let border = look.expected(.border)
      var first: Int?
      var last = 0
      for y in 0..<rep.pixelsHigh where rep.rgba(x: x, y: y)?.isClose(to: border, tolerance: 2) == true {
        first = first ?? y
        last = y
      }
      return last - (first ?? 0) + 1
    }
    let compact = height(column: 16 + 70)
    let normal = height(column: 16 + 140 + 12 + 70)
    let delta =
      Metric.cardPadding.top + Metric.cardPadding.bottom - Metric.backlogCardPadding.top
      - Metric.backlogCardPadding.bottom
    #expect(abs(CGFloat(normal - compact) - delta) <= 1, "compact \(compact), normal \(normal), expected \(delta) less")
    // the rest of the state table is the card's: hover and the selected border use the same colours
    #expect(rep.rgba(x: 16, y: 16 + compact / 2)?.isClose(to: look.expected(.border)) == true)
  }

  // MARK: Symbols, filter chip, menu dot

  @Test(arguments: looks)
  func symbolGlyphDrawsAtTheMetricSizeInTheForegroundColour(look: SnapshotLook) throws {
    let rep = try #require(
      Snapshots.render("symbol-glyph", look: look, width: 80, height: 50) {
        HStack(spacing: 12) {
          SymbolGlyph("chevron.right", size: Metric.disclosureGlyph, weight: .semibold)
          SymbolGlyph("checkmark", size: Metric.iconGlyph)
        }
        .foregroundStyle(GnomeColor.text.color)
      })
    let bg = look.expected(.bg)
    var ink = 0
    for y in 16..<34 {
      for x in 16..<60 where rep.rgba(x: x, y: y)?.isClose(to: bg, tolerance: 30) == false { ink += 1 }
    }
    #expect(ink > 15, "the symbols are drawn (\(ink) px)")
  }

  @Test(arguments: looks)
  func aFilterChipMayGrowPastTheLabelChipLimitButNotPastItsOwn(look: SnapshotLook) throws {
    func width(_ maxWidth: CGFloat) -> CGFloat {
      let chip = Chip(removeLabel: "x", maxWidth: maxWidth) {
        Text(verbatim: String(repeating: "ステータス: 進行中, ", count: 12))
      } remove: {
      }
      return NSHostingView(rootView: chip.fixedSize()).fittingSize.width
    }
    #expect(width(Metric.chipMaxWidth) <= Metric.chipMaxWidth)
    #expect(width(Metric.filterChipMaxWidth) > Metric.chipMaxWidth)
    #expect(width(Metric.filterChipMaxWidth) <= Metric.filterChipMaxWidth)
    let rep = try #require(
      Snapshots.render("chip-filter", look: look, width: 360, height: 60) {
        Chip(removeLabel: "Clear", maxWidth: Metric.filterChipMaxWidth) {
          Text(verbatim: "Status: Todo, In Progress, In Review").textRole(.chip)
        } remove: {
        }
      })
    #expect(rep.rgba(x: 16, y: 16 + 11)?.isClose(to: look.expected(.border), tolerance: 3) == true, "chip border")
  }

  @Test(arguments: looks)
  func theMenuDotIsTheSwatchInAFourteenPointSquare(look: SnapshotLook) throws {
    for index in 0..<TagPalette.count {
      let rep = render(
        NSImage(
          size: NSSize(width: 14, height: 14), flipped: false,
          drawingHandler: { rect in
            let image = TagDot.menuImageNSImage(index: index)
            image.draw(in: rect)
            return true
          }), points: 14, appearance: look.appearance)
      #expect(
        rep.rgba(x: 7, y: 7)?.isClose(to: RGBA(hex: TagPalette.swatches[index]), tolerance: 3) == true,
        "swatch \(index): \(String(describing: rep.rgba(x: 7, y: 7)))")
      #expect((rep.rgba(x: 0, y: 0)?.alpha ?? 255) < 20, "a dot, not a square")
    }
  }
}
