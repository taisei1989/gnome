// Toast HUD and the app icon artwork. The ONLY file in the repo that may call `.glassEffect` (rule A11).
//
// MARK: Usage
//
//   ToastCapsule(text: message.text)                           // the ONLY glass in the app
//   NSApp.applicationIconImage = AppIconArtwork.image(.dark)   // shell, from Preferences.iconVariant
//   // build time: render the Icon Composer layers (apps/macos/Gnome AppIcon.icon) from the SAME geometry
//   AppIconArtwork.iconComposerLayers()                        // [(name, svg)]
//   // asset catalog PNGs: scripts/generate-app-icon.sh (a GnomeDesignTests test writes them from this file)

public import AppKit
public import SwiftUI

/// Bottom-centre, single instance, 13/400 text (02 toast). CHANGE: a Liquid Glass capsule instead of the bordered
/// `--raised` box: the toast floats above content, which is exactly the control layer glass is for.
///
/// - The capsule hugs its text (`max-width: calc(100vw - 32px)` in the reference: the caller leaves the 16 pt
///   gutters; a longer message wraps inside the proposed width).
/// - Accessibility: appearing posts a VoiceOver announcement (reference `role=status aria-live=polite`).
/// - Duration: `Metric.toastDuration` (3.6 s). The MODEL owns the timer; this view only draws.
public struct ToastCapsule: View {
  let text: String
  public init(text: String) { self.text = text }

  public var body: some View {
    Text(verbatim: text).textRole(.body)
      .multilineTextAlignment(.center)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.horizontal, 14).padding(.vertical, 8)
      .glassEffect(.regular, in: .capsule)
      .accessibilityElement(children: .combine)
      .onAppear { AccessibilityNotification.Announcement(text).post() }
  }
}

/// `drawIcon(variant)` geometry (02 section A.9) as ONE table: a 256 canvas, tile 16/16/224/224 r54 stroke 3, bars
/// r10 at x 60/109/158. The CoreGraphics drawing (`image`, `bitmap`, `pngData`) and the Icon Composer layers
/// (`iconComposerLayers`) both read `IconGeometry`, and a test compares it with the DERIVED SVGs, so the shipped
/// icon, the Dock override and the in-app tiles cannot drift (derived, not synced).
nonisolated public enum AppIconArtwork {
  public enum Variant: String, CaseIterable, Sendable { case dark, light }

  /// The geometry of docs/spec/icons/DERIVED-app-icon-{dark,light}.svg (y-down, 256-unit canvas), scaled to `pixels`
  /// and rendered into a bitmap of exactly `pixels` x `pixels` (1x, so the image is crisp at every size).
  public static func image(_ variant: Variant, pixels: Int = 256) -> NSImage {
    let side = CGFloat(max(pixels, 1))
    let image = NSImage(size: NSSize(width: side, height: side))
    image.addRepresentation(bitmap(variant, pixels: pixels))
    return image
  }

  /// A bitmap of exactly `pixels` x `pixels` px, sRGB, RGBA with transparent corners. Not a lazy drawing handler:
  /// what is exported is what was drawn at that pixel size. The context IS sRGB, so the reference hex values are the
  /// bytes in the file (no device-to-sRGB shift).
  public static func bitmap(_ variant: Variant, pixels: Int) -> NSBitmapImageRep {
    let side = max(pixels, 1)
    let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    guard
      let context = CGContext(
        data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
      let image = { () -> CGImage? in
        draw(variant, in: context, side: CGFloat(side))
        return context.makeImage()
      }()
    else { return NSBitmapImageRep() }
    let rep = NSBitmapImageRep(cgImage: image)
    rep.size = NSSize(width: side, height: side)  // 1x: one pixel per point
    return rep
  }

  /// PNG bytes of `bitmap(_:pixels:)` (the asset catalog slices).
  public static func pngData(_ variant: Variant, pixels: Int) -> Data? {
    bitmap(variant, pixels: pixels).representation(using: .png, properties: [:])
  }

  /// SVG strings for the Icon Composer layers (a build-time tool writes them; Icon Composer supplies the default /
  /// dark / clear / tinted looks on macOS 26): the accent bar and the two neutral bars as separate layers over the
  /// system background (the tile is the system's, so it is not a layer). Same geometry as the CoreGraphics drawing.
  public static func iconComposerLayers(_ variant: Variant = .dark) -> [(name: String, svg: String)] {
    let look = IconGeometry.look(variant)
    return IconGeometry.bars.map { bar in
      let hex = String(format: "#%06x", bar.isAccent ? look.accent : look.bars)
      let canvas = IconGeometry.canvas
      let svg =
        "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(Int(canvas))\" height=\"\(Int(canvas))\" "
        + "viewBox=\"0 0 \(Int(canvas)) \(Int(canvas))\">"
        + "<rect x=\"\(bar.x)\" y=\"\(bar.y)\" width=\"\(bar.width)\" height=\"\(bar.height)\" "
        + "rx=\"\(IconGeometry.barRadius)\" fill=\"\(hex)\"/></svg>"
      return (bar.name, svg)
    }
  }

  // MARK: Drawing

  private static func draw(_ variant: Variant, in context: CGContext, side: CGFloat) {
    let look = IconGeometry.look(variant)
    let scale = side / IconGeometry.canvas
    context.saveGState()
    context.setShouldAntialias(true)
    context.interpolationQuality = .high
    // y-down, 256-unit canvas (the reference's coordinate system), scaled to the bitmap.
    context.translateBy(x: 0, y: side)
    context.scaleBy(x: scale, y: -scale)

    let tile = IconGeometry.tile
    let tilePath = CGPath(
      roundedRect: CGRect(x: tile.x, y: tile.y, width: tile.size, height: tile.size), cornerWidth: tile.radius,
      cornerHeight: tile.radius, transform: nil)
    context.addPath(tilePath)
    context.setFillColor(color(look.background))
    context.fillPath()
    context.addPath(tilePath)
    context.setStrokeColor(color(look.border))
    context.setLineWidth(tile.stroke)  // centred on the path: 1.5 in, 1.5 out
    context.strokePath()

    for bar in IconGeometry.bars {
      let rect = CGRect(x: bar.x, y: bar.y, width: bar.width, height: bar.height)
      context.addPath(
        CGPath(
          roundedRect: rect, cornerWidth: IconGeometry.barRadius, cornerHeight: IconGeometry.barRadius,
          transform: nil))
      context.setFillColor(color(bar.isAccent ? look.accent : look.bars))
      context.fillPath()
    }
    context.restoreGState()
  }

  private static func color(_ hex: UInt32) -> CGColor {
    CGColor(
      srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
      blue: CGFloat(hex & 0xff) / 255, alpha: 1)
  }
}

/// The ONE geometry table of the app icon (02 section A.9, js `drawIcon`): internal so the tests can compare it
/// with `docs/spec/icons/DERIVED-app-icon-{dark,light}.svg`.
nonisolated enum IconGeometry {
  static let canvas: CGFloat = 256

  /// Tile: rounded rect x=16, y=16, w=h=224, radius 54, 3 pt stroke centred on the path.
  static let tile = (x: CGFloat(16), y: CGFloat(16), size: CGFloat(224), radius: CGFloat(54), stroke: CGFloat(3))

  /// Bars: rounded rects, radius 10, no stroke (the workspace mark `ws-mark.svg` scaled by about 9.75).
  static let barRadius: CGFloat = 10
  struct Bar {
    let name: String
    let x: CGFloat
    let y: CGFloat
    let width: CGFloat
    let height: CGFloat
    let isAccent: Bool
  }
  static let bars: [Bar] = [
    Bar(name: "bar-accent", x: 60, y: 70, width: 38, height: 116, isAccent: true),
    Bar(name: "bar-neutral-1", x: 109, y: 70, width: 38, height: 78, isAccent: false),
    Bar(name: "bar-neutral-2", x: 158, y: 70, width: 38, height: 96, isAccent: false),
  ]

  static func look(_ variant: AppIconArtwork.Variant) -> AppIconLook.Look {
    variant == .dark ? AppIconLook.dark : AppIconLook.light
  }

  /// The asset catalog slices (`AppIcon.appiconset`): file name and pixel size.
  static let iconSet: [(file: String, pixels: Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32), ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256), ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512), ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
  ]
}
