import AppKit
import Foundation
import Testing

@testable import GnomeDesign

/// The app icon (02 section A.9): one geometry table feeds the CoreGraphics drawing, the Icon Composer layers and the
/// committed asset catalog PNGs; these tests compare all three with the reference SVGs and with each other.
@MainActor
struct AppIconTests {
  static let appIconSet = "apps/macos/Gnome/Assets.xcassets/AppIcon.appiconset"
  nonisolated static var writing: Bool { ProcessInfo.processInfo.environment["GNOME_WRITE_APP_ICONS"] == "1" }

  // MARK: Geometry vs DERIVED-app-icon-*.svg

  private struct Rect {
    var attributes: [String: String]
    func number(_ key: String) -> Double? { attributes[key].flatMap(Double.init) }
  }

  private func rects(in svg: String) -> [Rect] {
    svg.matches(of: /<rect\b([^>]*)\/>/).map { match in
      var attributes: [String: String] = [:]
      for pair in String(match.1).matches(of: /([a-z-]+)="([^"]*)"/) { attributes[String(pair.1)] = String(pair.2) }
      return Rect(attributes: attributes)
    }
  }

  private func hex(_ value: UInt32) -> String { String(format: "#%06x", value) }

  @Test(arguments: AppIconArtwork.Variant.allCases)
  func geometryMatchesTheDerivedSVG(variant: AppIconArtwork.Variant) throws {
    let svg = try Repo.text("docs/spec/icons/DERIVED-app-icon-\(variant.rawValue).svg")
    let rects = rects(in: svg)
    #expect(rects.count == 4, "tile + three bars")
    let look = IconGeometry.look(variant)

    let tile = try #require(rects.first)
    let t = IconGeometry.tile
    #expect(tile.number("x") == Double(t.x) && tile.number("y") == Double(t.y))
    #expect(tile.number("width") == Double(t.size) && tile.number("height") == Double(t.size))
    #expect(tile.number("rx") == Double(t.radius) && tile.number("stroke-width") == Double(t.stroke))
    #expect(tile.attributes["fill"] == hex(look.background))
    #expect(tile.attributes["stroke"] == hex(look.border))
    #expect(t.x == 16 && t.size == 224 && t.radius == 54 && t.stroke == 3)

    let bars = Array(rects.dropFirst())
    #expect(bars.count == IconGeometry.bars.count)
    for (svgBar, bar) in zip(bars, IconGeometry.bars) {
      #expect(svgBar.number("x") == Double(bar.x) && svgBar.number("y") == Double(bar.y), "\(bar.name) origin")
      #expect(
        svgBar.number("width") == Double(bar.width) && svgBar.number("height") == Double(bar.height),
        "\(bar.name) size")
      #expect(svgBar.number("rx") == Double(IconGeometry.barRadius), "\(bar.name) radius")
      #expect(svgBar.attributes["fill"] == hex(bar.isAccent ? look.accent : look.bars), "\(bar.name) fill")
    }
    #expect(IconGeometry.bars.map(\.x) == [60, 109, 158])
    #expect(IconGeometry.bars.map(\.height) == [116, 78, 96])
    #expect(IconGeometry.bars.allSatisfy { $0.y == 70 && $0.width == 38 } && IconGeometry.barRadius == 10)
  }

  /// The CoreGraphics render and the SVG, rasterised independently, agree pixel for pixel up to anti-aliasing.
  @Test(arguments: AppIconArtwork.Variant.allCases)
  func renderMatchesTheDerivedSVGPixels(variant: AppIconArtwork.Variant) throws {
    let svgData = try Data(contentsOf: Repo.file("docs/spec/icons/DERIVED-app-icon-\(variant.rawValue).svg"))
    let reference = try #require(NSImage(data: svgData))
    let expected = render(reference, points: 256, scale: 1)
    let actual = AppIconArtwork.bitmap(variant, pixels: 256)
    #expect(expected.pixelsWide == 256 && actual.pixelsWide == 256)
    var total = 0
    var different = 0
    for y in 0..<256 {
      for x in 0..<256 {
        guard let a = actual.rgba(x: x, y: y), let e = expected.rgba(x: x, y: y) else { continue }
        total += 1
        // compare only where both are clearly inked (edges differ by anti-aliasing); alpha must agree everywhere else
        if a.alpha > 250, e.alpha > 250 {
          if !a.isClose(to: e, tolerance: 8) { different += 1 }
        } else if abs(a.alpha - e.alpha) > 160 {
          different += 1
        }
      }
    }
    #expect(Double(different) / Double(total) < 0.002, "\(different) of \(total) pixels differ from the SVG")
  }

  // MARK: Drawing

  @Test(arguments: AppIconArtwork.Variant.allCases)
  func samplesAtTheGeometry(variant: AppIconArtwork.Variant) throws {
    let look = IconGeometry.look(variant)
    for pixels in [256, 512, 1024] {
      let rep = AppIconArtwork.bitmap(variant, pixels: pixels)
      let k = Double(pixels) / 256
      func at(_ x: Double, _ y: Double) -> RGBA? { rep.rgba(x: Int(x * k), y: Int(y * k)) }
      #expect(at(2, 2)?.alpha == 0, "outer margin is transparent @\(pixels)")
      #expect(at(20, 20)?.alpha == 0, "the 54 pt corner radius cuts the tile corner @\(pixels)")
      #expect(at(128, 40)?.isClose(to: RGBA(hex: look.background), tolerance: 1) == true, "tile @\(pixels)")
      #expect(at(79, 128)?.isClose(to: RGBA(hex: look.accent), tolerance: 1) == true, "accent bar @\(pixels)")
      #expect(at(128, 100)?.isClose(to: RGBA(hex: look.bars), tolerance: 1) == true, "neutral bar 1 @\(pixels)")
      #expect(at(177, 120)?.isClose(to: RGBA(hex: look.bars), tolerance: 1) == true, "neutral bar 2 @\(pixels)")
      // the stroke is centred on the tile edge x=16: it covers 14.5...17.5
      #expect(at(15, 128)?.isClose(to: RGBA(hex: look.border), tolerance: 1) == true, "border @\(pixels)")
    }
  }

  @Test func imageIsABitmapOfExactlyThatManyPixels() throws {
    for pixels in [16, 32, 64, 128, 256, 512, 1024] {
      let rep = AppIconArtwork.bitmap(.dark, pixels: pixels)
      #expect(rep.pixelsWide == pixels && rep.pixelsHigh == pixels)
      #expect(rep.colorSpace == .sRGB)
      let image = AppIconArtwork.image(.dark, pixels: pixels)
      let bitmap = try #require(image.representations.first as? NSBitmapImageRep)
      #expect(bitmap.pixelsWide == pixels, "not a lazy drawing handler: a real bitmap")
      #expect(image.size == NSSize(width: pixels, height: pixels))
    }
    #expect(AppIconArtwork.image(.light).representations.first?.pixelsWide == 256)
  }

  @Test func theTwoVariantsDiffer() throws {
    let dark = AppIconArtwork.bitmap(.dark, pixels: 64)
    let light = AppIconArtwork.bitmap(.light, pixels: 64)
    #expect(dark.rgba(x: 32, y: 10) != light.rgba(x: 32, y: 10))
  }

  // MARK: Icon Composer layers

  @Test func iconComposerLayersAreTheBarsOverTheSystemBackground() throws {
    for variant in AppIconArtwork.Variant.allCases {
      let layers = AppIconArtwork.iconComposerLayers(variant)
      #expect(layers.count == 3)
      #expect(layers.map(\.name) == ["bar-accent", "bar-neutral-1", "bar-neutral-2"])
      let look = IconGeometry.look(variant)
      for (layer, bar) in zip(layers, IconGeometry.bars) {
        let parsed = try #require(rects(in: layer.svg).first, "\(layer.name)")
        #expect(rects(in: layer.svg).count == 1, "one bar per layer")
        #expect(parsed.number("x") == Double(bar.x) && parsed.number("y") == Double(bar.y))
        #expect(parsed.number("width") == Double(bar.width) && parsed.number("height") == Double(bar.height))
        #expect(parsed.number("rx") == Double(IconGeometry.barRadius))
        #expect(parsed.attributes["fill"] == hex(bar.isAccent ? look.accent : look.bars))
        #expect(layer.svg.contains("viewBox=\"0 0 256 256\""))
        let image = try #require(NSImage(data: Data(layer.svg.utf8)), "\(layer.name) is valid SVG")
        let rep = render(image, points: 256)
        let inside = rep.rgba(x: Int(bar.x + bar.width / 2), y: Int(bar.y + bar.height / 2))
        #expect(inside?.isClose(to: RGBA(hex: bar.isAccent ? look.accent : look.bars), tolerance: 6) == true)
        #expect(rep.rgba(x: 5, y: 5)?.alpha == 0, "the layer is transparent outside its bar")
      }
    }
    #expect(AppIconArtwork.iconComposerLayers().count == 3, "dark is the default look")
  }

  // MARK: Asset catalog slices

  @Test func iconSetIsTheTenSlicesOfContentsJSON() throws {
    let contents = try Repo.text("\(Self.appIconSet)/Contents.json")
    for slice in IconGeometry.iconSet {
      #expect(contents.contains("\"\(slice.file)\""), "\(slice.file) in Contents.json")
    }
    #expect(IconGeometry.iconSet.count == 10)
    // "icon_16x16@2x.png" is 32 px: name size x scale
    for slice in IconGeometry.iconSet {
      let match = try #require(slice.file.firstMatch(of: /icon_(\d+)x\d+(@2x)?\.png/))
      #expect(Int(match.1)! * (match.2 == nil ? 1 : 2) == slice.pixels, "\(slice.file)")
    }
  }

  @Test func committedPNGsDecodeAtTheRightSizeAndMatchAFreshRender() throws {
    guard !Self.writing else { return }  // regenerating right now: nothing to compare
    for slice in IconGeometry.iconSet {
      let url = Repo.file("\(Self.appIconSet)/\(slice.file)")
      let data = try Data(contentsOf: url)
      let rep = try #require(NSBitmapImageRep(data: data), "\(slice.file) decodes")
      #expect(rep.pixelsWide == slice.pixels && rep.pixelsHigh == slice.pixels, "\(slice.file) is \(slice.pixels) px")
      let fresh = AppIconArtwork.bitmap(.dark, pixels: slice.pixels)
      var total = 0
      var different = 0
      for y in 0..<slice.pixels {
        for x in 0..<slice.pixels {
          guard let a = rep.rgba(x: x, y: y), let b = fresh.rgba(x: x, y: y) else { continue }
          total += 1
          if abs(a.alpha - b.alpha) > 3 || (a.alpha > 3 && !a.isClose(to: b, tolerance: 3)) { different += 1 }
        }
      }
      #expect(different == 0, "\(slice.file): \(different) of \(total) pixels differ: run scripts/generate-app-icon.sh")
    }
  }

  /// `scripts/generate-app-icon.sh` runs this with GNOME_WRITE_APP_ICONS=1; otherwise it is skipped.
  @Test(.enabled(if: AppIconTests.writing, "set GNOME_WRITE_APP_ICONS=1 (scripts/generate-app-icon.sh)"))
  func writesTheAppIconSet() throws {
    let directory = Repo.file(Self.appIconSet)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    for slice in IconGeometry.iconSet {
      let data = try #require(AppIconArtwork.pngData(.dark, pixels: slice.pixels), "\(slice.file) encodes")
      try data.write(to: directory.appendingPathComponent(slice.file), options: .atomic)
    }
  }
}
