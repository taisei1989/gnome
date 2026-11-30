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
    /// Holds the answer to a refresh_token grant back until opened.
    var refreshGate: Gate?
    var refreshStatus = 0
    /// Answers for the next files.get calls (status, gate), consumed in order; then the normal logic.
    var filesScript: [(status: Int, gate: Gate?)] = []
    /// The next 403 body's `reason` (every files.get answers 403 while set).
    var forbidReason: String?
    var forbidden = false
    /// Holds the answer to a revocation back until opened.
    var revokeGate: Gate?
    /// The `scope` the token endpoint answers with on an authorization-code exchange and on a refresh (nil: no such field).
    var exchangeScope: String? = GoogleConnector.scope
    var refreshScope: String? = GoogleConnector.scope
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
      api: "\(server.origin)/drive/v3", requestTimeout: 300)
  }

  private func handle(_ request: FakeRequest) -> FakeResponse {
    switch (request.method, request.path) {
    case ("POST", "/token"): return token(request)
    case ("POST", "/revoke"):
      var reply = FakeResponse(status: 200)
      reply.gate = snapshot.revokeGate
      return reply
    case ("GET", "/drive/v3/about"):
      guard authorized(request) else { return unauthorized }
      return .json(["user": snapshot.email.map { ["emailAddress": $0] } ?? [:]])
    case ("GET", _) where request.path.hasPrefix("/drive/v3/files/"):
      if let scripted = state.withLock({ $0.filesScript.isEmpty ? nil : $0.filesScript.removeFirst() }) {
        // A scripted 200 names the file after the account that asked, so a stale answer is recognisable.
        var reply =
          scripted.status == 200
          ? FakeResponse.json(["name": "Name for \(request.header("authorization") ?? "nobody")"])
          : FakeResponse.json(["error": ["code": scripted.status]], status: scripted.status)
        reply.gate = scripted.gate
        return reply
      }
      if snapshot.forbidden {
        let reason = snapshot.forbidReason
        return .json(
          [
            "error": [
              "code": 403, "errors": reason.map { [["reason": $0]] } ?? [], "status": reason ?? "PERMISSION_DENIED",
            ]
          ],
          status: 403)
      }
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
      return issueTokens(withRefreshToken: true, scope: current.exchangeScope)
    case "refresh_token":
      if current.refreshStatus != 0 { return .json(["error": "rate"], status: current.refreshStatus) }
      guard !current.rejectRefresh, form["refresh_token"] == current.refreshToken else {
        return .json(["error": "invalid_grant"], status: 400)
      }
      // Google does not return a new refresh token on a refresh.
      var reply = issueTokens(withRefreshToken: false, scope: current.refreshScope)
      reply.gate = current.refreshGate
      return reply
    default:
      return .json(["error": "unsupported_grant_type"], status: 400)
    }
  }

  private func issueTokens(withRefreshToken: Bool, scope: String?) -> FakeResponse {
    let serial = snapshot.serial + 1
    update {
      $0.serial = serial
      $0.accessToken = "at-\(serial)"
    }
    var body: [String: Any] = ["access_token": "at-\(serial)", "expires_in": 3599, "token_type": "Bearer"]
    if withRefreshToken { body["refresh_token"] = snapshot.refreshToken }
    if let scope { body["scope"] = scope }
    return .json(body)
  }
}

final class Recorder: Sendable {
  private let urls = Mutex<[URL]>([])

  func append(_ url: URL) { urls.withLock { $0.append(url) } }
  var first: URL? { urls.withLock { $0.first } }
}

final class FakeWebPage: Sendable {
  private let state = Mutex<(title: String?, calls: Int, urls: [String])>((nil, 0, []))

  func setTitle(_ title: String?) { state.withLock { $0.title = title } }
  var calls: Int { state.withLock { $0.calls } }
  /// The hrefs the fallback was asked to fetch, in order.
  var urls: [String] { state.withLock { $0.urls } }

  var resolve: GoogleConnector.WebTitle {
    { [self] url async throws(LinkResolveError) in
      let title = state.withLock { state -> String? in
        state.calls += 1
        state.urls.append(url.href.string)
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
    #expect(items["scope"] == "https://www.googleapis.com/auth/drive.readonly")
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
    await #expect(throws: ConnectError.googleAuthorizationDenied) {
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
    await #expect(throws: ConnectError.googleAuthorizationDenied) {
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

  @Test func theConnectMessagesNameTheirOwnService() {
    #expect(ConnectError.authorizationDenied.message == "Notion での許可が得られませんでした。")
    #expect(ConnectError.tokenExchangeFailed.message == "Notion の認証を完了できませんでした。")
    #expect(ConnectError.googleAuthorizationDenied.message == "Google での許可が得られませんでした。")
    #expect(ConnectError.googleTokenExchangeFailed.message == "Google の認証を完了できませんでした。")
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
    #expect(await rig.connector.disconnect() == .notConnected)
    let revoke = try #require(rig.google.server.requests(path: "/revoke").first)
    #expect(revoke.form["token"] == "rt-1")
    #expect(try rig.secrets.read(.googleCredential) == nil)
    #expect(await rig.connector.status() == .notConnected)
    #expect(await rig.connector.disconnect() == .notConnected)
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

  // MARK: Refresh racing a reconnect

  private func waitFor(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(60)
    while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
  }

  private func reconnectAsAnotherAccount(_ rig: Rig) async throws {
    rig.google.update {
      $0.refreshToken = "rt-B"
      $0.email = "b@example.com"
    }
    _ = try await rig.connect()
  }

  @Test func aRefreshThatFinishesAfterAReconnectDoesNotOverwriteTheNewTokens() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    let gate = Gate()
    rig.google.update {
      $0.expired.insert($0.accessToken)
      $0.refreshGate = gate
    }
    let connector = rig.connector
    let pending = Task { try await connector.title(for: FakeGoogle.docURL) }
    try await waitFor { rig.google.server.requests(path: "/token").count == 2 }  // the refresh is on the wire
    try await reconnectAsAnotherAccount(rig)
    let fresh = try rig.decodedCredential()
    gate.open()  // the late answer arrives now
    _ = try? await pending.value
    let after = try rig.decodedCredential()
    #expect(after == fresh)
    #expect(after.account == "b@example.com" && after.tokens.refreshToken == "rt-B")
    #expect(await rig.connector.status() == .connected(account: "b@example.com"))
  }

  @Test func aStale401DoesNotMarkTheNewCredentialNeedsReauth() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    // the first request is refused at once (a refresh follows), the retry's 401 is held back
    let gate = Gate()
    rig.google.update { $0.filesScript = [(401, nil), (401, gate)] }
    let connector = rig.connector
    let pending = Task { try await connector.title(for: FakeGoogle.docURL) }
    try await waitFor { rig.google.server.requests.filter { $0.path.hasPrefix("/drive/v3/files/") }.count == 2 }
    try await reconnectAsAnotherAccount(rig)
    gate.open()
    let title = try await pending.value  // asks again with the new credential
    #expect(title == "Quarterly plan")
    #expect(await rig.connector.status() == .connected(account: "b@example.com"))
    #expect(try rig.decodedCredential().needsReauth == false)
  }

  // MARK: Reconnecting with a new client

  @Test func pastingANewClientWhileNeedsReauthReplacesTheStoredOne() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    rig.google.update {
      $0.expired.insert($0.accessToken)
      $0.rejectRefresh = true
    }
    _ = try? await rig.connector.title(for: FakeGoogle.docURL)
    #expect(await rig.connector.status() == .needsReauth)
    rig.google.update {
      $0.clientID = "new-client.apps.googleusercontent.com"
      $0.clientSecret = "GOCSPX-new"
      $0.rejectRefresh = false
    }
    #expect(try await rig.connect() == .connected(account: "me@example.com"))
    let stored = try rig.decodedCredential()
    #expect(stored.clientID == "new-client.apps.googleusercontent.com" && stored.clientSecret == "GOCSPX-new")
    #expect(stored.needsReauth == false)
  }

  @Test func aRefreshHeldForOneAccountIsNotJoinedByTheNextAccountsFirst401() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    let gate = Gate()
    rig.google.update {
      $0.expired.insert($0.accessToken)
      $0.refreshGate = gate
    }
    let connector = rig.connector
    let first = Task { try await connector.title(for: FakeGoogle.docURL) }  // A: 401, then its refresh is held
    try await waitFor { rig.google.server.requests(path: "/token").count == 2 }
    try await reconnectAsAnotherAccount(rig)
    rig.google.update {
      $0.refreshGate = nil
      $0.filesScript = [(401, nil)]  // B's first files.get
    }
    let second = Task { try await connector.title(for: FakeGoogle.docURL) }
    try await waitFor {
      rig.google.server.requests(path: "/token").contains { $0.form["refresh_token"] == "rt-B" }
    }
    let refreshedB = rig.google.server.requests(path: "/token").contains { $0.form["refresh_token"] == "rt-B" }
    gate.open()  // A's refresh finally answers (and is dropped)
    _ = try? await first.value
    #expect(refreshedB)  // B's refresh ran on its own, not by waiting for A's
    #expect(try await second.value == "Quarterly plan")
    #expect(await rig.connector.status() == .connected(account: "b@example.com"))
    #expect(try rig.decodedCredential().needsReauth == false)
  }

  @Test func theRetryBudgetIsPerCredentialNotPerCall() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    // A: 401 (refresh), then its retry's 401 is held. B connects; B's first request is refused too: B refreshes once.
    let gate = Gate()
    rig.google.update { $0.filesScript = [(401, nil), (401, gate), (401, nil)] }
    let connector = rig.connector
    let pending = Task { try await connector.title(for: FakeGoogle.docURL) }
    try await waitFor { rig.google.server.requests.filter { $0.path.hasPrefix("/drive/v3/files/") }.count == 2 }
    try await reconnectAsAnotherAccount(rig)
    gate.open()
    #expect(try await pending.value == "Quarterly plan")
    #expect(await rig.connector.status() == .connected(account: "b@example.com"))
    let refreshes = rig.google.server.requests(path: "/token").filter { $0.form["grant_type"] == "refresh_token" }
    #expect(refreshes.map { $0.form["refresh_token"] } == ["rt-1", "rt-B"])
  }

  @Test func aNameFetchedWithAReplacedAccountsTokenIsNotReturned() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    let gate = Gate()
    rig.google.update { $0.filesScript = [(200, gate)] }  // A's request: answered 200 the old account's name, held
    let connector = rig.connector
    let pending = Task { try await connector.title(for: FakeGoogle.docURL) }
    try await waitFor { rig.google.server.requests.contains { $0.path.hasPrefix("/drive/v3/files/") } }
    try await reconnectAsAnotherAccount(rig)
    gate.open()
    #expect(try await pending.value == "Quarterly plan")  // asked again as B, not the old account's name
    let last = try #require(rig.google.server.requests.last { $0.path.hasPrefix("/drive/v3/files/") })
    #expect(last.header("authorization") != "Bearer at-2")
  }

  // MARK: Disconnect

  @Test func disconnectingDeletesLocallyBeforeTheRevokeAndAReconnectDuringItSurvives() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    let gate = Gate()
    rig.google.update { $0.revokeGate = gate }
    let connector = rig.connector
    let disconnecting = Task { await connector.disconnect() }
    try await waitFor { !rig.google.server.requests(path: "/revoke").isEmpty }  // the revoke is on the wire, held
    #expect(try rig.secrets.read(.googleCredential) == nil)  // the item was already gone
    #expect(await rig.connector.status() == .notConnected)
    rig.google.update {
      $0.revokeGate = nil
      $0.refreshToken = "rt-B"
      $0.email = "b@example.com"
    }
    _ = try await rig.connect()
    gate.open()
    _ = await disconnecting.value
    #expect(try rig.decodedCredential().account == "b@example.com")
    #expect(await rig.connector.status() == .connected(account: "b@example.com"))
    #expect(rig.google.server.requests(path: "/revoke").first?.form["token"] == "rt-1")  // the snapshotted token
  }

  @Test func disconnectingWhileAConnectIsInProgressRefusesAndKeepsItsResult() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    let opened = Gate()
    let release = Gate()
    let browser = rig.browser
    let holding: WebAuthorizer = { url, scheme in
      opened.open()
      await withCheckedContinuation { continuation in release.whenOpen { continuation.resume() } }
      return try await browser(url, scheme)
    }
    rig.google.update {
      $0.refreshToken = "rt-B"
      $0.email = "b@example.com"
    }
    let snapshot = rig.google.snapshot
    let connector = rig.connector
    let connecting = Task {
      try await connector.connect(clientID: snapshot.clientID, clientSecret: snapshot.clientSecret, authorize: holding)
    }
    await withCheckedContinuation { continuation in opened.whenOpen { continuation.resume() } }
    #expect(await rig.connector.disconnect() == .connected(account: "me@example.com"))  // refused: unchanged
    #expect(rig.google.server.requests(path: "/revoke").isEmpty)
    #expect(try rig.decodedCredential().account == "me@example.com")
    release.open()
    #expect(try await connecting.value == .connected(account: "b@example.com"))
    #expect(try rig.decodedCredential().account == "b@example.com")
  }

  @Test func disconnectingWhenTheKeychainRefusesKeepsTheCredentialAndItsStatus() async throws {
    let secrets = InMemorySecretStore()
    let failing = DeleteFailingStore(base: secrets)
    let google = FakeGoogle()
    google.update { $0.names[FakeGoogle.fileID] = "Quarterly plan" }
    let web = FakeWebPage()
    let connector = GoogleConnector(
      secrets: failing, session: FakeServer.session(), endpoints: google.endpoints, webTitle: web.resolve)
    let snapshot = google.snapshot
    let browser: WebAuthorizer = { url, scheme in
      guard let target = google.authorize(url) else { throw URLError(.badURL) }
      let (_, response) = try await URLSession(
        configuration: .ephemeral, delegate: NotionFlowTests.NoRedirect(), delegateQueue: nil
      ).data(from: target)
      guard let location = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Location"),
        let callback = URL(string: location)
      else { throw URLError(.badServerResponse) }
      return callback
    }
    _ = try await connector.connect(
      clientID: snapshot.clientID, clientSecret: snapshot.clientSecret, authorize: browser)
    failing.failDeletes()
    #expect(await connector.disconnect() == .connected(account: "me@example.com"))
    #expect(try secrets.read(.googleCredential) != nil)
    #expect(google.server.requests(path: "/revoke").isEmpty)  // nothing is revoked when the local delete failed
    #expect(await connector.status() == .connected(account: "me@example.com"))
    #expect(try await connector.title(for: FakeGoogle.docURL) == "Quarterly plan")  // still usable
  }

  // MARK: The loopback

  @Test func aStrayRequestToTheLoopbackRootDoesNotEndTheWait() async throws {
    let rig = Rig()
    let statuses = Mutex<[Int]>([])
    let probing: WebAuthorizer = { url, scheme in
      let items = FakeRequest(method: "GET", url: url, headers: [:], body: Data()).query
      let redirect = try #require(items["redirect_uri"])
      for probe in [redirect, redirect + "?foo=1", redirect + "?state=only-state", redirect + "?code=only-code"] {
        let (_, response) = try await URLSession(
          configuration: .ephemeral, delegate: NotionFlowTests.NoRedirect(), delegateQueue: nil
        ).data(from: try #require(URL(string: probe)))
        statuses.withLock { $0.append((response as? HTTPURLResponse)?.statusCode ?? 0) }
      }
      return try await rig.browser(url, scheme)
    }
    let snapshot = rig.google.snapshot
    let status = try await rig.connector.connect(
      clientID: snapshot.clientID, clientSecret: snapshot.clientSecret, authorize: probing)
    #expect(status == .connected(account: "me@example.com"))
    #expect(statuses.withLock { $0 } == [404, 404, 404, 404])
  }

  @Test(arguments: [
    ("code=c&state=s", true), ("state=s&error=access_denied", true), ("state=s", false), ("code=c", false),
    ("", false), ("foo=1", false), ("code=c&state=s&iss=https%3A%2F%2Faccounts.google.com", true),
    ("code=c&state=other", false), ("code=c&state=s&state=s", false), ("code=&state=s", false),
    ("code=c&state=%zz", false), ("code=%zz&state=s", false), ("code=c&state=%", false),
  ])
  func onlyThisConnectsAuthorizationResponseIsServed(query: String, served: Bool) {
    #expect(GoogleConnector.isAuthorizationResponse(query: query, expectedState: "s") == served)
  }

  /// A request line sent as raw bytes (URLSession would re-encode a bad `%` escape): the status code of the answer.
  private static func rawGET(port: UInt16, target: String) -> Int {
    let descriptor = socket(AF_INET, SOCK_STREAM, 0)
    guard descriptor >= 0 else { return 0 }
    defer { close(descriptor) }
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    let connected = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard connected == 0 else { return 0 }
    let request = Array("GET \(target) HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n".utf8)
    guard write(descriptor, request, request.count) == request.count else { return 0 }
    var buffer = [UInt8](repeating: 0, count: 64)
    let count = read(descriptor, &buffer, buffer.count)
    let line = String(decoding: buffer.prefix(max(count, 0)), as: UTF8.self)
    return Int(line.split(separator: " ").dropFirst().first ?? "") ?? 0
  }

  @Test func malformedAndForgedRequestsDoNotEndTheWaitAndTheRealCallbackStillCompletes() async throws {
    let rig = Rig()
    let statuses = Mutex<[Int]>([])
    let probing: WebAuthorizer = { url, scheme in
      let items = FakeRequest(method: "GET", url: url, headers: [:], body: Data()).query
      let redirect = try #require(items["redirect_uri"])
      let port = try #require(URL(string: redirect)?.port.flatMap { UInt16(exactly: $0) })
      let state = try #require(items["state"])
      let probes = [
        "/?code=c&state=%zz", "/?code=%zz&state=\(state)", "/?code=c&state=%", "/?code=c&state=forged",
        "/?error=access_denied&state=forged", "/?code=c&state=\(state)&state=\(state)",
      ]
      for probe in probes {
        let status = Self.rawGET(port: port, target: probe)
        statuses.withLock { $0.append(status) }
      }
      return try await rig.browser(url, scheme)
    }
    let snapshot = rig.google.snapshot
    let status = try await rig.connector.connect(
      clientID: snapshot.clientID, clientSecret: snapshot.clientSecret, authorize: probing)
    #expect(status == .connected(account: "me@example.com"))
    #expect(statuses.withLock { $0 } == [404, 404, 404, 404, 404, 404])
  }

  // MARK: Resource keys

  @Test func aResourceKeyTravelsInTheDriveHeader() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    let url = try #require(
      HTTPURL(
        normalizing: JSString("https://drive.google.com/file/d/\(FakeGoogle.fileID)/view?resourcekey=0-sample")))
    #expect(try await rig.connector.title(for: url) == "Quarterly plan")
    let request = try #require(rig.google.server.requests.last { $0.path.hasPrefix("/drive/v3/files/") })
    #expect(request.header("X-Goog-Drive-Resource-Keys") == "\(FakeGoogle.fileID)/0-sample")
  }

  @Test func withoutAResourceKeyNoHeaderIsSent() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    _ = try await rig.connector.title(for: FakeGoogle.docURL)
    let request = try #require(rig.google.server.requests.last { $0.path.hasPrefix("/drive/v3/files/") })
    #expect(request.header("X-Goog-Drive-Resource-Keys") == nil)
  }

  // MARK: Transient failures

  @Test func aRateLimitedRefreshIsUnavailableNotNeedsReauth() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    rig.google.update {
      $0.expired.insert($0.accessToken)
      $0.refreshStatus = 429
    }
    await #expect(throws: LinkResolveError(code: .fetchFailed)) {
      try await rig.connector.title(for: FakeGoogle.docURL)
    }
    #expect(await rig.connector.status() == .connected(account: "me@example.com"))
    #expect(try rig.decodedCredential().needsReauth == false)
  }

  @Test(arguments: ["rateLimitExceeded", "userRateLimitExceeded", "quotaExceeded", "RESOURCE_EXHAUSTED"])
  func aRateLimit403IsFetchFailedWithoutTheWebFallback(reason: String) async throws {
    let rig = Rig()
    _ = try await rig.connect()
    rig.web.setTitle("Would be a public title")
    rig.google.update {
      $0.forbidden = true
      $0.forbidReason = reason
    }
    await #expect(throws: LinkResolveError(code: .fetchFailed)) {
      try await rig.connector.title(for: FakeGoogle.docURL)
    }
    #expect(rig.web.calls == 0)
  }

  @Test func anyOther403StillFallsBackToThePublicPage() async throws {
    let rig = Rig()
    _ = try await rig.connect()
    rig.web.setTitle("Shared doc")
    rig.google.update {
      $0.forbidden = true
      $0.forbidReason = "forbidden"
    }
    #expect(try await rig.connector.title(for: FakeGoogle.docURL) == "Shared doc")
    rig.google.update { $0.forbidReason = nil }  // PERMISSION_DENIED status only
    #expect(try await rig.connector.title(for: FakeGoogle.docURL) == "Shared doc")
    #expect(rig.web.calls == 2)
  }

  // MARK: The public page fallback

  @Test(arguments: [
    ("https://drive.usercontent.google.com/download?id=\(FakeGoogle.fileID)&export=download", false),
    ("https://drive.usercontent.google.com/uc?id=\(FakeGoogle.fileID)&resourcekey=0-Rk_1", true),
    ("https://drive.google.com/uc?export=download&id=\(FakeGoogle.fileID)", false),
    ("https://drive.google.com/open?id=\(FakeGoogle.fileID)&resourcekey=0-Rk_1", true),
  ])
  func aDownloadLinkFallsBackToTheViewPageNotTheDownload(link: String, hasKey: Bool) async throws {
    let rig = Rig()
    rig.web.setTitle("Public file")
    let url = try #require(HTTPURL(normalizing: JSString(link)))
    #expect(try await rig.connector.title(for: url) == "Public file")  // no credential: the fallback answers
    let expected = "https://drive.google.com/file/d/\(FakeGoogle.fileID)/view" + (hasKey ? "?resourcekey=0-Rk_1" : "")
    #expect(rig.web.urls == [expected])
  }

  @Test func aDocumentLinkFallsBackToItsOwnPage() async throws {
    let rig = Rig()
    rig.web.setTitle("Public doc")
    _ = try await rig.connector.title(for: FakeGoogle.docURL)
    #expect(rig.web.urls == [FakeGoogle.docURL.href.string])
  }

  @Test func aFileThatRedirectsToTheSignInPageHasNoTitle() async throws {
    let accounts = FakeServer(host: "accounts.google.com") { _ in
      .text("<html><title>Google Drive: Sign-in</title></html>")
    }
    let drive = FakeServer { _ in
      FakeResponse(status: 302, headers: ["Location": "https://accounts.google.com/v3/signin/identifier?x=1"])
    }
    let href = JSString("\(drive.origin)/open?id=\(FakeGoogle.fileID)")
    await #expect(throws: LinkResolveError(code: .fetchFailed)) {
      try await WebTitles.googlePublicTitle(href: href, client: .fixture(FakeServer.session()))
    }
    #expect(accounts.requests.count == 1)  // it did follow the redirect: the host check is what refused it
  }

  @Test func anErrorPageWithATitleIsNotATitle() async throws {
    let docs = FakeServer { _ in .text("<title>ページが見つかりません</title>", status: 404) }
    await #expect(throws: LinkResolveError(code: .fetchFailed)) {
      try await WebTitles.googlePublicTitle(
        href: JSString("\(docs.origin)/document/d/\(FakeGoogle.fileID)/edit"), client: .fixture(FakeServer.session()))
    }
  }

  @Test func aPublicPageStillGivesItsTitle() async throws {
    let docs = FakeServer { _ in .text("<title>Shared plan - Google ドキュメント</title>") }
    let title = try await WebTitles.googlePublicTitle(
      href: JSString("\(docs.origin)/document/d/\(FakeGoogle.fileID)/edit"), client: .fixture(FakeServer.session()))
    #expect(title == "Shared plan - Google ドキュメント")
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

/// A store whose deletes can be made to fail, like a locked Keychain.
final class DeleteFailingStore: SecretStore {
  private let base: InMemorySecretStore
  private let failing = Mutex(false)

  init(base: InMemorySecretStore) { self.base = base }

  func failDeletes() { failing.withLock { $0 = true } }
  func read(_ key: SecretKey) throws(SecretStoreError) -> Data? { try base.read(key) }
  func write(_ data: Data, for key: SecretKey) throws(SecretStoreError) { try base.write(data, for: key) }
  func delete(_ key: SecretKey) throws(SecretStoreError) {
    if failing.withLock({ $0 }) { throw SecretStoreError(status: -25308) }
    try base.delete(key)
  }
}
