import AppKit
import SwiftUI
import Testing

@testable import GnomeDesign

@MainActor
struct TokenTests {
  // MARK: Metrics (A21, D6)

  @Test func windowMinimumIsTheSumOfTheThreeMinimums() {
    let minimum = Metric.windowMinimum
    #expect(minimum.width == Metric.sidebarWidth.min + Metric.boardMinWidth + Metric.inspectorWidth.min)
    #expect(Metric.boardMinWidth == Metric.columnMinWidth * 1.5)
    #expect(minimum.width == 928)
    #expect(minimum.height == 560)
    #expect(Metric.inspectorWidth.ideal == 520)
    #expect(Metric.inspectorWidth.min == 380 && Metric.inspectorWidth.max == 720)
    #expect(Metric.sidebarWidth.min == 200 && Metric.sidebarWidth.ideal == 232 && Metric.sidebarWidth.max == 300)
  }

  // MARK: Motion (A18)

  @Test func theUsersOwnCardMoveSnapsAndAnotherWritersAnimatesUnlessReduceMotionIsOn() {
    #expect(Motion.cardMove(reduceMotion: false, animated: false) == nil)
    #expect(Motion.cardMove(reduceMotion: true, animated: false) == nil)
    #expect(Motion.cardMove(reduceMotion: false, animated: true) == .snappy(duration: 0.25))
    #expect(Motion.cardMove(reduceMotion: true, animated: true) == .linear(duration: 0))
  }

  @Test func controlMetricsMatchTheReference() {
    #expect(Metric.chipHeight == 22 && Metric.chipMaxWidth == 180 && Metric.chipGap == 6)
    #expect(Metric.iconButton == 28 && Metric.controlHeight == 28 && Metric.subRowHeight == 32)
    #expect(Metric.composerMaxTextHeight == 240)
    #expect(Metric.toastDuration == 3.6)
    #expect(Radius.card == 6 && Radius.column == 8 && Radius.favicon == 3 && Radius.small == 4)
  }

  // MARK: Type scale (D5, 02 A.2)

  /// (role, size, weight, CSS line-height multiplier, line box in points) straight from 02 section A.2.
  private static let table: [(TextRole, CGFloat, NSFont.Weight, CGFloat, CGFloat)] = [
    (.body, 13, .regular, 1.45, 18.85),
    (.bodyMedium, 13, .medium, 1.45, 18.85),
    (.bodySemibold, 13, .semibold, 1.45, 18.85),
    (.meta, 12, .regular, 1.45, 17.4),
    (.metaMedium, 12, .medium, 1.45, 17.4),
    (.chip, 11.5, .regular, 1.45, 16.675),
    (.cardTitle, 13.5, .medium, 1.4, 18.9),
    (.prose, 13, .regular, 1.55, 20.15),
    (.description, 16, .regular, 1.8, 28.8),
    (.runError, 12.5, .regular, 1.45, 18.125),
    (.sheetTitle, 15, .semibold, 1.45, 21.75),
    (.newIssueTitle, 17, .semibold, 1.3, 22.1),
    (.panelTitle, 24, .semibold, 1.3, 31.2),
    (.mono, 12, .regular, 1.55, 18.6),
    (.monoHint, 12, .regular, 1.4, 16.8),
    (.monogram, 10.5, .semibold, 1.0, 10.5),
    (.favicon, 11.5, .semibold, 14 / 11.5, 14),
  ]

  @Test func everyRoleIsInTheTable() {
    #expect(Set(Self.table.map(\.0)) == Set(TextRole.allCases))
  }

  @Test func roleSizesWeightsAndLineBoxesMatchTheSpec() {
    for (role, size, weight, multiplier, points) in Self.table {
      #expect(role.size == size, "\(role) size")
      #expect(role.nsWeight == weight, "\(role) weight")
      #expect(abs(role.lineHeightMultiplier - multiplier) < 1e-9, "\(role) multiplier")
      #expect(abs(role.lineHeightPoints - points) < 1e-9, "\(role) line box \(role.lineHeightPoints) vs \(points)")
      #expect(role.nsFont.pointSize == size, "\(role) font size")
      #expect(role.paragraphStyle.minimumLineHeight == role.lineHeightPoints)
      #expect(role.paragraphStyle.maximumLineHeight == role.lineHeightPoints)
      #expect(role.lineHeight == .exact(points: role.lineHeightPoints), "\(role) is an EXACT line box (D5)")
    }
  }

  @Test func onlyTheDescriptionRoleSpacesItsParagraphs() {
    for role in TextRole.allCases {
      let expected: CGFloat = role == .description ? 8 : 0
      #expect(role.paragraphSpacing == expected, "\(role) paragraph gap")
      #expect(role.paragraphStyle.paragraphSpacing == expected, "\(role) paragraph style gap")
    }
  }

  @Test func cssLineBoxesAreExactCSSPoints() {
    #expect(abs(TextRole.body.lineHeightPoints - 18.85) < 1e-9)  // 13 px x 1.45
    #expect(abs(TextRole.meta.lineHeightPoints - 17.4) < 1e-9)  // 12 px
    #expect(abs(TextRole.chip.lineHeightPoints - 16.675) < 1e-9)  // 11.5 px
    #expect(TextRole.cardTitle.lineHeightMultiplier == 1.4)
    #expect(TextRole.prose.lineHeightMultiplier == 1.55)
  }

  @Test func fontsCarryTheSpecWeightAndFamily() {
    for (role, _, weight, _, _) in Self.table {
      let traits = role.nsFont.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
      let value = (traits?[.weight] as? NSNumber)?.doubleValue ?? .nan
      #expect(abs(value - Double(weight.rawValue)) < 0.02, "\(role) weight trait \(value) vs \(weight.rawValue)")
      #expect(role.nsFont.isFixedPitch == role.isMonospaced, "\(role) monospaced")
    }
  }

  @Test func metaUsesTabularDigitsOnBothSides() {
    // AppKit side: every digit has the same advance.
    let meta = TextRole.meta.nsFont
    let widths = (0...9).map { ("\($0)" as NSString).size(withAttributes: [.font: meta]).width }
    #expect(Set(widths.map { ($0 * 100).rounded() }).count == 1, "tabular digits: \(widths)")
    // SwiftUI side: the same font, so a `Text` of narrow and wide digits measures the same.
    func width(of text: String, role: TextRole) -> CGFloat {
      NSHostingView(rootView: Text(verbatim: text).font(role.font).fixedSize()).fittingSize.width
    }
    #expect(abs(width(of: "1111", role: .meta) - width(of: "0000", role: .meta)) < 0.01)
  }

  @Test func bothSidesComeFromOneFactoryKeyedOnTheFamilyConstant() {
    #expect(TextRole.family == .system)
    for role in TextRole.allCases {
      #expect(role.nsFont == role.nsFont(family: TextRole.family), "\(role)")
    }
    // The system family is SF Pro; Inter falls back to it when it is not installed (and mono stays SF Mono).
    let inter = NSFont(name: "Inter-Regular", size: 13)
    for role in TextRole.allCases where !role.isMonospaced {
      let font = role.nsFont(family: .inter)
      #expect(font.pointSize == role.size)
      if inter == nil { #expect(font.fontName == role.nsFont(family: .system).fontName, "\(role) falls back") }
    }
    for role in TextRole.allCases where role.isMonospaced {
      #expect(role.nsFont(family: .inter).fontName == role.nsFont(family: .system).fontName)
    }
  }

  // MARK: Colour tokens resolve per appearance (D4)

  @Test func oneColourObjectPerToken() {
    for token in GnomeColor.allCases {
      #expect(token.nsColor === token.nsColor, "\(token) is cached: SwiftUI and NSTextView share it")
    }
  }

  @Test func everyColourResolvesInBothAppearances() throws {
    for token in GnomeColor.allCases {
      let light = try #require(resolve(token.nsColor, in: Appearances.aqua), "\(token) light")
      let dark = try #require(resolve(token.nsColor, in: Appearances.darkAqua), "\(token) dark")
      #expect(light == RGBA(hex: token.values.light), "\(token) light value")
      #expect(dark == RGBA(hex: token.values.dark), "\(token) dark value")
    }
  }

  /// The tokens the reference redefines for dark (02 A.1): twelve differ, accent / onAccent / ok / warn do not.
  @Test func tokensDifferBetweenAquaAndDarkAquaWhereTheSpecSays() throws {
    let themed: Set<GnomeColor> = [
      .bg, .card, .cardHover, .raised, .border, .borderStrong, .text, .muted, .secondary, .tertiary, .accentHover,
      .danger,
    ]
    for token in GnomeColor.allCases {
      let light = try #require(resolve(token.nsColor, in: Appearances.aqua))
      let dark = try #require(resolve(token.nsColor, in: Appearances.darkAqua))
      if themed.contains(token) {
        #expect(light != dark, "\(token) must differ between aqua and darkAqua")
      } else {
        #expect(light == dark, "\(token) is identical in both themes")
      }
    }
  }

  /// Increase Contrast (05 section 5.3): border, borderStrong and tertiary get their own variants; the rest follow
  /// the plain light / dark value.
  @Test func highContrastVariantsResolve() throws {
    let highContrast: Set<GnomeColor> = [.border, .borderStrong, .tertiary]
    for token in GnomeColor.allCases {
      let light = try #require(resolve(token.nsColor, in: Appearances.aqua))
      let dark = try #require(resolve(token.nsColor, in: Appearances.darkAqua))
      let hcLight = try #require(resolve(token.nsColor, in: Appearances.highContrastAqua), "\(token) hc light")
      let hcDark = try #require(resolve(token.nsColor, in: Appearances.highContrastDarkAqua), "\(token) hc dark")
      if highContrast.contains(token) {
        #expect(hcLight != light && hcDark != dark, "\(token) has a high-contrast variant")
        #expect(hcLight == RGBA(hex: try #require(token.values.highContrastLight)))
        #expect(hcDark == RGBA(hex: try #require(token.values.highContrastDark)))
      } else {
        #expect(hcLight == light && hcDark == dark, "\(token) has no high-contrast variant")
      }
    }
  }

  @Test func highContrastTertiaryIsAtLeastAsContrastyAsTheNormalOne() throws {
    // A dark hairline gets lighter and a light hairline darker in HC: contrast against bg increases.
    func luminance(_ c: RGBA) -> Double { 0.2126 * Double(c.red) + 0.7152 * Double(c.green) + 0.0722 * Double(c.blue) }
    let bgLight = try #require(resolve(GnomeColor.bg.nsColor, in: Appearances.aqua))
    let bgDark = try #require(resolve(GnomeColor.bg.nsColor, in: Appearances.darkAqua))
    for token in [GnomeColor.border, .borderStrong, .tertiary] {
      let normalLight = try #require(resolve(token.nsColor, in: Appearances.aqua))
      let hcLight = try #require(resolve(token.nsColor, in: Appearances.highContrastAqua))
      let normalDark = try #require(resolve(token.nsColor, in: Appearances.darkAqua))
      let hcDark = try #require(resolve(token.nsColor, in: Appearances.highContrastDarkAqua))
      #expect(abs(luminance(hcLight) - luminance(bgLight)) > abs(luminance(normalLight) - luminance(bgLight)))
      #expect(abs(luminance(hcDark) - luminance(bgDark)) > abs(luminance(normalDark) - luminance(bgDark)))
    }
  }
}
