// Session-scoped link title and favicon resolution, fed every board snapshot.
//
// Titles: each (task, url) is tried ONCE per session, `ok` links never, through a pool of 2. Resolvers: GitHub
// (`gh api`, offline for a repository), the web (URLSession), and the injected Notion, Slack and Google resolvers (a
// missing credential is the persisted code `notion_not_connected` / `slack_not_connected` / `google_not_connected`, so the
// UI shows "取得失敗" with a help text). Results go back through the store as `.setLinkMeta` (rule I3; it does not bump `updatedAt`, so cards never
// reorder). Favicons: google s2 at 64 px, pool of 2, once per `FaviconKey` per session, persisted through
// `store.saveFavicons` in the `favicons.json` format (host keys only) and published on `favicons`.
//
// MARK: Usage
//
//   let enricher = LinkEnricher(store: store, processes: ProcessRunner(), notion: notionConnector, slack: slackConnector,
//                               google: googleConnector)
//   for await event in store.events() { if case .board(let board, _, _) = event { await enricher.consider(board) } }
//   Task { for await map in enricher.favicons { model.setFavicons(map) } }       // favicon key -> PNG bytes, full map each time
//   await enricher.forgetAttempts()          // Settings > リンク情報を再取得 (right after `.resetLinkMeta`)
//   await enricher.retry(.notion)            // right after a successful Notion connect: pending/error links resolve now

public import Foundation
public import JSCompat
public import TaskboardCore
public import TaskboardStore

/// The three store calls the enricher makes. `TaskboardStore` is the production conformance; tests use a fake.
protocol LinkEnrichmentStore: Sendable {
  func setLinkMeta(task: JSString, url: JSString, meta: LinkMeta) async throws
  func favicons() async -> [JSString: JSString]
  func saveFavicons(_ map: [JSString: JSString]) async throws
}

extension TaskboardStore: LinkEnrichmentStore {
  func setLinkMeta(task: JSString, url: JSString, meta: LinkMeta) async throws {
    _ = try await apply(.setLinkMeta(task, url: url, meta))
  }
}

public actor LinkEnricher {
  private struct LinkKey: Hashable {
    let task: TaskID
    let url: HTTPURL
  }

  /// `createPool(limit)`: at most `limit` jobs run at once, the rest wait in arrival order.
  private struct Pool {
    var active = 0
    var waiting: [@Sendable () async -> Void] = []
  }

  private enum PoolKind { case links, favicons }

  static let poolSize = 2

  private let store: any LinkEnrichmentStore
  private let processes: ProcessRunner
  private let notion: any NotionTitleResolver
  private let slack: any SlackTitleResolver
  private let google: any GoogleTitleResolver
  private let preview: PreviewClient

  private var lastBoard: Board?
  /// Links tried this session, by resolver (`retry(_:)` forgets one resolver's links).
  private var attempted: [LinkKey: LinkSource] = [:]
  private var inFlight: Set<LinkKey> = []
  /// Set by `retry(.google)`: the live Google links to resolve once more even when `ok` (an earlier fallback may have
  /// stored a junk title). A link leaves the set when a job for it is enqueued.
  private var healing: Set<LinkKey> = []
  /// Marked links whose job was already running when `retry(.google)` came: that job used the older credential, so its
  /// result is not written (or is followed by) a fresh job when it finishes.
  private var rerun: Set<LinkKey> = []
  private var pools: [PoolKind: Pool] = [.links: Pool(), .favicons: Pool()]

  private var faviconData: [JSString: JSString] = [:]
  private var faviconsLoaded = false
  private var faviconsLoading = false
  private var faviconsTried: Set<JSString> = []
  private var subscribers: [UUID: AsyncStream<[JSString: Data]>.Continuation] = [:]

  public init(
    store: TaskboardStore, processes: ProcessRunner, notion: any NotionTitleResolver, slack: any SlackTitleResolver,
    google: any GoogleTitleResolver
  ) {
    self.init(
      sink: store, processes: processes, notion: notion, slack: slack, google: google, preview: .live)
  }

  init(
    sink: any LinkEnrichmentStore, processes: ProcessRunner, notion: any NotionTitleResolver,
    slack: any SlackTitleResolver, google: any GoogleTitleResolver, preview: PreviewClient
  ) {
    self.store = sink
    self.processes = processes
    self.notion = notion
    self.slack = slack
    self.google = google
    self.preview = preview
  }

  // MARK: Feed

  /// Called with every board snapshot: enqueues the links not yet tried and the favicons not yet fetched. A link that is
  /// no longer on the board forgets its attempt (adding the same url again tries it again).
  public func consider(_ board: Board) {
    lastBoard = board
    var live = Set<LinkKey>()
    for task in board.tasks {
      for link in task.links {
        let key = LinkKey(task: task.id, url: link.url)
        live.insert(key)
        if (link.state == .ok && !healing.contains(key)) || attempted[key] != nil || inFlight.contains(key) { continue }
        attempted[key] = LinkSource(link)
        healing.remove(key)
        enqueueLink(key, link)
      }
    }
    attempted = attempted.filter { live.contains($0.key) }
    healing.formIntersection(live)
    rerun.formIntersection(live)
    if faviconsLoaded {
      enqueueFavicons(board)
    } else {
      loadFavicons()
    }
  }

  /// Settings "リンク情報を再取得": clears the session's attempted set (the store resets the board).
  public func forgetAttempts() { attempted.removeAll() }

  /// After a successful Notion/Slack/Google connect: forgets this session's attempts for links of that source (and only
  /// those), so pending and error links resolve immediately, without a board write. Google also re-resolves every live
  /// link once, `ok` ones included: an earlier fallback may have stored a sign-in or error page's title as if it were the
  /// file's name. A link whose job is running now is re-run when that job ends, and the job's stale result is not written.
  /// A re-resolution never turns an `ok` title into an error: only a success is written over it.
  public func retry(_ source: LinkSource) {
    attempted = attempted.filter { $0.value != source }
    if source == .google, let lastBoard {
      for task in lastBoard.tasks {
        for link in task.links where LinkSource(link) == .google {
          let key = LinkKey(task: task.id, url: link.url)
          healing.insert(key)
          if inFlight.contains(key) { rerun.insert(key) }
        }
      }
    }
    if let lastBoard { consider(lastBoard) }
  }

  // MARK: Pools

  private func enqueue(_ kind: PoolKind, _ job: @escaping @Sendable () async -> Void) {
    pools[kind, default: Pool()].waiting.append(job)
    pump(kind)
  }

  private func pump(_ kind: PoolKind) {
    while let pool = pools[kind], pool.active < Self.poolSize, !pool.waiting.isEmpty {
      let job = pools[kind]?.waiting.removeFirst()
      pools[kind]?.active += 1
      guard let job else { break }
      Task {
        await job()
        self.finished(kind)
      }
    }
  }

  private func finished(_ kind: PoolKind) {
    pools[kind]?.active -= 1
    pump(kind)
  }

  // MARK: Titles

  /// `keepsTitle`: the link already shows a good title, which an error result must not replace.
  private func enqueueLink(_ key: LinkKey, _ link: Link, keepsTitle: Bool? = nil) {
    inFlight.insert(key)
    let id = key.task.raw
    let keeps = keepsTitle ?? (link.state == .ok)
    enqueue(.links) { [self] in
      let meta = await self.resolve(link)
      await self.recorded(key, task: id, link: link, meta: meta, keepsTitle: keeps)
    }
  }

  private func currentLink(_ key: LinkKey) -> Link? {
    lastBoard?.tasks.first { $0.id == key.task }?.links[url: key.url]
  }

  /// `resolveLink`: the resolver of the link's source; a failure is `{title: nil, state: error(code)}`.
  private nonisolated func resolve(_ link: Link) async -> LinkMeta {
    let href = link.url.href
    do {
      let title: JSString
      switch LinkSource(link) {
      case .github:
        let preview = preview
        title = try await GitHubTitles.title(href: href, processes: processes) { (url) async throws(LinkResolveError) in
          try await WebTitles.title(href: url, client: preview)
        }
      case .notion: title = try await notion.title(for: link.url)
      case .slack: title = try await slack.title(for: link.url)
      case .google: title = try await google.title(for: link.url)
      case .web: title = try await WebTitles.title(href: href, client: preview)
      }
      return LinkMeta(title: title, state: .ok)
    } catch {
      let code = (error as? LinkResolveError)?.code ?? .failed
      return LinkMeta(title: nil, state: .error(code: JSString(code.rawValue)))
    }
  }

  /// Writes the result unless it is stale (a re-run was requested while the job ran) or would replace a good title with an
  /// error. The key stays in flight until the write is done, so a `retry` arriving meanwhile queues a re-run, which starts
  /// here, after this job's write: a stale result can never land after a newer one.
  private func recorded(_ key: LinkKey, task: JSString, link: Link, meta: LinkMeta, keepsTitle: Bool) async {
    var isError = false
    if case .error = meta.state { isError = true }
    var shownOK = keepsTitle
    if !rerun.contains(key), !(keepsTitle && isError) {
      // The task or link may have been removed while resolving: the write is then refused, which is fine.
      try? await store.setLinkMeta(task: task, url: link.url.href, meta: meta)
      shownOK = !isError
    }
    inFlight.remove(key)
    guard rerun.remove(key) != nil, let current = currentLink(key) else { return }
    attempted[key] = LinkSource(current)
    healing.remove(key)
    enqueueLink(key, current, keepsTitle: shownOK || current.state == .ok)
  }

  // MARK: Favicons

  private func loadFavicons() {
    guard !faviconsLoading else { return }
    faviconsLoading = true
    Task {
      let saved = await self.store.favicons()
      self.faviconsLoaded(saved)
    }
  }

  private func faviconsLoaded(_ saved: [JSString: JSString]) {
    faviconData.merge(saved) { current, _ in current }
    faviconsLoaded = true
    faviconsLoading = false
    publish()
    if let lastBoard { enqueueFavicons(lastBoard) }
  }

  /// `enqueueFavicons`: per link `FaviconKey.of(url)` (the lowercased hostname, or an app's key on a shared host), a table
  /// key or a host matching `^[a-z0-9.-]+$`, not cached and not tried this session.
  private func enqueueFavicons(_ board: Board) {
    for task in board.tasks {
      for link in task.links {
        let key = FaviconKey.of(link.url)
        guard FaviconKey.page(for: key) != nil || Self.isFetchableHost(key), faviconData[key] == nil,
          faviconsTried.insert(key).inserted
        else { continue }
        enqueue(.favicons) { [self] in
          guard let png = await WebTitles.favicon(key: key, client: self.preview) else { return }
          await self.faviconFetched(key, png)
        }
      }
    }
  }

  static func isFetchableHost(_ host: JSString) -> Bool {
    !host.isEmpty
      && host.units.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2E || $0 == 0x2D }
  }

  /// A host key is written to `favicons.json`, which the store reads back host-shaped keys only. An app's key
  /// (`docs.google.com/document`) stays in memory: it is fetched again once per session.
  private func faviconFetched(_ key: JSString, _ png: Data) async {
    faviconData[key] = WebTitles.dataURL(png)
    if Self.isFetchableHost(key) {
      try? await store.saveFavicons(faviconData.filter { Self.isFetchableHost($0.key) })
    }
    publish()
  }

  private func decodedFavicons() -> [JSString: Data] {
    faviconData.compactMapValues { WebTitles.png(fromDataURL: $0) }
  }

  private func publish() {
    let map = decodedFavicons()
    for continuation in subscribers.values { continuation.yield(map) }
  }

  /// favicon key -> PNG bytes: the whole map on subscription (once the saved cache is loaded) and again whenever a favicon
  /// arrives. Any number of subscribers.
  public nonisolated var favicons: AsyncStream<[JSString: Data]> {
    AsyncStream { continuation in
      let id = UUID()
      Task { await self.subscribe(id, continuation) }
      continuation.onTermination = { _ in Task { await self.unsubscribe(id) } }
    }
  }

  private func subscribe(_ id: UUID, _ continuation: AsyncStream<[JSString: Data]>.Continuation) {
    subscribers[id] = continuation
    if faviconsLoaded {
      continuation.yield(decodedFavicons())
    } else {
      loadFavicons()
    }
  }

  private func unsubscribe(_ id: UUID) { subscribers[id] = nil }
}
