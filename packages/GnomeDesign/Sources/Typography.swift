// The reference type scale (docs/spec/02 section A.2) as roles. Sizes, weights and line heights are preserved
// EXACTLY; the family is SF Pro (system), not Inter.
//
// Decision (ADR 0002, "Typography: SF Pro, not Inter"): in a scene-first shell the system draws a large share of
// the Latin text on screen (toolbar search, New issue, badges, menus, Picker/DatePicker/Toggle labels, sheet
// buttons, Settings forms). Inter in the content layer would put two sans-serif families side by side at 13 pt.
// Japanese renders in Hiragino Sans under BOTH options, so the visible delta is Latin and digits only. Reversal
// cost: `family` below is the single switch.
//
// MARK: Usage
//
//   Text(verbatim: card.title).textRole(.cardTitle)               // 13.5 / 500 / 1.4
//   Text(verbatim: card.idText).textRole(.meta).foregroundStyle(GnomeColor.tertiary.color)
//   GrowingTextView(...).textRole(.panelTitle)                    // the representable reads the SAME role
//   textView.font = TextRole.prose.nsFont                         // AppKit side of the same table

public import AppKit
public import SwiftUI

nonisolated public enum TextRole: CaseIterable, Sendable {
  case body  // 13 / 400 / 1.45: base, link titles, toast, sub-issue title
  case bodyMedium  // 13 / 500: column name, crumb chip, integration name, btn-link
  case bodySemibold  // 13 / 600: workspace "Gnome", section titles
  case meta  // 12 / 400: card id, counts, sub id, timeline row + time (tabular digits)
  case metaMedium  // 12 / 500: run sheet task id
  case chip  // 11.5 / 400
  case cardTitle  // 13.5 / 500 / 1.4
  case prose  // 13 / 400 / 1.55: timeline card body, composer, run message
  case description  // 16 / 400 / 1.8 + 8 pt paragraph gap: inspector description (read view and edit mode)
  case runError  // 12.5 / 400
  case sheetTitle  // 15 / 600
  case newIssueTitle  // 17 / 600 / 1.3
  case panelTitle  // 24 / 600 / 1.3 (the -0.3 tracking is DROPPED: SF Pro Display tightens itself)
  case mono  // 12 / 400 / 1.55 SF Mono: paths, copy boxes
  case monoHint  // 12 / 400 / 1.4 SF Mono: project root under the run sheet picker
  case monogram  // 10.5 / 600 / 1.0: provider monogram tile
  case favicon  // 11.5 / 600 / 14 pt fixed: link favicon letter tile (.fav-tile)

  /// (size, weight, CSS unitless line-height) per role: the whole table.
  private var spec:
    (
      size: CGFloat, weight: Font.Weight, nsWeight: NSFont.Weight, lineHeight: CGFloat, paragraphSpacing: CGFloat
    )
  {
    switch self {
    case .body: (13, .regular, .regular, 1.45, 0)
    case .bodyMedium: (13, .medium, .medium, 1.45, 0)
    case .bodySemibold: (13, .semibold, .semibold, 1.45, 0)
    case .meta: (12, .regular, .regular, 1.45, 0)
    case .metaMedium: (12, .medium, .medium, 1.45, 0)
    case .chip: (11.5, .regular, .regular, 1.45, 0)
    case .cardTitle: (13.5, .medium, .medium, 1.4, 0)
    case .prose: (13, .regular, .regular, 1.55, 0)
    case .description: (16, .regular, .regular, 1.8, paragraphSpacing: 8)
    case .runError: (12.5, .regular, .regular, 1.45, 0)
    case .sheetTitle: (15, .semibold, .semibold, 1.45, 0)
    case .newIssueTitle: (17, .semibold, .semibold, 1.3, 0)
    case .panelTitle: (24, .semibold, .semibold, 1.3, 0)
    case .mono: (12, .regular, .regular, 1.55, 0)
    case .monoHint: (12, .regular, .regular, 1.4, 0)
    case .monogram: (10.5, .semibold, .semibold, 1.0, 0)
    case .favicon: (11.5, .semibold, .semibold, 14 / 11.5, 0)
    }
  }

  public var size: CGFloat { spec.size }
  public var weight: Font.Weight { spec.weight }
  var nsWeight: NSFont.Weight { spec.nsWeight }
  /// CSS unitless line-height multiplier. Rendered as EXACT points (size x multiplier), which is the CSS line box;
  /// `LineHeight.multiple` would multiply SF's natural line height (about 1.19x) and overshoot.
  public var lineHeightMultiplier: CGFloat { spec.lineHeight }
  /// The CSS line box in points: `size * lineHeightMultiplier` (13 px at 1.45 is 18.85 pt).
  public var lineHeightPoints: CGFloat { spec.size * spec.lineHeight }
  /// Extra space after every paragraph (a line break in the text), empty ones included.
  public var paragraphSpacing: CGFloat { spec.paragraphSpacing }
  public var isMonospaced: Bool { self == .mono || self == .monoHint }
  /// Roles that render numbers use tabular digits (reference `font-variant-numeric: tabular-nums`).
  public var usesTabularDigits: Bool { self == .meta }

  /// SwiftUI side of the role. Built from the SAME `NSFont` as `nsFont` (one factory), so `Text` and the AppKit text
  /// engine can never disagree about family, size, weight or digit spacing.
  public var font: Font { Font(nsFont as CTFont) }

  /// AppKit side of the role (`GrowingTextView`, menu drawing).
  public var nsFont: NSFont { FontFactory.font(for: self) }

  public var lineHeight: AttributedString.LineHeight { .exact(points: lineHeightPoints) }

  /// NSParagraphStyle min/max line height for GrowingTextView (same points as `lineHeight`).
  public var paragraphStyle: NSParagraphStyle {
    let style = NSMutableParagraphStyle()
    style.minimumLineHeight = lineHeightPoints
    style.maximumLineHeight = lineHeightPoints
    style.paragraphSpacing = paragraphSpacing
    return style
  }

  /// The one switch if design review insists on Inter (bundle Inter-{Regular,Medium,SemiBold}.ttf and change this
  /// constant to `.inter`): every role, SwiftUI and AppKit, follows through `FontFactory`.
  static let family: Family = .system
  enum Family: Sendable { case system, inter }

  /// The font of this role in an explicit family (the factory behind `nsFont`; tests drive both families).
  func nsFont(family: Family) -> NSFont { FontFactory.make(self, family: family) }
}

/// The ONE place a role becomes a font, keyed on `TextRole.family`.
nonisolated private enum FontFactory {
  static func font(for role: TextRole) -> NSFont { make(role, family: TextRole.family) }

  static func make(_ role: TextRole, family: TextRole.Family) -> NSFont {
    let base: NSFont
    if role.isMonospaced {
      base = NSFont.monospacedSystemFont(ofSize: role.size, weight: role.nsWeight)
    } else {
      switch family {
      case .system: base = NSFont.systemFont(ofSize: role.size, weight: role.nsWeight)
      case .inter: base = inter(role) ?? NSFont.systemFont(ofSize: role.size, weight: role.nsWeight)
      }
    }
    return role.usesTabularDigits ? withTabularDigits(base) : base
  }

  /// Inter by PostScript name (Regular / Medium / SemiBold are the three weights the reference loads); nil when the
  /// family is not installed or bundled, and the caller falls back to the system font.
  private static func inter(_ role: TextRole) -> NSFont? {
    let face =
      switch role.nsWeight {
      case .semibold: "Inter-SemiBold"
      case .medium: "Inter-Medium"
      default: "Inter-Regular"
      }
    return NSFont(name: face, size: role.size)
  }

  /// `font-variant-numeric: tabular-nums`: the AAT "monospaced numbers" feature on whatever face we ended up with.
  private static func withTabularDigits(_ font: NSFont) -> NSFont {
    let descriptor = font.fontDescriptor.addingAttributes([
      .featureSettings: [
        [
          NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
          NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector,
        ]
      ]
    ])
    return NSFont(descriptor: descriptor, size: font.pointSize) ?? font
  }
}

extension EnvironmentValues {
  /// Read by AppKit-backed views (GrowingTextView) so `.textRole(_:)` styles them like `Text`.
  @Entry public var gnomeTextRole: TextRole = .body
}

extension View {
  /// Font + CSS line box + tabular digits, and publishes the role for representables underneath.
  public func textRole(_ role: TextRole) -> some View {
    font(role.font).lineHeight(role.lineHeight).environment(\.gnomeTextRole, role)
  }
}
