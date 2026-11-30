// Link previews: which links load (the selected issue's Google links, once each, only while connected), what clears the cache
// and how it is bounded. The images come from a fake `GoogleThumbnailResolver`; nothing here reaches the network.

import Foundation
import JSCompat
import Synchronization
import TaskboardCore
import TaskboardStore
import Testing

@testable import GnomeIntegrations
@testable import GnomeModel

/// Answers every Google link with its own href as the image bytes, and remembers what it was asked for.
final class FakeThumbnails: GoogleThumbnailResolver {
  private let asked = Mutex<[String]>([])

  var requested: [String] { asked.withLock { $0 } }

  func thumbnail(for url: HTTPURL) async -> Data? {
    asked.withLock { $0.append(url.href.string) }
    return Data(url.href.string.utf8)
  }
}

/// Holds every request until the test answers it, so an answer can arrive after the cache was cleared.
final class HeldThumbnails: GoogleThumbnailResolver {
  private let held = Mutex<[CheckedContinuation<Data?, Never>]>([])

  var waiting: Int { held.withLock { $0.count } }

  func thumbnail(for url: HTTPURL) async -> Data? {
    await withCheckedContinuation { continuation in held.withLock { $0.append(continuation) } }
  }

  func answer(_ index: Int, with data: Data?) {
    let continuation = held.withLock { $0[index] }
    continuation.resume(returning: data)
  }
}

@MainActor
@Suite("Link previews")
struct LinkPreviewTests {
  static let doc = "https://docs.google.com/document/d/1AbCdEfGhIjKlMnOpQrStUv/edit"
  static let sheet = "https://docs.google.com/spreadsheets/d/1ZyXwVuTsRqPoNmLkJiHgFe/edit"
  static let page = "https://example.com/page"

  static let driveRead = "https://www.googleapis.com/auth/drive.readonly"

  /// What the Keychain holds for a connected account (no `expiresAt`: the token is current). `scopes: nil` is an item written
  /// before the granted scopes were recorded.
  static func credential(needsReauth: Bool = false, scopes: [String]? = [driveRead]) -> Data {
    let granted = scopes.map { #","grantedScopes":[\#($0.map { "\"\($0)\"" }.joined(separator: ","))]"# } ?? ""
    return Data(
      """
      {"clientID":"c","clientSecret":"s","tokens":{"accessToken":"a","refreshToken":"r"},\
      "redirectURI":"http://127.0.0.1:1/","account":"me@example.com","needsReauth":\(needsReauth)\(granted)}
      """.utf8)
  }

  private func harness(
    connected: Bool = true, needsReauth: Bool = false, scopes: [String]? = [driveRead],
    thumbnails: FakeThumbnails = FakeThumbnails()
  ) throws -> (harness: Harness, thumbnails: FakeThumbnails) {
    let secrets = InMemorySecretStore()
    if connected || needsReauth {
      try secrets.write(Self.credential(needsReauth: needsReauth, scopes: scopes), for: .googleCredential)
    }
    return (try Harness(secrets: secrets, thumbnails: thumbnails), thumbnails)
  }

  private func hrefs(_ gnome: Gnome) -> [String] { gnome.inspector?.links.map(\.url) ?? [] }

  @Test func onlyTheOpenIssuesGoogleLinksLoadAndEachOnce() async throws {
    let (harness, fake) = try harness()
    defer { harness.finish() }
    let first = try await harness.seed("A", links: [Self.doc, Self.page])
    let second = try await harness.seed("B", links: [Self.sheet])
    try await harness.sync()
    let gnome = harness.gnome
    #expect(gnome.linkPreviews.isEmpty)
    #expect(await settles { fake.requested.isEmpty }, "nothing is open: nothing loads")

    gnome.open(IssueID(text: first))
    let doc = try #require(hrefs(gnome).first { $0.contains("document") })
    #expect(await eventually { gnome.linkPreviews[doc] == Data(doc.utf8) })
    #expect(gnome.linkPreviews.count == 1, "the web link has no preview")
    #expect(fake.requested == [doc])

    try await harness.sync()  // another snapshot, and the same issue opened again
    gnome.open(IssueID(text: first))
    #expect(await settles { fake.requested.count == 1 })

    gnome.open(IssueID(text: second))
    let sheet = try #require(hrefs(gnome).first)
    #expect(await eventually { gnome.linkPreviews[sheet] == Data(sheet.utf8) })
    #expect(fake.requested == [doc, sheet])
    #expect(gnome.linkPreviews.count == 2)
  }

  @Test func aLinkAddedToTheOpenIssueLoadsWhenItsSnapshotArrives() async throws {
    let (harness, fake) = try harness()
    defer { harness.finish() }
    let id = try await harness.seed("A", links: [Self.page])
    try await harness.sync()
    harness.gnome.open(IssueID(text: id))
    #expect(await settles { fake.requested.isEmpty })
    _ = try await harness.store.apply(.updateTask(JSString(id), TaskPatch(addLinks: [JSString(Self.doc)])))
    try await harness.sync()
    let doc = try #require(hrefs(harness.gnome).first { $0.contains("document") })
    #expect(await eventually { harness.gnome.linkPreviews[doc] != nil })
  }

  @Test func nothingLoadsWhileGoogleIsNotConnectedOrNeedsAReconnect() async throws {
    // not connected; a rejected refresh; a token stored before the scopes were recorded; a token granted metadata access only
    let states: [(connected: Bool, needsReauth: Bool, scopes: [String]?)] = [
      (false, false, [Self.driveRead]), (false, true, [Self.driveRead]), (true, false, nil),
      (true, false, ["https://www.googleapis.com/auth/drive.metadata.readonly"]),
    ]
    for state in states {
      let (harness, fake) = try harness(
        connected: state.connected, needsReauth: state.needsReauth, scopes: state.scopes)
      defer { harness.finish() }
      let id = try await harness.seed("A", links: [Self.doc])
      try await harness.sync()
      harness.gnome.open(IssueID(text: id))
      try await Task.sleep(for: .milliseconds(150))
      #expect(await settles { fake.requested.isEmpty && harness.gnome.linkPreviews.isEmpty })
      #expect(harness.gnome.previewsAttempted.isEmpty, "not tried, so connecting later loads it")
    }
  }

  @Test func disconnectingClearsTheCacheAndLoadsNothingMore() async throws {
    let (harness, fake) = try harness()
    defer { harness.finish() }
    let id = try await harness.seed("A", links: [Self.doc])
    try await harness.sync()
    let gnome = harness.gnome
    gnome.open(IssueID(text: id))
    #expect(await eventually { !gnome.linkPreviews.isEmpty })
    gnome.integrations.disconnect(.google)
    #expect(await eventually { gnome.linkPreviews.isEmpty })
    #expect(gnome.previewsAttempted.isEmpty)
    #expect(await settles { fake.requested.count == 1 && gnome.linkPreviews.isEmpty })
  }

  @Test func aConnectionChangeStartsOverForTheOpenIssue() async throws {
    let (harness, fake) = try harness()
    defer { harness.finish() }
    let id = try await harness.seed("A", links: [Self.doc])
    try await harness.sync()
    let gnome = harness.gnome
    gnome.open(IssueID(text: id))
    #expect(await eventually { !gnome.linkPreviews.isEmpty })
    gnome.integrations.googleChanged?()  // what a successful connect calls
    #expect(await eventually { fake.requested.count == 2 })
    #expect(await eventually { !gnome.linkPreviews.isEmpty })
  }

  @Test func refetchingLinkInfoLoadsThePreviewsAgain() async throws {
    let (harness, fake) = try harness()
    defer { harness.finish() }
    let id = try await harness.seed("A", links: [Self.doc])
    try await harness.sync()
    let gnome = harness.gnome
    gnome.open(IssueID(text: id))
    #expect(await eventually { fake.requested.count == 1 && !gnome.linkPreviews.isEmpty })
    gnome.refetchLinkTitles()
    #expect(await eventually { fake.requested.count == 2 })
  }

  @Test func aResultThatArrivesAfterAClearIsDropped() async throws {
    let held = HeldThumbnails()
    let secrets = InMemorySecretStore()
    try secrets.write(Self.credential(), for: .googleCredential)
    let harness = try Harness(secrets: secrets, thumbnails: held)
    defer { harness.finish() }
    let id = try await harness.seed("A", links: [Self.doc])
    try await harness.sync()
    let gnome = harness.gnome
    gnome.open(IssueID(text: id))
    #expect(await eventually { held.waiting == 1 })
    gnome.integrations.googleChanged?()  // the account changed while the first image was on its way
    #expect(await eventually { held.waiting == 2 })
    let doc = try #require(hrefs(gnome).first)
    held.answer(1, with: Data("new account".utf8))
    #expect(await eventually { gnome.linkPreviews[doc] == Data("new account".utf8) })
    held.answer(0, with: Data("old account".utf8))  // late: dropped, never written over the new one
    #expect(await settles { gnome.linkPreviews[doc] == Data("new account".utf8) && gnome.linkPreviews.count == 1 })
  }

  @Test func aLoadWithoutAnImageThatOutlivesAClearDoesNotClaimTheNextLink() async throws {
    let held = HeldThumbnails()
    let secrets = InMemorySecretStore()
    try secrets.write(Self.credential(), for: .googleCredential)
    let harness = try Harness(secrets: secrets, thumbnails: held)
    defer { harness.finish() }
    let id = try await harness.seed("A", links: [Self.doc, Self.sheet])
    try await harness.sync()
    let gnome = harness.gnome
    gnome.open(IssueID(text: id))
    #expect(await eventually { held.waiting == 1 })
    gnome.integrations.googleChanged?()
    #expect(await eventually { held.waiting == 2 })
    let sheet = try #require(hrefs(gnome).first { $0.contains("spreadsheets") })
    held.answer(0, with: nil)
    held.answer(1, with: Data("doc".utf8))
    #expect(await eventually { held.waiting == 3 })
    held.answer(2, with: Data("sheet".utf8))
    #expect(await eventually { gnome.linkPreviews[sheet] == Data("sheet".utf8) }, "the new load fetched the sheet")
  }

  @Test func disconnectingDropsThePreviewsAtOnceNotWhenGooglesRevocationAnswers() async throws {
    let hold = HeldNetwork.Hold()
    let secrets = InMemorySecretStore()
    try secrets.write(Self.credential(), for: .googleCredential)
    let fake = FakeThumbnails()
    var endpoints = GoogleConnector.Endpoints()
    endpoints.revocation = "https://\(hold.host)/revoke"
    let google = GoogleConnector(
      secrets: secrets, session: hold.session(), endpoints: endpoints,
      webTitle: { _ async throws(LinkResolveError) in throw LinkResolveError(code: .noTitle) })
    let harness = try Harness(secrets: secrets, thumbnails: fake, google: google)
    defer { harness.finish() }
    let id = try await harness.seed("A", links: [Self.doc])
    try await harness.sync()
    let gnome = harness.gnome
    gnome.open(IssueID(text: id))
    #expect(await eventually { !gnome.linkPreviews.isEmpty })

    gnome.integrations.disconnect(.google)
    #expect(await eventually { hold.arrived == 1 }, "the revocation is on the wire and unanswered")
    #expect(
      gnome.linkPreviews.isEmpty && gnome.previewsAttempted.isEmpty, "the previews went when the user disconnected")
    #expect(await settles { fake.requested.count == 1 }, "and nothing was loaded again meanwhile")

    hold.release()
    #expect(await eventually { gnome.integrations.google.action == .enterClient })
    #expect(gnome.linkPreviews.isEmpty)
    #expect(await settles { fake.requested.count == 1 && gnome.linkPreviews.isEmpty })
  }

  @Test func closingTheIssueStopsALoadWithoutClaimingTheRemainingLinks() async throws {
    let held = HeldThumbnails()
    let secrets = InMemorySecretStore()
    try secrets.write(Self.credential(), for: .googleCredential)
    let harness = try Harness(secrets: secrets, thumbnails: held)
    defer { harness.finish() }
    let id = try await harness.seed("A", links: [Self.doc, Self.sheet])
    try await harness.sync()
    let gnome = harness.gnome
    gnome.open(IssueID(text: id))
    #expect(await eventually { held.waiting == 1 })
    let sheet = try #require(hrefs(gnome).first { $0.contains("spreadsheets") })
    gnome.closeInspector()
    held.answer(0, with: Data("doc".utf8))
    #expect(await settles { held.waiting == 1 }, "the second link is never requested for a closed issue")
    #expect(!gnome.previewsAttempted.contains(sheet), "and it is not marked as tried")

    gnome.open(IssueID(text: id))  // reopening loads it
    #expect(await eventually { held.waiting == 2 })
    held.answer(1, with: Data("sheet".utf8))
    #expect(await eventually { gnome.linkPreviews[sheet] == Data("sheet".utf8) })
    #expect(held.waiting == 2, "the first link was not asked for again")
  }

  @Test func switchingToAnotherIssueStopsTheLoadOfTheFirst() async throws {
    let held = HeldThumbnails()
    let secrets = InMemorySecretStore()
    try secrets.write(Self.credential(), for: .googleCredential)
    let harness = try Harness(secrets: secrets, thumbnails: held)
    defer { harness.finish() }
    let first = try await harness.seed("A", links: [Self.doc, Self.sheet])
    let second = try await harness.seed("B", links: [Self.page])
    try await harness.sync()
    let gnome = harness.gnome
    gnome.open(IssueID(text: first))
    #expect(await eventually { held.waiting == 1 })
    gnome.open(IssueID(text: second))
    held.answer(0, with: nil)
    #expect(await settles { held.waiting == 1 }, "B has no Google link, and A's second link is left alone")
    #expect(gnome.previewsAttempted.count == 1)
  }

  @Test func theCacheKeepsTheNewestImagesAndForgetsThatTheOldestWereTried() {
    let gnome = makeGnome(nil)
    let limit = Gnome.maxLinkPreviews
    #expect(limit == 50)
    for number in 0..<(limit + 3) {
      gnome.previewsAttempted.insert("k\(number)")
      gnome.remember(Data([UInt8(number)]), for: "k\(number)")
    }
    #expect(gnome.linkPreviews.count == limit && gnome.previewOrder.count == limit)
    #expect(gnome.linkPreviews["k0"] == nil && gnome.linkPreviews["k2"] == nil && gnome.linkPreviews["k3"] != nil)
    #expect(!gnome.previewsAttempted.contains("k0") && gnome.previewsAttempted.contains("k3"))
    gnome.remember(Data([9]), for: "k3")  // replacing an entry does not make it newer or count twice
    #expect(gnome.linkPreviews.count == limit && gnome.linkPreviews["k3"] == Data([9]))
  }

  @Test func aFixtureShowsItsPreviewAndLoadsNothing() {
    let gnome = Gnome.preview(.withLinkPreview)
    #expect(gnome.linkPreviews.keys.sorted() == [PreviewBoard.previewLinkURL])
    let image = gnome.linkPreviews[PreviewBoard.previewLinkURL]
    #expect(image?.starts(with: [0x89, 0x50, 0x4E, 0x47]) == true, "a PNG")
    gnome.open(issue(4))
    #expect(gnome.inspector?.links.map(\.url) == [PreviewBoard.previewLinkURL])
    #expect(gnome.linkPreviews.count == 1)
    #expect(Gnome.preview().linkPreviews.isEmpty, "the plain seed has none: its snapshots keep their layout")
  }
}
