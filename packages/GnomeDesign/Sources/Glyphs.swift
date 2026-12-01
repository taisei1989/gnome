// Icons. Two sources, split by rule (docs/spec/05 section 4.5):
//   - Custom glyphs whose geometry IS the design language ship as the reference SVGs verbatim (docs/spec/icons ->
//     the `Glyphs` resource of this target, a drift-guarded copy), rendered by NSImage (native SVG support), so
//     stroke widths and dash patterns are the reference's own. `currentColor` glyphs are template images.
//   - Generic glyphs (plus, xmark, magnifyingglass, gearshape, arrow.up, checkmark) are SF Symbols in the views that
//     need them: under 0.3 pt stroke difference, and they match system chrome. `calendar`, `tag` and `link` are
//     custom here because the board draws them at 12 and 14 pt next to custom meta glyphs.
//
// Gnome's own art (NEW, no reference icon): the status glyphs In Review, Canceled and Duplicate and the five priority
// glyphs live in `GlyphsGnome/`, a second resource directory, so `Glyphs/` stays the byte-identical copy of
// docs/spec/icons that the drift guard compares. Their colours follow the precedent of `status-done.svg`, which bakes its
// fills into the SVG: In Review is green `#4cb782`, Canceled and Duplicate are a `#95a2b3` disc with a white mark (the
// grey and the green have no style.css rule, so they are not `GnomeColor` tokens; the parity test is untouched). The
// priority glyphs are `currentColor` templates with the dimmed bars at 30 % opacity, tinted by `fixedTint`.
//
// One SVG feeds BOTH content views (`image(size:)`) and native menus (`menuImage`, `Picker`/`Menu` items accept only
// Text/Image: custom SwiftUI icon views are dropped there, 05 pitfall 11).
//
// Stroke widths: NSImage renders the SVG at the size it is drawn, so the spec's "rendered stroke" (02 A.12:
// 1.4 of a 16 box is 1.23 pt at 14 pt, 1.05 pt at 12 pt) comes out right as long as callers use `image(size:)` at the
// spec sizes (14 for chrome glyphs, 12 for card meta).
//
// MARK: Usage
//
//   GnomeGlyph.statusInProgress.image(size: 14)                                       // content
//   Label { Text(verbatim: "In Progress") } icon: { GnomeGlyph.statusInProgress.menuImage }   // inside a Picker(.menu)
//   ProviderLogo(key: "claudeAgent", name: "Claude").frame(width: 16, height: 16)
//   FaviconTile(png: favicons[host], host: host, size: 14)

public import AppKit
public import Foundation
public import SwiftUI

public enum GnomeGlyph: String, CaseIterable, Sendable {
  case workspaceMark = "ws-mark"
  case navIssues = "nav-issues"
  case statusBacklog = "status-backlog"
  case statusTodo = "status-todo"
  case statusInProgress = "status-in_progress"
  case statusInReview = "status-in_review"
  case statusDone = "status-done"
  case statusCanceled = "status-canceled"
  case statusDuplicate = "status-duplicate"
  case priorityNone = "priority-none"
  case priorityUrgent = "priority-urgent"
  case priorityHigh = "priority-high"
  case priorityMedium = "priority-medium"
  case priorityLow = "priority-low"
  case checklist = "ui-checklist"
  case checklistDone = "ui-checklist-done"
  case agent = "ui-agent"
  case calendar = "ui-calendar"
  case tag = "ui-tag"
  case link = "ui-link"

  /// The glyphs with no reference icon: their SVGs are in `GlyphsGnome/`, not in the drift-guarded `Glyphs/`.
  static let gnomeOnly: [GnomeGlyph] = [
    .statusInReview, .statusCanceled, .statusDuplicate, .priorityNone, .priorityUrgent, .priorityHigh, .priorityMedium,
    .priorityLow,
  ]

  /// Template (tinted by foregroundStyle) unless the SVG has fixed colours: Done, In Review, Canceled and Duplicate.
  public var isTemplate: Bool {
    switch self {
    case .statusDone, .statusInReview, .statusCanceled, .statusDuplicate: false
    default: true
    }
  }

  /// Fixed tint for template glyphs whose colour is a token, e.g. In Progress = warn, the priority bars = secondary,
  /// Urgent = text. nil = inherit foregroundStyle. (Menus render template images in the menu's text colour, so the
  /// tinted glyphs are pre-tinted non-template copies for menu use.)
  public var fixedTint: GnomeColor? {
    switch self {
    case .statusInProgress: .warn
    case .priorityNone, .priorityHigh, .priorityMedium, .priorityLow: .secondary
    case .priorityUrgent: .text
    default: nil
    }
  }

  /// The colour baked into `menuImage`: the fixed tint, else `--secondary` (every reference glyph that reaches a menu
  /// is secondary: backlog, todo). nil = the SVG's own colours (done: accent disc, white check).
  var menuTint: GnomeColor? { isTemplate ? (fixedTint ?? .secondary) : nil }

  /// The SVG at its declared point size (14, 16 or 18), template-flagged. One image per case for the whole process.
  public var nsImage: NSImage {
    if let cached = GlyphStore.images[self] { return cached }
    let image = GlyphResources.image(named: rawValue) ?? NSImage(size: NSSize(width: 14, height: 14))
    image.isTemplate = isTemplate
    GlyphStore.images[self] = image
    return image
  }

  /// At the SVG's own size (not resizable). Prefer `image(size:)`.
  public var image: Image { Image(nsImage: nsImage) }

  /// A resizable, aspect-fit glyph in a `size` x `size` frame. Template glyphs take the surrounding foregroundStyle
  /// (glyphs with a `fixedTint` use it).
  public func image(size: CGFloat) -> some View { GlyphView(glyph: self, size: size) }

  /// Pre-tinted, non-template, appearance-aware copy for NSMenu-backed controls (14 pt). The image is drawn by a
  /// drawing handler, so it follows the appearance of whatever draws it (a menu in the app's theme).
  public var menuImage: Image {
    if let cached = GlyphStore.menuImages[self] { return Image(nsImage: cached) }
    let image = GlyphResources.menuImage(named: rawValue, tint: menuTint, box: 14)
    GlyphStore.menuImages[self] = image
    return Image(nsImage: image)
  }
}

/// Per-case caches (main actor: the enum is): the template images, and the menu images. A menu image costs a file read
/// and an SVG parse to build, and the status picker asks for four of them every time an inspector is built.
private enum GlyphStore {
  static var images: [GnomeGlyph: NSImage] = [:]
  static var menuImages: [GnomeGlyph: NSImage] = [:]
}

private struct GlyphView: View {
  let glyph: GnomeGlyph
  let size: CGFloat

  var body: some View {
    let image = Image(nsImage: glyph.nsImage).resizable().renderingMode(glyph.isTemplate ? .template : .original)
      .aspectRatio(contentMode: .fit).frame(width: size, height: size)
    if let tint = glyph.fixedTint {
      image.foregroundStyle(tint.color)
    } else {
      image
    }
  }
}

// MARK: - Resources

/// Loading and drawing of the bundled SVGs. `nonisolated`: the menu-image drawing handlers run wherever AppKit draws.
nonisolated enum GlyphResources {
  /// The reference copy (`Glyphs/`, byte-identical to docs/spec/icons), then Gnome's own art (`GlyphsGnome/`).
  static let directories = ["Glyphs", "GlyphsGnome"]

  static func data(named name: String) -> Data? {
    for directory in directories {
      if let url = Bundle.module.url(forResource: name, withExtension: "svg", subdirectory: directory) {
        return try? Data(contentsOf: url)
      }
    }
    return nil
  }

  /// A fresh parse of `Glyphs/<name>.svg` (NSImage with its SVG representation), or nil if the resource is missing.
  static func image(named name: String) -> NSImage? {
    guard let data = data(named: name) else { return nil }
    return NSImage(data: data)
  }

  /// The SVG with every `currentColor` replaced by `hex`, parsed: vector-crisp, no compositing needed. Parsed per
  /// draw (a menu draws its images when it opens; an `NSImage` cache would not be `Sendable`).
  static func tintedImage(named name: String, hex: UInt32) -> NSImage? {
    guard let data = data(named: name), let text = String(data: data, encoding: .utf8) else { return nil }
    let hexString = String(format: "#%06x", hex)
    return NSImage(data: Data(text.replacingOccurrences(of: "currentColor", with: hexString).utf8))
  }

  /// A non-template image in a `box` x `box` pt square that draws the SVG aspect-fit. `tint` bakes the token's
  /// colour for the drawing appearance into `currentColor`; nil draws the SVG as it is.
  static func menuImage(named name: String, tint: GnomeColor?, box: CGFloat) -> NSImage {
    let aspect = image(named: name).map { $0.size.width / max($0.size.height, 1) } ?? 1
    return NSImage(size: NSSize(width: box, height: box), flipped: false) { rect in
      let source: NSImage?
      if let tint {
        source = tintedImage(named: name, hex: tint.srgbHex(for: NSAppearance.currentDrawing()))
      } else {
        source = image(named: name)
      }
      source?.draw(in: fit(aspect: aspect, in: rect), from: .zero, operation: .sourceOver, fraction: 1)
      return true
    }
  }

  /// The largest rect of `aspect` (width / height) centred in `rect`.
  static func fit(aspect: CGFloat, in rect: NSRect) -> NSRect {
    guard aspect > 0, rect.width > 0, rect.height > 0 else { return rect }
    var size = rect.size
    if size.width / size.height > aspect {
      size.width = size.height * aspect
    } else {
      size.height = size.width / aspect
    }
    return NSRect(
      x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)
  }
}

// MARK: - Provider logos

/// Which provider keys have a bundled logo, and whether it is a `currentColor` (template) mark.
nonisolated enum ProviderLogoCatalog {
  /// key -> is template. Mono logos follow `--text`; claudeAgent, kiro, muse and antigravity keep their colour.
  static let templates: [String: Bool] = [
    "claudeAgent": false, "codex": true, "grok": true, "cursor": true, "opencode": true, "fx": true,
    "kiro": false, "muse": false, "pi": true, "antigravity": false, "acpRegistry:devin": true,
  ]

  /// The resource name of a key (`acpRegistry:devin` -> `provider-acpRegistry-devin`), nil when unknown.
  static func resource(for key: String) -> String? {
    guard templates[key] != nil else { return nil }
    return "provider-" + key.replacingOccurrences(of: ":", with: "-")
  }

  /// The monogram of a provider name: its first Unicode scalar, trimmed and uppercased; `?` when empty.
  static func monogram(_ name: String) -> String {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let first = trimmed.unicodeScalars.first else { return "?" }
    return String(first).uppercased()
  }

  /// The logo scaled to a 16 pt long side (the reference forces the 16 x 16 `.pi` box; the sources have no size).
  @MainActor static func image(for key: String) -> (image: NSImage, isTemplate: Bool)? {
    guard let resource = resource(for: key), let isTemplate = templates[key],
      let image = GlyphResources.image(named: resource)
    else { return nil }
    let longSide = max(image.size.width, image.size.height)
    guard longSide > 0 else { return nil }
    let scale = 16 / longSide
    image.size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
    image.isTemplate = isTemplate
    return (image, isTemplate)
  }
}

/// Provider logos by key (`driver`, or `acpRegistry:<id>`); unknown: 16 pt monogram tile (first code point
/// uppercased, `?` if empty). Mono logos are template (drawn in `--text`, like the reference `.pi`);
/// claudeAgent/kiro/muse/antigravity keep colour.
public struct ProviderLogo: View {
  let key: String
  let name: String
  public init(key: String, name: String) {
    self.key = key
    self.name = name
  }

  public var body: some View {
    Group {
      if let logo = ProviderLogoCatalog.image(for: key) {
        Image(nsImage: logo.image).resizable().renderingMode(logo.isTemplate ? .template : .original)
          .aspectRatio(contentMode: .fit)
          .foregroundStyle(GnomeColor.text.color)
      } else {
        MonogramTile(letter: ProviderLogoCatalog.monogram(name))
      }
    }
    .frame(width: 16, height: 16)
    .accessibilityHidden(true)
  }

  /// Same art as an NSImage, for the provider `Picker` menu items: non-template, `--text` baked into mono logos,
  /// drawn by a handler so it follows the menu's appearance. Unknown keys get the monogram tile.
  public static func menuImage(key: String, name: String) -> Image {
    guard let resource = ProviderLogoCatalog.resource(for: key), let isTemplate = ProviderLogoCatalog.templates[key]
    else {
      return Image(nsImage: monogramMenuImage(letter: ProviderLogoCatalog.monogram(name)))
    }
    return Image(nsImage: GlyphResources.menuImage(named: resource, tint: isTemplate ? .text : nil, box: 16))
  }

  static func monogramMenuImage(letter: String) -> NSImage {
    NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
      GnomeColor.border.nsColor.setFill()
      NSBezierPath(roundedRect: rect, xRadius: Radius.small, yRadius: Radius.small).fill()
      let attributes: [NSAttributedString.Key: Any] = [
        .font: TextRole.monogram.nsFont, .foregroundColor: GnomeColor.secondary.nsColor,
      ]
      let text = letter as NSString
      let size = text.size(withAttributes: attributes)
      text.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: attributes)
      return true
    }
  }
}

/// `.pi-mono`: 16 pt tile, radius 4, `--border` fill, secondary 10.5/600 letter.
private struct MonogramTile: View {
  let letter: String
  var body: some View {
    Text(verbatim: letter).textRole(.monogram).foregroundStyle(GnomeColor.secondary.color)
      .frame(width: 16, height: 16)
      .background(GnomeColor.border.color, in: .rect(cornerRadius: Radius.small))
  }
}

// MARK: - Favicons

/// Link chip / row leading icon: favicon PNG if cached, else the letter tile (first char of host minus `www.`,
/// uppercased, 600 weight on `--border`). Clipped to radius 3.
public struct FaviconTile: View {
  let png: Data?
  let host: String
  let size: CGFloat
  public init(png: Data?, host: String, size: CGFloat) {
    self.png = png
    self.host = host
    self.size = size
  }

  public var body: some View {
    Group {
      if let image = FaviconCache.image(png: png, host: host) {
        Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
          .frame(width: size, height: size)
          .clipShape(.rect(cornerRadius: Radius.favicon))
      } else {
        Text(verbatim: Self.letter(host: host)).textRole(.favicon).foregroundStyle(GnomeColor.secondary.color)
          .frame(width: size, height: size)
          .background(GnomeColor.border.color, in: .rect(cornerRadius: Radius.favicon))
      }
    }
    .accessibilityHidden(true)
  }

  /// First character of the host without a leading `www.`, uppercased; `?` when empty (reference `faviconHtml`).
  static func letter(host: String) -> String {
    let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    guard let first = bare.first else { return "?" }
    return String(first).uppercased()
  }
}

/// Decoded favicons by host + byte count: a changed icon for the same host re-decodes, an unchanged one never does.
private enum FaviconCache {
  static let images = NSCache<NSString, NSImage>()

  static func image(png: Data?, host: String) -> NSImage? {
    guard let png, !png.isEmpty else { return nil }
    let key = "\(host)#\(png.count)" as NSString
    if let cached = images.object(forKey: key) { return cached }
    guard let image = NSImage(data: png), image.isValid else { return nil }
    images.setObject(image, forKey: key)
    return image
  }
}
