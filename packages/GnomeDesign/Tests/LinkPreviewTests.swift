import AppKit
import SwiftUI
import Testing

@testable import GnomeDesign

// The link preview (NEW, no reference rule): fitted inside the row width and `Metric.linkPreviewMaxHeight`, never enlarged,
// clipped to `Radius.linkPreview` with the 1 pt `--border`, and silent for VoiceOver. Snapshots in light, dark and Increase
// Contrast at 1x (A17): <repo>/.build/ui-snapshots/design/link-preview-<look>.png.

@MainActor
struct LinkPreviewTests {
  private static let blue = RGBA(red: 66, green: 133, blue: 244)

  /// A solid `color` PNG of exactly `width` x `height` pixels (72 dpi: points = pixels).
  static func png(width: Int, height: Int, color: RGBA = blue) -> Data {
    guard
      let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
      let data = rep.bitmapData
    else { preconditionFailure("could not make a test bitmap") }
    for pixel in 0..<(rep.bytesPerRow / 4 * height) {
      data[pixel * 4] = UInt8(color.red)
      data[pixel * 4 + 1] = UInt8(color.green)
      data[pixel * 4 + 2] = UInt8(color.blue)
      data[pixel * 4 + 3] = 255
    }
    rep.size = NSSize(width: width, height: height)
    guard let encoded = rep.representation(using: .png, properties: [:]) else {
      preconditionFailure("could not encode a test bitmap")
    }
    return encoded
  }

  private func fitting(_ data: Data, width: CGFloat = 400) -> CGSize {
    NSHostingView(rootView: LinkPreview(data: data).frame(width: width)).fittingSize
  }

  @Test func theTokensAreTheNamedOnes() {
    #expect(Metric.linkPreviewMaxHeight == 160)
    #expect(Radius.linkPreview == 4)
  }

  @Test func aWideImageIsFittedToTheMaxHeight() {
    let size = fitting(Self.png(width: 640, height: 360))
    #expect(abs(size.height - Metric.linkPreviewMaxHeight) <= 1, "\(size)")  // fittingSize rounds up
  }

  @Test func aTallImageIsLimitedByHeightAndKeepsItsAspect() throws {
    let rep = try #require(
      Snapshots.render("link-preview-tall", look: .light, width: 400, height: 200) {
        LinkPreview(data: Self.png(width: 100, height: 400))
      })
    #expect(rep.rgba(x: 16 + 20, y: 16 + 80)?.isClose(to: Self.blue, tolerance: 3) == true)
    #expect(rep.rgba(x: 16 + 60, y: 16 + 80)?.isClose(to: RGBA(hex: GnomeColor.bg.values.light), tolerance: 14) == true)
  }

  @Test func aSmallImageIsNotEnlarged() {
    let size = fitting(Self.png(width: 40, height: 20))
    #expect(size.height == 20, "\(size)")
  }

  @Test func bytesThatAreNotAnImageDrawNothing() {
    #expect(fitting(Data("not an image".utf8)).height == 0)
    #expect(fitting(Data()).height == 0)
  }

  @Test func theDecodedImageCacheIsBoundedLikeTheModelsPreviewCache() {
    #expect(LinkPreviewCache.imageLimit == 50, "mirrors Gnome.maxLinkPreviews, which GnomeDesign cannot see")
    #expect(LinkPreviewCache.images.countLimit == LinkPreviewCache.imageLimit)
  }

  @Test(arguments: SnapshotLook.allCases)
  func snapshots(look: SnapshotLook) throws {
    let rep = try #require(
      Snapshots.renderHosted("link-preview", look: look, width: 400, height: 200) {
        LinkPreview(data: Self.png(width: 320, height: 180))
      })
    #expect(rep.pixelsWide == 400 && rep.pixelsHigh == 200, "1x")
    // 320 x 180 fitted into 160 high is 284 wide: the image, then the board background to its right and below
    #expect(rep.rgba(x: 16 + 100, y: 16 + 80)?.isClose(to: Self.blue, tolerance: 3) == true, "image \(look)")
    #expect(
      rep.rgba(x: 16 + 320, y: 16 + 80)?.isClose(to: look.expected(.bg), tolerance: 3) == true, "right of the image")
    #expect(rep.rgba(x: 16 + 100, y: 16 + 170)?.isClose(to: look.expected(.bg), tolerance: 3) == true, "below it")
    // the content box's border on the left edge (the image is clipped to radius 4 and outlined by `--border`)
    // (SwiftUI content has no Increase Contrast rendering in-process, so that look shows the dark token)
    let border = look == .darkHighContrast ? SnapshotLook.dark.expected(.border) : look.expected(.border)
    #expect(rep.rgba(x: 16, y: 16 + 80)?.isClose(to: border, tolerance: 12) == true, "border \(look)")
  }
}
