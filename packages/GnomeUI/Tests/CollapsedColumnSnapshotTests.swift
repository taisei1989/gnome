// Snapshots (rule A17) of the collapsed column strip and the Done column's footer, light, dark and dark Increase Contrast
// at 1x, and the strip's behaviour in a live board: a click opens it, the header chevron folds a column.

import AppKit
import GnomeDesign
import GnomeModel
import SwiftUI
import Testing

@testable import GnomeUI

extension GnomeUISuite {
  @MainActor
  @Suite("Collapsed columns and the Done footer")
  struct CollapsedColumnSnapshots {
    private let gutter = 16

    /// The smallest rectangle that holds every pixel of `rect` that differs from `background`; nil when there is none.
    private func inkBounds(_ shot: Snapshot.Shot, in rect: CGRect, background: Snapshot.SRGB) -> CGRect? {
      let area = CGRect(x: 0, y: 0, width: shot.pixelsWide, height: shot.pixelsHigh).intersection(rect)
      var bounds: CGRect?
      for y in Int(area.minY)..<Int(area.maxY) {
        for x in Int(area.minX)..<Int(area.maxX)
        where !shot.color(x: x, y: y).isClose(to: background, tolerance: 0.08) {
          let pixel = CGRect(x: x, y: y, width: 1, height: 1)
          bounds = bounds.map { $0.union(pixel) } ?? pixel
        }
      }
      return bounds
    }

    private func foldedStrip(
      _ name: String, status: StatusID, language: AppLanguage, board: PreviewBoard = .seed
    ) -> (gnome: Gnome, shots: [Snapshot.Shot]) {
      let gnome = Fixture.gnome(board: board, language: language)
      gnome.collapseColumn(status)
      let size = CGSize(width: Metric.columnCollapsedWidth + 2 * CGFloat(gutter), height: 360)
      let shots = Snapshot.captureAll(name, size: size) {
        OnBoard(gnome) { ColumnView(status: status).frame(width: Metric.columnCollapsedWidth, height: 328) }
      }
      return (gnome, shots)
    }

    // MARK: The strip

    @Test func aFoldedColumnIsAStripWithChevronGlyphCountAndANameTurnedOnItsSide() {
      let strips: [(name: String, status: StatusID, language: AppLanguage, glyph: GnomeColor)] = [
        ("column-collapsed-done", .done, .ja, .accent),
        ("column-collapsed-in-progress", .inProgress, .en, .warn),
      ]
      for strip in strips {
        let (_, shots) = foldedStrip(strip.name, status: strip.status, language: strip.language)
        Expect.rendered(shots, width: 72, height: 360, minInk: 0.002)
        for shot in shots {
          let bg = Snapshot.resolve(GnomeColor.bg.nsColor, in: shot.mode)
          let width = Int(Metric.columnCollapsedWidth)
          Expect.contains(
            shot, strip.glyph, in: CGRect(x: gutter, y: gutter + 28, width: width, height: 30), tolerance: 0.1,
            "\(strip.name) status glyph")
          let chevron = inkBounds(shot, in: CGRect(x: 0, y: 0, width: 72, height: gutter + 36), background: bg)
          #expect(chevron != nil, "\(strip.name) \(shot.mode): the expand chevron is drawn in the header row")
          let label = inkBounds(shot, in: CGRect(x: 0, y: gutter + 56, width: 72, height: 300), background: bg)
          #expect(label != nil, "\(strip.name) \(shot.mode): count and name are drawn")
          if let label {
            // count over a name that runs top to bottom: much taller than wide
            #expect(label.height > 2 * label.width, "\(strip.name) \(shot.mode): the name is turned, got \(label)")
          }
          let everything = inkBounds(shot, in: CGRect(x: 0, y: 0, width: 72, height: 360), background: bg)
          #expect(
            everything.map { $0.minX >= CGFloat(gutter) && $0.maxX <= CGFloat(gutter + width) } ?? false,
            "\(strip.name) \(shot.mode): nothing spills out of the strip, got \(String(describing: everything))")
        }
      }
    }

    @Test func aFoldedColumnCountsEveryIssueItHolds() {
      // Done holds 5 in this fixture, 3 of them older than the window: the strip still says 5.
      let gnome = Fixture.gnome(board: .withOldCompletions)
      gnome.collapseColumn(.done)
      let column = gnome.index.column(.done, matching: gnome.filter)
      #expect(column.count == 5 && column.cards.count == 2 && column.hiddenCount == 3)
      #expect(gnome.l10n.collapsedColumn(.done, count: column.count) == "完了、5件、折りたたみ中")
    }

    @Test func aCardDroppedOnAFoldedColumnStillMovesThere() {
      let gnome = Fixture.gnome()
      gnome.collapseColumn(.done)
      #expect(BoardDragRouting.drop([CardDragItem(id: Fixture.issue(1))], on: .done, gnome: gnome))
      #expect(gnome.index.card(Fixture.issue(1))?.status == .done)
    }

    // MARK: The footer

    @Test func theDoneFooterSaysWhatIsHiddenAndOffersToShowIt() {
      let gnome = Fixture.gnome(board: .withOldCompletions)
      let shots = Snapshot.captureAll("done-footer-hidden", size: CGSize(width: 264, height: 520)) {
        OnBoard(gnome) { ColumnView(status: .done).frame(width: Metric.columnMinWidth, height: 488) }
      }
      Expect.rendered(shots, width: 264, height: 520, minInk: 0.01)
      #expect(gnome.footer(of: gnome.index.column(.done, matching: gnome.filter)) == .hidden(count: 3))
      for shot in shots {
        let bg = Snapshot.resolve(GnomeColor.bg.nsColor, in: shot.mode)
        #expect(
          inkBounds(shot, in: CGRect(x: 20, y: 270, width: 224, height: 22), background: bg) != nil,
          "\(shot.mode): the hidden-count line")
        Expect.contains(
          shot, .accent, in: CGRect(x: gutter, y: 292, width: 232, height: 28), tolerance: 0.12, "the すべて表示 link")
      }
    }

    @Test func theDoneFooterOffersTheWayBackWhileEverythingIsShown() {
      let gnome = Fixture.gnome(board: .withOldCompletions)
      gnome.perform(.showAllCompleted)
      #expect(gnome.footer(of: gnome.index.column(.done, matching: gnome.filter)) == .showingAll)
      let shots = Snapshot.captureAll("done-footer-showing-all", size: CGSize(width: 264, height: 700)) {
        OnBoard(gnome) { ColumnView(status: .done).frame(width: Metric.columnMinWidth, height: 668) }
      }
      Expect.rendered(shots, width: 264, height: 700, minInk: 0.01)
      for shot in shots {
        Expect.contains(
          shot, .accent, in: CGRect(x: gutter, y: 566, width: 232, height: 30), tolerance: 0.12,
          "the 最近7日間のみ表示 link")
      }
    }

    @Test func aDoneColumnWithNothingHiddenHasNoFooter() {
      let gnome = Fixture.gnome()
      let shots = Snapshot.captureAll(
        "done-footer-none", modes: Snapshot.plainModes, size: CGSize(width: 264, height: 520)
      ) {
        OnBoard(gnome) { ColumnView(status: .done).frame(width: Metric.columnMinWidth, height: 488) }
      }
      Expect.rendered(shots, width: 264, height: 520, minInk: 0.01)
      #expect(gnome.footer(of: gnome.index.column(.done, matching: gnome.filter)) == nil)
      for shot in shots {
        let accent = Snapshot.resolve(GnomeColor.accent.nsColor, in: shot.mode)
        #expect(
          !shot.contains(accent, in: CGRect(x: gutter, y: 272, width: 232, height: 80), tolerance: 0.12),
          "\(shot.mode): no link under the last card")
      }
    }

    @Test func theEnglishFooterWrapsInsideTheColumn() {
      let gnome = Fixture.gnome(board: .withOldCompletions, language: .en)
      let shots = Snapshot.captureAll(
        "done-footer-hidden-en", modes: Snapshot.plainModes, size: CGSize(width: 264, height: 520)
      ) {
        OnBoard(gnome) { ColumnView(status: .done).frame(width: Metric.columnMinWidth, height: 488) }
      }
      Expect.rendered(shots, width: 264, height: 520, minInk: 0.01)
      for shot in shots {
        let bg = Snapshot.resolve(GnomeColor.bg.nsColor, in: shot.mode)
        let line = inkBounds(shot, in: CGRect(x: 0, y: 270, width: 264, height: 60), background: bg)
        #expect(
          line.map { $0.minX >= CGFloat(gutter) && $0.maxX <= 264 - CGFloat(gutter) } ?? false,
          "\(shot.mode): the footer stays inside the column, got \(String(describing: line))")
      }
    }

    // MARK: In a live board

    /// Clicks `point` (top-left origin, in the hosted view) through the window's event path.
    private func click(_ point: CGPoint, in host: Snapshot.Host<some View>) {
      let location = host.hosting.convert(point, to: nil)
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        guard
          let event = NSEvent.mouseEvent(
            with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: host.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        else { preconditionFailure("could not build a mouse event") }
        host.window.sendEvent(event)
      }
      host.settle(0.3)
    }

    @Test(.tags(.timing)) func aClickOnTheStripOpensTheColumnAndTheHeaderChevronFoldsOne() {
      let gnome = Fixture.gnome()
      gnome.collapseColumn(.done)
      let size = CGSize(width: 1048, height: 420)
      let host = Snapshot.Host(
        content: BoardView().environment(gnome).background(GnomeColor.bg.color).tint(GnomeColor.accent.color)
          .frame(width: size.width, height: size.height),
        size: size, mode: .light, wait: .fixed(0.5))
      defer { host.close() }
      // The board holds every status and scrolls once they no longer fit: the open columns are never narrower than the
      // minimum, and the Done strip follows the open columns before it
      let columns = StatusID.allCases.count
      let viewport = size.width - Metric.boardPadding.leading - Metric.boardPadding.trailing
      let open = Metric.expandedColumnWidth(viewport: viewport, columns: columns, collapsed: 1)
      let doneIndex = CGFloat(StatusID.allCases.firstIndex(of: .done) ?? 0)
      let strip = Metric.boardPadding.leading + doneIndex * (open + Metric.columnGap) + Metric.columnCollapsedWidth / 2
      click(CGPoint(x: strip, y: 250), in: host)
      #expect(gnome.collapsedColumns.isEmpty, "a click anywhere on the strip opens the column")

      // every column open now: the first header's chevron sits left of its "+"
      let column = Metric.expandedColumnWidth(viewport: viewport, columns: columns, collapsed: 0)
      let chevron = Metric.boardPadding.leading + column - 4 - Metric.iconButton - Metric.iconButton / 2
      click(CGPoint(x: chevron, y: Metric.boardPadding.top + Metric.columnHeaderHeight / 2), in: host)
      #expect(gnome.collapsedColumns == [.backlog], "the header chevron folds its own column")
    }
  }
}
