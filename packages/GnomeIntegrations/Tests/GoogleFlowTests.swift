import CryptoKit
import Foundation
import JSCompat
import Synchronization
import TaskboardCore
import Testing

@testable import GnomeIntegrations

/// The Google side of the flow: an authorization endpoint that only the fake browser visits, the token and revocation
/// endpoints and the Drive API, in one fake host. Behaviour knobs are set before a test runs.
final class FakeGoogle: Sendable {
  struct State: Sendable {
    var clientID = "1234-abc.apps.googleusercontent.com"
    var clientSecret = "GOCSPX-secret"
    var codes: [String: (challenge: String, redirectURI: String)] = [:]
    var accessToken = "at-1"
    var refreshToken = "rt-1"
    var serial = 1
    var rejectRefresh = false
    var email: String? = "me@example.com"
    var names: [String: String] = [:]
    var missing: Set<String> = []
    /// Access tokens the Drive API treats as expired (401).
    var expired: Set<String> = []
  }

  static let fileID = "1AbCdEfGhIjKlMnOpQrStUv"
  static let docURL = HTTPURL(normalizing: JSString("https://docs.google.com/document/d/\(fileID)/edit"))!

  let server: FakeServer
  let state = Mutex(State())

  init() {
    server = FakeServer()
    server.setHandler { [unowned self] request in self.handle(request) }
  }

  func update(_ change: (inout State) -> Void) { state.withLock { change(&$0) } }
  var snapshot: State { state.withLock { $0 } }

  var endpoints: GoogleConnector.Endpoints {
    GoogleConnector.Endpoints(
      authorization: "\(server.origin)/auth", token: "\(server.origin)/token", revocation: "\(server.origin)/revoke",
      api: "\(server.origin)/drive/v3")
  }

  private func handle(_ request: FakeRequest) -> FakeResponse {
    switch (request.method, request.path) {
    case ("POST", "/token"): return token(request)
    case ("POST", "/revoke"): return FakeResponse(status: 200)
    case ("GET", "/drive/v3/about"):
      guard authorized(request) else { return unauthorized }
      return .json(["user": snapshot.email.map { ["emailAddress": $0] } ?? [:]])
    case ("GET", _) where request.path.hasPrefix("/drive/v3/files/"):
      guard authorized(request) else { return unauthorized }
      let id = String(request.path.dropFirst("/drive/v3/files/".count))
      guard !snapshot.missing.contains(id) else { return .json(["error": ["code": 404]], status: 404) }
      return .json(["name": snapshot.names[id] ?? "Untitled"])
    default: return .notFound
    }
  }

  private var unauthorized: FakeResponse { .json(["error": ["code": 401]], status: 401) }

  private func authorized(_ request: FakeRequest) -> Bool {
    let current = snapshot
    return request.header("authorization") == "Bearer \(current.accessToken)"
      && !current.expired.contains(current.accessToken)
  }

  /// What the browser step does: validates the authorization request and returns the redirect target with a code.
  func authorize(_ url: URL) -> URL? {
    let items = FakeRequest(method: "GET", url: url, headers: [:], body: Data()).query
    guard items["response_type"] == "code", items["code_challenge_method"] == "S256",
      let challenge = items["code_challenge"], let redirect = items["redirect_uri"], let state = items["state"],
      items["client_id"] == snapshot.clientID, items["scope"] == GoogleConnector.scope,
      items["access_type"] == "offline", items["prompt"] == "consent", items["resource"] == nil,
      redirect.hasPrefix("http://127.0.0.1:")
    else { return nil }
    let code = "code-\(UUID().uuidString.prefix(6))"
    update { $0.codes[code] = (challenge, redirect) }
    return URL(string: "\(redirect)?code=\(code)&state=\(state)&iss=https://accounts.google.com")
  }

  private func token(_ request: FakeRequest) -> FakeResponse {
    let form = request.form
    let current = snapshot
    guard form["client_id"] == current.clientID, form["client_secret"] == current.clientSecret, form["resource"] == nil
    else { return .json(["error": "invalid_client"], status: 401) }
    switch form["grant_type"] {
    case "authorization_code":
      guard let code = form["code"], let issued = current.codes[code], form["redirect_uri"] == issued.redirectURI,
        let verifier = form["code_verifier"]
      else { return .json(["error": "invalid_grant"], status: 400) }
      let digest = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
      guard digest == issued.challenge else { return .json(["error": "invalid_grant"], status: 400) }
      update { $0.codes[code] = nil }
      return issueTokens(withRefreshToken: true)
    case "refresh_token":
      guard !current.rejectRefresh, form["refresh_token"] == current.refreshToken else {
        return .json(["error": "invalid_grant"], status: 400)
      }
      // Google does not return a new refresh token on a refresh.
      return issueTokens(withRefreshToken: false)
    default:
      return .json(["error": "unsupported_grant_type"], status: 400)
    }
  }

  private func issueTokens(withRefreshToken: Bool) -> FakeResponse {
    let serial = snapshot.serial + 1
    update {
      $0.serial = serial
      $0.accessToken = "at-\(serial)"
    }
    var body: [String: Any] = ["access_token": "at-\(serial)", "expires_in": 3599, "token_type": "Bearer"]
    if withRefreshToken { body["refresh_token"] = snapshot.refreshToken }
    return .json(body)
  }
}

final class Recorder: Sendable {
  private let urls = Mutex<[URL]>([])

  func append(_ url: URL) { urls.withLock { $0.append(url) } }
  var first: URL? { urls.withLock { $0.first } }
}

final class FakeWebPage: Sendable {
  private let state = Mutex<(title: String?, calls: Int)>((nil, 0))

  func setTitle(_ title: String?) { state.withLock { $0.title = title } }
  var calls: Int { state.withLock { $0.calls } }

  var resolve: GoogleConnector.WebTitle {
    { [self] _ async throws(LinkResolveError) in
      let title = state.withLock { state -> String? in
        state.calls += 1
        return state.title
      }
      guard let title else { throw LinkResolveError(code: .noTitle) }
      return JSString(title)
    }
  }
}

@Suite("Google connector", .serialized)
struct GoogleFlowTests {
  struct Rig {
    let google = FakeGoogle()
    let web = FakeWebPage()
    let secrets = InMemorySecretStore()
    let connector: GoogleConnector
    let callbacks = Recorder()
    let authorizationURLs = Recorder()

    init() {
      connector = GoogleConnector(
        secrets: secrets, session: FakeServer.session(), endpoints: google.endpoints, webTitle: web.resolve)
      google.update { $0.names[FakeGoogle.fileID] = "Quarterly plan" }
    }

    /// The fake browser: validates the authorization request, then requests the loopback redirect for real; the listener
    /// answers with a 302 to the app scheme, which is the callback.
    var browser: WebAuthorizer {
      let google = google
      let callbacks = callbacks
      let authorizationURLs = authorizationURLs
      return { url, scheme in
        authorizationURLs.append(url)
        guard let target = google.authorize(url) else { throw URLError(.badURL) }
        let (_, response) = try await URLSession(
          configuration: .ephemeral, delegate: NotionFlowTests.NoRedirect(), delegateQueue: nil
        ).data(from: target)
        guard let location = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Location"),
          let callback = URL(string: location), callback.scheme == scheme
        else { throw URLError(.badServerResponse) }
        callbacks.append(callback)
        return callback
      }
    }

    func connect() async throws -> ConnectorStatus {
      let snapshot = google.snapshot
      return try await connector.connect(
        clientID: snapshot.clientID, clientSecret: snapshot.clientSecret, authorize: browser)
    }

    func decodedCredential() throws -> GoogleCredential {
      let data = try #require(try secrets.read(.googleCredential))
      return try JSONDecoder().decode(GoogleCredential.self, from: data)
    }
  }

  @Test func connectingStoresOneCredentialAndShowsTheAccountEmail() async throws {
    let rig = Rig()
    #expect(await rig.connector.status() == .notConnected)
    #expect(try await rig.connect() == .connected(account: "me@example.com"))
    let stored = try rig.decodedCredential()
    #expect(stored.clientID == rig.google.snapshot.clientID && stored.clientSecret == rig.google.snapshot.clientSecret)
    #expect(
      stored.tokens.accessToken == "at-2" && stored.tokens.refreshToken == "rt-1" && stored.tokens.expiresAt != nil)
    #expect(stored.account == "me@example.com" && stored.needsReauth == false)
    #expect(await rig.connector.status() == .connected(account: "me@example.com"))
  }

  @Test func theAuthorizationRequestAsksForOfflineReadOnlyDriveAccessWithoutAResource() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    let url = try #require(rig.authorizationURLs.first)
    let items = FakeRequest(method: "GET", url: url, headers: [:], body: Data()).query
    #expect(url.host == rig.google.server.host && url.path == "/auth")
    #expect(items["scope"] == "https://www.googleapis.com/auth/drive.metadata.readonly")
    #expect(items["code_challenge_method"] == "S256" && (items["code_challenge"]?.count ?? 0) == 43)
    #expect(items["access_type"] == "offline" && items["prompt"] == "consent")
    #expect(items["resource"] == nil)
    #expect((items["state"]?.count ?? 0) >= 16)
    let redirect = try #require(items["redirect_uri"])
    #expect(redirect.hasPrefix("http://127.0.0.1:") && redirect.hasSuffix("/"))
  }

  @Test func theLoopbackAnswersWithA302ToTheAppScheme() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    let callback = try #require(rig.callbacks.first)
    #expect(callback.absoluteString.hasPrefix("dev.gnome.app:/oauth/google?code="))
  }

  @Test func theTokenExchangeSendsTheClientSecretAndNoResource() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    let token = try #require(rig.google.server.requests(path: "/token").first)
    #expect(token.form["grant_type"] == "authorization_code")
    #expect(token.form["client_secret"] == rig.google.snapshot.clientSecret)
    #expect(token.form["resource"] == nil && token.form["code_verifier"] != nil)
    #expect(token.form["redirect_uri"]?.hasPrefix("http://127.0.0.1:") == true)
  }

  @Test func theClientFieldsArePastedAndTrimmed() async throws {
    let rig = Rig()
    let snapshot = rig.google.snapshot
    let status = try await rig.connector.connect(
      clientID: "  \(snapshot.clientID)\n", clientSecret: " \(snapshot.clientSecret) ", authorize: rig.browser)
    #expect(status == .connected(account: "me@example.com"))
  }

  @Test func aStateMismatchIsRefused() async throws {
    let rig = Rig()
    let tampering: WebAuthorizer = { url, scheme in
      let callback = try await rig.browser(url, scheme)
      return URL(string: callback.absoluteString.replacingOccurrences(of: "state=", with: "state=x"))!
    }
    let snapshot = rig.google.snapshot
    await #expect(throws: ConnectError.authorizationDenied) {
      try await rig.connector.connect(
        clientID: snapshot.clientID, clientSecret: snapshot.clientSecret, authorize: tampering)
    }
    #expect(await rig.connector.status() == .notConnected)
    #expect(rig.google.server.requests(path: "/token").isEmpty)
  }

  @Test func anIssuerThatIsNotGoogleIsRefused() async throws {
    let rig = Rig()
    let impostor: WebAuthorizer = { url, scheme in
      let callback = try await rig.browser(url, scheme)
      return URL(
        string: callback.absoluteString.replacingOccurrences(of: "iss=https://accounts", with: "iss=https://evil"))!
    }
    let snapshot = rig.google.snapshot
    await #expect(throws: ConnectError.authorizationDenied) {
      try await rig.connector.connect(
        clientID: snapshot.clientID, clientSecret: snapshot.clientSecret, authorize: impostor)
    }
    #expect(rig.google.server.requests(path: "/token").isEmpty)
  }

  @Test func aClosedSheetIsACancellation() async throws {
    let rig = Rig()
    let closing: WebAuthorizer = { _, _ in throw CancellationError() }
    let snapshot = rig.google.snapshot
    await #expect(throws: ConnectError.cancelled) {
      try await rig.connector.connect(
        clientID: snapshot.clientID, clientSecret: snapshot.clientSecret, authorize: closing)
    }
    #expect(try rig.secrets.read(.googleCredential) == nil)
  }

  @Test func aWrongClientSecretIsInvalidClientAndKeepsTheStoredCredential() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    let before = try rig.decodedCredential()
    let snapshot = rig.google.snapshot
    await #expect(throws: ConnectError.invalidClient) {
      try await rig.connector.connect(clientID: snapshot.clientID, clientSecret: "wrong", authorize: rig.browser)
    }
    #expect(try rig.decodedCredential() == before)
    #expect(ConnectError.invalidClient.message == "クライアント ID またはクライアントシークレットが正しくありません。")
  }

  @Test func reconnectingReusesTheStoredClientAndWithoutOneIsInvalidClient() async throws {
    let rig = Rig()
    await #expect(throws: ConnectError.invalidClient) {
      try await rig.connector.connect(clientID: nil, clientSecret: nil, authorize: rig.browser)
    }
    await #expect(throws: ConnectError.invalidClient) {
      try await rig.connector.connect(clientID: "only-an-id", clientSecret: "", authorize: rig.browser)
    }
    _ = try await rig.connect()
    #expect(
      try await rig.connector.connect(clientID: nil, clientSecret: "", authorize: rig.browser)
        == .connected(account: "me@example.com"))
    #expect(rig.google.server.requests(path: "/token").count == 2)
  }

  @Test func theNeutralConnectMessagesNameNoService() {
    #expect(ConnectError.authorizationDenied.message == "許可が得られませんでした。")
    #expect(ConnectError.tokenExchangeFailed.message == "認証を完了できませんでした。")
  }

  @Test func aTitleIsTheDriveFileName() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    let title = try await rig.connector.title(for: FakeGoogle.docURL)
    #expect(title == "Quarterly plan")
    let request = try #require(rig.google.server.requests.last { $0.path.hasPrefix("/drive/v3/files/") })
    #expect(request.path == "/drive/v3/files/\(FakeGoogle.fileID)")
    #expect(request.query["fields"] == "name" && request.query["supportsAllDrives"] == "true")
    #expect(request.header("authorization") == "Bearer at-2")
    #expect(rig.web.calls == 0)
  }

  @Test func anEmptyNameIsNoTitle() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    rig.google.update { $0.names[FakeGoogle.fileID] = "   " }
    await #expect(throws: LinkResolveError(code: .noTitle)) { try await rig.connector.title(for: FakeGoogle.docURL) }
  }

  @Test func a401RefreshesOnceAndRetries() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    rig.google.update { $0.expired.insert($0.accessToken) }
    let title = try await rig.connector.title(for: FakeGoogle.docURL)
    #expect(title == "Quarterly plan")
    let refreshes = rig.google.server.requests(path: "/token").dropFirst().map(\.form)
    #expect(refreshes.count == 1)
    #expect(refreshes[0]["grant_type"] == "refresh_token" && refreshes[0]["refresh_token"] == "rt-1")
    #expect(refreshes[0]["client_secret"] == rig.google.snapshot.clientSecret && refreshes[0]["resource"] == nil)
    #expect(try rig.decodedCredential().tokens.accessToken == "at-3")
    #expect(try rig.decodedCredential().tokens.refreshToken == "rt-1")  // Google sends none on a refresh
  }

  @Test func aRejectedRefreshIsNeedsReauth() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    rig.google.update {
      $0.expired.insert($0.accessToken)
      $0.rejectRefresh = true
    }
    await #expect(throws: LinkResolveError(code: .needsReauth)) {
      try await rig.connector.title(for: FakeGoogle.docURL)
    }
    #expect(await rig.connector.status() == .needsReauth)
    #expect(try rig.decodedCredential().needsReauth)
    // the client survives, so 再接続 needs no pasted fields
    #expect(
      try await rig.connector.connect(clientID: nil, clientSecret: nil, authorize: rig.browser)
        == .connected(account: "me@example.com"))
  }

  @Test func aNotFoundFileFallsBackToThePublicPage() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    rig.google.update { $0.missing.insert(FakeGoogle.fileID) }
    rig.web.setTitle("Shared sheet - Google スプレッドシート")
    #expect(try await rig.connector.title(for: FakeGoogle.docURL) == "Shared sheet - Google スプレッドシート")
    rig.web.setTitle(nil)
    await #expect(throws: LinkResolveError(code: .googleNotFound)) {
      try await rig.connector.title(for: FakeGoogle.docURL)
    }
  }

  @Test func withoutACredentialAPublicPageStillWorksAndAPrivateOneIsNotConnected() async throws {
    let rig = Rig()
    rig.web.setTitle("Public doc")
    #expect(try await rig.connector.title(for: FakeGoogle.docURL) == "Public doc")
    rig.web.setTitle(nil)
    await #expect(throws: LinkResolveError(code: .googleNotConnected)) {
      try await rig.connector.title(for: FakeGoogle.docURL)
    }
    #expect(rig.google.server.requests.isEmpty)
  }

  @Test func aUrlThatIsNotADriveFileIsUnsupported() async throws {
    let rig = Rig()
    let url = try #require(HTTPURL(normalizing: JSString("https://docs.google.com/")))
    await #expect(throws: LinkResolveError(code: .unsupported)) { try await rig.connector.title(for: url) }
  }

  @Test func disconnectingRevokesAndClearsAndIsIdempotent() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    await rig.connector.disconnect()
    let revoke = try #require(rig.google.server.requests(path: "/revoke").first)
    #expect(revoke.form["token"] == "rt-1")
    #expect(try rig.secrets.read(.googleCredential) == nil)
    #expect(await rig.connector.status() == .notConnected)
    await rig.connector.disconnect()
    #expect(rig.google.server.requests(path: "/revoke").count == 1)
  }

  @Test func aFreshConnectorReadsTheStoredCredential() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    let fresh = GoogleConnector(
      secrets: rig.secrets, session: FakeServer.session(), endpoints: rig.google.endpoints, webTitle: rig.web.resolve)
    #expect(await fresh.status() == .connected(account: "me@example.com"))
    #expect(try await fresh.title(for: FakeGoogle.docURL) == "Quarterly plan")
  }
}
