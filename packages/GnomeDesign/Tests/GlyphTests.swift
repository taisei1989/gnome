import AppKit
import Foundation
import SwiftUI
import Testing

@testable import GnomeDesign

@MainActor
struct GlyphTests {
  // MARK: Drift guard

  private static let iconsDirectory = Repo.file("docs/spec/icons")
  private static let packageDirectory = Repo.file("packages/GnomeDesign/Sources/Glyphs")
  /// Gnome's own art (In Review, Canceled, Duplicate, the priorities): no reference icon, so no drift guard.
  private static let gnomeDirectory = Repo.file("packages/GnomeDesign/Sources/GlyphsGnome")

  private func fileNames(in directory: URL) throws -> Set<String> {
    Set(try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { !$0.hasPrefix(".") })
  }

  /// The package's copy of the icons is byte-identical to `docs/spec/icons` (the copy is a resource; the docs are
  /// the source). A refresh of the reference updates both in one commit, or this fails.
  @Test func packageGlyphsAreByteIdenticalToTheSpecIcons() throws {
    let source = try fileNames(in: Self.iconsDirectory)
    let copy = try fileNames(in: Self.packageDirectory)
    #expect(
      source == copy,
      "same file set: only in docs \(source.subtracting(copy)), only in package \(copy.subtracting(source))")
    #expect(source.count == 36)
    for name in source.sorted() {
      let original = try Data(contentsOf: Self.iconsDirectory.appendingPathComponent(name))
      let bundled = try Data(contentsOf: Self.packageDirectory.appendingPathComponent(name))
      #expect(original == bundled, "\(name) drifted")
    }
  }

  @Test func theBundleResourceIsTheCopy() throws {
    let gnomeOnly = try fileNames(in: Self.gnomeDirectory)
    for glyph in GnomeGlyph.allCases {
      let data = try #require(GlyphResources.data(named: glyph.rawValue), "\(glyph.rawValue).svg in Bundle.module")
      let file = glyph.rawValue + ".svg"
      // the reference glyphs are the docs' bytes; Gnome's own are their own directory's
      let directory = gnomeOnly.contains(file) ? Self.gnomeDirectory : Self.iconsDirectory
      #expect(data == (try Data(contentsOf: directory.appendingPathComponent(file))), "\(file)")
    }
  }

  /// `Glyphs/` stays the reference copy: Gnome's art never shares a name with a reference icon, and every file of
  /// `GlyphsGnome/` is a glyph of the enum (nothing bundled and unused).
  @Test func gnomeArtLivesBesideTheReferenceCopyNotInIt() throws {
    let gnomeOnly = try fileNames(in: Self.gnomeDirectory)
    #expect(gnomeOnly.isDisjoint(with: try fileNames(in: Self.iconsDirectory)))
    #expect(gnomeOnly == Set(GnomeGlyph.gnomeOnly.map { $0.rawValue + ".svg" }))
    #expect(gnomeOnly.count == 8)
  }

  // MARK: Glyphs

  /// The size each glyph is drawn at in the app: 14 for chrome glyphs, 12 for card meta (02 A.5, A.12).
  private static func specSize(_ glyph: GnomeGlyph) -> CGFloat {
    switch glyph {
    case .workspaceMark: 18
    case .navIssues: 16
    case .checklist, .checklistDone, .calendar: 12
    default: 14
    }
  }

  @Test(arguments: GnomeGlyph.allCases)
  func glyphLoadsAndRendersAtItsSpecSize(glyph: GnomeGlyph) throws {
    let image = glyph.nsImage
    #expect(image.size.width > 0 && image.size.height > 0, "\(glyph) has a size")
    #expect(image.isTemplate == glyph.isTemplate)
    #expect(image === glyph.nsImage, "one image per case")
    let size = Self.specSize(glyph)
    for scale in [1, 2] {
      let rep = render(image, points: size, scale: scale)
      #expect(rep.pixelsWide == Int(size) * scale)
      #expect(rep.inkedPixelCount > 8, "\(glyph) @\(scale)x draws pixels")
    }
  }

  @Test func glyphsDeclareTheirSVGSize() {
    #expect(GnomeGlyph.workspaceMark.nsImage.size == NSSize(width: 18, height: 18))
    #expect(GnomeGlyph.navIssues.nsImage.size == NSSize(width: 16, height: 16))
    for glyph in [
      GnomeGlyph.statusBacklog, .statusTodo, .statusInProgress, .statusInReview, .statusDone, .statusCanceled,
      .statusDuplicate, .priorityNone, .priorityUrgent, .priorityHigh, .priorityMedium, .priorityLow, .calendar, .tag,
      .link, .agent,
    ] {
      #expect(glyph.nsImage.size == NSSize(width: 14, height: 14), "\(glyph)")
    }
  }

  @Test func newGlyphsRender() {
    for glyph in [GnomeGlyph.calendar, .tag, .link] {
      #expect(render(glyph.nsImage, points: 14, scale: 2).inkedPixelCount > 30, "\(glyph)")
    }
  }

  @Test func templateGlyphsDrawOpaqueInkSoTheyCanBeTinted() throws {
    let rep = render(GnomeGlyph.statusTodo.nsImage, points: 14, scale: 2)
    // The ring of the Todo circle: r 5.75 of 14 -> at 2x the leftmost ink is around x=2.5..4.
    var maxAlpha = 0.0
    for x in 0..<rep.pixelsWide {
      maxAlpha = max(maxAlpha, rep.colorAt(x: x, y: rep.pixelsHigh / 2)?.alphaComponent ?? 0)
    }
    #expect(maxAlpha > 0.9)
  }

  @Test func doneKeepsItsFixedColours() throws {
    let rep = render(GnomeGlyph.statusDone.nsImage, points: 14, scale: 2)
    let centre = try #require(rep.rgba(x: 14, y: 6))  // inside the disc, above the check
    #expect(centre.isClose(to: RGBA(hex: 0x5e6ad2), tolerance: 6), "accent disc \(centre)")
    #expect(!GnomeGlyph.statusDone.isTemplate)
    #expect(GnomeGlyph.statusInProgress.fixedTint == .warn)
  }

  /// 02 A.12: the rendered stroke is the viewBox stroke scaled to the drawn size (1.4 of 16 is 1.23 at 14, 1.05 at 12).
  @Test func strokeScalesWithTheDrawnSize() {
    func inkRatio(_ size: CGFloat) -> Double {
      let rep = render(GnomeGlyph.checklist.nsImage, points: size, scale: 4)
      return Double(rep.inkedPixelCount) / Double(rep.pixelsWide * rep.pixelsWide)
    }
    // Same geometry at two sizes: the share of inked pixels stays about the same (stroke and box scale together),
    // so it is NOT rendered at a fixed 1.4 pt line.
    let at12 = inkRatio(12)
    let at14 = inkRatio(14)
    #expect(abs(at12 - at14) < 0.03, "ink share \(at12) vs \(at14)")
  }

  // MARK: Menu images

  @Test(arguments: GnomeGlyph.allCases)
  func menuImageIsAPreTintedNonTemplateImage(glyph: GnomeGlyph) throws {
    let nsImage = GlyphResources.menuImage(named: glyph.rawValue, tint: glyph.menuTint, box: 14)
    #expect(!nsImage.isTemplate)
    #expect(nsImage.size == NSSize(width: 14, height: 14))
    #expect(render(nsImage, points: 14, scale: 2).inkedPixelCount > 8, "\(glyph)")
  }

  @Test func menuImagesBakeTheTokenColourPerAppearance() throws {
    func darkest(_ rep: NSBitmapImageRep) -> RGBA? {
      var best: RGBA?
      for y in 0..<rep.pixelsHigh {
        for x in 0..<rep.pixelsWide {
          guard let c = rep.rgba(x: x, y: y), c.alpha > 250 else { continue }
          if best == nil || c.red + c.green + c.blue < best!.red + best!.green + best!.blue { best = c }
        }
      }
      return best
    }
    let todo = GlyphResources.menuImage(named: "status-todo", tint: .secondary, box: 14)
    let light = try #require(darkest(render(todo, points: 14, scale: 4, appearance: Appearances.aqua)))
    let dark = try #require(darkest(render(todo, points: 14, scale: 4, appearance: Appearances.darkAqua)))
    #expect(light.isClose(to: RGBA(hex: GnomeColor.secondary.values.light), tolerance: 6), "light \(light)")
    #expect(dark.isClose(to: RGBA(hex: GnomeColor.secondary.values.dark), tolerance: 6), "dark \(dark)")

    let inProgress = GlyphResources.menuImage(named: "status-in_progress", tint: .warn, box: 14)
    let warn = try #require(darkest(render(inProgress, points: 14, scale: 4, appearance: Appearances.darkAqua)))
    #expect(warn.isClose(to: RGBA(hex: GnomeColor.warn.values.dark), tolerance: 6), "warn \(warn)")
  }

  @Test func menuTints() {
    #expect(GnomeGlyph.statusBacklog.menuTint == .secondary)
    #expect(GnomeGlyph.statusTodo.menuTint == .secondary)
    #expect(GnomeGlyph.statusInProgress.menuTint == .warn)
    #expect(GnomeGlyph.statusDone.menuTint == nil)
    // the fixed-colour statuses draw their own fills; the priorities are tinted templates
    for glyph in [GnomeGlyph.statusInReview, .statusCanceled, .statusDuplicate] { #expect(glyph.menuTint == nil) }
    #expect(GnomeGlyph.priorityUrgent.menuTint == .text)
    for glyph in [GnomeGlyph.priorityNone, .priorityHigh, .priorityMedium, .priorityLow] {
      #expect(glyph.menuTint == .secondary, "\(glyph)")
    }
  }

  // MARK: Provider logos

  private nonisolated static let providerKeys = [
    "claudeAgent", "codex", "grok", "cursor", "opencode", "fx", "kiro", "muse", "pi", "antigravity",
    "acpRegistry:devin",
  ]

  @Test func everyProviderSVGInTheSpecHasAKey() throws {
    let files = try fileNames(in: Self.iconsDirectory).filter { $0.hasPrefix("provider-") && $0.hasSuffix(".svg") }
    let resources = Set(Self.providerKeys.compactMap(ProviderLogoCatalog.resource(for:)).map { $0 + ".svg" })
    #expect(files == resources)
    #expect(ProviderLogoCatalog.resource(for: "acpRegistry:devin") == "provider-acpRegistry-devin")
    #expect(ProviderLogoCatalog.resource(for: "nope") == nil)
    #expect(ProviderLogoCatalog.resource(for: "../search") == nil)
  }

  @Test(arguments: providerKeys)
  func providerLogoLoadsAndRenders(key: String) throws {
    let logo = try #require(ProviderLogoCatalog.image(for: key), "\(key) loads")
    #expect(max(logo.image.size.width, logo.image.size.height) == 16, "\(key) is 16 pt on its long side")
    #expect(logo.image.isTemplate == logo.isTemplate)
    let rep = render(logo.image, points: 16, scale: 2)
    #expect(rep.inkedPixelCount > 40, "\(key) draws pixels")
  }

  @Test(arguments: providerKeys)
  func templateFlagMatchesTheSVG(key: String) throws {
    let name = try #require(ProviderLogoCatalog.resource(for: key))
    let svg = String(decoding: try #require(GlyphResources.data(named: name)), as: UTF8.self)
    #expect(svg.contains("currentColor") == ProviderLogoCatalog.templates[key], "\(key): mono = currentColor")
    let colour: Set<String> = ["claudeAgent", "kiro", "muse", "antigravity"]
    #expect((ProviderLogoCatalog.templates[key] == false) == colour.contains(key))
  }

  @Test(arguments: providerKeys)
  func providerMenuImageIsNonTemplate(key: String) throws {
    let name = try #require(ProviderLogoCatalog.resource(for: key))
    let tint: GnomeColor? = ProviderLogoCatalog.templates[key] == true ? .text : nil
    let image = GlyphResources.menuImage(named: name, tint: tint, box: 16)
    #expect(!image.isTemplate)
    #expect(render(image, points: 16, scale: 2).inkedPixelCount > 40)
  }

  @Test func monoLogoMenuImageUsesTheTextColour() throws {
    let image = GlyphResources.menuImage(named: "provider-codex", tint: .text, box: 16)
    let rep = render(image, points: 16, scale: 4, appearance: Appearances.darkAqua)
    var counts: [RGBA: Int] = [:]
    for y in 0..<rep.pixelsHigh {
      for x in 0..<rep.pixelsWide { if let c = rep.rgba(x: x, y: y), c.alpha > 250 { counts[c, default: 0] += 1 } }
    }
    let dominant = try #require(counts.max { $0.value < $1.value }?.key)
    #expect(dominant.isClose(to: RGBA(hex: GnomeColor.text.values.dark), tolerance: 4), "\(dominant)")
  }

  @Test func monograms() {
    #expect(ProviderLogoCatalog.monogram("Claude") == "C")
    #expect(ProviderLogoCatalog.monogram("  devin ") == "D")
    #expect(ProviderLogoCatalog.monogram("") == "?")
    #expect(ProviderLogoCatalog.monogram("   ") == "?")
    #expect(ProviderLogoCatalog.monogram("日本") == "日")
    #expect(ProviderLogoCatalog.monogram("😀smile") == "😀")
  }

  @Test func unknownProviderGetsAMonogramTile() throws {
    #expect(ProviderLogoCatalog.image(for: "mystery") == nil)
    let rep = render(ProviderLogo.monogramMenuImage(letter: "M"), points: 16, scale: 2)
    #expect(rep.inkedPixelCount > 100)
    #expect(rep.rgba(x: 1, y: 16)?.isClose(to: RGBA(hex: GnomeColor.border.values.light), tolerance: 3) == true)
  }

  // MARK: Favicon tile

  @Test func faviconLetters() {
    #expect(FaviconTile.letter(host: "www.github.com") == "G")
    #expect(FaviconTile.letter(host: "notion.so") == "N")
    #expect(FaviconTile.letter(host: "www.") == "?")
    #expect(FaviconTile.letter(host: "") == "?")
    #expect(FaviconTile.letter(host: "例え.jp") == "例")
    #expect(FaviconTile.letter(host: "ßeta.dev") == "SS")  // JS toUpperCase() of ß is "SS" too
  }
}
