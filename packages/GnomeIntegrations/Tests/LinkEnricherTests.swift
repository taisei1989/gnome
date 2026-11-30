import Foundation
import JSCompat
import Synchronization
import TaskboardCore
import TaskboardStore
import Testing

@testable import GnomeIntegrations

/// A Notion / Slack / Google resolver the test scripts: counts calls, measures concurrency, answers from a closure.
final class ScriptedResolver: NotionTitleResolver, SlackTitleResolver, GoogleTitleResolver {
  private struct State {
    var calls: [JSString] = []
    var active = 0
    var maxActive = 0
  }
  private let state = Mutex(State())
  private let answer: Mutex<@Sendable (JSString) async throws -> JSString>
  let delay: Duration

  init(delay: Duration = .zero, _ answer: @escaping @Sendable (JSString) async throws -> JSString) {
    self.answer = Mutex(answer)
    self.delay = delay
  }

  var calls: [JSString] { state.withLock { $0.calls } }
  var maxConcurrency: Int { state.withLock { $0.maxActive } }
  func setAnswer(_ next: @escaping @Sendable (JSString) async throws -> JSString) { answer.withLock { $0 = next } }

  func title(for url: HTTPURL) async throws -> JSString {
    state.withLock { state in
      state.calls.append(url.href)
      state.active += 1
      state.maxActive = max(state.maxActive, state.active)
    }
    defer { state.withLock { $0.active -= 1 } }
    if delay > .zero { try? await Task.sleep(for: delay) }
    let current = answer.withLock { $0 }
    return try await current(url.href)
  }
}

/// A real `TaskboardStore` on a temp directory, an enricher over it, and fakes for everything it talks to.
struct EnricherRig {
  let temp: TempDirectory
  let store: TaskboardStore
  let notion: ScriptedResolver
  let slack: ScriptedResolver
  let google: ScriptedResolver
  let web = FakeServer()
  let enricher: LinkEnricher

  init(
    notion: ScriptedResolver = ScriptedResolver { _ in throw LinkResolveError(code: .notionNotConnected) },
    slack: ScriptedResolver = ScriptedResolver { _ in throw LinkResolveError(code: .slackNotConnected) },
    google: ScriptedResolver = ScriptedResolver { _ in throw LinkResolveError(code: .googleNotConnected) },
    ghBody: String = #"echo "Fix the thing""#
  ) throws {
    temp = try TempDirectory()
    store = TaskboardStore(location: StoreLocation(boardFile: temp.file("board.json")))
    self.notion = notion
    self.slack = slack
    self.google = google
    try temp.script(".local/bin/gh", ghBody)
    let processes = ProcessRunner(
      environment: ["HOME": temp.path, "PATH": "/usr/bin:/bin"], searchPrefix: [temp.file(".local/bin")])
    web.setHandler { _ in .text("<title>Web page</title>") }
    enricher = LinkEnricher(
      sink: store, processes: processes, notion: notion, slack: slack, google: google,
      preview: .fixture(FakeServer.session(for: [web])))
  }

  var webURL: String { "\(web.origin)/page" }

  func add(_ title: String = "T", links: [String]) async throws -> Board {
    try await store.apply(.addTask(NewTask(title: JSString(title), links: links.map { JSString($0) }))).board
  }

  func board() async throws -> Board { try await store.readBoard() }

  /// Polls the store until `condition` holds (or 10 s pass).
  func eventually(_ condition: (Board) -> Bool) async throws -> Board {
    let deadline = ContinuousClock.now + .seconds(10)
    while ContinuousClock.now < deadline {
      let board = try await self.board()
      if condition(board) { return board }
      try await Task.sleep(for: .milliseconds(25))
    }
    return try await board()
  }

  func link(_ board: Board, _ url: String, task: Int = 0) -> Link? {
    guard task < board.tasks.count, let key = HTTPURL(normalizing: JSString(url)) else { return nil }
    return board.tasks[task].links[url: key]
  }

  func remove() { temp.remove() }
}

private func settled(_ board: Board) -> Bool {
  board.tasks.allSatisfy { $0.links.allSatisfy { $0.state != .pending } }
}

// Serialized: every enricher also fetches favicons from the fixed host www.google.com, which the favicon tests fake.
@Suite("LinkEnricher", .serialized, .tags(.timing))
struct LinkEnricherTests {
  private static let github = "https://github.com/acme/repo"
  private static let issue = "https://github.com/acme/repo/issues/7"
  private static let notionPage = "https://www.notion.so/Roadmap-1"
  private static let slackMessage = "https://acme.slack.com/archives/C0123456789/p1700000000123456"
  private static let googleDoc = "https://docs.google.com/document/d/1AbCdEfGhIjKlMnOp/edit"
  private static let googleForm = "https://docs.google.com/forms/d/e/1FAIpQLSdPublishedFormId/viewform"

  @Test func everyKindResolvesAndIsWrittenBackWithoutBumpingUpdatedAt() async throws {
    let rig = try EnricherRig(
      notion: ScriptedResolver { _ in "Roadmap Q4" },
      slack: ScriptedResolver { _ in throw LinkResolveError(code: .needsReauth) })
    defer { rig.remove() }
    let before = try await rig.add(links: [
      rig.webURL, Self.github, Self.issue, Self.notionPage, Self.slackMessage, "https://github.com/acme/repo/tree/main",
    ])
    let updatedAt = try #require(before.tasks.first).updatedAt
    await rig.enricher.consider(before)
    let after = try await rig.eventually(settled)

    #expect(rig.link(after, rig.webURL)?.title == "Web page" && rig.link(after, rig.webURL)?.state == .ok)
    #expect(rig.link(after, Self.github)?.title == "acme/repo" && rig.link(after, Self.github)?.state == .ok)
    #expect(rig.link(after, Self.issue)?.title == "#7 Fix the thing")
    #expect(rig.link(after, Self.notionPage)?.title == "Roadmap Q4")
    let slack = try #require(rig.link(after, Self.slackMessage))
    #expect(slack.title == nil && slack.state == .error(code: "needs_reauth"))
    // a github page that is not a repo/issue/pull falls back to the web resolver (here: the fake web is another host,
    // so the page is unreachable and the code is fetch_failed)
    #expect(rig.link(after, "https://github.com/acme/repo/tree/main")?.state == .error(code: "fetch_failed"))
    // updatedAt untouched: cards never reorder because a title arrived
    #expect(after.tasks[0].updatedAt == updatedAt)
  }

  @Test func eachLinkIsTriedOncePerSession_okIsNeverRetried() async throws {
    let rig = try EnricherRig()
    defer { rig.remove() }
    let board = try await rig.add(links: [Self.notionPage, Self.slackMessage, rig.webURL])
    await rig.enricher.consider(board)
    let settledBoard = try await rig.eventually(settled)
    #expect(rig.notion.calls.count == 1 && rig.slack.calls.count == 1 && rig.web.requests.count == 1)
    // snapshots keep coming: nothing is tried again (the two error links stay errors this session, the ok one stays ok)
    for _ in 0..<3 { await rig.enricher.consider(settledBoard) }
    await rig.enricher.consider(board)  // even a stale snapshot that still says "pending"
    try await Task.sleep(for: .milliseconds(200))
    #expect(rig.notion.calls.count == 1 && rig.slack.calls.count == 1 && rig.web.requests.count == 1)
    #expect(rig.link(settledBoard, Self.notionPage)?.state == .error(code: "notion_not_connected"))
    #expect(rig.link(settledBoard, Self.slackMessage)?.state == .error(code: "slack_not_connected"))
  }

  @Test func theTitlePoolRunsTwoAtATime() async throws {
    let slow = ScriptedResolver(delay: .milliseconds(150)) { _ in "Slow" }
    let rig = try EnricherRig(notion: slow)
    defer { rig.remove() }
    let links = (1...6).map { "https://www.notion.so/Page-\($0)" }
    let board = try await rig.add(links: links)
    await rig.enricher.consider(board)
    let done = try await rig.eventually(settled)
    #expect(slow.calls.count == 6)
    #expect(slow.maxConcurrency == 2, "pool of 2, saw \(slow.maxConcurrency)")
    #expect(done.tasks[0].links.allSatisfy { $0.state == .ok })
  }

  @Test func refetchAfterAResetResolvesEverythingAgain() async throws {
    let rig = try EnricherRig(notion: ScriptedResolver { _ in "Notion" })
    defer { rig.remove() }
    let board = try await rig.add(links: [Self.notionPage])
    await rig.enricher.consider(board)
    _ = try await rig.eventually(settled)
    #expect(rig.notion.calls.count == 1)
    // Settings > リンク情報を再取得: the store resets the board, the enricher forgets its attempts
    let reset = try await rig.store.apply(.resetLinkMeta).board
    #expect(reset.tasks[0].links.allSatisfy { $0.state == .pending && $0.title == nil })
    await rig.enricher.forgetAttempts()
    await rig.enricher.consider(reset)
    let again = try await rig.eventually(settled)
    #expect(rig.notion.calls.count == 2 && rig.link(again, Self.notionPage)?.title == "Notion")
  }

  @Test func retryForgetsOnlyTheKindThatConnected() async throws {
    let rig = try EnricherRig()
    defer { rig.remove() }
    let board = try await rig.add(links: [Self.notionPage, Self.slackMessage])
    await rig.enricher.consider(board)
    let failed = try await rig.eventually(settled)
    #expect(rig.link(failed, Self.notionPage)?.state == .error(code: "notion_not_connected"))
    // the user connects Notion
    rig.notion.setAnswer { _ in "Now connected" }
    await rig.enricher.retry(.notion)
    let resolved = try await rig.eventually { rig.link($0, Self.notionPage)?.state == .ok }
    #expect(rig.link(resolved, Self.notionPage)?.title == "Now connected")
    #expect(rig.notion.calls.count == 2)
    // Slack was not retried, and nothing else was written for it
    #expect(
      rig.slack.calls.count == 1 && rig.link(resolved, Self.slackMessage)?.state == .error(code: "slack_not_connected"))
  }

  @Test func aDriveLinkGoesToTheGoogleResolverAndOtherGoogleHostPagesToTheWebOne() async throws {
    let rig = try EnricherRig(google: ScriptedResolver { _ in "Quarterly plan" })
    defer { rig.remove() }
    let board = try await rig.add(links: [Self.googleDoc, Self.googleForm])
    await rig.enricher.consider(board)
    let after = try await rig.eventually(settled)
    #expect(rig.link(after, Self.googleDoc)?.title == "Quarterly plan")
    #expect(rig.google.calls.map(\.string) == [Self.googleDoc])
    // a published form is not a Drive file: it is a plain web link (the fake web is another host, so it is unreachable)
    #expect(rig.link(after, Self.googleForm)?.state == .error(code: "fetch_failed"))
  }

  @Test func retryGoogleReResolvesOnlyGoogleLinks() async throws {
    let rig = try EnricherRig()
    defer { rig.remove() }
    let board = try await rig.add(links: [Self.googleDoc, Self.notionPage])
    await rig.enricher.consider(board)
    let failed = try await rig.eventually(settled)
    #expect(rig.link(failed, Self.googleDoc)?.state == .error(code: "google_not_connected"))
    rig.google.setAnswer { _ in "Connected title" }
    await rig.enricher.retry(.google)
    let resolved = try await rig.eventually { rig.link($0, Self.googleDoc)?.state == .ok }
    #expect(rig.link(resolved, Self.googleDoc)?.title == "Connected title")
    #expect(rig.google.calls.count == 2 && rig.notion.calls.count == 1)
  }

  @Test func retryGoogleHealsLinksStoredAsOkWithAJunkTitle() async throws {
    let rig = try EnricherRig(google: ScriptedResolver { _ in "Google Drive: Sign-in" })
    defer { rig.remove() }
    let board = try await rig.add(links: [Self.googleDoc, Self.notionPage])
    await rig.enricher.consider(board)
    let junk = try await rig.eventually(settled)
    #expect(
      rig.link(junk, Self.googleDoc)?.state == .ok && rig.link(junk, Self.googleDoc)?.title == "Google Drive: Sign-in")
    await rig.enricher.consider(junk)  // an ok link is not touched by a plain snapshot
    #expect(rig.google.calls.count == 1)
    rig.google.setAnswer { _ in "Quarterly plan" }
    await rig.enricher.retry(.google)
    let healed = try await rig.eventually { rig.link($0, Self.googleDoc)?.title == "Quarterly plan" }
    #expect(rig.link(healed, Self.googleDoc)?.state == .ok)
    #expect(rig.google.calls.count == 2)
    // once: the healed snapshot does not resolve it a third time, and Notion was not retried
    await rig.enricher.consider(healed)
    try await Task.sleep(for: .milliseconds(100))
    #expect(rig.google.calls.count == 2 && rig.notion.calls.count == 1)
  }

  @Test func retryGoogleWhileTheLinkIsInFlightRunsItAgainAndDropsTheStaleResult() async throws {
    let gate = Gate()
    let rig = try EnricherRig(
      google: ScriptedResolver { _ in
        await withCheckedContinuation { continuation in gate.whenOpen { continuation.resume() } }
        return "Older credential's title"
      })
    defer { rig.remove() }
    let board = try await rig.add(links: [Self.googleDoc])
    await rig.enricher.consider(board)
    while rig.google.calls.isEmpty { try await Task.sleep(for: .milliseconds(10)) }  // the job is running, held
    rig.google.setAnswer { _ in "Newer credential's title" }
    await rig.enricher.retry(.google)  // the link is in flight right now
    gate.open()
    let healed = try await rig.eventually { rig.link($0, Self.googleDoc)?.title == "Newer credential's title" }
    #expect(rig.link(healed, Self.googleDoc)?.title == "Newer credential's title")
    try await Task.sleep(for: .milliseconds(100))
    let final = try await rig.board()
    #expect(rig.link(final, Self.googleDoc)?.title == "Newer credential's title")
    #expect(rig.google.calls.count == 2)
  }

  @Test func retryGoogleNeverReplacesAnOkTitleWithAnError() async throws {
    let rig = try EnricherRig(google: ScriptedResolver { _ in "Quarterly plan" })
    defer { rig.remove() }
    let board = try await rig.add(links: [Self.googleDoc])
    await rig.enricher.consider(board)
    let ok = try await rig.eventually(settled)
    #expect(rig.link(ok, Self.googleDoc)?.title == "Quarterly plan")
    await rig.enricher.consider(ok)  // the enricher is fed every snapshot, so it knows the link is ok
    rig.google.setAnswer { _ in throw LinkResolveError(code: .fetchFailed) }
    await rig.enricher.retry(.google)
    while rig.google.calls.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
    try await Task.sleep(for: .milliseconds(150))
    let after = try await rig.board()
    #expect(rig.link(after, Self.googleDoc)?.title == "Quarterly plan" && rig.link(after, Self.googleDoc)?.state == .ok)
  }

  @Test func retryNotionLeavesOkLinksAlone() async throws {
    let rig = try EnricherRig(notion: ScriptedResolver { _ in "Roadmap" })
    defer { rig.remove() }
    let board = try await rig.add(links: [Self.notionPage])
    await rig.enricher.consider(board)
    await rig.enricher.consider(try await rig.eventually(settled))  // the enricher is fed every snapshot
    await rig.enricher.retry(.notion)
    try await Task.sleep(for: .milliseconds(100))
    #expect(rig.notion.calls.count == 1)
  }

  @Test func removingALinkAndAddingItAgainTriesItAgain() async throws {
    let rig = try EnricherRig(notion: ScriptedResolver { _ in "Notion" })
    defer { rig.remove() }
    var board = try await rig.add(links: [Self.notionPage])
    await rig.enricher.consider(board)
    _ = try await rig.eventually(settled)
    // remove the link (the board no longer has it), then add it back: it is a new link, pending again
    let id = board.tasks[0].id.raw
    board = try await rig.store.apply(.updateTask(id, TaskPatch(removeLinks: [JSString(Self.notionPage)]))).board
    await rig.enricher.consider(board)
    board = try await rig.store.apply(.updateTask(id, TaskPatch(addLinks: [JSString(Self.notionPage)]))).board
    #expect(rig.link(board, Self.notionPage)?.state == .pending)
    await rig.enricher.consider(board)
    _ = try await rig.eventually(settled)
    #expect(rig.notion.calls.count == 2)
  }

  @Test func aLinkRemovedWhileResolvingIsHarmless() async throws {
    let slow = ScriptedResolver(delay: .milliseconds(300)) { _ in "Late" }
    let rig = try EnricherRig(notion: slow)
    defer { rig.remove() }
    let board = try await rig.add(links: [Self.notionPage])
    await rig.enricher.consider(board)
    _ = try await rig.store.apply(.deleteTask(board.tasks[0].id.raw))  // the whole task goes away mid-flight
    try await Task.sleep(for: .milliseconds(700))
    #expect(try await rig.board().tasks.isEmpty)
  }

  @Test func theStoreHoldsNoSecretsOrWireTextFromTheConnectors() async throws {
    let rig = try EnricherRig(notion: ScriptedResolver { _ in throw NSError(domain: "boom", code: 1) })
    defer { rig.remove() }
    let board = try await rig.add(links: [Self.notionPage])
    await rig.enricher.consider(board)
    let after = try await rig.eventually(settled)
    // an unknown failure is the persisted code `failed` (`^[a-z_]{2,40}$`), never the error's text
    #expect(rig.link(after, Self.notionPage)?.state == .error(code: "failed"))
  }
}

extension LinkEnricherTests {
  private static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + Array(repeating: 7, count: 40))

  @Test func faviconsComeFromGoogleAsPNGOnly() async throws {
    let google = FakeServer(host: "www.google.com") { request in
      request.query["domain"] == "github.com" ? .bytes(Self.png) : .text("<html>404</html>", status: 404)
    }
    let session = FakeServer.session(for: [google])
    #expect(await WebTitles.favicon(key: "github.com", client: .fixture(session)) == Self.png)
    #expect(await WebTitles.favicon(key: "other.example", client: .fixture(session)) == nil)
    #expect(google.requests.compactMap { $0.query["domain"] } == ["github.com"])
    #expect(await WebTitles.favicon(key: "slack.com", client: .fixture(session)) == nil)  // reject non-PNG replies
    let request = try #require(google.requests.first)
    #expect(request.path == "/s2/favicons" && request.query["sz"] == "64")
  }

  /// A PNG body that differs per `tag`, so a test can tell which request an icon came from.
  private static func png(tag: UInt8) -> Data { Data(Array(png.prefix(8)) + Array(repeating: tag, count: 40)) }

  @Test func anAppKeyAsksTheIconServiceAboutItsOwnPageAndNothingElse() async throws {
    let google = FakeServer(host: "www.google.com") { request in
      switch request.query["domain_url"] {
      case "https://docs.google.com/document/": .bytes(Self.png(tag: 1))
      case "https://docs.google.com/spreadsheets/": .bytes(Self.png(tag: 2))
      case "https://docs.google.com/presentation/": .bytes(Self.png(tag: 3))
      case "https://drive.google.com/": .bytes(Self.png(tag: 4))
      default: .text("<html>404</html>", status: 404)
      }
    }
    let client = PreviewClient.fixture(FakeServer.session(for: [google]))
    #expect(await WebTitles.favicon(key: "docs.google.com/document", client: client) == Self.png(tag: 1))
    #expect(await WebTitles.favicon(key: "docs.google.com/spreadsheets", client: client) == Self.png(tag: 2))
    #expect(await WebTitles.favicon(key: "docs.google.com/presentation", client: client) == Self.png(tag: 3))
    #expect(await WebTitles.favicon(key: "drive.google.com/", client: client) == Self.png(tag: 4))
    // a Google host that is not in the table is not a fixed service: nothing is asked
    #expect(await WebTitles.favicon(key: "docs.google.com", client: client) == nil)
    #expect(await WebTitles.favicon(key: "docs.google.com/forms", client: client) == nil)
    #expect(google.requests.count == 4)
    #expect(
      google.requests.allSatisfy { $0.path == "/s2/favicons" && $0.query["sz"] == "64" && $0.query["domain"] == nil })
  }

  @Test func eachGoogleDocumentKindDrawsItsOwnIconAndOnlyHostKeysArePersisted() async throws {
    let rig = try EnricherRig()
    defer { rig.remove() }
    let google = FakeServer(host: "www.google.com") { request in
      switch request.query["domain_url"] {
      case "https://docs.google.com/document/": .bytes(Self.png(tag: 1))
      case "https://docs.google.com/spreadsheets/": .bytes(Self.png(tag: 2))
      case "https://docs.google.com/presentation/": .bytes(Self.png(tag: 3))
      case .some: .text("<html>404</html>", status: 404)
      case nil: request.query["domain"] == "github.com" ? .bytes(Self.png(tag: 9)) : .text("404", status: 404)
      }
    }
    // the cache an older taskboard left behind: every docs.google.com link shared one host key and its "G"
    try await rig.store.saveFavicons(["docs.google.com": WebTitles.dataURL(Self.png(tag: 7))])
    let ids = ["1AbCdEfGhIjKlMnOp", "1QrStUvWxYzAbCdEf", "1GhIjKlMnOpQrStUv"]
    let board = try await rig.add(links: [
      "https://docs.google.com/document/u/0/d/\(ids[0])/edit",
      "https://docs.google.com/spreadsheets/d/\(ids[1])/edit#gid=0",
      "https://docs.google.com/presentation/d/\(ids[2])/edit",
      "https://docs.google.com/forms/d/e/1FAIpQLSdPublishedFormId/viewform",
      "https://github.com/acme/repo",
    ])
    let seen = Mutex<[JSString: Data]>([:])
    let collector = Task { for await map in rig.enricher.favicons { seen.withLock { $0 = map } } }
    defer { collector.cancel() }
    await rig.enricher.consider(board)
    let deadline = ContinuousClock.now + .seconds(10)
    while ContinuousClock.now < deadline, seen.withLock({ $0.count }) < 5 {
      try await Task.sleep(for: .milliseconds(25))
    }
    let latest = seen.withLock { $0 }
    #expect(
      latest == [
        "docs.google.com/document": Self.png(tag: 1), "docs.google.com/spreadsheets": Self.png(tag: 2),
        "docs.google.com/presentation": Self.png(tag: 3), "github.com": Self.png(tag: 9),
        "docs.google.com": Self.png(tag: 7),
      ], "\(latest.keys.sorted())")
    // favicons.json keeps host keys only, and the older cache entry is untouched: the form link still has its host key
    let saved = await rig.store.favicons()
    #expect(Set(saved.keys) == ["docs.google.com", "github.com"], "\(saved.keys.sorted())")
    #expect(saved["docs.google.com"] == WebTitles.dataURL(Self.png(tag: 7)))
    // the icon service saw the three app pages and github.com, never a document id
    try await Task.sleep(for: .milliseconds(300))
    let asked = google.requests.map { $0.query["domain_url"] ?? $0.query["domain"] ?? "?" }.sorted()
    #expect(
      asked == [
        "github.com", "https://docs.google.com/document/", "https://docs.google.com/presentation/",
        "https://docs.google.com/spreadsheets/",
      ], "\(asked)")
    #expect(google.requests.allSatisfy { request in ids.allSatisfy { !request.url.absoluteString.contains($0) } })
    await rig.enricher.consider(board)
    try await Task.sleep(for: .milliseconds(200))
    #expect(google.requests.count == 4, "an app key is fetched once per session")
  }

  @Test func faviconsAreFetchedOncePerHostPersistedAndPublished() async throws {
    let rig = try EnricherRig(notion: ScriptedResolver { _ in "N" })
    defer { rig.remove() }
    let google = FakeServer(host: "www.google.com") { _ in .bytes(Self.png) }
    let board = try await rig.add(links: [
      "https://www.notion.so/a", "https://www.notion.so/b", "https://acme.slack.com/archives/C1/p1700000000123456",
      "https://broken.example/x", "http://[::1]/ipv6",
    ])
    var stream = rig.enricher.favicons.makeAsyncIterator()
    await rig.enricher.consider(board)
    // the first published map is the (empty) saved cache, then it grows as favicons arrive
    var latest: [JSString: Data] = [:]
    let deadline = ContinuousClock.now + .seconds(10)
    while ContinuousClock.now < deadline, latest.count < 2, let map = await stream.next() { latest = map }
    #expect(Set(latest.keys) == ["www.notion.so", "acme.slack.com"])
    #expect(latest.values.allSatisfy { $0 == Self.png })
    // persisted in the favicons.json format: host -> data URL, the broken host NOT stored
    let saved = await rig.store.favicons()
    #expect(Set(saved.keys) == ["www.notion.so", "acme.slack.com"])
    #expect(saved["acme.slack.com"] == WebTitles.dataURL(Self.png))
    // Only service domains reach Google, even when the board includes a tenant subdomain and a private host.
    try await Task.sleep(for: .milliseconds(300))
    let domains = google.requests.compactMap { $0.query["domain"] }.sorted()
    #expect(domains == ["notion.so", "slack.com"], "\(domains)")
    await rig.enricher.consider(board)
    await rig.enricher.consider(board)
    try await Task.sleep(for: .milliseconds(200))
    #expect(google.requests.count == 2)
  }

  @Test func aSavedCacheIsLoadedAndNotFetchedAgain() async throws {
    let rig = try EnricherRig(notion: ScriptedResolver { _ in "N" })
    defer { rig.remove() }
    let google = FakeServer(host: "www.google.com") { _ in .bytes(Self.png) }
    try await rig.store.saveFavicons(["www.notion.so": WebTitles.dataURL(Self.png), "stale.invalid": "not a data url"])
    let board = try await rig.add(links: ["https://www.notion.so/a"])
    var stream = rig.enricher.favicons.makeAsyncIterator()
    await rig.enricher.consider(board)
    let first = await stream.next()
    #expect(first == ["www.notion.so": Self.png])  // the invalid entry was dropped on load
    try await Task.sleep(for: .milliseconds(300))
    #expect(google.requests.isEmpty)
  }

  @Test func everySubscriberSeesTheMap() async throws {
    let rig = try EnricherRig(notion: ScriptedResolver { _ in "N" })
    defer { rig.remove() }
    _ = FakeServer(host: "www.google.com") { _ in .bytes(Self.png) }
    let board = try await rig.add(links: ["https://www.notion.so/a"])
    var one = rig.enricher.favicons.makeAsyncIterator()
    var two = rig.enricher.favicons.makeAsyncIterator()
    await rig.enricher.consider(board)
    var seenOne: [JSString: Data] = [:]
    var seenTwo: [JSString: Data] = [:]
    let deadline = ContinuousClock.now + .seconds(10)
    while ContinuousClock.now < deadline, seenOne.isEmpty || seenTwo.isEmpty {
      if seenOne.isEmpty, let map = await one.next() { seenOne = map }
      if seenTwo.isEmpty, let map = await two.next() { seenTwo = map }
    }
    #expect(seenOne == ["www.notion.so": Self.png] && seenTwo == seenOne)
  }
}
