import Foundation
import JSCompat
import TaskboardCore
import Testing

@testable import GnomeIntegrations

// Link previews: `GoogleConnector.thumbnail(for:)` against the fake Drive API (`FakeGoogle`) and its `*.googleusercontent.com`
// image host. The Bearer must go only to that host; the answer must be a small 2xx image; the account that asked must still
// be the connected one when it arrives.

extension GoogleFlowTests {
  private func drive(_ rig: Rig) -> [FakeRequest] {
    rig.google.server.requests.filter { $0.path.hasPrefix("/drive/v3/files/") }
  }

  @Test func aThumbnailIsFetchedWithTheBearerAtTheRequestedSize() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    rig.google.serveThumbnail()
    let image = await rig.connector.thumbnail(for: FakeGoogle.docURL)
    #expect(image == rig.google.snapshot.image)
    let metadata = try #require(drive(rig).last)
    #expect(metadata.path == "/drive/v3/files/\(FakeGoogle.fileID)")
    #expect(metadata.query["fields"] == "thumbnailLink" && metadata.query["supportsAllDrives"] == "true")
    #expect(metadata.header("authorization") == "Bearer at-2")
    let fetched = try #require(rig.google.images.requests.first)
    #expect(rig.google.images.requests.count == 1)
    #expect(fetched.path == "/drive-storage/thumb-1=s640", "the =s220 suffix of the link became =s640")
    #expect(fetched.header("authorization") == "Bearer at-2")
    #expect(rig.web.calls == 0, "no public fallback for a preview")
  }

  @Test func theResourceKeyTravelsWithTheThumbnailQueryToo() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    rig.google.serveThumbnail()
    let link = try #require(
      HTTPURL(
        normalizing: JSString("https://docs.google.com/document/d/\(FakeGoogle.fileID)/edit?resourcekey=0-AbCd")))
    _ = await rig.connector.thumbnail(for: link)
    let metadata = try #require(drive(rig).last)
    #expect(metadata.header("X-Goog-Drive-Resource-Keys") == "\(FakeGoogle.fileID)/0-AbCd")
  }

  @Test func aLinkThatIsNotOnGoogleusercontentGetsNoRequestAndNoBearer() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    let elsewhere = FakeServer()
    for link in [
      "https://\(elsewhere.host)/thumb=s220",
      "https://\(rig.google.images.host).\(elsewhere.host)/thumb=s220",
      "https://user@\(elsewhere.host)/thumb=s220",
    ] {
      rig.google.update { $0.thumbnailLinks[FakeGoogle.fileID] = link }
      #expect(await rig.connector.thumbnail(for: FakeGoogle.docURL) == nil, "\(link)")
    }
    #expect(elsewhere.requests.isEmpty)
    #expect(rig.google.images.requests.isEmpty)
  }

  @Test(arguments: [
    (
      "https://lh3.googleusercontent.com/drive-storage/abc=s220",
      "https://lh3.googleusercontent.com/drive-storage/abc=s640"
    ),
    ("https://googleusercontent.com/x=s1", "https://googleusercontent.com/x=s640"),
    ("https://lh3.googleusercontent.com/x=w220-h330", "https://lh3.googleusercontent.com/x=w220-h330"),
    ("https://LH3.GoogleUserContent.com/x=s220", "https://LH3.GoogleUserContent.com/x=s640"),
    ("https://lh3.googleusercontent.com:443/x=s220", "https://lh3.googleusercontent.com:443/x=s640"),
  ])
  func theBearerHostRuleAcceptsOnlyGoogleusercontent(link: String, resized: String) {
    #expect(GoogleConnector.thumbnailURL(link, size: 640)?.absoluteString == resized)
  }

  @Test(arguments: [
    "http://lh3.googleusercontent.com/x=s220",
    "https://lh3.googleusercontent.com.evil.example/x=s220",
    "https://evilgoogleusercontent.com/x=s220",
    "https://googleusercontent.com.evil.example/x=s220",
    "https://lh3.googleusercontent.com@evil.example/x=s220",
    "https://evil.example\\@lh3.googleusercontent.com/x=s220",
    "https://evil.example#.googleusercontent.com/x=s220",
    "https://evil.example/.googleusercontent.com/x=s220",
    "https://lh3.googleusercontent.com:8443/x=s220",
    "https://lh3.googleusercontent.com./x=s220",
    "https://lh3%2egoogleusercontent.com/x=s220",
    "https://drive.google.com/thumbnail?id=abc",
    "data:image/png;base64,AAAA",
    "//lh3.googleusercontent.com/x=s220",
    "",
  ])
  func aHostThatIsNotGoogleusercontentIsRefused(link: String) {
    #expect(GoogleConnector.thumbnailURL(link, size: 640) == nil, "\(link)")
  }

  @Test func aFileWithoutAThumbnailLinkIsNil() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    #expect(await rig.connector.thumbnail(for: FakeGoogle.docURL) == nil)
    #expect(rig.google.images.requests.isEmpty)
  }

  @Test func withoutAConnectionOrAfterNeedsReauthThereIsNoRequestAtAll() async throws {
    let rig = Rig()
    rig.google.serveThumbnail()
    #expect(await rig.connector.thumbnail(for: FakeGoogle.docURL) == nil)
    #expect(rig.google.server.requests.isEmpty && rig.google.images.requests.isEmpty)

    _ = try await rig.connect()
    rig.google.update {
      $0.expired.insert($0.accessToken)
      $0.rejectRefresh = true
    }
    // the rejected refresh marks the credential needs_reauth
    _ = try? await rig.connector.title(for: FakeGoogle.docURL)
    #expect(await rig.connector.status() == .needsReauth)
    let before = rig.google.server.requests.count
    #expect(await rig.connector.thumbnail(for: FakeGoogle.docURL) == nil)
    #expect(rig.google.server.requests.count == before && rig.google.images.requests.isEmpty)
  }

  @Test func aUrlThatIsNotADriveFileIsNil() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    let page = try #require(HTTPURL(normalizing: JSString("https://example.com/page")))
    #expect(await rig.connector.thumbnail(for: page) == nil)
    #expect(drive(rig).isEmpty)
  }

  @Test func aTitleAndAThumbnailShareOneRefreshAfterA401() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    rig.google.serveThumbnail()
    rig.google.update { $0.expired.insert($0.accessToken) }
    let connector = rig.connector
    async let title = connector.title(for: FakeGoogle.docURL)
    async let image = connector.thumbnail(for: FakeGoogle.docURL)
    #expect(try await title == "Quarterly plan")
    #expect(await image == rig.google.snapshot.image)
    let refreshes = rig.google.server.requests(path: "/token").dropFirst().map(\.form)
    #expect(refreshes.count == 1, "one single-flight refresh for both verbs")
    #expect(refreshes[0]["grant_type"] == "refresh_token")
    #expect(try rig.decodedCredential().tokens.accessToken == "at-3")
    #expect(rig.google.images.requests.last?.header("authorization") == "Bearer at-3")
  }

  @Test func anImage401IsNoPreviewAndNeverTouchesTheCredential() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    rig.google.serveThumbnail()
    // the Drive API accepts at-2, the image host refuses it (twice, if asked)
    rig.google.update { $0.imageScript = [401, 401] }
    #expect(await rig.connector.thumbnail(for: FakeGoogle.docURL) == nil)
    #expect(await rig.connector.status() == .connected(account: "me@example.com"))
    #expect(try rig.decodedCredential().needsReauth == false)
    #expect(
      rig.google.server.requests(path: "/token").count == 1, "connect only: an image host's 401 refreshes nothing")
    #expect(rig.google.images.requests.count == 1, "asked once, with the current token, never again")
  }

  @Test func aRejectedRefreshMakesTheThumbnailNilAndNeedsReauth() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    rig.google.serveThumbnail()
    rig.google.update {
      $0.expired.insert($0.accessToken)
      $0.rejectRefresh = true
    }
    #expect(await rig.connector.thumbnail(for: FakeGoogle.docURL) == nil)
    #expect(await rig.connector.status() == .needsReauth)
  }

  @Test func aThumbnailRequestedBeforeADisconnectIsNotReturned() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    rig.google.serveThumbnail()
    let gate = Gate()
    rig.google.update { $0.thumbnailGate = gate }
    let connector = rig.connector
    let pending = Task { await connector.thumbnail(for: FakeGoogle.docURL) }
    try await waitFor { !drive(rig).isEmpty }
    #expect(await connector.disconnect() == .notConnected)
    gate.open()
    #expect(await pending.value == nil)
    #expect(rig.google.images.requests.isEmpty, "the old account's link is never fetched")
  }

  @Test func anImageThatArrivesAfterADisconnectIsNotReturned() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    rig.google.serveThumbnail()
    let gate = Gate()
    rig.google.update { $0.imageGate = gate }
    let connector = rig.connector
    let pending = Task { await connector.thumbnail(for: FakeGoogle.docURL) }
    try await waitFor { !rig.google.images.requests.isEmpty }
    #expect(await connector.disconnect() == .notConnected)
    gate.open()
    #expect(await pending.value == nil)
  }

  @Test func aLinkFetchedForOneAccountIsNotSatisfiedByTheNextAccountsImage() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    rig.google.serveThumbnail()
    let gate = Gate()
    rig.google.update { $0.imageGate = gate }
    let connector = rig.connector
    let pending = Task { await connector.thumbnail(for: FakeGoogle.docURL) }
    try await waitFor { !rig.google.images.requests.isEmpty }
    try await reconnectAsAnotherAccount(rig)  // another account is connected when A's image arrives
    rig.google.update { $0.imageGate = nil }
    gate.open()
    #expect(await pending.value == nil, "the link came from account A's metadata call: it is not B's preview")
    #expect(rig.google.images.requests.count == 1, "A's link was never asked for again, so never with B's token")
    #expect(rig.google.images.requests.allSatisfy { $0.header("authorization") == "Bearer at-2" })
    #expect(await connector.status() == .connected(account: "b@example.com"), "B's credential is untouched")
    #expect(try rig.decodedCredential().needsReauth == false)
  }

  @Test func anOldAccountsImageThatTheImageHostWouldRefuseForTheNewTokenDoesNotMarkTheNewAccount() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    rig.google.serveThumbnail()
    let gate = Gate()
    rig.google.update { $0.imageGate = gate }
    let connector = rig.connector
    let pending = Task { await connector.thumbnail(for: FakeGoogle.docURL) }
    try await waitFor { !rig.google.images.requests.isEmpty }
    try await reconnectAsAnotherAccount(rig)
    rig.google.update {
      $0.imageGate = nil
      $0.imageScript = [401, 401]  // were the old link asked for again, the image host would refuse B's token twice
    }
    gate.open()
    #expect(await pending.value == nil)
    #expect(await connector.status() == .connected(account: "b@example.com"))
    #expect(rig.google.server.requests(path: "/token").count == 2, "two connects, no refresh")
  }

  @Test(arguments: ["text/html", "application/json", "image/svg+xml", ""])
  func anAnswerThatIsNotARasterImageIsNil(contentType: String) async throws {
    let rig = Rig()
    _ = try await rig.connect()
    rig.google.serveThumbnail()
    rig.google.update { $0.imageType = contentType }
    #expect(await rig.connector.thumbnail(for: FakeGoogle.docURL) == nil)
  }

  @Test(arguments: ["image/png", "image/jpeg", "IMAGE/PNG; charset=binary", "image/webp"])
  func aRasterImageContentTypeIsAccepted(contentType: String) async throws {
    let rig = Rig()
    _ = try await rig.connect()
    rig.google.serveThumbnail()
    rig.google.update { $0.imageType = contentType }
    #expect(await rig.connector.thumbnail(for: FakeGoogle.docURL) == rig.google.snapshot.image)
  }

  @Test(arguments: [404, 403, 500])
  func aNon2xxImageAnswerIsNil(status: Int) async throws {
    let rig = Rig()
    _ = try await rig.connect()
    rig.google.serveThumbnail()
    rig.google.update { $0.imageStatus = status }
    #expect(await rig.connector.thumbnail(for: FakeGoogle.docURL) == nil)
  }

  @Test func anImageOverTheCapIsNilAndTheCapItselfIsAccepted() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    rig.google.serveThumbnail()
    rig.google.update { $0.image = Data(count: GoogleConnector.maxThumbnailBytes + 1) }
    #expect(await rig.connector.thumbnail(for: FakeGoogle.docURL) == nil)
    rig.google.update { $0.image = Data(count: GoogleConnector.maxThumbnailBytes) }
    #expect(await rig.connector.thumbnail(for: FakeGoogle.docURL)?.count == GoogleConnector.maxThumbnailBytes)
  }

  @Test(.tags(.timing)) func aRedirectFromTheImageHostIsNotFollowed() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    rig.google.serveThumbnail()
    let elsewhere = FakeServer()
    rig.google.update { $0.imageRedirect = "https://\(elsewhere.host)/stolen" }
    // The fake protocol never answers a refused redirect again (a real connection delivers the 3xx), so the head of the
    // reply never arrives: a short budget ends the wait.
    var endpoints = rig.google.endpoints
    endpoints.requestTimeout = 2
    let connector = GoogleConnector(
      secrets: rig.secrets, session: FakeServer.session(), endpoints: endpoints, webTitle: rig.web.resolve)
    #expect(await connector.thumbnail(for: FakeGoogle.docURL) == nil)
    #expect(rig.google.images.requests.count == 1)
    #expect(elsewhere.requests.isEmpty, "the Bearer never leaves googleusercontent.com")
  }

  @Test func aBodyThatEndsShortOfItsAnnouncedLengthIsNotAnImage() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    rig.google.serveThumbnail()
    let image = rig.google.snapshot.image
    rig.google.update { $0.imageHeaders = ["content-length": String(image.count + 100)] }
    #expect(await rig.connector.thumbnail(for: FakeGoogle.docURL) == nil, "a truncated transfer is no partial image")
    rig.google.update { $0.imageHeaders = ["content-length": String(image.count)] }
    #expect(await rig.connector.thumbnail(for: FakeGoogle.docURL) == image)
  }

  @Test(.tags(.timing)) func anImageThatIsStillComingWhenTheTimeIsUpIsNil() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    rig.google.serveThumbnail()
    rig.google.update { $0.imageTrailingDelay = 30 }  // every byte arrives, the end of the response never does
    var endpoints = rig.google.endpoints
    endpoints.requestTimeout = 1
    let connector = GoogleConnector(
      secrets: rig.secrets, session: FakeServer.session(), endpoints: endpoints, webTitle: rig.web.resolve)
    let started = ContinuousClock.now
    #expect(await connector.thumbnail(for: FakeGoogle.docURL) == nil)
    #expect(ContinuousClock.now - started < .seconds(10), "the budget ends the wait")
  }

  @Test func aMissingOrForbiddenFileIsNilWithoutAnImageRequest() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    rig.google.serveThumbnail()
    rig.google.update { $0.missing.insert(FakeGoogle.fileID) }
    #expect(await rig.connector.thumbnail(for: FakeGoogle.docURL) == nil)
    rig.google.update {
      $0.missing = []
      $0.forbidden = true
    }
    #expect(await rig.connector.thumbnail(for: FakeGoogle.docURL) == nil)
    #expect(rig.google.images.requests.isEmpty)
  }

  // MARK: Credentials stored by earlier versions

  @Test func aCredentialStoredByAnEarlierVersionKeepsRefreshingWithItsOwnClient() async throws {
    let rig = Rig()
    let snapshot = rig.google.snapshot
    // The shape every earlier version wrote: the user's own client id and secret next to the tokens, and no record of the
    // granted scopes. `expiresAt` 0 is 2001-01-01, long gone, so the first request refreshes.
    let stored = """
      {"clientID":"\(snapshot.clientID)","clientSecret":"\(snapshot.clientSecret)",\
      "tokens":{"accessToken":"at-old","refreshToken":"\(snapshot.refreshToken)","expiresAt":0},\
      "redirectURI":"http://127.0.0.1:1/","account":"me@example.com","needsReauth":false}
      """
    try rig.secrets.write(Data(stored.utf8), for: .googleCredential)
    #expect(await rig.connector.status() == .needsReauth, "no recorded scope: a reconnect is offered")
    #expect(await rig.connector.thumbnail(for: FakeGoogle.docURL) == nil, "no thumbnail before drive.readonly is known")
    #expect(try await rig.connector.title(for: FakeGoogle.docURL) == "Quarterly plan")
    let refresh = try #require(rig.google.server.requests(path: "/token").first).form
    #expect(refresh["grant_type"] == "refresh_token" && refresh["client_id"] == snapshot.clientID)
    #expect(refresh["client_secret"] == snapshot.clientSecret)
    #expect(try rig.decodedCredential().clientSecret == snapshot.clientSecret)
    #expect(
      await rig.connector.status() == .connected(account: "me@example.com"),
      "the refresh answer names drive.readonly, so the scope is learned")
  }

  @Test func aCredentialWithoutRecordedScopesNeedsAReconnectButStillTitlesFiles() async throws {
    let rig = Rig()
    let snapshot = rig.google.snapshot
    // `at-1` is the token the fake Drive API accepts; no `expiresAt`, so it is used as it is.
    let stored = """
      {"clientID":"\(snapshot.clientID)","clientSecret":"\(snapshot.clientSecret)",\
      "tokens":{"accessToken":"at-1","refreshToken":"\(snapshot.refreshToken)"},\
      "redirectURI":"http://127.0.0.1:1/","account":"me@example.com","needsReauth":false}
      """
    try rig.secrets.write(Data(stored.utf8), for: .googleCredential)
    #expect(await rig.connector.status() == .needsReauth)
    #expect(try await rig.connector.title(for: FakeGoogle.docURL) == "Quarterly plan", "Drive, with the stored token")
    #expect(rig.web.calls == 0 && rig.google.server.requests(path: "/token").isEmpty)
    let drive = try #require(rig.google.server.requests.last { $0.path.hasPrefix("/drive/v3/files/") })
    #expect(drive.header("authorization") == "Bearer at-1")
    #expect(try rig.decodedCredential().needsReauth == false, "the flag is the rejected-refresh flag: not set here")
    // the stored client is reused by the one-click reconnect, and the answer records what was granted
    #expect(
      try await rig.connector.connect(clientID: nil, clientSecret: nil, authorize: rig.browser)
        == .connected(account: "me@example.com"))
    #expect(try rig.decodedCredential().grantedScopes == [GoogleConnector.scope])
  }

  @Test func aCredentialWithoutDriveReadAsksNoThumbnail() async throws {
    let rig = Rig()
    let snapshot = rig.google.snapshot
    let stored = """
      {"clientID":"\(snapshot.clientID)","clientSecret":"\(snapshot.clientSecret)",\
      "tokens":{"accessToken":"at-1","refreshToken":"\(snapshot.refreshToken)"},\
      "redirectURI":"http://127.0.0.1:1/","account":"me@example.com","needsReauth":false,\
      "grantedScopes":["https://www.googleapis.com/auth/drive.metadata.readonly"]}
      """
    try rig.secrets.write(Data(stored.utf8), for: .googleCredential)
    #expect(await rig.connector.thumbnail(for: FakeGoogle.docURL) == nil)
    #expect(
      rig.google.server.requests.isEmpty, "a token that cannot read content gets no thumbnailLink: nothing is asked")
  }

  @Test func anExchangeThatGrantsDriveReadIsConnectedAndRecordsTheScopes() async throws {
    let rig = Rig()
    rig.google.update { $0.exchangeScope = "openid \(GoogleConnector.scope)" }  // space-delimited, in any order
    #expect(try await rig.connect() == .connected(account: "me@example.com"))
    #expect(try rig.decodedCredential().grantedScopes == ["openid", GoogleConnector.scope])
    #expect(await rig.connector.status() == .connected(account: "me@example.com"))
  }

  @Test func anExchangeThatGrantsOnlyMetadataAccessNeedsAReconnect() async throws {
    let rig = Rig()
    rig.google.update { $0.exchangeScope = "https://www.googleapis.com/auth/drive.metadata.readonly" }
    #expect(try await rig.connect() == .needsReauth)
    #expect(await rig.connector.status() == .needsReauth)
    #expect(try rig.decodedCredential().needsReauth == false)
    #expect(try await rig.connector.title(for: FakeGoogle.docURL) == "Quarterly plan", "titles keep working")
  }

  @Test func anExchangeWithoutAScopeGrantedWhatWasAsked() async throws {
    let rig = Rig()
    rig.google.update { $0.exchangeScope = nil }  // RFC 6749 section 5.1: an omitted scope is the requested one
    #expect(try await rig.connect() == .connected(account: "me@example.com"))
    #expect(try rig.decodedCredential().grantedScopes == [GoogleConnector.scope])
  }

  @Test func aRefreshWithoutAScopeKeepsTheRecordedOneAndAScopedRefreshReplacesIt() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    rig.google.update {
      $0.expired.insert($0.accessToken)
      $0.refreshScope = nil
    }
    #expect(try await rig.connector.title(for: FakeGoogle.docURL) == "Quarterly plan")
    #expect(try rig.decodedCredential().tokens.accessToken == "at-3", "it did refresh")
    #expect(try rig.decodedCredential().grantedScopes == [GoogleConnector.scope])
    #expect(await rig.connector.status() == .connected(account: "me@example.com"))

    rig.google.update {
      $0.expired.insert($0.accessToken)
      $0.refreshScope = "https://www.googleapis.com/auth/drive.metadata.readonly"
    }
    #expect(try await rig.connector.title(for: FakeGoogle.docURL) == "Quarterly plan")
    #expect(try rig.decodedCredential().grantedScopes == ["https://www.googleapis.com/auth/drive.metadata.readonly"])
    #expect(await rig.connector.status() == .needsReauth)
  }
}
