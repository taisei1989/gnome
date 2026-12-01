// GnomeDesign: the reference design language as native values. Domain-free (imports nothing of ours).
//
// Two-layer rule (docs/spec/05 section 4.1), encoded as API surface rather than prose:
//   CHROME  (sidebar, toolbar, search, menus, sheets, Settings, alerts) is system-drawn Liquid Glass.
//           GnomeDesign exposes NOTHING for chrome except `GnomeColor.accent` for `.tint`.
//           The retired tokens `--sidebar`, `--scrim`, `--ring` do not exist here, so they cannot be used.
//   CONTENT (board, cards, chips, inspector body, timeline, composer) is drawn with the tokens below.
//
// MARK: Usage
//
//   // a card surface (content layer)
//   RoundedRectangle(cornerRadius: Radius.card).fill(GnomeColor.card.color)
//     .strokeBorder(GnomeColor.border.color, lineWidth: 1)
//   // NSTextView text colour: the SAME token, so AppKit and SwiftUI can never drift
//   textView.textColor = GnomeColor.muted.nsColor
//   // root of every scene
//   .tint(GnomeColor.accent.color)
//
// Why dynamic NSColor and not an asset catalog or a ShapeStyle:
//   - one value type serves SwiftUI (`Color(nsColor:)`) AND the AppKit text engine (`GrowingTextView`);
//     a ShapeStyle cannot colour an NSTextView, an asset catalog cannot be unit-tested under `swift test`.
//   - appearance is resolved by AppKit from the view's effective NSAppearance, so the theme setting
//     (`NSApp.appearance`, applied once by the shell) flips every surface, sheet and menu at once, and
//     Increase Contrast picks the high-contrast column automatically.

public import AppKit
public import SwiftUI

/// Every content-layer colour of style.css (docs/spec/02 section A.1). The ONLY place hex values exist in Swift.
/// A parity test (GnomeDesignTests) parses the frozen reference style.css and asserts light/dark equality.
nonisolated public enum GnomeColor: CaseIterable, Sendable {
  case bg, card, cardHover, raised, border, borderStrong
  case text, muted, secondary, tertiary
  case accent, accentHover, onAccent
  case danger, ok, warn

  /// sRGB 0xRRGGBB per appearance. `highContrast*` nil = same as the normal value.
  struct Values: Sendable {
    let light: UInt32
    let dark: UInt32
    var highContrastLight: UInt32?
    var highContrastDark: UInt32?
  }

  var values: Values {
    switch self {
    case .bg: Values(light: 0xfcfcfd, dark: 0x0f1011)
    case .card: Values(light: 0xffffff, dark: 0x141516)
    case .cardHover: Values(light: 0xf4f4f6, dark: 0x18191a)
    case .raised: Values(light: 0xffffff, dark: 0x191a1b)
    // High-contrast variants exist only where docs/spec/05 section 5.3 asks (hairlines + tertiary). The values
    // are a design decision to review in snapshot tests, not reference values.
    case .border:
      Values(light: 0xe6e6e9, dark: 0x23252a, highContrastLight: 0xb9b9c0, highContrastDark: 0x4a4c53)
    case .borderStrong:
      Values(light: 0xd3d3d9, dark: 0x34343a, highContrastLight: 0x8e8e96, highContrastDark: 0x6a6c73)
    case .text: Values(light: 0x1b1b1f, dark: 0xf7f8f8)
    case .muted: Values(light: 0x3f4247, dark: 0xd0d6e0)
    case .secondary: Values(light: 0x6b6f76, dark: 0x8a8f98)
    case .tertiary:
      Values(light: 0x9b9ea4, dark: 0x62666d, highContrastLight: 0x6b6f76, highContrastDark: 0x9a9ea6)
    case .accent: Values(light: 0x5e6ad2, dark: 0x5e6ad2)
    case .accentHover: Values(light: 0x4b57c0, dark: 0x828fff)  // the dark hover is LIGHTER (reference)
    case .onAccent: Values(light: 0xffffff, dark: 0xffffff)
    case .danger: Values(light: 0xcf222e, dark: 0xf2555a)
    case .ok: Values(light: 0x30a46c, dark: 0x30a46c)
    case .warn: Values(light: 0xf2c94c, dark: 0xf2c94c)
    }
  }

  /// Dynamic: resolves per effective appearance (aqua, darkAqua and the two high-contrast variants). ONE `NSColor`
  /// per case lives for the whole process (`TokenTable`), so SwiftUI (`color`) and the AppKit text engine
  /// (`GrowingTextView`) share the identical object: there is no second copy that could drift or go stale.
  public var nsColor: NSColor { TokenTable.colors[self] ?? TokenTable.make(values) }

  public var color: Color { Color(nsColor: nsColor) }

  /// `0xRRGGBB` of this token under `appearance` (used where a colour must be baked into vector art).
  func srgbHex(for appearance: NSAppearance) -> UInt32 { values.hex(for: appearance) }
}

/// The cache behind `GnomeColor.nsColor`: built once, read from anywhere.
nonisolated private enum TokenTable {
  static let colors: [GnomeColor: NSColor] = Dictionary(
    uniqueKeysWithValues: GnomeColor.allCases.map { ($0, make($0.values)) })

  /// A dynamic colour: AppKit resolves it per effective appearance every time it is drawn.
  static func make(_ values: GnomeColor.Values) -> NSColor {
    NSColor(name: nil) { appearance in NSColor(srgbHex: values.hex(for: appearance)) }
  }
}

extension GnomeColor.Values {
  /// The value for an appearance: the ONE resolution rule (dynamic colour and pre-coloured SVG glyphs share it).
  nonisolated func hex(for appearance: NSAppearance) -> UInt32 {
    let match = appearance.bestMatch(from: [
      .aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
    ])
    return switch match {
    case .some(.darkAqua): dark
    case .some(.accessibilityHighContrastAqua): highContrastLight ?? light
    case .some(.accessibilityHighContrastDarkAqua): highContrastDark ?? dark
    default: light
    }
  }
}

extension NSColor {
  /// `0xRRGGBB` in sRGB, opaque.
  nonisolated convenience init(srgbHex hex: UInt32) {
    self.init(
      srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
      blue: CGFloat(hex & 0xff) / 255, alpha: 1)
  }
}

/// The two looks of the drawn app icon (reference `ICON_LOOKS`, app.js, 02 section A.9). Theme-independent. The dark
/// look is the bundle icon. Kept here so every hex value lives in this file.
nonisolated enum AppIconLook {
  struct Look: Sendable {
    let background: UInt32
    let border: UInt32
    let accent: UInt32
    let bars: UInt32
  }
  static let dark = Look(background: 0x0f1011, border: 0x34343a, accent: 0x5e6ad2, bars: 0x62666d)
  static let light = Look(background: 0xf7f8f8, border: 0xd3d3d9, accent: 0x5e6ad2, bars: 0xa6aab1)
}

/// Fixed tag swatches (theme-independent, docs/spec/02 section A.8). The index is the domain's `tagPaletteIndex`
/// (the identity rule is domain; the swatch is design); GnomeModel hands the index to the views.
nonisolated public enum TagPalette {
  static let swatches: [UInt32] = [0xe5484d, 0xf76b15, 0xf2c94c, 0x30a46c, 0x12a594, 0x3e63dd, 0x8e4ec6, 0xd6409f]

  public static var count: Int { swatches.count }

  public static func color(index: Int) -> Color { Color(nsColor: nsColor(index: index)) }

  /// The swatch as an `NSColor` (the menu dot draws with it).
  static func nsColor(index: Int) -> NSColor {
    NSColor(srgbHex: swatches[((index % swatches.count) + swatches.count) % swatches.count])
  }

  /// The palette slot of a tag (02 section A.8, reference `tagColor`): a 31-multiplier hash over the Unicode scalars
  /// of the lowercased tag, wrapping at 32 bits (JS `>>> 0`), modulo 8. `Bug` and `bug` share a slot.
  /// (JS `toLowerCase()` applies Final_Sigma; Swift maps per scalar: differs only for Greek tags, A.8 caveat.)
  public static func index(for tag: String) -> Int {
    var hash: UInt32 = 0
    for scalar in tag.lowercased().unicodeScalars { hash = hash &* 31 &+ scalar.value }
    return Int(hash % UInt32(swatches.count))
  }

  /// `color(index: index(for: tag))`.
  public static func color(for tag: String) -> Color { color(index: index(for: tag)) }
}

/// Content-layer metrics (docs/spec/02 sections A.3, A.4), named by role. System controls are NOT forced to these
/// heights (05 section 4.4): toolbar, Picker, DatePicker and Toggle take macOS 26 metrics.
nonisolated public enum Metric {
  // MARK: Split items (AppKit owns the final numbers; views never repeat them)

  public static let sidebarWidth: (min: CGFloat, ideal: CGFloat, max: CGFloat) = (200, 232, 300)
  /// The resizable inspector column. The detail split caps the ideal and maximum at the available width.
  public static let inspectorWidth: (min: CGFloat, ideal: CGFloat, max: CGFloat) = (380, 520, 720)

  // MARK: Board

  public static let boardPadding = EdgeInsets(top: 12, leading: 16, bottom: 16, trailing: 16)
  public static let columnMinWidth: CGFloat = 232
  public static let columnGap: CGFloat = 10
  public static let columnHeaderHeight: CGFloat = 36
  public static let columnBodyPadding = EdgeInsets(top: 2, leading: 4, bottom: 8, trailing: 4)
  public static let cardPadding = EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12)
  public static let cardSpacing: CGFloat = 8
  public static let cardInnerSpacing: CGFloat = 6
  /// NEW (Gnome only, no reference rule): the footer row at the end of a column body (the Done column's hidden count).
  public static let columnFooterInsets = EdgeInsets(top: 4, leading: 8, bottom: 8, trailing: 8)

  // MARK: Backlog card, hidden columns, list, filter bar, palette (NEW, Gnome only, no reference rule)

  /// A Backlog card draws only its title and its label chips, so it is shorter than the 10 / 12 card: 6 pt above and below
  /// the title (one 18.9 pt line plus 12 pt is a 31 pt card) and 4 pt between the title and its chips. The column packs
  /// its Backlog cards 4 pt apart instead of `cardSpacing`.
  public static let backlogCardPadding = EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
  public static let backlogCardInnerSpacing: CGFloat = 4
  public static let backlogCardSpacing: CGFloat = 4

  /// The "Hidden columns" panel at the right end of the board: its own column surface, narrower than a column. Its header
  /// is `columnHeaderHeight`; one row per hidden status is `hiddenRowHeight`; an expanded status lists its issues as
  /// one-line rows of `hiddenIssueRowHeight`.
  public static let hiddenPanelWidth: CGFloat = 200
  public static let hiddenRowHeight: CGFloat = 32
  public static let hiddenIssueRowHeight: CGFloat = 28
  /// The disclosure chevron of a hidden-panel row and of a list group header (a 9 pt SF Symbol, like the chip's x).
  public static let disclosureGlyph: CGFloat = 9
  /// The issue rows of an expanded status start under the status name: the disclosure chevron, the status glyph and the two
  /// 8 pt gaps of the row above.
  public static var hiddenIssueIndent: CGFloat { disclosureGlyph + glyphStatus + 16 }

  /// The visible columns share the viewport minus the hidden panel (when there is one) and the gaps between all the
  /// surfaces, each at least `columnMinWidth` (below that the board scrolls). With no hidden panel and four columns this
  /// is the reference rule, max(232, (w - 3 gaps) / 4). With no visible column there is nothing to size.
  public static func visibleColumnWidth(viewport: CGFloat, columns: Int, hiddenPanel: Bool) -> CGFloat {
    guard columns > 0 else { return columnMinWidth }
    let surfaces = columns + (hiddenPanel ? 1 : 0)
    let free = viewport - (hiddenPanel ? hiddenPanelWidth : 0) - CGFloat(surfaces - 1) * columnGap
    return max(columnMinWidth, free / CGFloat(columns))
  }

  /// The List layout: a row is 32 pt (priority, status, title, chips, due, created date), a group header is a column header.
  public static let listRowHeight: CGFloat = 32
  public static let listRowInsets = EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12)
  public static let listRowSpacing: CGFloat = 8
  public static let listGroupHeaderHeight: CGFloat = columnHeaderHeight
  /// A row shows at most this many label chips, then "+N".
  public static let listMaxChips = 3
  /// The created-date column of a row (`11月30日`, tabular digits), so the dates line up.
  public static let listCreatedWidth: CGFloat = 72
  /// The no-priority dashes of a row are drawn dimmed: most issues have no priority, and the row should not shout it.
  public static let listNoPriorityOpacity: Double = 0.5

  /// The active-filter bar under the toolbar: one chip per active facet, `chipHeight` tall.
  public static let filterBarInsets = EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16)
  public static let filterBarGap: CGFloat = 6
  public static var filterBarHeight: CGFloat { filterBarInsets.top + chipHeight + filterBarInsets.bottom }
  /// An active-filter chip is `title: every selected value`, so it may grow past a label chip's 180 pt before it truncates.
  public static let filterChipMaxWidth: CGFloat = 320

  /// The status and priority palette (a search field over a list of glyph + name + shortcut digit rows) and the
  /// created-date range popover.
  public static let paletteWidth: CGFloat = 280
  public static let paletteSearchHeight: CGFloat = 40
  public static let paletteRowHeight: CGFloat = 32
  public static let palettePadding = EdgeInsets(top: 4, leading: 6, bottom: 8, trailing: 6)
  public static let paletteDigitWidth: CGFloat = 20
  /// The highlighted row of the palette is the accent at this opacity: a neutral grey would vanish on the sheet's own
  /// translucent background in one of the two appearances.
  public static let paletteHighlightOpacity: Double = 0.12
  public static let customRangeWidth: CGFloat = 280

  /// The board column keeps at least 1.5 columns visible between sidebar and inspector (measured in the
  /// split-view spike: a window narrower than the three minimums GROWS when the inspector opens).
  public static var boardMinWidth: CGFloat { columnMinWidth * 1.5 }

  // MARK: Window (DERIVED, never hard-coded: rule A21)

  /// sidebar min + board min + inspector min = 200 + 348 + 380 = 928 wide; 560 tall. The reference was 720 x 480.
  public static var windowMinimum: CGSize {
    CGSize(width: sidebarWidth.min + boardMinWidth + inspectorWidth.min, height: 560)
  }
  public static let windowDefault = CGSize(width: 1280, height: 800)

  // MARK: Content-layer controls

  public static let chipHeight: CGFloat = 22
  public static let chipMaxWidth: CGFloat = 180
  public static let chipGap: CGFloat = 6
  /// `.chip .x`: 16 x 16 hit area, 9 pt glyph.
  public static let chipRemoveSize: CGFloat = 16
  public static let chipRemoveGlyph: CGFloat = 9
  /// `.btn-link`.
  public static let inlineLinkHeight: CGFloat = 26
  /// Glyph size inside `.icon` and `.send` buttons (reference: 14 px x / arrow, 16 px plus).
  public static let iconGlyph: CGFloat = 14
  public static let controlHeight: CGFloat = 28
  public static let iconButton: CGFloat = 28
  public static let inspectorPadding = EdgeInsets(top: 20, leading: 24, bottom: 24, trailing: 24)
  public static let sectionSpacing: CGFloat = 24
  /// Gap between the title and the 16 pt description, which has a taller line box than the 13 pt prose it replaced.
  public static let descriptionTopSpacing: CGFloat = 12
  public static let subRowHeight: CGFloat = 32
  public static let timelineRowHeight: CGFloat = 24
  /// Gnome-only (style.css `.link-row` was min 36 = 4 + 28 + 4 inside a bordered box): the native link row has no box,
  /// so it is as tall as its remove button.
  public static let linkRowHeight: CGFloat = controlHeight
  public static let tagInputMinWidth: CGFloat = 96
  public static let composerMaxTextHeight: CGFloat = 240
  public static let descriptionEditorMinHeight: CGFloat = 88
  public static let newIssueDescriptionMinHeight: CGFloat = 72
  public static let runMessageHeight: (min: CGFloat, max: CGFloat) = (120, 260)
  public static let checklistIndentStep: CGFloat = 7
  public static let checklistIndentCap = 12
  public static let toastBottomInset: CGFloat = 20
  /// How long a toast stays (reference: auto-hide 3600 ms). The MODEL owns the timer; this documents the number.
  public static let toastDuration: TimeInterval = 3.6
  public static let sheetWidth: (newIssue: CGFloat, run: CGFloat) = (640, 680)
  public static let settingsWidth: CGFloat = 560
  public static let settingsMinHeight: CGFloat = 420
}

nonisolated public enum Radius {
  public static let favicon: CGFloat = 3
  public static let small: CGFloat = 4
  public static let control: CGFloat = 6
  public static let card: CGFloat = 6
  public static let chip: CGFloat = 6
  public static let row: CGFloat = 6
  public static let column: CGFloat = 8
  public static let timelineCard: CGFloat = 8
  public static let composer: CGFloat = 8
  // No `modal: 10`: sheets use system corners (05 section 4.4).
}

/// Motion (05 section 5.1): every custom animation goes through here so Reduce Motion is honoured in one place
/// (rule A18).
public enum Motion {
  /// Card insert/remove when it lands at the top of another column, for a change that is NOT the user's own: their own
  /// move passes `animated: false` and snaps (nil is an instant change). The animation re-rasterises the card text
  /// every frame, which keeps the main thread busy for the whole 0.25 s; a move the user just made should feel instant.
  public static func cardMove(reduceMotion: Bool, animated: Bool) -> Animation? {
    guard animated else { return nil }
    return reduceMotion ? .linear(duration: 0) : .snappy(duration: 0.25)
  }
  /// A column hiding or showing again: the neighbours' widths follow it.
  public static let columnFold = Animation.snappy(duration: 0.2)
  public static let hover = Animation.easeOut(duration: 0.1)
  public static let dropTarget = Animation.easeOut(duration: 0.12)
  public static let toastIn = Animation.spring(duration: 0.3, bounce: 0)
  public static let toastOut = Animation.easeIn(duration: 0.2)
  /// External-add halo: held for 6 s by the model; the view fades the last 0.4 s.
  public static let freshFade = Animation.easeOut(duration: 0.4)

  /// `animation`, or nil (an instant change) when Reduce Motion is on.
  public static func resolve(_ animation: Animation, reduceMotion: Bool) -> Animation? {
    reduceMotion ? nil : animation
  }
}

extension View {
  /// `.animation(_:value:)` that honours Reduce Motion: pass a `Motion.*` animation.
  public func gnomeAnimation<Value: Equatable>(_ animation: Animation, value: Value) -> some View {
    modifier(ReduceMotionAnimation(animation: animation, value: value))
  }
}

private struct ReduceMotionAnimation<Value: Equatable>: ViewModifier {
  let animation: Animation
  let value: Value
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func body(content: Content) -> some View {
    content.animation(Motion.resolve(animation, reduceMotion: reduceMotion), value: value)
  }
}
