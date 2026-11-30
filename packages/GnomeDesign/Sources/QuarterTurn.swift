// QuarterTurn: a label turned a quarter turn clockwise (reading top to bottom) that lays out as the turned shape.
// `rotationEffect` alone keeps the unturned frame, so a long status name would spill out of the narrow strip it sits in
// and overlap the glyph and count above it. NEW (Gnome only, no reference rule): the collapsed column strip.
//
// MARK: Usage
//
//   QuarterTurn { Text(verbatim: name).textRole(.bodyMedium) }      // as wide as one line is tall, as tall as the name is long

public import SwiftUI

public struct QuarterTurn<Content: View>: View {
  let content: Content

  public init(@ViewBuilder content: () -> Content) { self.content = content() }

  public var body: some View {
    QuarterTurnLayout { content.fixedSize().rotationEffect(.degrees(90)) }
  }
}

/// Reports its one subview's size with width and height swapped and centres it, so the rotated drawing fills that box.
struct QuarterTurnLayout: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let subview = subviews.first else { return .zero }
    let size = subview.sizeThatFits(.unspecified)
    return CGSize(width: size.height, height: size.width)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews.first?.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: .unspecified)
  }
}
