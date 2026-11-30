import AppKit
import SwiftUI
import Testing

@testable import GnomeDesign

@MainActor
@Suite("Collapsed column metrics")
struct CollapsedColumnTests {
  private func width(_ viewport: CGFloat, collapsed: Int) -> CGFloat {
    Metric.expandedColumnWidth(viewport: viewport, columns: 4, collapsed: collapsed)
  }

  @Test func withNothingCollapsedItIsTheReferenceRule() {
    for viewport in [600, 928, 1100, 1500] as [CGFloat] {
      #expect(width(viewport, collapsed: 0) == max(Metric.columnMinWidth, (viewport - 3 * Metric.columnGap) / 4))
    }
  }

  @Test func theExpandedColumnsShareWhatTheStripsLeaveFree() {
    // 1400 - 2 strips (80) - 3 gaps (30) = 1290 over 2 columns
    #expect(width(1400, collapsed: 2) == 645)
    // one strip: (1400 - 40 - 30) / 3
    #expect(width(1400, collapsed: 1) == 1330.0 / 3)
    // three strips: the one column takes the rest
    #expect(width(1400, collapsed: 3) == 1400 - 3 * Metric.columnCollapsedWidth - 3 * Metric.columnGap)
  }

  @Test func aColumnNeverShrinksBelowItsMinimumSoTheBoardScrolls() {
    #expect(width(700, collapsed: 1) == Metric.columnMinWidth)
    #expect(width(0, collapsed: 0) == Metric.columnMinWidth)
  }

  @Test func everyColumnCollapsedLeavesNothingToSize() {
    #expect(width(1400, collapsed: 4) == Metric.columnMinWidth)
  }

  @Test func aStripFitsTheHeaderIconButtonAndStaysNarrowerThanAColumn() {
    #expect(Metric.columnCollapsedWidth >= Metric.iconButton)
    #expect(Metric.columnCollapsedWidth < Metric.columnMinWidth)
  }

  @Test func foldingAColumnIsAnAnimationThatReduceMotionTurnsOff() {
    #expect(Motion.columnFold == .snappy(duration: 0.2))
    #expect(Motion.resolve(Motion.columnFold, reduceMotion: true) == nil)
    #expect(Motion.resolve(Motion.columnFold, reduceMotion: false) == Motion.columnFold)
  }

  @Test func aQuarterTurnLaysOutAsTheTurnedShape() {
    let text = Text(verbatim: "In Progress").font(.system(.body))
    let flat = NSHostingView(rootView: text.fixedSize()).fittingSize
    let turned = NSHostingView(rootView: QuarterTurn { text }).fittingSize
    #expect(flat.width > flat.height)
    #expect(turned.width == flat.height && turned.height == flat.width)
  }
}
