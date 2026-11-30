// Link previews: the Drive thumbnail under a Google link of the open issue. The model decides what loads; a view only reads
// `linkPreviews[row.url]`.
//
// Rules: only the selected issue's Google links (`LinkSource.google`) load, each tried once per session (a failure is not
// retried until the cache is cleared), and only while Google is connected. A load belongs to the issue that was open when it
// started: it stops when that issue is closed or another opened. The cache is cleared when the Google connection changes
// (another account must not see the last one's files), when the user disconnects (at once, not when the revocation answers)
// and by リンク情報を再取得, and it holds at most `maxLinkPreviews` images: the oldest goes first, and its link may load again
// when it comes back into view. All async work goes through `Gnome.spawn` (M8).
//
// MARK: Usage
//
//   gnome.open(id)                          // loads the previews of that issue's Google links
//   if let image = gnome.linkPreviews[row.url] { LinkPreview(data: image) }

internal import Foundation
internal import GnomeIntegrations
internal import JSCompat
internal import TaskboardCore

extension Gnome {
  static let maxLinkPreviews = 50

  /// Starts loading the previews of the selected issue's Google links that were not tried yet. Called when an issue is
  /// opened, on every snapshot (its links may have changed) and after the cache was cleared; a no-op for a fixture.
  func refreshLinkPreviews() {
    guard let services, let selection, let task = index.task(selection) else { return }
    let wanted = task.links.filter { LinkSource($0) == .google && !previewsAttempted.contains($0.url.href.string) }
      .map(\.url)
    guard !wanted.isEmpty else { return }
    let epoch = previewEpoch
    spawn { await self.loadLinkPreviews(wanted, for: selection, epoch: epoch, services: services) }
  }

  /// Not connected (or needing a reconnect) loads nothing and marks nothing as tried, so connecting later loads them. The
  /// load belongs to the issue that was open when it started: once another is open, or none, it stops before claiming the
  /// next link (the links it left are tried when their issue is opened again). The epoch is the one current when the load was
  /// queued: a load queued before a clear (a disconnect) never runs under the epoch the clear started.
  private func loadLinkPreviews(_ urls: [HTTPURL], for opened: IssueID, epoch: Int, services: AppServices) async {
    guard epoch == previewEpoch, case .connected = await services.google.status(), epoch == previewEpoch else { return }
    for url in urls {
      guard selection == opened, index.task(opened) != nil else { return }
      let key = url.href.string
      guard previewsAttempted.insert(key).inserted else { continue }
      let image = await services.thumbnails.thumbnail(for: url)
      // Cleared while the request was out: stop before claiming the next link in the new tried set.
      guard epoch == previewEpoch else { return }
      guard let image else { continue }
      remember(image, for: key)
    }
  }

  func remember(_ image: Data, for key: String) {
    if linkPreviews[key] == nil { previewOrder.append(key) }
    linkPreviews[key] = image
    while previewOrder.count > Self.maxLinkPreviews {
      let oldest = previewOrder.removeFirst()
      linkPreviews[oldest] = nil
      previewsAttempted.remove(oldest)
    }
  }

  func clearLinkPreviews() {
    previewEpoch += 1
    linkPreviews = [:]
    previewOrder = []
    previewsAttempted = []
  }

  /// The Google connection changed, or the links are being fetched again: start over for the open issue.
  func reloadLinkPreviews() {
    clearLinkPreviews()
    refreshLinkPreviews()
  }
}
