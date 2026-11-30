import AppKit
import Foundation
import SwiftUI
import Testing

@testable import GnomeDesign

// Shared helpers of the GnomeDesign tests: the repo root, pixel reading, snapshot rendering, run-loop pumping.

enum Repo {
  /// The repository root: the nearest ancestor of this file that holds `Package.swift`.
  static let root: URL = {
    var url = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent()
    while url.path != "/" {
      if FileManager.default.fileExists(atPath: url.appendingPathComponent("Package.swift").path) { return url }
      url.deleteLastPathComponent()
    }
    return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
  }()

  static func file(_ relative: String) -> URL { root.appendingPathComponent(relative) }

  static func text(_ relative: String) throws -> String {
    try String(contentsOf: file(relative), encoding: .utf8)
  }
}

// MARK: - Colour reading

struct RGBA: Hashable, CustomStringConvertible {
  var red: Int
  var green: Int
  var blue: Int
  var alpha: Int

  init(red: Int, green: Int, blue: Int, alpha: Int = 255) {
    self.red = red
    self.green = green
    self.blue = blue
    self.alpha = alpha
  }

  init(hex: UInt32) {
    self.init(red: Int((hex >> 16) & 0xff), green: Int((hex >> 8) & 0xff), blue: Int(hex & 0xff))
  }

  init?(_ color: NSColor) {
    guard let c = color.usingColorSpace(.sRGB) else { return nil }
    self.init(
      red: Int((c.redComponent * 255).rounded()), green: Int((c.greenComponent * 255).rounded()),
      blue: Int((c.blueComponent * 255).rounded()), alpha: Int((c.alphaComponent * 255).rounded()))
  }

  var description: String { String(format: "#%02x%02x%02x/%d", red, green, blue, alpha) }

  /// Equal within `tolerance` per channel (colour management rounds by one or two steps).
  func isClose(to other: RGBA, tolerance: Int = 2) -> Bool {
    abs(red - other.red) <= tolerance && abs(green - other.green) <= tolerance && abs(blue - other.blue) <= tolerance
  }
}

@MainActor
enum Appearances {
  static let aqua = NSAppearance(named: .aqua)
  static let darkAqua = NSAppearance(named: .darkAqua)
  // `NSAppearance(named:)` collapses the accessibility names to plain aqua / darkAqua; `init(appearanceNamed:bundle:)`
  // builds the real high-contrast appearances (their `name` is the accessibility one).
  static let highContrastAqua = NSAppearance(appearanceNamed: .accessibilityHighContrastAqua, bundle: nil)
  static let highContrastDarkAqua = NSAppearance(appearanceNamed: .accessibilityHighContrastDarkAqua, bundle: nil)
}

/// The sRGB value a (dynamic) colour has when drawn under `appearance`.
@MainActor
func resolve(_ color: NSColor, in appearance: NSAppearance?) -> RGBA? {
  guard let appearance else { return nil }
  var result: RGBA?
  appearance.performAsCurrentDrawingAppearance { result = RGBA(color) }
  return result
}

// MARK: - Pixels

extension NSBitmapImageRep {
  /// The 8-bit sRGB value of a pixel. sRGB-tagged RGBA bitmaps (everything the helpers below produce) are read raw
  /// and un-premultiplied: `colorAt` would hand back a "calibrated" colour whose conversion shifts the values.
  func rgba(x: Int, y: Int) -> RGBA? {
    guard x >= 0, y >= 0, x < pixelsWide, y < pixelsHigh else { return nil }
    if colorSpace == .sRGB, bitsPerSample == 8, samplesPerPixel == 4, let data = bitmapData {
      let pixel = data + y * bytesPerRow + x * 4
      let alphaFirst = bitmapFormat.contains(.alphaFirst)
      var samples =
        alphaFirst ? [Int(pixel[1]), Int(pixel[2]), Int(pixel[3])] : [Int(pixel[0]), Int(pixel[1]), Int(pixel[2])]
      let alpha = Int(alphaFirst ? pixel[0] : pixel[3])
      if !bitmapFormat.contains(.alphaNonpremultiplied), alpha > 0, alpha < 255 {
        samples = samples.map { min(255, ($0 * 255 + alpha / 2) / alpha) }
      }
      return RGBA(red: samples[0], green: samples[1], blue: samples[2], alpha: alpha)
    }
    guard let color = colorAt(x: x, y: y) else { return nil }
    return RGBA(color)
  }

  /// Pixels that are visibly drawn (alpha above a small threshold).
  var inkedPixelCount: Int {
    var count = 0
    for y in 0..<pixelsHigh {
      for x in 0..<pixelsWide where (colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.05 { count += 1 }
    }
    return count
  }

  /// Distinct colours (quantised to 16 levels), a cheap "is this more than a flat fill" measure.
  var distinctColorCount: Int {
    var seen = Set<UInt32>()
    for y in 0..<pixelsHigh {
      for x in 0..<pixelsWide {
        guard let c = RGBA(colorAt(x: x, y: y) ?? .clear) else { continue }
        seen.insert(UInt32(c.red >> 4) << 16 | UInt32(c.green >> 4) << 8 | UInt32(c.blue >> 4))
      }
    }
    return seen.count
  }

  func pngData() -> Data? { representation(using: .png, properties: [:]) }
}

/// Draws `image` into an exactly `points*scale` pixel sRGB bitmap (a `points`-sized image at `scale` x).
@MainActor
func render(_ image: NSImage, points: CGFloat, scale: Int = 1, appearance: NSAppearance? = Appearances.aqua)
  -> NSBitmapImageRep
{
  let side = Int(points) * scale
  let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
  guard
    let context = CGContext(
      data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
  else { return NSBitmapImageRep() }
  context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
  let saved = NSGraphicsContext.current
  NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
  (appearance ?? Appearances.aqua)?.performAsCurrentDrawingAppearance {
    image.draw(in: NSRect(x: 0, y: 0, width: points, height: points), from: .zero, operation: .sourceOver, fraction: 1)
  }
  NSGraphicsContext.current = saved
  guard let cgImage = context.makeImage() else { return NSBitmapImageRep() }
  let rep = NSBitmapImageRep(cgImage: cgImage)
  rep.size = NSSize(width: points, height: points)
  return rep
}

/// Re-draws any bitmap (a `cacheDisplay` result in the display profile, an `ImageRenderer` image) into sRGB, so its
/// pixels can be compared with token hex values.
func srgb(_ rep: NSBitmapImageRep) -> NSBitmapImageRep {
  let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
  guard let source = rep.cgImage,
    let context = CGContext(
      data: nil, width: source.width, height: source.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
  else { return rep }
  context.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
  guard let converted = context.makeImage() else { return rep }
  let result = NSBitmapImageRep(cgImage: converted)
  result.size = rep.size
  return result
}

// MARK: - Run loop

/// Lets SwiftUI and AppKit finish pending work (view updates, main-queue hops).
@MainActor
func pump(_ seconds: TimeInterval = 0.05) {
  RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
}

extension NSView {
  func firstSubview<T: NSView>(ofType type: T.Type) -> T? {
    if let match = self as? T { return match }
    for sub in subviews { if let match = sub.firstSubview(ofType: type) { return match } }
    return nil
  }
}

// MARK: - Snapshots (A17)

/// One of the three looks every content component is snapshotted in.
enum SnapshotLook: String, CaseIterable, Sendable {
  case light
  case dark
  case darkHighContrast = "dark-hc"

  var colorScheme: ColorScheme { self == .light ? .light : .dark }

  /// The sRGB value a token must have in this look (Increase Contrast uses the dark high-contrast variants).
  func expected(_ token: GnomeColor) -> RGBA {
    switch self {
    case .light: RGBA(hex: token.values.light)
    case .dark: RGBA(hex: token.values.dark)
    case .darkHighContrast: RGBA(hex: token.values.highContrastDark ?? token.values.dark)
    }
  }

  @MainActor var appearance: NSAppearance? {
    switch self {
    case .light: Appearances.aqua
    case .dark: Appearances.darkAqua
    case .darkHighContrast: Appearances.highContrastDarkAqua
    }
  }
}

enum Snapshots {
  static let directory: URL = {
    let url = Repo.file(".build/ui-snapshots/design")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }()

  @MainActor
  static func write(_ rep: NSBitmapImageRep, name: String, look: SnapshotLook) {
    let url = directory.appendingPathComponent("\(name)-\(look.rawValue).png")
    try? rep.pngData()?.write(to: url)
  }

  /// Renders SwiftUI content on the `bg` token in light or dark, writes the PNG and returns the bitmap
  /// (`ImageRenderer`, scale 1, `colorScheme` environment). `colorSchemeContrast` has no public setter and SwiftUI
  /// ignores high-contrast NSAppearances, so SwiftUI content has no HC rendering. `ImageRenderer` cannot draw
  /// NSViewRepresentable content: use `renderHosted` for those.
  @MainActor
  static func render<Content: View>(
    _ name: String, look: SnapshotLook, width: CGFloat, height: CGFloat, @ViewBuilder content: () -> Content
  ) -> NSBitmapImageRep? {
    let framed = content()
      .padding(16)
      .frame(width: width, height: height, alignment: .topLeading)
      .background(GnomeColor.bg.color)
      .environment(\.colorScheme, look.colorScheme)
    let renderer = ImageRenderer(content: framed)
    renderer.scale = 1
    guard let cgImage = renderer.cgImage else { return nil }
    let rep = srgb(NSBitmapImageRep(cgImage: cgImage))
    write(rep, name: name, look: look)
    return rep
  }

  /// Renders (possibly AppKit-backed) content in an offscreen window with the look's appearance and caches the
  /// display into a bitmap (no screen-recording permission needed).
  @MainActor
  static func renderHosted<Content: View>(
    _ name: String, look: SnapshotLook, width: CGFloat, height: CGFloat, @ViewBuilder content: () -> Content
  ) -> NSBitmapImageRep? {
    // The window carries the real appearance (HC dark for Increase Contrast); the colour scheme is also stated in the
    // environment because SwiftUI maps a high-contrast dark appearance to the LIGHT scheme here.
    let root = content()
      .padding(16)
      .frame(width: width, height: height, alignment: .topLeading)
      .background(GnomeColor.bg.color)
      .environment(\.colorScheme, look.colorScheme)
    let hosting = NSHostingView(rootView: root)
    hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
    let window = HostWindow.make(content: hosting, appearance: look.appearance)
    hosting.layoutSubtreeIfNeeded()
    pump(0.1)
    hosting.layoutSubtreeIfNeeded()
    // 1x: a bitmap of exactly width x height pixels (the window's backing scale would double it)
    guard
      let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(width), pixelsHigh: Int(height), bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
    else { return nil }
    rep.size = hosting.bounds.size
    hosting.cacheDisplay(in: hosting.bounds, to: rep)
    window.orderOut(nil)
    let converted = srgb(rep)
    write(converted, name: name, look: look)
    return converted
  }
}

enum HostWindow {
  /// An offscreen borderless window that holds `content`; AppKit-backed views get a real responder chain.
  @MainActor
  static func make(content: NSView, appearance: NSAppearance? = Appearances.aqua) -> NSWindow {
    _ = NSApplication.shared
    let window = NSWindow(
      contentRect: NSRect(x: -20000, y: -20000, width: content.frame.width, height: content.frame.height),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = appearance
    window.contentView = content
    window.orderFrontRegardless()
    return window
  }
}
