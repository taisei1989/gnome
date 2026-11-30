import AppKit
import SwiftUI
import Testing

@testable import GnomeDesign

// A17: every content component has light, dark and Increase-Contrast snapshots at 1x. The PNGs land in
// <repo>/.build/ui-snapshots/design/<name>-<light|dark|dark-hc>.png for a human to look at; the assertions sample real
// pixels (card colours, borders, halos, glyph tints) so the tests are not vacuous.

/// SwiftUI-drawn components are snapshotted in light and dark. Increase Contrast cannot be put on SwiftUI content
/// in-process (`colorSchemeContrast` has no public setter, and SwiftUI does not map the high-contrast NSAppearance
/// names), so the high-contrast look is covered where AppKit resolves the tokens itself: the token sheet below, the
/// text engine of GrowingTextView (GrowingTextViewTests) and the resolution tests in TokenTests.
private let looks: [SnapshotLook] = [.light, .dark]

/// The darkest / most distant pixel from `background` inside a rect: the ink colour of a glyph or text.
private func inkColor(in rep: NSBitmapImageRep, rect: CGRect, background: RGBA) -> RGBA? {
  var best: RGBA?
  var bestDistance = 0
  for y in Int(rect.minY)..<min(Int(rect.maxY), rep.pixelsHigh) {
    for x in Int(rect.minX)..<min(Int(rect.maxX), rep.pixelsWide) {
      guard let c = rep.rgba(x: x, y: y), c.alpha > 250 else { continue }
      let d = abs(c.red - background.red) + abs(c.green - background.green) + abs(c.blue - background.blue)
      if d > bestDistance {
        bestDistance = d
        best = c
      }
    }
  }
  return best
}

private func blend(_ top: RGBA, over bottom: RGBA, alpha: Double) -> RGBA {
  func mix(_ a: Int, _ b: Int) -> Int { Int((Double(a) * alpha + Double(b) * (1 - alpha)).rounded()) }
  return RGBA(red: mix(top.red, bottom.red), green: mix(top.green, bottom.green), blue: mix(top.blue, bottom.blue))
}

/// A caption under a sample.
private struct Caption: View {
  let text: String
  var body: some View {
    Text(verbatim: text).textRole(.meta).foregroundStyle(GnomeColor.tertiary.color).lineLimit(1)
  }
}

@MainActor
struct SnapshotTests {
  // MARK: Looks resolve (the premise of every other assertion)

  @Test(arguments: looks)
  func tokensResolvePerLookInsideRenderedContent(look: SnapshotLook) throws {
    let rep = try #require(
      Snapshots.render("tokens", look: look, width: 96, height: 64) {
        HStack(spacing: 0) {
          ForEach([GnomeColor.card, .border, .borderStrong, .tertiary], id: \.self) { token in
            Rectangle().fill(token.color).frame(width: 16, height: 16)
          }
        }
      })
    #expect(rep.pixelsWide == 96 && rep.pixelsHigh == 64, "1x")
    #expect(rep.rgba(x: 2, y: 2)?.isClose(to: look.expected(.bg)) == true, "the bg token behind: \(look)")
    for (index, token) in [GnomeColor.card, .border, .borderStrong, .tertiary].enumerated() {
      let sample = rep.rgba(x: 16 + index * 16 + 8, y: 24)
      #expect(sample?.isClose(to: look.expected(token)) == true, "\(token) in \(look): \(String(describing: sample))")
    }
  }

  // MARK: Cards (every state)

  private struct CardStrip: View {
    var body: some View {
      let states: [(String, CardButtonStyle, ForcedInteraction?, Bool)] = [
        ("rest", .card(selected: false, fresh: false, lifted: false), nil, true),
        ("hover", .card(selected: false, fresh: false, lifted: false), .hover, true),
        ("pressed", .card(selected: false, fresh: false, lifted: false), .pressed, true),
        ("selected", .card(selected: true, fresh: false, lifted: false), nil, true),
        ("selected+hover", .card(selected: true, fresh: false, lifted: false), .hover, true),
        ("fresh", .card(selected: false, fresh: true, lifted: false), nil, true),
        ("lifted", .card(selected: false, fresh: false, lifted: true), nil, true),
        ("disabled", .card(selected: false, fresh: false, lifted: false), nil, false),
      ]
      HStack(alignment: .top, spacing: 12) {
        ForEach(0..<states.count, id: \.self) { index in
          let state = states[index]
          VStack(alignment: .leading, spacing: 6) {
            Button {
            } label: {
              VStack(alignment: .leading, spacing: Metric.cardInnerSpacing) {
                Text(verbatim: "TB-12").textRole(.meta).foregroundStyle(GnomeColor.tertiary.color)
                Text(verbatim: "Card title").textRole(.cardTitle).foregroundStyle(GnomeColor.text.color)
              }
            }
            .buttonStyle(state.1)
            .environment(\.gnomeForcedInteraction, state.2)
            .disabled(!state.3)
            Caption(text: state.0)
          }
          .frame(width: 120)
        }
      }
    }
  }

  @Test(arguments: looks)
  func cardStyleStates(look: SnapshotLook) throws {
    let rep = try #require(Snapshots.render("button-card", look: look, width: 1300, height: 110) { CardStrip() })
    let pitch = 132
    func column(_ index: Int) -> (x: Int, y: Int) { (16 + index * pitch, 16) }
    // card height: 10 + 17.4 + 6 + 18.9 + 10 + borders: sample the left edge in the middle and the padding inside
    func fill(_ index: Int) -> RGBA? { rep.rgba(x: column(index).x + 8, y: column(index).y + 6) }
    func edge(_ index: Int) -> RGBA? { rep.rgba(x: column(index).x, y: column(index).y + 28) }
    let bg = look.expected(.bg)

    // rest: card fill + border
    #expect(fill(0)?.isClose(to: look.expected(.card)) == true, "rest fill \(String(describing: fill(0)))")
    #expect(edge(0)?.isClose(to: look.expected(.border)) == true, "rest border \(String(describing: edge(0)))")
    // hover and pressed: cardHover + borderStrong
    for index in [1, 2] {
      #expect(fill(index)?.isClose(to: look.expected(.cardHover)) == true, "hover fill \(index)")
      #expect(edge(index)?.isClose(to: look.expected(.borderStrong)) == true, "hover border \(index)")
    }
    // selected: accent border (1 pt), selection beats hover
    for index in [3, 4] {
      #expect(edge(index)?.isClose(to: look.expected(.accent)) == true, "selected border \(index)")
    }
    #expect(fill(3)?.isClose(to: look.expected(.card)) == true)
    #expect(fill(4)?.isClose(to: look.expected(.cardHover)) == true)
    // fresh: a 2 pt accent halo OUTSIDE the 1 pt border
    let fresh = column(5)
    #expect(rep.rgba(x: fresh.x - 1, y: fresh.y + 28)?.isClose(to: look.expected(.accent)) == true, "halo outside")
    #expect(rep.rgba(x: fresh.x - 2, y: fresh.y + 28)?.isClose(to: look.expected(.accent)) == true, "halo 2 pt")
    #expect(rep.rgba(x: fresh.x - 4, y: fresh.y + 28)?.isClose(to: bg) == true, "nothing beyond the halo")
    #expect(edge(5)?.isClose(to: look.expected(.border)) == true, "the border itself is unchanged")
    // lifted: opacity 0.4 (the border is the card border at 40 % over bg); the rest of the row has no halo
    let liftedEdge = blend(look.expected(.border), over: bg, alpha: 0.4)
    #expect(
      edge(6)?.isClose(to: liftedEdge, tolerance: 3) == true, "lifted \(String(describing: edge(6))) vs \(liftedEdge)")
    #expect(rep.rgba(x: column(6).x - 1, y: column(6).y + 28)?.isClose(to: bg) == true)
    // disabled: half opacity, no hover
    let disabledEdge = blend(look.expected(.border), over: bg, alpha: 0.5)
    #expect(edge(7)?.isClose(to: disabledEdge, tolerance: 3) == true, "disabled \(String(describing: edge(7)))")
  }

  // MARK: Icon, row, inline link, send

  private struct IconStrip: View {
    var body: some View {
      HStack(spacing: 16) {
        ForEach(
          [
            ("rest", nil as ForcedInteraction?, true), ("hover", .hover, true), ("pressed", .pressed, true),
            ("disabled", nil, false),
          ],
          id: \.0
        ) { item in
          VStack(spacing: 6) {
            Button("Add", systemImage: "plus") {}
              .buttonStyle(.icon).environment(\.gnomeForcedInteraction, item.1).disabled(!item.2)
            Caption(text: item.0)
          }
          .frame(width: 64)
        }
      }
    }
  }

  @Test(arguments: looks)
  func iconButtonStates(look: SnapshotLook) throws {
    let rep = try #require(Snapshots.render("button-icon", look: look, width: 340, height: 80) { IconStrip() })
    // Each plate is 28 x 28; the corner pixel (5, 5) is inside the radius-6 plate, away from the glyph.
    // each column is 64 wide (the caption), the 28 pt plate is centred in it: x + 18
    let pitch = 64 + 16
    func plate(_ index: Int) -> RGBA? { rep.rgba(x: 16 + index * pitch + 18 + 6, y: 16 + 3) }
    #expect(plate(0)?.isClose(to: look.expected(.bg)) == true, "rest is transparent")
    #expect(plate(1)?.isClose(to: look.expected(.cardHover)) == true, "hover plate")
    #expect(plate(2)?.isClose(to: look.expected(.cardHover)) == true, "pressed plate")
    #expect(plate(3)?.isClose(to: look.expected(.bg)) == true, "disabled shows no hover")
    // glyph: secondary at rest, text on hover
    let centre = { (i: Int) in CGRect(x: 16 + i * pitch + 18 + 8, y: 16 + 8, width: 12, height: 12) }
    let rest = inkColor(in: rep, rect: centre(0), background: look.expected(.bg))
    let hover = inkColor(in: rep, rect: centre(1), background: look.expected(.cardHover))
    #expect(
      rest?.isClose(to: look.expected(.secondary), tolerance: 14) == true, "rest glyph \(String(describing: rest))")
    #expect(hover?.isClose(to: look.expected(.text), tolerance: 14) == true, "hover glyph \(String(describing: hover))")
  }

  private struct RowStrip: View {
    var body: some View {
      VStack(spacing: 10) {
        ForEach(
          [
            ("rest", nil as ForcedInteraction?, true), ("hover", .hover, true), ("pressed", .pressed, true),
            ("disabled", nil, false),
          ],
          id: \.0
        ) { item in
          Button {
          } label: {
            HStack(spacing: 10) {
              GnomeGlyph.statusTodo.image(size: 14)
              Text(verbatim: "Sub-issue title (\(item.0))").textRole(.body).lineLimit(1)
              Spacer(minLength: 0)
              Text(verbatim: "TB-7").textRole(.meta).foregroundStyle(GnomeColor.tertiary.color)
            }
          }
          .buttonStyle(.row).environment(\.gnomeForcedInteraction, item.1).disabled(!item.2)
        }
      }
      .frame(width: 320)
    }
  }

  @Test(arguments: looks)
  func rowButtonStates(look: SnapshotLook) throws {
    let rep = try #require(Snapshots.render("button-row", look: look, width: 352, height: 180) { RowStrip() })
    // four rows of min height 32, gap 10
    func row(_ i: Int) -> Int { 16 + i * 42 }
    func plate(_ i: Int) -> RGBA? { rep.rgba(x: 16 + 120, y: row(i) + 3) }
    #expect(plate(0)?.isClose(to: look.expected(.bg)) == true)
    #expect(plate(1)?.isClose(to: look.expected(.cardHover)) == true, "hover \(String(describing: plate(1)))")
    #expect(plate(2)?.isClose(to: look.expected(.cardHover)) == true)
    #expect(plate(3)?.isClose(to: look.expected(.bg)) == true)
    // the plate is full width and 32 high: its bottom edge is at +31, the next pixel is bg again
    #expect(rep.rgba(x: 16 + 300, y: row(1) + 28)?.isClose(to: look.expected(.cardHover)) == true, "full width")
    #expect(rep.rgba(x: 16 + 120, y: row(1) + 34)?.isClose(to: look.expected(.bg)) == true, "min height 32")
  }

  private struct LinkStrip: View {
    var body: some View {
      HStack(spacing: 16) {
        ForEach(
          [
            ("rest", nil as ForcedInteraction?, true), ("hover", .hover, true), ("pressed", .pressed, true),
            ("disabled", nil, false),
          ],
          id: \.0
        ) { item in
          VStack(spacing: 6) {
            Button {
            } label: {
              Text(verbatim: "Open in T3")
            }
            .buttonStyle(.inlineLink).environment(\.gnomeForcedInteraction, item.1).disabled(!item.2)
            Caption(text: item.0)
          }
        }
      }
    }
  }

  @Test(arguments: looks)
  func inlineLinkStates(look: SnapshotLook) throws {
    let rep = try #require(Snapshots.render("button-inline-link", look: look, width: 480, height: 80) { LinkStrip() })
    // widths differ per caption; locate the first plate by scanning for the hover plate colour at the top edge
    func ink(_ x: Int, _ w: Int, background: GnomeColor) -> RGBA? {
      inkColor(in: rep, rect: CGRect(x: x, y: 16 + 4, width: w, height: 18), background: look.expected(background))
    }
    let first = ink(16, 90, background: .bg)
    #expect(
      first?.isClose(to: look.expected(.accent), tolerance: 40) == true,
      "rest text is accent \(String(describing: first))")
    // find hover plate x: first pixel row 16+3 with the cardHover colour
    var hoverX: Int?
    for x in 100..<400 where rep.rgba(x: x, y: 16 + 3)?.isClose(to: look.expected(.cardHover), tolerance: 1) == true {
      hoverX = x
      break
    }
    let plateX = try #require(hoverX, "a hover plate exists")
    let hovered = ink(plateX, 90, background: .cardHover)
    let distanceToHover = hovered.map {
      abs($0.red - look.expected(.accentHover).red) + abs($0.blue - look.expected(.accentHover).blue)
    }
    let distanceToRest = hovered.map {
      abs($0.red - look.expected(.accent).red) + abs($0.blue - look.expected(.accent).blue)
    }
    #expect(
      (distanceToHover ?? 999) < (distanceToRest ?? 0), "hover text is accentHover \(String(describing: hovered))")
    #expect(rep.rgba(x: 16 + 2, y: 16 + 13)?.isClose(to: look.expected(.bg)) == true, "rest has no plate")
  }

  private struct SendStrip: View {
    var body: some View {
      HStack(spacing: 16) {
        ForEach(
          [
            ("rest", nil as ForcedInteraction?, true), ("hover", .hover, true), ("pressed", .pressed, true),
            ("disabled", nil, false),
          ],
          id: \.0
        ) { item in
          VStack(spacing: 6) {
            Button("Send", systemImage: "arrow.up") {}
              .buttonStyle(.send).environment(\.gnomeForcedInteraction, item.1).disabled(!item.2)
            Caption(text: item.0)
          }
          .frame(width: 64)
        }
      }
    }
  }

  @Test(arguments: looks)
  func sendButtonStates(look: SnapshotLook) throws {
    let rep = try #require(Snapshots.render("button-send", look: look, width: 340, height: 80) { SendStrip() })
    let pitch = 64 + 16
    func disc(_ i: Int) -> RGBA? { rep.rgba(x: 16 + i * pitch + 18 + 5, y: 16 + 14) }
    #expect(disc(0)?.isClose(to: look.expected(.accent)) == true, "rest accent")
    #expect(disc(1)?.isClose(to: look.expected(.accentHover)) == true, "hover accentHover")
    #expect(disc(2)?.isClose(to: look.expected(.accentHover)) == true, "pressed accentHover")
    #expect(disc(3)?.isClose(to: look.expected(.border)) == true, "disabled is the border colour")
    // a circle: the square corner of the 28 pt frame is background
    #expect(rep.rgba(x: 16 + 18 + 1, y: 16 + 1)?.isClose(to: look.expected(.bg)) == true, "circle, not a square")
    // glyph: on-accent (white) when enabled, tertiary when disabled
    let enabledGlyph = inkColor(
      in: rep, rect: CGRect(x: 16 + 18 + 9, y: 16 + 9, width: 10, height: 10), background: look.expected(.accent))
    #expect(enabledGlyph?.isClose(to: look.expected(.onAccent), tolerance: 20) == true, "on-accent glyph")
    let disabledGlyph = inkColor(
      in: rep, rect: CGRect(x: 16 + 3 * pitch + 18 + 9, y: 16 + 9, width: 10, height: 10),
      background: look.expected(.border))
    #expect(
      disabledGlyph?.isClose(to: look.expected(.tertiary), tolerance: 24) == true,
      "tertiary glyph \(String(describing: disabledGlyph))")
  }

  // MARK: Chips, dots, flow

  @Test(arguments: looks)
  func tagDotsShowAllEightSwatches(look: SnapshotLook) throws {
    let rep = try #require(
      Snapshots.render("tag-dots", look: look, width: 200, height: 60) {
        VStack(alignment: .leading, spacing: 8) {
          HStack(spacing: 8) { ForEach(0..<8, id: \.self) { TagDot(index: $0) } }
          HStack(spacing: 8) { ForEach(0..<8, id: \.self) { Caption(text: "\($0)").frame(width: 8) } }
        }
      })
    for index in 0..<8 {
      let sample = rep.rgba(x: 16 + index * 16 + 4, y: 16 + 4)
      #expect(
        sample?.isClose(to: RGBA(hex: TagPalette.swatches[index]), tolerance: 2) == true,
        "swatch \(index): \(String(describing: sample))")
    }
    // a circle, not a square: the corner of the 8 pt box is background
    #expect(rep.rgba(x: 16, y: 16)?.isClose(to: look.expected(.bg), tolerance: 14) == true)
  }

  private func chipGallery() -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Chip {
        TagDot(index: TagPalette.index(for: "bug"))
        Text(verbatim: "bug")
      }
      Chip {
        FaviconTile(png: nil, host: "www.github.com", size: 14)
        Text(verbatim: "Pull request: add the design package")
      }
      Chip(removeLabel: "Remove design") {
        TagDot(index: TagPalette.index(for: "design"))
        Text(verbatim: "design")
      } remove: {
      }
      Chip {
        TagDot(index: 3)
        Text(verbatim: "a very long tag name that does not fit into one hundred and eighty points")
      }
      Chip {
        FaviconTile(png: Self.faviconPNG, host: "antigravity.google", size: 14)
        Text(verbatim: "Link with favicon")
      }
    }
  }

  static let faviconPNG: Data? = try? Data(
    contentsOf: Repo.file("packages/GnomeDesign/Sources/Glyphs/provider-antigravity.png"))

  @Test(arguments: looks)
  func chipSnapshots(look: SnapshotLook) throws {
    let rep = try #require(Snapshots.render("chip", look: look, width: 260, height: 200) { chipGallery() })
    // first chip: 22 pt high with a 1 pt border; the top-left corner pixel (radius 6) is background, the left edge
    // pixel in the middle is the border token
    #expect(rep.rgba(x: 16, y: 16 + 11)?.isClose(to: look.expected(.border), tolerance: 3) == true, "chip border")
    #expect(rep.rgba(x: 16, y: 16)?.isClose(to: look.expected(.bg), tolerance: 14) == true, "rounded corner")
    // tag dot inside the first chip: x = 16 + 1 + 8 padding; centre y = 16 + 11
    let dot = rep.rgba(x: 16 + 9 + 4, y: 16 + 11)
    #expect(dot?.isClose(to: RGBA(hex: TagPalette.swatches[TagPalette.index(for: "bug")]), tolerance: 3) == true)
    // the label is muted
    let text = inkColor(
      in: rep, rect: CGRect(x: 16 + 9 + 8 + 6, y: 16 + 3, width: 30, height: 16), background: look.expected(.bg))
    #expect(text?.isClose(to: look.expected(.muted), tolerance: 40) == true, "muted label \(String(describing: text))")
    #expect(rep.inkedPixelCount > 1000)
  }

  @Test func chipSizing() throws {
    func fitting(_ view: some View) -> CGSize { NSHostingView(rootView: view.fixedSize()).fittingSize }
    let short = fitting(Chip { Text(verbatim: "bug") })
    #expect(short.height == Metric.chipHeight)
    #expect(short.width < 60 && short.width > 20)
    let long = fitting(Chip { Text(verbatim: String(repeating: "long tag ", count: 20)) })
    #expect(long.height == Metric.chipHeight)
    #expect(
      long.width <= Metric.chipMaxWidth && long.width > Metric.chipMaxWidth - 12,
      "max width 180, truncated: \(long.width)")
    let removable = fitting(Chip(removeLabel: "x", content: { Text(verbatim: "bug") }, remove: {}))
    #expect(removable.width > short.width && removable.width < short.width + 24)
    #expect(removable.height == Metric.chipHeight)
  }

  private struct Box: View {
    let width: CGFloat
    var body: some View { Rectangle().fill(GnomeColor.accent.color).frame(width: width, height: 20) }
  }

  @Test func flowLayoutWrapsAtTheProposedWidth() throws {
    func fitting(width: CGFloat?, count: Int = 5, spacing: CGFloat = 6) -> CGSize {
      let flow = FlowLayout(spacing: spacing) { ForEach(0..<count, id: \.self) { _ in Box(width: 50) } }
      let view: AnyView = width.map { AnyView(flow.frame(width: $0)) } ?? AnyView(flow.fixedSize())
      return NSHostingView(rootView: view).fittingSize
    }
    // 50 + 6 + 50 = 106 <= 120 < 162: two per row, three rows, spacing both ways
    let wrapped = fitting(width: 120)
    #expect(wrapped.width == 120)
    #expect(wrapped.height == CGFloat(3 * 20 + 2 * 6), "rows of 2, 2, 1: \(wrapped.height)")
    // exactly fits: 3 x 50 + 2 x 6 = 162
    #expect(fitting(width: 162).height == CGFloat(2 * 20 + 6), "3 then 2")
    #expect(fitting(width: 161).height == CGFloat(3 * 20 + 2 * 6), "one less point: 2, 2, 1")
    // nothing proposed: one row of 5 x 50 + 4 x 6
    let single = fitting(width: nil)
    #expect(single.width == CGFloat(5 * 50 + 4 * 6) && single.height == 20)
    // narrower than one item: every item gets its own row, no crash
    #expect(fitting(width: 10).height == CGFloat(5 * 20 + 4 * 6))
    #expect(fitting(width: 0).height >= 20)
    // empty and single
    #expect(NSHostingView(rootView: FlowLayout { EmptyView() }.fixedSize()).fittingSize == .zero)
    #expect(fitting(width: 200, count: 1).height == 20)
    // custom spacing applies both ways
    #expect(fitting(width: 110, spacing: 10).height == CGFloat(3 * 20 + 2 * 10))
  }

  @Test func flowLayoutHandlesInfiniteAndUnboundedProposals() throws {
    let flow = FlowLayout { ForEach(0..<4, id: \.self) { _ in Box(width: 60) } }
    // a horizontal ScrollView proposes an unbounded width: one row
    let scrolled = NSHostingView(rootView: ScrollView(.horizontal) { flow }.frame(width: 100, height: 40))
    scrolled.frame = NSRect(x: 0, y: 0, width: 100, height: 40)
    scrolled.layoutSubtreeIfNeeded()
    #expect(scrolled.fittingSize.width == 100)
    // `.frame(maxWidth: .infinity)` proposes a finite parent width, never NaN
    let filled = NSHostingView(rootView: flow.frame(maxWidth: .infinity).frame(width: 300))
    #expect(filled.fittingSize.height == 20)
    // a subview wider than the width is measured at that width (a chip truncates) and gets its own row
    let wide = NSHostingView(
      rootView: FlowLayout {
        Text(verbatim: String(repeating: "wide ", count: 30)).lineLimit(1); Box(width: 30)
      }.frame(width: 100))
    #expect(wide.fittingSize.width == 100)
    #expect(wide.fittingSize.height >= 20 + 6 + 20 - 8)
  }

  @Test(arguments: looks)
  func flowLayoutSnapshot(look: SnapshotLook) throws {
    let rep = try #require(
      Snapshots.render("flow-layout", look: look, width: 180, height: 120) {
        FlowLayout {
          ForEach(["bug", "design", "mcp", "documentation", "x", "board"], id: \.self) { tag in
            Chip {
              TagDot(index: TagPalette.index(for: tag))
              Text(verbatim: tag)
            }
          }
        }
        .frame(width: 148)
      })
    // wrapped: ink in two distinct rows separated by the 6 pt gap
    func rowHasInk(_ y: Int) -> Bool {
      (16..<164).contains { rep.rgba(x: $0, y: y)?.isClose(to: look.expected(.border), tolerance: 3) == true }
    }
    #expect(rowHasInk(16 + 11), "first row")
    #expect(rowHasInk(16 + 22 + 6 + 11), "second row after the 6 pt row gap")
    #expect(!rowHasInk(16 + 22 + 3), "gap between rows")
  }

  // MARK: Surfaces

  @Test(arguments: looks)
  func columnSurfaceStates(look: SnapshotLook) throws {
    let rep = try #require(
      Snapshots.render("column-surface", look: look, width: 300, height: 100) {
        HStack(spacing: 20) {
          Color.clear.frame(width: 110, height: 60).columnSurface(isDropTarget: false)
          Color.clear.frame(width: 110, height: 60).columnSurface(isDropTarget: true)
        }
      })
    #expect(rep.rgba(x: 16 + 55, y: 16 + 30)?.isClose(to: look.expected(.bg)) == true, "rest is transparent")
    #expect(rep.rgba(x: 16, y: 16 + 30)?.isClose(to: look.expected(.bg)) == true, "rest has no border")
    let drop = 16 + 110 + 20
    #expect(rep.rgba(x: drop + 55, y: 16 + 30)?.isClose(to: look.expected(.cardHover)) == true, "drop target fill")
    #expect(rep.rgba(x: drop, y: 16 + 30)?.isClose(to: look.expected(.borderStrong)) == true, "drop target border")
  }

  @Test(arguments: looks)
  func contentBoxStates(look: SnapshotLook) throws {
    let rep = try #require(
      Snapshots.render("content-box", look: look, width: 400, height: 100) {
        HStack(spacing: 20) {
          Color.clear.frame(width: 110, height: 60).contentBox(radius: Radius.timelineCard)
          Color.clear.frame(width: 110, height: 60).contentBox(radius: Radius.timelineCard, focused: true)
          Color.clear.frame(width: 110, height: 60).contentBox(radius: Radius.composer, hoverable: true)
            .environment(\.gnomeForcedInteraction, .hover)
        }
      })
    for (index, border) in [(0, GnomeColor.border), (1, .accent), (2, .borderStrong)] {
      let x = 16 + index * 130
      #expect(rep.rgba(x: x + 55, y: 16 + 30)?.isClose(to: look.expected(.card)) == true, "card fill \(index)")
      #expect(rep.rgba(x: x, y: 16 + 30)?.isClose(to: look.expected(border), tolerance: 2) == true, "border \(index)")
    }
  }

  // MARK: Glyphs

  private func glyphSheet() -> some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 14) {
        ForEach(GnomeGlyph.allCases, id: \.self) { glyph in
          glyph.image(size: Self.size(of: glyph)).foregroundStyle(GnomeColor.secondary.color)
        }
      }
      HStack(spacing: 14) {
        ForEach(
          [
            "claudeAgent", "codex", "grok", "cursor", "opencode", "fx", "kiro", "muse", "pi", "antigravity",
            "acpRegistry:devin",
          ], id: \.self
        ) {
          ProviderLogo(key: $0, name: $0)
        }
        ProviderLogo(key: "mystery", name: "Mystery")
        ProviderLogo(key: "none", name: "")
      }
      HStack(spacing: 14) {
        FaviconTile(png: nil, host: "www.github.com", size: 14)
        FaviconTile(png: nil, host: "notion.so", size: 16)
        FaviconTile(png: nil, host: "", size: 14)
        FaviconTile(png: Self.faviconPNG, host: "antigravity.google", size: 14)
        FaviconTile(png: Self.faviconPNG, host: "antigravity.google", size: 16)
      }
    }
  }

  private static func size(of glyph: GnomeGlyph) -> CGFloat {
    switch glyph {
    case .workspaceMark: 18
    case .navIssues: 16
    case .checklist, .checklistDone, .calendar: 12
    default: 14
    }
  }

  @Test(arguments: looks)
  func glyphSheetSnapshot(look: SnapshotLook) throws {
    let rep = try #require(Snapshots.render("glyph-sheet", look: look, width: 400, height: 120) { glyphSheet() })
    #expect(rep.inkedPixelCount > 1000)
    #expect(rep.distinctColorCount > 6)
    // first row, first glyph is the 18 pt workspace mark: secondary ink on bg
    let mark = inkColor(in: rep, rect: CGRect(x: 16, y: 16, width: 18, height: 18), background: look.expected(.bg))
    #expect(
      mark?.isClose(to: look.expected(.secondary), tolerance: 12) == true,
      "template glyph takes foregroundStyle: \(String(describing: mark))")
    // favicon letter tiles: the first tile of the third row is the `--border` fill
    let tileY = 16 + 18 + 14 + 16 + 14
    #expect(
      rep.rgba(x: 16 + 1, y: tileY + 7)?.isClose(to: look.expected(.border), tolerance: 3) == true, "letter tile fill")
  }

  @Test(arguments: looks)
  func glyphTintsFollowTheirTokens(look: SnapshotLook) throws {
    let rep = try #require(
      Snapshots.render("glyph-tints", look: look, width: 190, height: 50) {
        HStack(spacing: 16) {
          GnomeGlyph.statusInProgress.image(size: 14)  // fixed warn
          GnomeGlyph.statusTodo.image(size: 14).foregroundStyle(GnomeColor.secondary.color)
          GnomeGlyph.statusDone.image(size: 14)  // fixed accent disc
          ProviderLogo(key: "codex", name: "Codex")  // template: text colour
          ProviderLogo(key: "claudeAgent", name: "Claude")  // keeps colour
        }
      })
    let offsets = [0, 30, 60, 90, 122]  // 14, 14, 14, 16, 16 wide with 16 between
    func ink(_ i: Int, size: Int) -> RGBA? {
      inkColor(
        in: rep, rect: CGRect(x: 16 + offsets[i], y: 16, width: size, height: size), background: look.expected(.bg))
    }
    #expect(ink(0, size: 14)?.isClose(to: look.expected(.warn), tolerance: 16) == true, "in progress is warn")
    #expect(ink(1, size: 14)?.isClose(to: look.expected(.secondary), tolerance: 16) == true, "todo is secondary")
    let disc = rep.rgba(x: 16 + offsets[2] + 2, y: 16 + 1 + 7)  // left of the white check, inside the disc
    #expect(
      disc?.isClose(to: look.expected(.accent), tolerance: 6) == true,
      "done keeps the accent disc: \(String(describing: disc))")
    #expect(ink(3, size: 16)?.isClose(to: look.expected(.text), tolerance: 16) == true, "mono logo is --text")
    #expect(ink(4, size: 16)?.isClose(to: RGBA(hex: 0xd97757), tolerance: 20) == true, "colour logo keeps its colour")
  }

  // MARK: Toast

  @Test(arguments: looks)
  func toastCapsuleSnapshot(look: SnapshotLook) throws {
    let rep = try #require(
      Snapshots.render("toast", look: look, width: 360, height: 110) {
        VStack(spacing: 14) {
          ToastCapsule(text: "Task TB-12 not found")
          ToastCapsule(
            text: "Board is locked by another process (pid 4242); retry in a moment, the lock is held briefly")
        }
      })
    #expect(rep.inkedPixelCount > 1000)
    // the text is drawn in the body role over the glass: some pixels are far from the bg
    let ink = inkColor(in: rep, rect: CGRect(x: 16, y: 16, width: 328, height: 40), background: look.expected(.bg))
    #expect(ink != nil)
  }

  @Test func toastAnnouncesWhenItAppears() throws {
    // The announcement itself is posted through AccessibilityNotification (not observable in-process); what the
    // view guarantees is that it is one combined element carrying the text.
    let hosting = NSHostingView(rootView: ToastCapsule(text: "Saved").fixedSize())
    hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)
    let window = HostWindow.make(content: hosting)
    pump(0.1)
    window.orderOut(nil)
    #expect(hosting.fittingSize.height > 20)
    #expect(Metric.toastDuration == 3.6)
  }

  // MARK: GrowingTextView (AppKit-backed: hosted, not ImageRenderer)

  private func editor(
    _ text: String, placeholder: String = "Leave a comment", minHeight: CGFloat? = nil, maxHeight: CGFloat? = nil,
    focused: Bool = false
  ) -> some View {
    GrowingTextView(
      .draft(.constant(text)), placeholder: placeholder, returnKey: .newline, minHeight: minHeight, maxHeight: maxHeight
    )
    .textRole(.prose)
    .padding(.horizontal, 12).padding(.vertical, 6)
    .contentBox(radius: Radius.composer, focused: focused)
    .frame(width: 300)
  }

  @Test(arguments: looks)
  func growingTextViewPlaceholder(look: SnapshotLook) throws {
    let rep = try #require(
      Snapshots.renderHosted("editor-placeholder", look: look, width: 332, height: 80) { editor("") })
    // composer box: border at the left edge, card fill, placeholder ink in tertiary
    #expect(rep.rgba(x: 16, y: 16 + 15)?.isClose(to: look.expected(.border), tolerance: 3) == true, "box border")
    #expect(rep.rgba(x: 16 + 200, y: 16 + 15)?.isClose(to: look.expected(.card)) == true, "card fill")
    let ink = inkColor(
      in: rep, rect: CGRect(x: 16 + 12, y: 16 + 6, width: 120, height: 22), background: look.expected(.card))
    #expect(ink != nil, "placeholder is drawn")
    // closer to tertiary than to the text colour
    if let ink {
      let toTertiary = abs(ink.red - look.expected(.tertiary).red)
      let toText = abs(ink.red - look.expected(.text).red)
      #expect(toTertiary < toText, "placeholder is tertiary, not text: \(ink)")
    }
  }

  @Test(arguments: looks)
  func growingTextViewFilled(look: SnapshotLook) throws {
    let rep = try #require(
      Snapshots.renderHosted("editor-filled", look: look, width: 332, height: 80) { editor("Hello, composer") })
    let ink = inkColor(
      in: rep, rect: CGRect(x: 16 + 12, y: 16 + 6, width: 140, height: 22), background: look.expected(.card))
    #expect(
      ink?.isClose(to: look.expected(.text), tolerance: 40) == true,
      "text is the text token: \(String(describing: ink))")
  }

  @Test(arguments: looks)
  func growingTextViewFocusedBoxHasAnAccentBorder(look: SnapshotLook) throws {
    let rep = try #require(
      Snapshots.renderHosted("editor-focused", look: look, width: 332, height: 80) { editor("Typing", focused: true) })
    #expect(rep.rgba(x: 16, y: 16 + 15)?.isClose(to: look.expected(.accent), tolerance: 3) == true)
  }

  @Test(arguments: looks)
  func growingTextViewMultiLineGrows(look: SnapshotLook) throws {
    let short = try #require(
      Snapshots.renderHosted("editor-one-line", look: look, width: 332, height: 220) { editor("one") })
    let tall = try #require(
      Snapshots.renderHosted("editor-multi-line", look: look, width: 332, height: 220) {
        editor("one\ntwo\nthree\nfour")
      })
    func boxBottom(_ rep: NSBitmapImageRep) -> Int {
      // the last row (scanning down the left edge) whose pixel is the box border
      var last = 0
      for y in 16..<rep.pixelsHigh
      where rep.rgba(x: 16, y: y)?.isClose(to: look.expected(.border), tolerance: 3) == true { last = y }
      return last
    }
    let oneLine = boxBottom(short)
    let fourLines = boxBottom(tall)
    let line = Int(TextRole.prose.lineHeightPoints.rounded())
    #expect(oneLine > 16 + line && oneLine < 16 + 2 * line + 16, "box height for one line: \(oneLine - 16)")
    #expect(abs((fourLines - oneLine) - 3 * line) <= 4, "three more lines: \(fourLines - oneLine) vs \(3 * line)")
  }

  @Test(arguments: looks)
  func growingTextViewStopsAtMaxHeightAndScrolls(look: SnapshotLook) throws {
    let lines = (1...14).map { "line \($0)" }.joined(separator: "\n")
    let rep = try #require(
      Snapshots.renderHosted("editor-max-height", look: look, width: 332, height: 260) { editor(lines, maxHeight: 100) }
    )
    // the box is 100 + 12 (padding) + 2 (border) tall: below it there is only the bg
    let bottom = 16 + 100 + 12 + 1
    #expect(
      rep.rgba(x: 16 + 150, y: bottom + 30)?.isClose(to: look.expected(.bg)) == true, "nothing below the max height")
    #expect(
      rep.rgba(x: 16, y: bottom - 20)?.isClose(to: look.expected(.border), tolerance: 3) == true, "box edge still there"
    )
    let ink = inkColor(
      in: rep, rect: CGRect(x: 16 + 12, y: 16 + 6, width: 120, height: 90), background: look.expected(.card))
    #expect(ink?.isClose(to: look.expected(.text), tolerance: 40) == true)
  }

  // MARK: App icon

  @Test(arguments: looks)
  func appIconSnapshot(look: SnapshotLook) throws {
    let rep = try #require(
      Snapshots.render("app-icon", look: look, width: 300, height: 160) {
        HStack(spacing: 16) {
          ForEach(AppIconArtwork.Variant.allCases, id: \.self) { variant in
            Image(nsImage: AppIconArtwork.image(variant, pixels: 128)).resizable().frame(width: 128, height: 128)
          }
        }
      })
    // dark variant first: the tile's bg and the accent bar (bars at 60..98 of 256 = 30..49 of 128)
    #expect(rep.rgba(x: 16 + 64, y: 16 + 20)?.isClose(to: RGBA(hex: AppIconLook.dark.background), tolerance: 3) == true)
    #expect(rep.rgba(x: 16 + 40, y: 16 + 64)?.isClose(to: RGBA(hex: AppIconLook.dark.accent), tolerance: 3) == true)
    let light = 16 + 128 + 16
    #expect(
      rep.rgba(x: light + 64, y: 16 + 20)?.isClose(to: RGBA(hex: AppIconLook.light.background), tolerance: 3) == true)
    #expect(
      rep.rgba(x: 16 + 2, y: 16 + 2)?.isClose(to: look.expected(.bg), tolerance: 2) == true,
      "transparent corner shows the page")
  }

  // MARK: Increase Contrast, where AppKit resolves the tokens itself

  /// All 16 tokens drawn by AppKit under each appearance (light, dark, dark + Increase Contrast): the token sheet.
  @Test(arguments: SnapshotLook.allCases)
  func tokenSheet(look: SnapshotLook) throws {
    let columns = 4
    let swatch = 40
    let tokens = GnomeColor.allCases
    let width = columns * swatch
    let height = (tokens.count / columns) * swatch
    let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    let context = try #require(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let saved = NSGraphicsContext.current
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    context.translateBy(x: 0, y: CGFloat(height))
    context.scaleBy(x: 1, y: -1)
    try #require(look.appearance).performAsCurrentDrawingAppearance {
      for (index, token) in tokens.enumerated() {
        token.nsColor.setFill()
        NSRect(x: (index % columns) * swatch, y: (index / columns) * swatch, width: swatch, height: swatch).fill()
      }
    }
    NSGraphicsContext.current = saved
    let rep = NSBitmapImageRep(cgImage: try #require(context.makeImage()))
    Snapshots.write(rep, name: "token-sheet", look: look)
    for (index, token) in tokens.enumerated() {
      let sample = rep.rgba(x: (index % columns) * swatch + 20, y: (index / columns) * swatch + 20)
      #expect(
        sample?.isClose(to: look.expected(token), tolerance: 1) == true,
        "\(token) in \(look): \(String(describing: sample))")
    }
  }
}
