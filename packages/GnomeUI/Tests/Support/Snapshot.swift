// Snapshot helper (rule A17): renders a SwiftUI view to a PNG at scale 1 under
// `<repo>/.build/ui-snapshots/ui/<name>-<light|dark|dark-hc>.png` and hands back the pixels for real assertions.
//
// Everything renders through an offscreen `NSWindow` + `NSHostingView` (never `ImageRenderer`: it cannot draw
// NSViewRepresentable content such as `GrowingTextView`, nor `List` or `NavigationSplitView`). The window is
// borderless, parked far outside every screen and ordered front, so layout, appearance and the SwiftUI update cycle
// run for real; `cacheDisplay(in:to:)` then draws the view hierarchy into a 1x bitmap. No screen-recording
// permission is involved (the window server is never asked for pixels).

import AppKit
import SwiftUI

@MainActor
enum Snapshot {
  /// The appearances of A17: light, dark and Increase Contrast (the high-contrast variant of each).
  enum Mode: String, CaseIterable, Sendable {
    case light
    case dark
    case lightHighContrast = "light-hc"
    case darkHighContrast = "dark-hc"

    var appearanceName: NSAppearance.Name {
      switch self {
      case .light: .aqua
      case .dark: .darkAqua
      case .lightHighContrast: .accessibilityHighContrastAqua
      case .darkHighContrast: .accessibilityHighContrastDarkAqua
      }
    }

    var isDark: Bool { self == .dark || self == .darkHighContrast }
  }

  /// The modes every content component records (light, dark, dark Increase Contrast: the three of the brief).
  static let standardModes: [Mode] = [.light, .dark, .darkHighContrast]

  /// Whether some display can hold a REAL window of `size`. A real window draws only where a display is (the part
  /// off-screen stays transparent in `cacheDisplay`), and CI runners have a 1024x768 display, so the 1280 pt
  /// real-window snapshots run where they can be true. The composed snapshots do not depend on the display.
  nonisolated static func displayHolds(_ size: CGSize) async -> Bool {
    await MainActor.run {
      NSScreen.screens.contains { $0.frame.width >= size.width && $0.frame.height >= size.height }
    }
  }
  /// The two plain modes (large composite surfaces).
  static let plainModes: [Mode] = [.light, .dark]

  /// `<repo>/.build/ui-snapshots/ui`, from this file's own path (`<repo>/packages/GnomeUI/Tests/Support/Snapshot.swift`).
  /// `GNOME_SNAPSHOT_DIR` overrides it (a build tree that reaches these sources through a symlink).
  static let directory: URL = {
    if let override = ProcessInfo.processInfo.environment["GNOME_SNAPSHOT_DIR"], !override.isEmpty {
      return URL(fileURLWithPath: override, isDirectory: true)
    }
    var url = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { url.deleteLastPathComponent() }
    return url.appending(path: ".build/ui-snapshots/ui", directoryHint: .isDirectory)
  }()

  /// One rendered image: the bitmap (1 pixel = 1 point) and where it was written.
  struct Shot {
    let name: String
    let mode: Mode
    let size: CGSize
    let rep: NSBitmapImageRep
    let url: URL

    var pixelsWide: Int { rep.pixelsWide }
    var pixelsHigh: Int { rep.pixelsHigh }

    /// The sRGB colour of the pixel at (x, y), y down from the top.
    func color(x: Int, y: Int) -> SRGB {
      guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return SRGB(r: 0, g: 0, b: 0, a: 0) }
      return SRGB(
        r: Double(color.redComponent), g: Double(color.greenComponent), b: Double(color.blueComponent),
        a: Double(color.alphaComponent))
    }

    /// Every pixel of a rectangle (clamped to the image).
    func pixels(in rect: CGRect? = nil) -> [SRGB] {
      let full = CGRect(x: 0, y: 0, width: pixelsWide, height: pixelsHigh)
      let area = rect.map { $0.intersection(full) } ?? full
      var result: [SRGB] = []
      result.reserveCapacity(Int(area.width * area.height))
      for y in Int(area.minY)..<Int(area.maxY) {
        for x in Int(area.minX)..<Int(area.maxX) { result.append(color(x: x, y: y)) }
      }
      return result
    }

    /// Number of distinct colours (quantised to 5 bits per channel): a blank image has one or two.
    var distinctColors: Int {
      var seen = Set<UInt32>()
      for pixel in pixels() { seen.insert(pixel.quantised) }
      return seen.count
    }

    /// The share of pixels that differ from the corner pixel: 0 for a flat image.
    var inkFraction: Double {
      let all = pixels()
      guard let first = all.first else { return 0 }
      let differing = all.filter { !$0.isClose(to: first, tolerance: 0.02) }.count
      return Double(differing) / Double(all.count)
    }

    /// True if some pixel in `rect` is within `tolerance` of `expected`.
    func contains(_ expected: SRGB, in rect: CGRect? = nil, tolerance: Double = 0.02) -> Bool {
      pixels(in: rect).contains { $0.isClose(to: expected, tolerance: tolerance) }
    }

    /// The most frequent colour of a rectangle (quantised), as a representative pixel.
    func dominantColor(in rect: CGRect? = nil) -> SRGB {
      var counts: [UInt32: (count: Int, color: SRGB)] = [:]
      for pixel in pixels(in: rect) {
        let key = pixel.quantised
        counts[key] = (((counts[key]?.count ?? 0) + 1), pixel)
      }
      return counts.values.max { $0.count < $1.count }?.color ?? SRGB(r: 0, g: 0, b: 0, a: 0)
    }
  }

  struct SRGB: Equatable {
    var r: Double
    var g: Double
    var b: Double
    var a: Double

    func isClose(to other: SRGB, tolerance: Double) -> Bool {
      abs(r - other.r) <= tolerance && abs(g - other.g) <= tolerance && abs(b - other.b) <= tolerance
    }

    /// 5 bits per channel, packed.
    var quantised: UInt32 {
      func q(_ v: Double) -> UInt32 { UInt32(max(0, min(31, (v * 31).rounded()))) }
      return (q(r) << 10) | (q(g) << 5) | q(b)
    }

    init(r: Double, g: Double, b: Double, a: Double = 1) {
      self.r = r
      self.g = g
      self.b = b
      self.a = a
    }

    init(hex: UInt32) {
      self.init(
        r: Double((hex >> 16) & 0xff) / 255, g: Double((hex >> 8) & 0xff) / 255, b: Double(hex & 0xff) / 255)
    }
  }

  /// The sRGB value of a dynamic `NSColor` token as `mode`'s appearance resolves it.
  static func resolve(_ color: NSColor, in mode: Mode) -> SRGB {
    var result = SRGB(r: 0, g: 0, b: 0, a: 0)
    NSAppearance(named: mode.appearanceName)?.performAsCurrentDrawingAppearance {
      if let rgb = color.usingColorSpace(.sRGB) {
        result = SRGB(
          r: Double(rgb.redComponent), g: Double(rgb.greenComponent), b: Double(rgb.blueComponent),
          a: Double(rgb.alphaComponent))
      }
    }
    return result
  }

  // MARK: Hosting

  /// A live offscreen window hosting `content`; kept open by the caller while it interacts with the view.
  @MainActor
  final class Host<Content: View> {
    let window: NSWindow
    let hosting: NSHostingView<Content>

    init(content: Content, size: CGSize, mode: Mode) {
      _ = NSApplication.shared
      hosting = NSHostingView(rootView: content)
      hosting.frame = CGRect(origin: .zero, size: size)
      window = NSWindow(
        contentRect: CGRect(origin: CGPoint(x: -30_000, y: -30_000), size: size), styleMask: [.borderless],
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.appearance = NSAppearance(named: mode.appearanceName)
      window.contentView = hosting
      window.orderFrontRegardless()
      settle()
    }

    /// Lets the SwiftUI update cycle, layout and display run.
    func settle(_ seconds: TimeInterval = 0.25) {
      hosting.layoutSubtreeIfNeeded()
      RunLoop.current.run(until: Date().addingTimeInterval(seconds))
      hosting.layoutSubtreeIfNeeded()
      hosting.displayIfNeeded()
    }

    func close() { window.orderOut(nil) }

    isolated deinit { window.orderOut(nil) }
  }

  /// A titled, unified-toolbar window hosting a whole scene root (`MainWindow`), built like the `Window` scene's: a
  /// hosting controller with no size feedback (the window keeps the size the test gives it) and a toolbar without
  /// a title. Parked at 1% alpha so nothing flashes on a real screen; AppKit still lays out and draws it.
  /// Captured through the theme frame, so the title bar and the toolbar are in the image. Known limits of
  /// `cacheDisplay`: Liquid Glass is not composited (the New issue capsule shows without its tint) and the sidebar's
  /// glass container is not drawn (the sidebar is snapshotted on its own).
  /// A titled window that keeps the size the test gives it. AppKit constrains a titled window's frame to its screen,
  /// and CI runners have a 1024x768 display: the 1280 pt snapshots came out 1024 wide (blank where the samples
  /// look). Snapshots are about the window's content at a stated width, not about the screen they happen to run on.
  final class UnconstrainedWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
  }

  @MainActor
  final class WindowHost {
    let window: NSWindow
    let mode: Mode

    init<Content: View>(
      content: Content, size: CGSize, mode: Mode, sizing: NSHostingSizingOptions = []
    ) {
      _ = NSApplication.shared
      self.mode = mode
      let controller = NSHostingController(rootView: content)
      controller.sizingOptions = sizing
      window = UnconstrainedWindow(contentViewController: controller)
      window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
      window.toolbarStyle = .unified
      window.titleVisibility = .hidden
      window.isReleasedWhenClosed = false
      window.appearance = NSAppearance(named: mode.appearanceName)
      window.setContentSize(size)
      window.alphaValue = 0.01
      window.makeKeyAndOrderFront(nil)
      settle()
    }

    func settle(_ seconds: TimeInterval = 0.9) {
      RunLoop.current.run(until: Date().addingTimeInterval(seconds))
      window.contentView?.layoutSubtreeIfNeeded()
    }

    func resize(to size: CGSize) {
      var frame = window.frame
      frame.size = size
      window.setFrame(frame, display: true)
      settle()
    }

    /// The window frame (title bar and toolbar included) as a 1x bitmap, written as `<name>-<mode>.png`.
    func capture(_ name: String) -> Shot {
      guard let frameView = window.contentView?.superview else { preconditionFailure("window has no frame view") }
      let rep = Snapshot.bitmap(of: frameView)
      let url = Snapshot.write(rep, name: name, mode: mode)
      return Shot(name: name, mode: mode, size: frameView.bounds.size, rep: rep, url: url)
    }

    func close() { window.orderOut(nil) }

    isolated deinit { window.orderOut(nil) }
  }

  /// Every `NSView` of type `V` below `root`, depth first.
  static func descendants<V: NSView>(of root: NSView, as type: V.Type = V.self) -> [V] {
    var found: [V] = []
    func walk(_ view: NSView) {
      if let match = view as? V { found.append(match) }
      for child in view.subviews { walk(child) }
    }
    walk(root)
    return found
  }

  /// Draws a view hierarchy into a 1x bitmap (1 pixel = 1 point, whatever the screen's backing scale).
  static func bitmap(of view: NSView) -> NSBitmapImageRep {
    let bounds = view.bounds
    let width = max(1, Int(bounds.width.rounded()))
    let height = max(1, Int(bounds.height.rounded()))
    guard
      let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
    else { preconditionFailure("could not allocate a \(width)x\(height) bitmap") }
    rep.size = bounds.size  // 1 pixel per point
    view.cacheDisplay(in: bounds, to: rep)
    return rep
  }

  @discardableResult
  static func write(_ rep: NSBitmapImageRep, name: String, mode: Mode) -> URL {
    let url = directory.appending(path: "\(name)-\(mode.rawValue).png")
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      guard let data = rep.representation(using: .png, properties: [:]) else {
        preconditionFailure("PNG encoding failed for \(name)")
      }
      try data.write(to: url, options: .atomic)
    } catch {
      preconditionFailure("could not write \(url.path): \(error)")
    }
    return url
  }

  // MARK: Capture

  /// Renders `content` at `size` in `mode`, writes `<name>-<mode>.png` and returns the pixels.
  @discardableResult
  static func capture<Content: View>(
    _ name: String, mode: Mode, size: CGSize, settle: TimeInterval = 0.3,
    interact: ((NSView) -> Void)? = nil, @ViewBuilder content: () -> Content
  ) -> Shot {
    let host = Host(
      content: content().frame(width: size.width, height: size.height, alignment: .topLeading), size: size, mode: mode)
    host.settle(settle)
    if let interact {
      interact(host.hosting)
      host.settle(settle)
    }
    let rep = bitmap(of: host.hosting)
    let url = write(rep, name: name, mode: mode)
    host.close()
    return Shot(name: name, mode: mode, size: size, rep: rep, url: url)
  }

  /// Renders `content` to a bitmap without writing a file (a piece of a composed image).
  static func render<Content: View>(
    mode: Mode, size: CGSize, settle: TimeInterval = 0.4, @ViewBuilder content: () -> Content
  ) -> NSBitmapImageRep {
    let host = Host(
      content: content().frame(width: size.width, height: size.height, alignment: .topLeading), size: size, mode: mode)
    host.settle(settle)
    let rep = bitmap(of: host.hosting)
    host.close()
    return rep
  }

  /// One layer of a composed image: a bitmap and its top-left origin in the result.
  struct Layer {
    let rep: NSBitmapImageRep
    let origin: CGPoint
  }

  /// Draws `layers` over a flat `background` into a 1x bitmap of `size`, writes `<name>-<mode>.png` and returns it. Used
  /// for `main-composed-*`: the pieces of the main window rendered separately at the real column widths, where
  /// `cacheDisplay` of the live window cannot paint a piece (the sidebar's glass container, a toggled inspector).
  @discardableResult
  static func compose(
    _ name: String, mode: Mode, size: CGSize, background: NSColor, layers: [Layer]
  ) -> Shot {
    let width = Int(size.width)
    let height = Int(size.height)
    guard
      let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
      let context = NSGraphicsContext(bitmapImageRep: rep)
    else { preconditionFailure("could not allocate the composed bitmap") }
    rep.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    NSAppearance(named: mode.appearanceName)?.performAsCurrentDrawingAppearance {
      background.setFill()
      NSRect(origin: .zero, size: size).fill()
    }
    for layer in layers {
      let height = CGFloat(layer.rep.pixelsHigh)
      let rect = NSRect(
        x: layer.origin.x, y: size.height - layer.origin.y - height, width: CGFloat(layer.rep.pixelsWide),
        height: height)
      layer.rep.draw(in: rect)
    }
    NSGraphicsContext.restoreGraphicsState()
    let url = write(rep, name: name, mode: mode)
    return Shot(name: name, mode: mode, size: size, rep: rep, url: url)
  }

  /// `capture` for each mode; returns the shots in mode order.
  @discardableResult
  static func captureAll<Content: View>(
    _ name: String, modes: [Mode] = standardModes, size: CGSize, settle: TimeInterval = 0.3,
    interact: ((NSView) -> Void)? = nil, @ViewBuilder content: () -> Content
  ) -> [Shot] {
    modes.map { mode in capture(name, mode: mode, size: size, settle: settle, interact: interact, content: content) }
  }
}
