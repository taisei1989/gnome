// The preview image under a link row (NEW, Gnome only: the Drive thumbnail of a Google link; the reference has no previews).
// Content layer: the image fits inside the row's width and `Metric.linkPreviewMaxHeight`, is never drawn larger than its own
// size, is clipped to `Radius.linkPreview` and carries the content box's 1 pt `--border` (a white document thumbnail needs
// it on the dark `--card`). It is decorative: the row's title already labels the link for VoiceOver. An undecodable image
// draws nothing.
//
// MARK: Usage
//
//   if let png = gnome.linkPreviews[row.url] { LinkPreview(data: png) }

import AppKit
public import Foundation
public import SwiftUI

public struct LinkPreview: View {
  let data: Data

  public init(data: Data) { self.data = data }

  public var body: some View {
    if let image = LinkPreviewCache.image(for: data) {
      FittedImage(
        aspect: image.size.width / image.size.height,
        limit: CGSize(width: image.size.width, height: min(Metric.linkPreviewMaxHeight, image.size.height))
      ) {
        Image(nsImage: image).resizable().interpolation(.high)
      }
      .clipShape(.rect(cornerRadius: Radius.linkPreview))
      .overlay {
        RoundedRectangle(cornerRadius: Radius.linkPreview).strokeBorder(GnomeColor.border.color, lineWidth: 1)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityHidden(true)
    }
  }
}

/// Sizes its one subview to the largest rectangle of `aspect` (width / height) inside the proposal and `limit`, so the border
/// hugs the picture. (A `.frame(max...)` would be as large as it may be, not as large as the picture.)
private struct FittedImage: Layout {
  let aspect: CGFloat
  let limit: CGSize

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = min(proposal.width ?? limit.width, limit.width)
    let height = min(proposal.height ?? limit.height, limit.height)
    let fitted = min(width, height * aspect)
    return CGSize(width: fitted, height: fitted / aspect)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
  }
}

/// Decoded previews by byte count and content hash: re-rendering a row never decodes the same bytes twice.
enum LinkPreviewCache {
  /// The most decoded images kept. It mirrors `Gnome.maxLinkPreviews` (the model keeps that many images' bytes; GnomeDesign
  /// cannot see GnomeModel), so a decoded copy never outlives the bytes it came from by much: the cache is bounded too.
  static let imageLimit = 50

  static let images: NSCache<NSString, NSImage> = {
    let cache = NSCache<NSString, NSImage>()
    cache.countLimit = imageLimit
    return cache
  }()

  static func image(for data: Data) -> NSImage? {
    guard !data.isEmpty else { return nil }
    let key = "\(data.count)#\(data.hashValue)" as NSString
    if let cached = images.object(forKey: key) { return cached }
    guard let image = NSImage(data: data), image.isValid, image.size.width > 0, image.size.height > 0 else {
      return nil
    }
    images.setObject(image, forKey: key)
    return image
  }
}
