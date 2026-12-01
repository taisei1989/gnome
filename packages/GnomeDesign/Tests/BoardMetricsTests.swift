// The board's metrics (rule A21: derived, never typed in a view): the width of the visible columns beside the hidden
// panel, the compact Backlog card, the list row, the filter bar and the palette.

import SwiftUI
import Testing

@testable import GnomeDesign

@MainActor
@Suite("Board metrics")
struct BoardMetricsTests {
  private func width(_ viewport: CGFloat, columns: Int, panel: Bool) -> CGFloat {
    Metric.visibleColumnWidth(viewport: viewport, columns: columns, hiddenPanel: panel)
  }

  // MARK: Column widths

  @Test func withoutAHiddenPanelItIsTheReferenceRule() {
    for viewport in [600, 928, 1100, 1500] as [CGFloat] {
      #expect(
        width(viewport, columns: 4, panel: false) == max(Metric.columnMinWidth, (viewport - 3 * Metric.columnGap) / 4))
    }
  }

  @Test func theVisibleColumnsShareWhatThePanelAndTheGapsLeaveFree() {
    // 1400 - panel (200) - 4 gaps between the 5 surfaces (40) = 1160 over 4 columns
    #expect(Metric.hiddenPanelWidth == 200 && Metric.columnGap == 10)
    let four: CGFloat = (1400 - 200 - 40) / 4
    #expect(width(1400, columns: 4, panel: true) == four)
    #expect(four == 290)
    // the default board: five visible columns and the panel (6 surfaces, 5 gaps)
    let five: CGFloat = (1600 - 200 - 50) / 5
    #expect(width(1600, columns: 5, panel: true) == five)
    // one visible column takes everything the panel leaves
    #expect(width(1400, columns: 1, panel: true) == 1400 - Metric.hiddenPanelWidth - Metric.columnGap)
  }

  @Test func theHiddenPanelCostsTheColumnsExactlyItsWidthAndOneGap() {
    for columns in 1...6 {
      let with = width(2400, columns: columns, panel: true)
      let without = width(2400, columns: columns, panel: false)
      #expect(with < without)
      #expect(
        abs((without - with) * CGFloat(columns) - (Metric.hiddenPanelWidth + Metric.columnGap)) < 0.0001,
        "\(columns) columns")
    }
  }

  @Test func aColumnNeverShrinksBelowItsMinimumSoTheBoardScrolls() {
    #expect(width(700, columns: 4, panel: true) == Metric.columnMinWidth)
    #expect(width(0, columns: 5, panel: false) == Metric.columnMinWidth)
    #expect(width(1000, columns: 5, panel: true) == Metric.columnMinWidth)
  }

  @Test func noVisibleColumnLeavesNothingToSize() {
    #expect(width(1400, columns: 0, panel: true) == Metric.columnMinWidth)
    #expect(width(1400, columns: 0, panel: false) == Metric.columnMinWidth)
  }

  @Test func theHiddenPanelIsNarrowerThanAColumnButHoldsAHeaderButtonAndAName() {
    #expect(Metric.hiddenPanelWidth < Metric.columnMinWidth)
    #expect(Metric.hiddenPanelWidth >= 4 * Metric.iconButton)
  }

  @Test func theWindowMinimumIsStillDerivedAndUnchanged() {
    #expect(Metric.windowMinimum == CGSize(width: 928, height: 560))
    #expect(Metric.boardMinWidth == Metric.columnMinWidth * 1.5)
  }

  // MARK: Compact Backlog card

  @Test func aBacklogCardIsTighterThanAnyOtherCardInEveryVerticalMeasure() {
    #expect(Metric.backlogCardPadding.top < Metric.cardPadding.top)
    #expect(Metric.backlogCardPadding.bottom < Metric.cardPadding.bottom)
    #expect(Metric.backlogCardInnerSpacing < Metric.cardInnerSpacing)
    #expect(Metric.backlogCardSpacing < Metric.cardSpacing)
    #expect(Metric.backlogCardPadding.leading == Metric.cardPadding.leading, "the title still lines up with the others")
    // a one-line title card: padding + one 13.5 / 1.4 line (18.9 pt)
    let height = Metric.backlogCardPadding.top + TextRole.cardTitle.lineHeightPoints + Metric.backlogCardPadding.bottom
    #expect(height < 32 && height > 28, "\(height)")
  }

  // MARK: List, filter bar, palette

  @Test func aListRowIsAboutThirtyTwoPointsAndHoldsItsOwnText() {
    #expect((32...34).contains(Metric.listRowHeight))
    #expect(Metric.listRowHeight >= TextRole.body.lineHeightPoints + 2 * 4, "a body line with room")
    #expect(Metric.listGroupHeaderHeight == Metric.columnHeaderHeight, "a group header is a column header")
    #expect(Metric.listMaxChips == 3)
    #expect(Metric.listCreatedWidth >= 60)
  }

  @Test func theFilterBarIsOneChipTallPlusItsInsets() {
    #expect(Metric.filterBarHeight == Metric.filterBarInsets.top + Metric.chipHeight + Metric.filterBarInsets.bottom)
    #expect(Metric.filterBarHeight == 34)
  }

  @Test func theSevenStatusRowsOfThePaletteFitTheMinimumWindow() {
    let height =
      Metric.paletteSearchHeight + Metric.palettePadding.top + 7 * Metric.paletteRowHeight
      + Metric.palettePadding.bottom
    #expect(height < Metric.windowMinimum.height - 100, "\(height)")
    #expect(Metric.paletteWidth <= Metric.sidebarWidth.min + Metric.boardMinWidth)
    #expect(Metric.paletteRowHeight >= Metric.controlHeight)
    #expect(Metric.paletteDigitWidth > 0 && Metric.customRangeWidth > 0)
  }

  // MARK: Motion

  @Test func hidingAColumnIsAnAnimationThatReduceMotionTurnsOff() {
    #expect(Motion.columnFold == .snappy(duration: 0.2))
    #expect(Motion.resolve(Motion.columnFold, reduceMotion: true) == nil)
    #expect(Motion.resolve(Motion.columnFold, reduceMotion: false) == Motion.columnFold)
  }
}
