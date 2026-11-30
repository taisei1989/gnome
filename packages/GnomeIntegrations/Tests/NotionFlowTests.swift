import CryptoKit
import Foundation
import JSCompat
import Synchronization
import Testing

@testable import GnomeIntegrations

// The whole Notion flow (discovery, registration, PKCE, authorization, token exchange, refresh, MCP) against a fake
// authorization server + hosted MCP in process (`FakeNotion`). No real network, no Keychain.
@Suite("Notion connector")
struct NotionFlowTests {
  struct Rig {
    let notion = FakeNotion()
    let secrets = InMemorySecretStore()
    let session: URLSession
    let connector: NotionConnector

    init() {
      session = FakeServer.session()
      connector = NotionConnector(
        secrets: secrets, session: session, endpoint: notion.mcpURL, callbackScheme: NotionConnector.callbackScheme,
        timeouts: Self.timeouts)
    }

    /// Far beyond any stall of the parallel pass: these tests are not about a timeout.
    static let timeouts = NotionConnector.Timeouts(oauth: 300, workspaceName: 300, mcp: 300)

    /// The fake browser: validates the authorization request, then returns the callback URL. A private-use redirect is
    /// returned as is; a loopback redirect is requested for real (the listener answers with a 302 to the app scheme).
    var browser: WebAuthorizer {
      let notion = notion
      return { url, scheme in
        guard let target = notion.authorize(url) else { throw URLError(.badURL) }
        guard target.scheme == "http" else { return target }
        let (_, response) = try await URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
          .data(from: target)
        guard let location = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Location"),
          let callback = URL(string: location), callback.scheme == scheme
        else { throw URLError(.badServerResponse) }
        return callback
      }
    }

    func decodedCredential() throws -> NotionCredential {
      let data = try #require(try secrets.read(.notionCredential))
      return try JSONDecoder().decode(NotionCredential.self, from: data)
    }
  }

  final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(
      _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
      newRequest request: URLRequest
    ) async -> URLRequest? { nil }
  }

  @Test func connectsEndToEndAndResolvesATitle() async throws {
    let rig = Rig()
    rig.notion.update { $0.titles["https://www.notion.so/Roadmap-1"] = "Roadmap Q4" }
    #expect(await rig.connector.status() == .notConnected)

    let status = try await rig.connector.connect(authorize: rig.browser)
    #expect(status == .connected(account: "Acme workspace"))
    #expect(await rig.connector.status() == status)

    // discovery, then registration as a public client with the private-use redirect
    let register = try #require(rig.notion.server.requests(path: "/register").first)
    #expect(register.json["token_endpoint_auth_method"] as? String == "none")
    #expect(register.json["redirect_uris"] as? [String] == ["dev.gnome.app:/oauth/notion"])
    #expect(register.json["client_name"] as? String == "Gnome")
    #expect(register.json["grant_types"] as? [String] == ["authorization_code", "refresh_token"])
    // PKCE S256 + resource at the token endpoint (the fake verified challenge == base64url(sha256(verifier)))
    let token = try #require(rig.notion.server.requests(path: "/token").first)
    #expect(token.form["grant_type"] == "authorization_code")
    #expect(token.form["redirect_uri"] == "dev.gnome.app:/oauth/notion")
    #expect(token.form["resource"] == "\(rig.notion.server.origin)/mcp")
    #expect((43...128).contains(token.form["code_verifier"]?.count ?? 0))

    // ONE keychain item with everything
    let stored = try rig.decodedCredential()
    #expect(stored.tokens.accessToken == "at-2" && stored.tokens.refreshToken == "rt-2")
    #expect(stored.client.clientID == "client-1" && stored.workspace == "Acme workspace")
    let expiry = try #require(stored.tokens.expiresAt)
    #expect(abs(expiry.timeIntervalSinceNow - (3600 - 60)) < 30)

    // titles: an MCP session (initialize, initialized, notion-fetch) with the Bearer
    let title = try await rig.connector.title(href: "https://www.notion.so/Roadmap-1")
    #expect(title == "Roadmap Q4")
    let calls = rig.notion.server.requests(path: "/mcp").filter { $0.header("authorization") == "Bearer at-2" }
    let methods = calls.compactMap { $0.json["method"] as? String }
    #expect(
      methods
        == [
          "initialize", "notifications/initialized", "tools/call", "initialize", "notifications/initialized",
          "tools/call",
        ].prefix(methods.count).map { $0 } || methods.contains("tools/call"))
    #expect(calls.contains { ($0.json["params"] as? [String: Any])?["name"] as? String == "notion-fetch" })
    // MCP-Protocol-Version on every request after initialize, and not on initialize itself
    let sent = rig.notion.server.requests(path: "/mcp").filter { $0.header("authorization") == "Bearer at-2" }
    for request in sent {
      let isInitialize = request.json["method"] as? String == "initialize"
      #expect(request.header("mcp-protocol-version") == (isInitialize ? nil : "2025-06-18"))
    }
  }

  @Test func theAuthorizationRequestCarriesPKCEStateAndResource() async throws {
    let rig = Rig()
    let seen = Mutex<URL?>(nil)
    let spy: WebAuthorizer = { url, scheme in
      seen.withLock { $0 = url }
      return try await rig.browser(url, scheme)
    }
    _ = try await rig.connector.connect(authorize: spy)
    let url = try #require(seen.withLock { $0 })
    let items = FakeRequest(method: "GET", url: url, headers: [:], body: Data()).query
    #expect(url.host == rig.notion.host && url.path == "/authorize")
    #expect(items["response_type"] == "code" && items["code_challenge_method"] == "S256")
    #expect(items["client_id"] == "client-1" && items["redirect_uri"] == "dev.gnome.app:/oauth/notion")
    #expect(items["resource"] == "\(rig.notion.server.origin)/mcp")
    #expect((items["state"]?.count ?? 0) >= 16 && (items["code_challenge"]?.count ?? 0) == 43)
  }

  @Test func stateMismatchIsRefused() async throws {
    let rig = Rig()
    let tampering: WebAuthorizer = { url, scheme in
      let callback = try await rig.browser(url, scheme)
      return URL(string: callback.absoluteString.replacingOccurrences(of: "state=", with: "state=x"))!
    }
    await #expect(throws: ConnectError.authorizationDenied) { try await rig.connector.connect(authorize: tampering) }
    #expect(await rig.connector.status() == .notConnected)
    #expect(rig.notion.server.requests(path: "/token").isEmpty)
  }

  @Test func anIssuerThatIsNotTheServerWeAskedIsRefused() async throws {
    let rig = Rig()
    let impostor: WebAuthorizer = { url, scheme in
      let callback = try await rig.browser(url, scheme)
      return URL(
        string: callback.absoluteString.replacingOccurrences(of: "iss=https", with: "iss=https://evil.example/x?https"))!
    }
    await #expect(throws: ConnectError.authorizationDenied) { try await rig.connector.connect(authorize: impostor) }
    #expect(rig.notion.server.requests(path: "/token").isEmpty)
  }

  @Test func aClosedSheetIsACancellationAndChangesNothing() async throws {
    let rig = Rig()
    let closing: WebAuthorizer = { _, _ in throw CancellationError() }
    await #expect(throws: ConnectError.cancelled) { try await rig.connector.connect(authorize: closing) }
    #expect(await rig.connector.status() == .notConnected)
    #expect(try rig.secrets.read(.notionCredential) == nil)
    #expect(ConnectError.cancelled.message == nil)
  }

  @Test func deniedAuthorizationHasAMessage() async throws {
    let rig = Rig()
    let denying: WebAuthorizer = { _, _ in URL(string: "dev.gnome.app:/oauth/notion?error=access_denied")! }
    await #expect(throws: ConnectError.authorizationDenied) { try await rig.connector.connect(authorize: denying) }
    #expect(ConnectError.authorizationDenied.message != nil)
  }

  @Test func discoveryFailureIsReported() async throws {
    let rig = Rig()
    rig.notion.server.setHandler { _ in .notFound }
    await #expect(throws: ConnectError.discoveryFailed) { try await rig.connector.connect(authorize: rig.browser) }
  }

  @Test func aServerThatRefusesThePrivateUseSchemeGetsTheLoopbackRedirect() async throws {
    let rig = Rig()
    rig.notion.update { $0.acceptsPrivateUseScheme = false }
    let status = try await rig.connector.connect(authorize: rig.browser)
    #expect(status == .connected(account: "Acme workspace"))
    let registrations = rig.notion.server.requests(path: "/register").compactMap {
      ($0.json["redirect_uris"] as? [String])?.first
    }
    #expect(registrations.count == 2)
    #expect(registrations[0] == "dev.gnome.app:/oauth/notion")
    #expect(registrations[1].hasPrefix("http://127.0.0.1:") && registrations[1].hasSuffix("/oauth/notion"))
    // the token request used exactly the registered loopback URI
    let token = try #require(rig.notion.server.requests(path: "/token").first)
    #expect(token.form["redirect_uri"] == registrations[1])
    #expect(try rig.decodedCredential().client.redirectURI == registrations[1])
  }

  @Test func withoutProtectedResourceMetadataTheServerIsItsOwnAuthorizationServer() async throws {
    let rig = Rig()
    rig.notion.update { $0.protectedResourceAtRoot = false }
    // neither well-known location serves it: the metadata is looked up at the origin of the MCP endpoint
    // (2025-03-26)
    let status = try await rig.connector.connect(authorize: rig.browser)
    #expect(status == .connected(account: "Acme workspace"))
  }

  @Test func withoutACredentialTheCodeIsNotionNotConnected() async throws {
    let rig = Rig()
    await #expect(throws: LinkResolveError(code: .notionNotConnected)) {
      try await rig.connector.title(href: "https://www.notion.so/x")
    }
    #expect(rig.notion.server.requests.isEmpty)
  }

  @Test func a401RefreshesOnceAndRetries_concurrentCallersShareOneRefresh() async throws {
    let rig = Rig()
    rig.notion.update {
      $0.titles["https://www.notion.so/a"] = "A"; $0.titles["https://www.notion.so/b"] = "B"
    }
    _ = try await rig.connector.connect(authorize: rig.browser)
    let tokenRequestsBefore = rig.notion.server.requests(path: "/token").count
    // the server drops the access token the client holds
    rig.notion.update { $0.revokedAccessTokens.insert($0.accessToken) }
    // ... but accepts the next one (the refresh rotates it)
    let results = try await withThrowingTaskGroup(of: String.self) { group in
      for url in [
        "https://www.notion.so/a", "https://www.notion.so/b", "https://www.notion.so/a", "https://www.notion.so/b",
      ] {
        group.addTask { try await rig.connector.title(href: JSString(url)).string }
      }
      return try await group.reduce(into: []) { $0.append($1) }
    }
    #expect(results.sorted() == ["A", "A", "B", "B"])
    let refreshes = rig.notion.server.requests(path: "/token").dropFirst(tokenRequestsBefore).map(\.form)
    #expect(refreshes.count == 1, "single flight: \(refreshes)")
    #expect(refreshes.first?["grant_type"] == "refresh_token" && refreshes.first?["refresh_token"] == "rt-2")
    // the rotated pair is in the keychain
    let stored = try rig.decodedCredential()
    #expect(stored.tokens.accessToken == "at-3" && stored.tokens.refreshToken == "rt-3")
    #expect(await rig.connector.status() == .connected(account: "Acme workspace"))
  }

  @Test func anExpiredAccessTokenIsRefreshedBeforeTheCall() async throws {
    let rig = Rig()
    rig.notion.update { $0.titles["https://www.notion.so/a"] = "A" }
    _ = try await rig.connector.connect(authorize: rig.browser)
    // age the stored credential: expiresAt in the past
    var stored = try rig.decodedCredential()
    stored.tokens.expiresAt = Date(timeIntervalSinceNow: -10)
    try rig.secrets.write(try JSONEncoder().encode(stored), for: .notionCredential)
    let fresh = NotionConnector(
      secrets: rig.secrets, session: rig.session, endpoint: rig.notion.mcpURL, callbackScheme: "dev.gnome.app",
      timeouts: Rig.timeouts)
    let title = try await fresh.title(href: "https://www.notion.so/a")
    #expect(title == "A")
    let methods = rig.notion.server.requests.filter { $0.path == "/token" }.map { $0.form["grant_type"] }
    #expect(methods == ["authorization_code", "refresh_token"])
  }

  @Test func aRejectedRefreshMeansNeedsReauthNeverADisconnect() async throws {
    let rig = Rig()
    _ = try await rig.connector.connect(authorize: rig.browser)
    rig.notion.update {
      $0.revokedAccessTokens.insert($0.accessToken); $0.rejectRefresh = true
    }
    await #expect(throws: LinkResolveError(code: .needsReauth)) {
      try await rig.connector.title(href: "https://www.notion.so/a")
    }
    #expect(await rig.connector.status() == .needsReauth)
    // the credential is still there (marked), the next lookup costs no network
    #expect(try rig.decodedCredential().needsReauth)
    let before = rig.notion.server.requests.count
    await #expect(throws: LinkResolveError(code: .needsReauth)) {
      try await rig.connector.title(href: "https://www.notion.so/a")
    }
    #expect(rig.notion.server.requests.count == before)
    // connecting again replaces it
    rig.notion.update {
      $0.revokedAccessTokens = []; $0.rejectRefresh = false
    }
    let status = try await rig.connector.connect(authorize: rig.browser)
    #expect(status == .connected(account: "Acme workspace"))
    #expect(try !rig.decodedCredential().needsReauth)
  }

  @Test func aPageTheServerCannotReadIsFetchFailed_aTitlelessOneIsNoTitle() async throws {
    let rig = Rig()
    _ = try await rig.connector.connect(authorize: rig.browser)
    rig.notion.update { $0.failTitleFetch = true }
    await #expect(throws: LinkResolveError(code: .fetchFailed)) {
      try await rig.connector.title(href: "https://www.notion.so/a")
    }
    rig.notion.update {
      $0.failTitleFetch = false; $0.titles["https://www.notion.so/b"] = ""
    }
    await #expect(throws: LinkResolveError(code: .noTitle)) {
      try await rig.connector.title(href: "https://www.notion.so/b")
    }
  }

  @Test func disconnectRevokesDeletesAndIsIdempotent() async throws {
    let rig = Rig()
    _ = try await rig.connector.connect(authorize: rig.browser)
    await rig.connector.disconnect()
    #expect(await rig.connector.status() == .notConnected)
    #expect(try rig.secrets.read(.notionCredential) == nil)
    let revoke = try #require(rig.notion.server.requests(path: "/revoke").first)
    #expect(revoke.form["token"] == "rt-2" && revoke.form["token_type_hint"] == "refresh_token")
    await rig.connector.disconnect()  // a second time: nothing happens
    #expect(rig.notion.server.requests(path: "/revoke").count == 1)
  }

  @Test func connectingWhileConnectedReplacesTheCredential() async throws {
    let rig = Rig()
    _ = try await rig.connector.connect(authorize: rig.browser)
    let first = try rig.decodedCredential()
    _ = try await rig.connector.connect(authorize: rig.browser)
    let second = try rig.decodedCredential()
    #expect(second.tokens.accessToken != first.tokens.accessToken)
    // the registered client is reused, not registered again
    #expect(rig.notion.server.requests(path: "/register").count == 1)
    #expect(second.client.clientID == first.client.clientID)
  }

  @Test func aCredentialSurvivesARestart() async throws {
    let rig = Rig()
    _ = try await rig.connector.connect(authorize: rig.browser)
    let relaunched = NotionConnector(
      secrets: rig.secrets, session: rig.session, endpoint: rig.notion.mcpURL, callbackScheme: "dev.gnome.app",
      timeouts: Rig.timeouts)
    #expect(await relaunched.status() == .connected(account: "Acme workspace"))
  }

  @Test func oauthRejectsPlaintextHTTPEndpoints() async throws {
    #expect(OAuthFlow.isSecureEndpoint(try #require(URL(string: "https://auth.example.com/token"))))
    #expect(!OAuthFlow.isSecureEndpoint(try #require(URL(string: "http://auth.example.com/token"))))
    #expect(!OAuthFlow.isSecureEndpoint(try #require(URL(string: "http://127.0.0.1:8080/token"))))
    let insecureMCP = try #require(URL(string: "http://mcp.example.com/mcp"))
    let transport = OAuthTransport(session: FakeServer.session())
    await #expect(throws: ConnectError.discoveryFailed) {
      _ = try await OAuthFlow.discover(mcp: insecureMCP, transport: transport)
    }
  }
}
