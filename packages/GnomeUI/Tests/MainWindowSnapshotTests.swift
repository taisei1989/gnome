// THE main window (rule A17: the derived minimum 928 pt and 1280 pt), light and dark, with the inspector closed and
// open, and the key ones in Increase Contrast.
//
// Two kinds of image, both named in the report:
//  - `main-<width>-inspector-closed`: the REAL `MainWindow` hosted in a titled, unified-toolbar `NSWindow` (the way the
//    `Window` scene hosts it), captured through the theme frame, so the title bar and the toolbar are in the image.
//    Limits of `cacheDisplay`: Liquid Glass is not composited (the New issue capsule has no tint) and the sidebar's
//    glass container does not paint its List (the sidebar is snapshotted on its own).
//  - `main-composed-<width>-inspector-<closed|open>`: the same window assembled from separately rendered pieces at the
//    real column widths (sidebar | board | inspector under the real window's title bar and toolbar strip). Needed
//    because the sidebar List never paints inside the live window. Selection and layout are exercised separately
//    in a live window at the 930 pt regression width.

import AppKit
import GnomeDesign
import GnomeModel
import SwiftUI
import Testing

@testable import GnomeUI

extension GnomeUISuite {
  @MainActor
  @Suite("Main window")
  struct MainWindowSnapshots {
    /// The two widths of A17: the derived minimum (928 x 560 content + the 52 pt title bar) and 1280.
    static let narrow = CGSize(width: Metric.windowMinimum.width, height: Metric.windowMinimum.height + 52)
    static let wide = CGSize(width: Metric.windowDefault.width, height: Metric.windowDefault.height)
    /// The title bar / toolbar strip of a full-size-content window.
    static let titleBar: CGFloat = 52

    /// The REAL window, inspector closed.
    private func realWindow(_ name: String, size: CGSize, mode: Snapshot.Mode, gnome: Gnome = Fixture.gnome())
      -> Snapshot.Shot
    {
      let host = Snapshot.WindowHost(
        content: MainWindow().environment(gnome), size: size, mode: mode, wait: .untilStable(ceiling: 0.9))
      let shot = host.capture(name)
      host.close()
      return shot
    }

    /// The window assembled from pieces at the real column widths. `inspectorOpen` adds the inspector column at its
    /// ideal width (520) when the window is wide enough and at its minimum (380) otherwise, as measured in a live
    /// window (1280 -> 520, 928 -> 380).
    @discardableResult
    private func composed(
      _ name: String, size: CGSize, mode: Snapshot.Mode, inspectorOpen: Bool, titleStrip: Snapshot.Shot,
      gnome board: Gnome? = nil
    ) -> Snapshot.Shot {
      let gnome = board ?? Fixture.gnome(open: inspectorOpen ? "TB-5" : nil)
      let sidebarWidth = Metric.sidebarWidth.ideal
      let inspectorWidth: CGFloat =
        inspectorOpen
        ? (size.width >= Metric.windowDefault.width ? Metric.inspectorWidth.ideal : Metric.inspectorWidth.min) : 0
      let boardWidth = size.width - sidebarWidth - inspectorWidth
      let bodyHeight = size.height - Self.titleBar
      var layers: [Snapshot.Layer] = []
      layers.append(
        Snapshot.Layer(
          rep: Snapshot.render(mode: mode, size: CGSize(width: boardWidth, height: bodyHeight)) {
            BoardView().environment(gnome).background(GnomeColor.bg.color).tint(GnomeColor.accent.color)
          }, origin: CGPoint(x: sidebarWidth, y: Self.titleBar)))
      if inspectorOpen {
        layers.append(
          Snapshot.Layer(
            rep: Snapshot.render(mode: mode, size: CGSize(width: inspectorWidth, height: bodyHeight)) {
              InspectorHost().environment(gnome).tint(GnomeColor.accent.color)
            }, origin: CGPoint(x: sidebarWidth + boardWidth, y: Self.titleBar)))
      }
      layers.append(
        Snapshot.Layer(
          rep: Snapshot.render(mode: mode, size: CGSize(width: sidebarWidth, height: bodyHeight)) {
            Sidebar().environment(gnome)
          }, origin: CGPoint(x: 0, y: Self.titleBar)))
      // The title bar and toolbar strip come from the real window (traffic lights, New issue, search).
      guard let full = titleStrip.rep.cgImage,
        let cropped = full.cropping(to: CGRect(x: 0, y: 0, width: Int(size.width), height: Int(Self.titleBar)))
      else { preconditionFailure("could not crop the title bar strip") }
      layers.append(Snapshot.Layer(rep: NSBitmapImageRep(cgImage: cropped), origin: .zero))
      return Snapshot.compose(name, mode: mode, size: size, background: GnomeColor.bg.nsColor, layers: layers)
    }

    @Test(
      .enabled("needs a display that holds a 1280 pt window (CI has 1024x768)") {
        await Snapshot.displayHolds(MainWindowSnapshots.wide)
      })
    func realWindowInspectorClosedAt928And1280() {
      for mode in Snapshot.standardModes {
        for (name, size) in [("main-928-inspector-closed", Self.narrow), ("main-1280-inspector-closed", Self.wide)] {
          let shot = realWindow(name, size: size, mode: mode)
          Expect.rendered([shot], width: Int(size.width), height: Int(size.height), minInk: 0.02)
          // the board background below the cards, and the In Progress and Done column headers' glyph colours at 1280: the
          // columns sit at their shared width, which is the minimum once there are seven (the board then scrolls)
          Expect.pixel(shot, x: Int(size.width) - 40, y: Int(size.height) - 20, is: .bg, "board background")
          if size == Self.wide {
            let viewport =
              size.width - Metric.sidebarWidth.ideal - Metric.boardPadding.leading - Metric.boardPadding.trailing
            let width = Metric.expandedColumnWidth(viewport: viewport, columns: StatusID.allCases.count, collapsed: 0)
            func columnX(_ status: StatusID) -> CGFloat {
              let index = StatusID.allCases.firstIndex(of: status) ?? 0
              return Metric.sidebarWidth.ideal + Metric.boardPadding.leading + CGFloat(index)
                * (width + Metric.columnGap)
            }
            Expect.contains(
              shot, .warn, in: CGRect(x: columnX(.inProgress), y: 60, width: 40, height: 40), tolerance: 0.1,
              "In Progress glyph")
            Expect.contains(
              shot, .accent, in: CGRect(x: columnX(.done), y: 60, width: 40, height: 40), tolerance: 0.1, "Done glyph")
          }
        }
      }
    }

    @Test(
      .enabled("needs a display that holds a 1280 pt window (CI has 1024x768)") {
        await Snapshot.displayHolds(MainWindowSnapshots.wide)
      })
    func realWindowInIncreaseContrastLight() {
      for (name, size) in [("main-928-inspector-closed", Self.narrow), ("main-1280-inspector-closed", Self.wide)] {
        let shot = realWindow(name, size: size, mode: .lightHighContrast)
        Expect.rendered([shot], width: Int(size.width), height: Int(size.height), minInk: 0.02)
      }
    }

    @Test func composedWindowsAt928And1280() {
      for mode in Snapshot.standardModes + [.lightHighContrast] {
        for (width, size) in [("928", Self.narrow), ("1280", Self.wide)] {
          let strip = realWindow("main-strip-\(width)", size: size, mode: mode)
          for open in [false, true] {
            let shot = composed(
              "main-composed-\(width)-inspector-\(open ? "open" : "closed")", size: size, mode: mode,
              inspectorOpen: open,
              titleStrip: strip)
            Expect.rendered([shot], width: Int(size.width), height: Int(size.height), minInk: 0.02)
            // the board column sits right of the sidebar; with the inspector open its column holds the inspector bg
            Expect.pixel(shot, x: Int(size.width) - 6, y: Int(size.height) - 8, is: .bg, "bottom right corner")
          }
        }
      }
      // the strips are intermediates, not deliverables
      for mode in Snapshot.standardModes + [.lightHighContrast] {
        for width in ["928", "1280"] {
          try? FileManager.default.removeItem(
            at: Snapshot.directory.appending(path: "main-strip-\(width)-\(mode.rawValue).png"))
        }
      }
    }

    @Test func composedWindowsWithDoneFoldedAt928And1280() {
      for mode in Snapshot.standardModes {
        for (width, size) in [("928", Self.narrow), ("1280", Self.wide)] {
          let strip = realWindow("main-strip-\(width)", size: size, mode: mode)
          let gnome = Fixture.gnome(board: .withOldCompletions)
          gnome.collapseColumn(.done)
          let shot = composed(
            "main-composed-\(width)-done-folded", size: size, mode: mode, inspectorOpen: false, titleStrip: strip,
            gnome: gnome)
          Expect.rendered([shot], width: Int(size.width), height: Int(size.height), minInk: 0.02)
          // The first row of the board is the column headers. The open columns share what the strip leaves, never
          // below the minimum, so In Progress starts at the arithmetic's x and the Done strip follows the open columns
          // before it (with seven columns the board scrolls, and the strip is still inside the 1280 window).
          let board = size.width - Metric.sidebarWidth.ideal
          let viewport = board - Metric.boardPadding.leading - Metric.boardPadding.trailing
          let open = Metric.expandedColumnWidth(viewport: viewport, columns: StatusID.allCases.count, collapsed: 1)
          let doneIndex = StatusID.allCases.firstIndex(of: .done) ?? 0
          let headerY = Self.titleBar + Metric.boardPadding.top + Metric.columnHeaderHeight / 2
          let inProgressX = Metric.sidebarWidth.ideal + Metric.boardPadding.leading + 2 * (open + Metric.columnGap)
          Expect.contains(
            shot, .warn, in: CGRect(x: inProgressX, y: headerY - 12, width: 30, height: 24), tolerance: 0.1,
            "In Progress glyph at the first of the open columns' shared width")
          if size == Self.wide {
            let stripX =
              Metric.sidebarWidth.ideal + Metric.boardPadding.leading + CGFloat(doneIndex) * (open + Metric.columnGap)
            Expect.contains(
              shot, .accent,
              in: CGRect(x: stripX, y: headerY + 4, width: Metric.columnCollapsedWidth, height: 30), tolerance: 0.1,
              "the Done glyph in the folded strip, which fits at 1280")
          }
        }
      }
      for mode in Snapshot.standardModes {
        for width in ["928", "1280"] {
          try? FileManager.default.removeItem(
            at: Snapshot.directory.appending(path: "main-strip-\(width)-\(mode.rawValue).png"))
        }
      }
    }

    @Test(
      .enabled("needs a display that holds a 1280 pt window (CI has 1024x768)") {
        await Snapshot.displayHolds(MainWindowSnapshots.wide)
      })
    func theTagFilterShowsTheCrumbChipInTheToolbar() {
      let gnome = Fixture.gnome()
      gnome.selectSidebar(gnome.index.sidebarTags[0].item)  // links
      for mode in Snapshot.plainModes {
        let shot = realWindow("main-1280-tag-filter", size: Self.wide, mode: mode, gnome: gnome)
        Expect.rendered([shot], width: Int(Self.wide.width), height: Int(Self.wide.height), minInk: 0.02)
      }
      // the filtered board holds exactly the three `links` issues
      let ids = StatusID.allCases.flatMap { gnome.index.column($0, matching: gnome.filter).cards.map(\.idText) }
      #expect(Set(ids) == ["TB-5", "TB-7", "TB-8"])
    }

    @Test(.tags(.timing)) func openingAndClosingCardsAt930PointsKeepsTheWindowWidth() throws {
      let gnome = Fixture.gnome()
      let size = CGSize(width: 930, height: 560)
      let host = Snapshot.WindowHost(
        content: MainWindow().environment(gnome), size: size, mode: .light, sizing: [.minSize])
      defer { host.close() }
      let root = try #require(host.window.contentView)
      for id in [Fixture.issue(1), Fixture.issue(2)] {
        gnome.open(id)
        host.settle()
        let title = try #require(gnome.inspector?.title)
        let editor = try #require(Snapshot.descendants(of: root, as: NSTextView.self).first { $0.string == title })
        let editorFrame = host.window.convertToScreen(editor.convert(editor.bounds, to: nil))
        #expect(host.window.frame.contains(editorFrame), "the selected title must fit inside the window")
        #expect(host.window.frame.width == size.width)
        gnome.perform(.closeInspector)
        host.settle()
        #expect(!Snapshot.descendants(of: root, as: NSTextView.self).contains { $0.string == title })
      }
    }

    @Test func theDerivedMinimumIsTheSumOfItsParts() {
      // 200 (sidebar min) + 1.5 x 232 (board min) + 380 (inspector min) = 928, and the hosting controller publishes
      // exactly that as the window's content minimum.
      #expect(Metric.windowMinimum.width == Metric.sidebarWidth.min + Metric.boardMinWidth + Metric.inspectorWidth.min)
      #expect(Metric.windowMinimum.width == 928)
      let host = Snapshot.WindowHost(
        content: MainWindow().environment(Fixture.gnome()), size: Self.narrow, mode: .light, sizing: [.minSize])
      #expect(host.window.contentMinSize.width == Metric.windowMinimum.width, "got \(host.window.contentMinSize)")
      #expect(host.window.frame.width == Metric.windowMinimum.width, "the window kept the minimum width")
      host.close()
    }
  }
}
