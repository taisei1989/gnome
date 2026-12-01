// Content-layer component styles. Each owns its full state table (rest / hover / pressed / selected / disabled /
// focus) so screens cannot get a state wrong. Chrome buttons use SYSTEM styles (`.glassProminent`, `.bordered`,
// `.borderless`) and never these.
//
// Native-first rule (owner direction, rule D3): a style exists here only when no system control renders the
// reference element. Deliberately ABSENT: a checkbox style (checklists use the system `.checkbox` toggle style tinted
// with the accent), a switch style, a segmented style, a select/picker style, a modal style: the system controls are
// what the owner asked for, and the reference's custom drawings of them are CHANGES listed in the UI map.
//
// Hover is `@State` + `.onHover`; the interaction state of every style can be FORCED through the internal
// environment key `gnomeForcedInteraction`, so snapshot tests show every state without a pointer.
//
// MARK: Usage
//
//   Button { open(card.id) } label: { CardContent(card) }
//     .buttonStyle(.card(selected: isSelected, fresh: isFresh, lifted: isDragged))
//   Button(L10n.addToColumn(status), systemImage: "plus") { ... }.buttonStyle(.icon)
//   Button { open(sub.id) } label: { SubIssueRow(sub) }.buttonStyle(.row)
//   Button(L10n.openInT3) { ... }.buttonStyle(.inlineLink)
//   Button(L10n.sendComment, systemImage: "arrow.up") { send() }.buttonStyle(.send).disabled(draft.isBlank)
//   Chip { TagDot(index: 3); Text(verbatim: "bug") } remove: { removeTag("bug") }

import AppKit
public import SwiftUI

// MARK: - Interaction state

/// Test hook: forces the pointer state of every style below it (a snapshot cannot hover).
enum ForcedInteraction: Equatable, Sendable {
  case hover
  case pressed
}

extension EnvironmentValues {
  @Entry var gnomeForcedInteraction: ForcedInteraction? = nil
}

/// What a style needs to know to pick colours: hover (also true while pressed or forced), pressed and enabled.
/// Disabled controls never show hover or pressed.
struct InteractionState: Equatable {
  let isHovered: Bool
  let isPressed: Bool
  let isEnabled: Bool

  init(hovering: Bool, pressed: Bool, forced: ForcedInteraction?, isEnabled: Bool) {
    let pressed = pressed || forced == .pressed
    self.isEnabled = isEnabled
    isPressed = isEnabled && pressed
    isHovered = isEnabled && (hovering || pressed || forced == .hover)
  }
}

// MARK: - Card

/// `.card` (docs/spec/02 section A.5): bg card, 1 pt border, radius 6, padding 10/12; hover: cardHover +
/// borderStrong; selected: accent border (beats hover); fresh (external add): 2 pt accent halo OUTSIDE the border
/// (it fades in and out over `Motion.freshFade` when the caller flips `fresh`); lifted (drag source): opacity 0.4;
/// disabled: opacity 0.5. Focus: the SYSTEM focus ring (CHANGE from the 2 pt --ring), left alone. Pressed looks like
/// hover (the reference has no active state). The WHOLE card is the hit area. Being a `ButtonStyle` gives
/// Return/Space activation, Full Keyboard Access and VoiceOver for free.
public struct CardButtonStyle: ButtonStyle {
  public let selected: Bool
  public let fresh: Bool
  public let lifted: Bool
  /// The Backlog card (title and labels only): `Metric.backlogCardPadding` instead of the 10 / 12 card padding. Every other
  /// state of the table is unchanged.
  public let compact: Bool

  public func makeBody(configuration: Configuration) -> some View {
    CardChrome(configuration: configuration, style: self)
  }
}

struct CardChrome: View {
  let configuration: ButtonStyleConfiguration
  let style: CardButtonStyle
  @State private var hovering = false
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.gnomeForcedInteraction) private var forced

  private var interaction: InteractionState {
    InteractionState(hovering: hovering, pressed: configuration.isPressed, forced: forced, isEnabled: isEnabled)
  }

  var body: some View {
    let state = interaction
    let border: GnomeColor = style.selected ? .accent : state.isHovered ? .borderStrong : .border
    configuration.label
      .padding(style.compact ? Metric.backlogCardPadding : Metric.cardPadding)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        (state.isHovered ? GnomeColor.cardHover : GnomeColor.card).color, in: .rect(cornerRadius: Radius.card)
      )
      .overlay {
        RoundedRectangle(cornerRadius: Radius.card).strokeBorder(border.color, lineWidth: 1)
      }
      .overlay {
        // box-shadow: 0 0 0 2px accent: a ring of 2 pt around the border box.
        RoundedRectangle(cornerRadius: Radius.card + Self.haloWidth)
          .strokeBorder(GnomeColor.accent.color, lineWidth: Self.haloWidth)
          .padding(-Self.haloWidth)
          .opacity(style.fresh ? 1 : 0)
          .allowsHitTesting(false)
      }
      .opacity(style.lifted ? 0.4 : isEnabled ? 1 : 0.5)
      .contentShape(.rect(cornerRadius: Radius.card))
      .onHover { hovering = $0 }
      .gnomeAnimation(Motion.hover, value: state.isHovered)
      .gnomeAnimation(Motion.freshFade, value: style.fresh)
  }

  static let haloWidth: CGFloat = 2
}

// MARK: - Icon button

/// `.icon-btn`: 28x28 hit area, glyph secondary (text on hover), hover bg cardHover radius 6. Used for column "+",
/// sub-issue "+", inspector close, link remove, due clear. A `Label` is shown icon-only.
public struct IconButtonStyle: ButtonStyle {
  public func makeBody(configuration: Configuration) -> some View { IconChrome(configuration: configuration) }
}

struct IconChrome: View {
  let configuration: ButtonStyleConfiguration
  @State private var hovering = false
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.gnomeForcedInteraction) private var forced

  var body: some View {
    let state = InteractionState(
      hovering: hovering, pressed: configuration.isPressed, forced: forced, isEnabled: isEnabled)
    configuration.label
      .labelStyle(.iconOnly)
      .font(.system(size: Metric.iconGlyph, weight: .medium))
      .foregroundStyle((state.isHovered ? GnomeColor.text : GnomeColor.secondary).color)
      .frame(width: Metric.iconButton, height: Metric.iconButton)
      .background(
        state.isHovered ? GnomeColor.cardHover.color : Color.clear, in: .rect(cornerRadius: Radius.control)
      )
      .opacity(isEnabled ? 1 : 0.5)
      .contentShape(.rect(cornerRadius: Radius.control))
      .onHover { hovering = $0 }
      .gnomeAnimation(Motion.hover, value: state.isHovered)
  }
}

// MARK: - Row

/// `button.sub-row` and similar full-width rows: transparent, hover/pressed cardHover radius 6, min height 32,
/// padding 0 8, label left aligned.
public struct RowButtonStyle: ButtonStyle {
  /// 32 for a sub-issue row; a denser surface (the hidden-columns panel's issue rows) passes its own.
  public var minHeight: CGFloat = Metric.subRowHeight

  public func makeBody(configuration: Configuration) -> some View {
    RowChrome(configuration: configuration, minHeight: minHeight)
  }
}

struct RowChrome: View {
  let configuration: ButtonStyleConfiguration
  let minHeight: CGFloat
  @State private var hovering = false
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.gnomeForcedInteraction) private var forced

  var body: some View {
    let state = InteractionState(
      hovering: hovering, pressed: configuration.isPressed, forced: forced, isEnabled: isEnabled)
    configuration.label
      .padding(.horizontal, 8)
      .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
      .background(
        state.isHovered ? GnomeColor.cardHover.color : Color.clear, in: .rect(cornerRadius: Radius.row)
      )
      .opacity(isEnabled ? 1 : 0.5)
      .contentShape(.rect(cornerRadius: Radius.row))
      .onHover { hovering = $0 }
      .gnomeAnimation(Motion.hover, value: state.isHovered)
  }
}

// MARK: - List row

/// A row of the List layout (NEW, Gnome only, no reference rule): a full-width, 32 pt compact row, transparent at rest,
/// `cardHover` on hover and while pressed, and for the selected row (the open issue) the card's own selected look: card
/// fill and a 1 pt accent border, radius 6, so the open issue reads the same on the Board and in the List. Selected beats
/// hover on the border, like `.card`. System controls rejected: `List` rows (they draw the system selection capsule,
/// which is chrome, and cannot carry the board's tokens), `.row` (no selected state).
public struct ListRowButtonStyle: ButtonStyle {
  public let selected: Bool

  public func makeBody(configuration: Configuration) -> some View {
    ListRowChrome(configuration: configuration, style: self)
  }
}

struct ListRowChrome: View {
  let configuration: ButtonStyleConfiguration
  let style: ListRowButtonStyle
  @State private var hovering = false
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.gnomeForcedInteraction) private var forced

  var body: some View {
    let state = InteractionState(
      hovering: hovering, pressed: configuration.isPressed, forced: forced, isEnabled: isEnabled)
    let fill: GnomeColor = state.isHovered ? .cardHover : style.selected ? .card : .bg
    configuration.label
      .padding(Metric.listRowInsets)
      .frame(maxWidth: .infinity, minHeight: Metric.listRowHeight, alignment: .leading)
      .background(
        (state.isHovered || style.selected ? fill.color : Color.clear), in: .rect(cornerRadius: Radius.row)
      )
      .overlay {
        RoundedRectangle(cornerRadius: Radius.row)
          .strokeBorder(style.selected ? GnomeColor.accent.color : Color.clear, lineWidth: 1)
      }
      .opacity(isEnabled ? 1 : 0.5)
      .contentShape(.rect(cornerRadius: Radius.row))
      .onHover { hovering = $0 }
      .gnomeAnimation(Motion.hover, value: state.isHovered)
  }
}

// MARK: - Palette row

/// A row of the status and priority palette (NEW, Gnome only): the accent at `Metric.paletteHighlightOpacity`, radius 6, on the
/// highlighted row (the one Return picks; the pointer moves the highlight, so there is no second hover look) and while
/// pressed. System controls
/// rejected: a `Menu` / `Picker` (they cannot hold a search field, show a trailing digit or take digits and arrows as
/// picks), `List` (system selection capsule).
public struct PaletteRowButtonStyle: ButtonStyle {
  public let highlighted: Bool

  public func makeBody(configuration: Configuration) -> some View {
    PaletteRowChrome(configuration: configuration, style: self)
  }
}

struct PaletteRowChrome: View {
  let configuration: ButtonStyleConfiguration
  let style: PaletteRowButtonStyle
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.gnomeForcedInteraction) private var forced

  var body: some View {
    let lit = isEnabled && (style.highlighted || configuration.isPressed || forced == .pressed)
    configuration.label
      .padding(.horizontal, 8)
      .frame(maxWidth: .infinity, minHeight: Metric.paletteRowHeight, alignment: .leading)
      .background(
        lit ? GnomeColor.accent.color.opacity(Metric.paletteHighlightOpacity) : Color.clear,
        in: .rect(cornerRadius: Radius.row)
      )
      .opacity(isEnabled ? 1 : 0.5)
      .contentShape(.rect(cornerRadius: Radius.row))
  }
}

// MARK: - Inline link

/// `.btn-link` ("T3 Code で開く"): 26 high, padding 0 8, accent text 13/500, hover/pressed cardHover bg + accentHover
/// text, radius 6.
public struct InlineLinkButtonStyle: ButtonStyle {
  public func makeBody(configuration: Configuration) -> some View { InlineLinkChrome(configuration: configuration) }
}

struct InlineLinkChrome: View {
  let configuration: ButtonStyleConfiguration
  @State private var hovering = false
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.gnomeForcedInteraction) private var forced

  var body: some View {
    let state = InteractionState(
      hovering: hovering, pressed: configuration.isPressed, forced: forced, isEnabled: isEnabled)
    configuration.label
      .textRole(.bodyMedium)
      .lineLimit(1)
      .foregroundStyle((state.isHovered ? GnomeColor.accentHover : GnomeColor.accent).color)
      .padding(.horizontal, 8)
      .frame(height: Metric.inlineLinkHeight)
      .background(
        state.isHovered ? GnomeColor.cardHover.color : Color.clear, in: .rect(cornerRadius: Radius.control)
      )
      .opacity(isEnabled ? 1 : 0.5)
      .contentShape(.rect(cornerRadius: Radius.control))
      .onHover { hovering = $0 }
      .gnomeAnimation(Motion.hover, value: state.isHovered)
  }
}

// MARK: - Send

/// `.send`: 28 pt accent circle with an on-accent glyph; hover/pressed accentHover; disabled: border fill + tertiary
/// glyph and NO hover change (the reference's `.send:disabled` comes after `.send:hover`).
public struct SendButtonStyle: ButtonStyle {
  public func makeBody(configuration: Configuration) -> some View { SendChrome(configuration: configuration) }
}

struct SendChrome: View {
  let configuration: ButtonStyleConfiguration
  @State private var hovering = false
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.gnomeForcedInteraction) private var forced

  var body: some View {
    let state = InteractionState(
      hovering: hovering, pressed: configuration.isPressed, forced: forced, isEnabled: isEnabled)
    let fill: GnomeColor = !isEnabled ? .border : state.isHovered ? .accentHover : .accent
    configuration.label
      .labelStyle(.iconOnly)
      .font(.system(size: Metric.iconGlyph, weight: .semibold))
      .foregroundStyle((isEnabled ? GnomeColor.onAccent : GnomeColor.tertiary).color)
      .frame(width: Metric.iconButton, height: Metric.iconButton)
      .background(fill.color, in: .circle)
      .contentShape(.circle)
      .onHover { hovering = $0 }
      .gnomeAnimation(Motion.hover, value: state.isHovered)
  }
}

extension ButtonStyle where Self == CardButtonStyle {
  public static func card(selected: Bool, fresh: Bool, lifted: Bool, compact: Bool = false) -> CardButtonStyle {
    CardButtonStyle(selected: selected, fresh: fresh, lifted: lifted, compact: compact)
  }
}
extension ButtonStyle where Self == IconButtonStyle { public static var icon: IconButtonStyle { IconButtonStyle() } }
extension ButtonStyle where Self == RowButtonStyle {
  public static var row: RowButtonStyle { RowButtonStyle() }
  public static func row(minHeight: CGFloat) -> RowButtonStyle { RowButtonStyle(minHeight: minHeight) }
}
extension ButtonStyle where Self == InlineLinkButtonStyle {
  public static var inlineLink: InlineLinkButtonStyle { InlineLinkButtonStyle() }
}
extension ButtonStyle where Self == SendButtonStyle { public static var send: SendButtonStyle { SendButtonStyle() } }
extension ButtonStyle where Self == ListRowButtonStyle {
  public static func listRow(selected: Bool) -> ListRowButtonStyle { ListRowButtonStyle(selected: selected) }
}
extension ButtonStyle where Self == PaletteRowButtonStyle {
  public static func paletteRow(highlighted: Bool) -> PaletteRowButtonStyle {
    PaletteRowButtonStyle(highlighted: highlighted)
  }
}

// MARK: - Chip

/// `.chip`: 22 high, radius 6, 1 pt border, padding 0 8, gap 6, 11.5 pt muted text, max width 180 with tail
/// truncation; optional 16 pt remove button (radius 4, margin-right -4) with its own hover. Tooltips via `.help`
/// at the call site.
public struct Chip<Content: View>: View {
  let content: Content
  let remove: (() -> Void)?
  let removeLabel: String?
  let maxWidth: CGFloat

  public init(@ViewBuilder content: () -> Content) {
    self.content = content()
    remove = nil
    removeLabel = nil
    maxWidth = Metric.chipMaxWidth
  }

  /// `maxWidth` is `Metric.chipMaxWidth` (180) unless a surface says otherwise: the active-filter bar's chips hold a facet's
  /// whole selection, which is the information, so they may grow to `Metric.filterChipMaxWidth`.
  public init(
    removeLabel: String, maxWidth: CGFloat = Metric.chipMaxWidth, @ViewBuilder content: () -> Content,
    remove: @escaping () -> Void
  ) {
    self.content = content()
    self.remove = remove
    self.removeLabel = removeLabel
    self.maxWidth = maxWidth
  }

  public var body: some View {
    HStack(spacing: Metric.chipGap) {
      content.lineLimit(1).truncationMode(.tail)
      if let remove, let removeLabel {
        Button(removeLabel, systemImage: "xmark", action: remove)
          .buttonStyle(ChipRemoveButtonStyle())
          .help(removeLabel)
          .padding(.trailing, -4)
      }
    }
    .textRole(.chip)
    .foregroundStyle(GnomeColor.muted.color)
    .padding(.horizontal, 8)
    .frame(height: Metric.chipHeight)
    .overlay {
      RoundedRectangle(cornerRadius: Radius.chip).strokeBorder(GnomeColor.border.color, lineWidth: 1)
    }
    .layout(MaxWidthLayout(maxWidth: maxWidth))
  }
}

/// `max-width: 180px` as CSS means it: the chip HUGS its content and never grows past the limit (a flexible
/// `.frame(maxWidth:)` would expand to the limit whenever the parent offers more room). The child is always proposed
/// at most the limit, so a long label truncates.
private struct MaxWidthLayout: Layout {
  let maxWidth: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let child = subviews.first else { return .zero }
    let width = min(proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? maxWidth, maxWidth)
    let size = child.sizeThatFits(ProposedViewSize(width: width, height: proposal.height))
    return CGSize(width: min(size.width, maxWidth), height: size.height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews.first?.place(
      at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
  }
}

extension View {
  fileprivate func layout<L: Layout>(_ layout: L) -> some View { layout { self } }
}

/// `.chip .x`: 16x16, radius 4, glyph secondary; hover/pressed: text colour on cardHover. Internal: only `Chip`
/// shows it (the generic remove button of a row is `.icon`).
struct ChipRemoveButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View { ChipRemoveChrome(configuration: configuration) }
}

struct ChipRemoveChrome: View {
  let configuration: ButtonStyleConfiguration
  @State private var hovering = false
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.gnomeForcedInteraction) private var forced

  var body: some View {
    let state = InteractionState(
      hovering: hovering, pressed: configuration.isPressed, forced: forced, isEnabled: isEnabled)
    configuration.label
      .labelStyle(.iconOnly)
      .font(.system(size: Metric.chipRemoveGlyph, weight: .semibold))
      .foregroundStyle((state.isHovered ? GnomeColor.text : GnomeColor.secondary).color)
      .frame(width: Metric.chipRemoveSize, height: Metric.chipRemoveSize)
      .background(
        state.isHovered ? GnomeColor.cardHover.color : Color.clear, in: .rect(cornerRadius: Radius.small)
      )
      .opacity(isEnabled ? 1 : 0.5)
      .contentShape(.rect(cornerRadius: Radius.small))
      .onHover { hovering = $0 }
      .gnomeAnimation(Motion.hover, value: state.isHovered)
  }
}

/// A small SF Symbol at a token size: the disclosure chevron of a hidden-panel row and of a list group, the palette's
/// checkmark. GnomeUI never states a font size (rule A5), so the size is the caller's `Metric`, the weight is medium unless
/// said otherwise, and the symbol is decorative (hidden from VoiceOver: the row or button around it says what it is).
public struct SymbolGlyph: View {
  let systemName: String
  let size: CGFloat
  let weight: Font.Weight

  public init(_ systemName: String, size: CGFloat, weight: Font.Weight = .medium) {
    self.systemName = systemName
    self.size = size
    self.weight = weight
  }

  public var body: some View {
    Image(systemName: systemName).font(.system(size: size, weight: weight)).accessibilityHidden(true)
  }
}

/// 8 pt tag dot (docs/spec/02 section A.5). Colour from `TagPalette` by the domain's palette index.
public struct TagDot: View {
  let index: Int
  public init(index: Int) { self.index = index }
  public var body: some View {
    Circle().fill(TagPalette.color(index: index)).frame(width: 8, height: 8).accessibilityHidden(true)
  }

  /// The same dot as an image for native menus (`Menu` and `Picker` items take only Text and Image: a custom icon view is
  /// dropped there): the filter menu's label rows. A 14 pt square like `GnomeGlyph.menuImage`, so the names line up with
  /// the status and priority rows. The swatches are fixed colours (theme independent), so one image serves every look.
  public static func menuImage(index: Int) -> Image { Image(nsImage: menuImageNSImage(index: index)) }

  /// The same image as an `NSImage` (the tests draw it).
  static func menuImageNSImage(index: Int) -> NSImage { MenuDot.image(index: index) }
}

/// The menu dots, one per palette slot for the whole process.
private enum MenuDot {
  @MainActor static var cache: [Int: NSImage] = [:]

  @MainActor static func image(index: Int) -> NSImage {
    let slot = ((index % TagPalette.count) + TagPalette.count) % TagPalette.count
    if let cached = cache[slot] { return cached }
    let color = TagPalette.nsColor(index: slot)
    let image = NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
      color.setFill()
      NSBezierPath(ovalIn: rect.insetBy(dx: 3, dy: 3)).fill()
      return true
    }
    cache[slot] = image
    return image
  }
}

// MARK: - Surfaces

extension View {
  /// The column surface: transparent at rest; while a card hovers over it as a drop target: cardHover fill +
  /// borderStrong 1 pt, radius 8 (02 `.col.over`).
  public func columnSurface(isDropTarget: Bool) -> some View {
    background(isDropTarget ? GnomeColor.cardHover.color : Color.clear, in: .rect(cornerRadius: Radius.column))
      .overlay {
        RoundedRectangle(cornerRadius: Radius.column)
          .strokeBorder(isDropTarget ? GnomeColor.borderStrong.color : Color.clear, lineWidth: 1)
      }
      .gnomeAnimation(Motion.dropTarget, value: isDropTarget)
  }

  /// `.tl-card`, `.composer`, `.sub-add`: card fill, 1 pt border (accent when focused), radius 8 / 6. `hoverable`
  /// adds the composer's hover border (`.composer:hover`: borderStrong); focus beats hover.
  public func contentBox(radius: CGFloat, focused: Bool = false, hoverable: Bool = false) -> some View {
    modifier(ContentBox(radius: radius, focused: focused, hoverable: hoverable))
  }
}

private struct ContentBox: ViewModifier {
  let radius: CGFloat
  let focused: Bool
  let hoverable: Bool
  @State private var hovering = false
  @Environment(\.gnomeForcedInteraction) private var forced

  func body(content: Content) -> some View {
    let hovered = hoverable && (hovering || forced == .hover || forced == .pressed)
    let border: GnomeColor = focused ? .accent : hovered ? .borderStrong : .border
    content
      .background(GnomeColor.card.color, in: .rect(cornerRadius: radius))
      .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(border.color, lineWidth: 1) }
      .onHover { hovering = $0 }
      .gnomeAnimation(Motion.hover, value: hovered)
  }
}

// MARK: - FlowLayout

/// Wrapping row layout for chips (card chip row, inspector tag editor): left-to-right, wraps at the proposed width,
/// `spacing` both ways (02: gap 6). A finite proposed width is returned as the width (the rows are left aligned in
/// it); an unspecified or infinite proposal does not wrap and returns the used width. A subview wider than the
/// available width is re-measured at that width (a chip truncates) and gets its own row.
public struct FlowLayout: Layout {
  let spacing: CGFloat
  public init(spacing: CGFloat = Metric.chipGap) { self.spacing = spacing }

  public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let limit = Self.limit(proposal.width)
    let result = arrange(subviews, limit: limit)
    return CGSize(width: limit ?? result.size.width, height: result.size.height)
  }

  public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let result = arrange(subviews, limit: Self.limit(bounds.width))
    for (subview, frame) in zip(subviews, result.frames) {
      subview.place(
        at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), anchor: .topLeading,
        proposal: ProposedViewSize(width: frame.width, height: frame.height))
    }
  }

  /// nil = unbounded (unspecified, infinite or NaN); never negative.
  private static func limit(_ width: CGFloat?) -> CGFloat? {
    guard let width, width.isFinite else { return nil }
    return max(width, 0)
  }

  /// One pass shared by measuring and placing: frames relative to the origin and the bounding size.
  private func arrange(_ subviews: Subviews, limit: CGFloat?) -> (frames: [CGRect], size: CGSize) {
    var frames: [CGRect] = []
    frames.reserveCapacity(subviews.count)
    var x: CGFloat = 0
    var y: CGFloat = 0
    var rowHeight: CGFloat = 0
    var rowStart = 0
    var usedWidth: CGFloat = 0

    func centreRow(_ range: Range<Int>) {
      for index in range {
        frames[index].origin.y += (rowHeight - frames[index].height) / 2
      }
    }

    for subview in subviews {
      var size = subview.sizeThatFits(.unspecified)
      if let limit, size.width > limit {
        size = subview.sizeThatFits(ProposedViewSize(width: limit, height: nil))
        size.width = min(size.width, limit)
      }
      if let limit, x > 0, x + size.width > limit {
        centreRow(rowStart..<frames.count)
        y += rowHeight + spacing
        x = 0
        rowHeight = 0
        rowStart = frames.count
      }
      frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
      x += size.width + spacing
      rowHeight = max(rowHeight, size.height)
      usedWidth = max(usedWidth, x - spacing)
    }
    centreRow(rowStart..<frames.count)
    return (frames, CGSize(width: usedWidth, height: frames.isEmpty ? 0 : y + rowHeight))
  }
}
