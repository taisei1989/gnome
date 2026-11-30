// Round 2: native Notion / Slack link titles (owner: "must work natively for personal use").
//
// Public surface = two actors with the same four verbs (status / connect / disconnect / title; the third, Google, is in
// GoogleConnector.swift) plus the Keychain-backed `SecretStore` (Keychain.swift). Everything wire-level (OAuth metadata, DCR, PKCE, token refresh, MCP Streamable HTTP
// framing, Slack Web API envelopes) is `internal` (rule I6), so the app module cannot depend on a transport type.
//
// The browser is injected (`WebAuthorizer`), not owned: the UI passes SwiftUI's `\.webAuthenticationSession` action, so
// this module stays UI-free and testable with a fake (rule I3).
//
// MARK: Usage
//
//   // Settings > 連携 > Notion "接続" (one click: discovery + dynamic client registration + PKCE)
//   let status = try await notion.connect { url, scheme in
//     try await webAuth.authenticate(using: url, callback: .customScheme(scheme),
//                                    preferredBrowserSession: .shared, additionalHeaderFields: [:])
//   }                                                       // .connected(account: "Acme workspace")
//   // Settings > 連携 > Slack: paste the User OAuth Token of the user's own Slack app once
//   let status = try await slack.connect(userToken: "xoxp-...")   // validated with auth.test, yields the team name
//   // LinkEnricher (pool of 2): through the NotionTitleResolver / SlackTitleResolver seams
//   let title = try await notion.title(for: link.url)             // throws LinkResolveError(code:)

public import Foundation
public import JSCompat
public import TaskboardCore

// MARK: - Shared public vocabulary

/// Opens `url` in a system web-authentication session; returns the callback URL. Provided by the UI.
/// To report that the user closed the sheet, throw `CancellationError` (or the session's own cancelled-login error): the
/// connector treats it as `ConnectError.cancelled`; any other error is shown as a network problem.
public typealias WebAuthorizer = @MainActor @Sendable (_ url: URL, _ callbackScheme: String) async throws -> URL

public enum ConnectorStatus: Sendable, Hashable {
  case notConnected
  case connected(account: String?)
  /// A credential is present but refresh failed or the token was revoked (`needs_reauth` on links).
  case needsReauth
}

/// Connect failures, with Japanese UI text (shown in the Settings row detail line).
public enum ConnectError: Error, Sendable, Hashable {
  /// The user closed the auth sheet: no message, the row is unchanged.
  case cancelled
  case discoveryFailed, registrationFailed, authorizationDenied, tokenExchangeFailed
  /// Slack auth.test failed.
  case invalidToken
  /// Google rejected the pasted client id / secret (or none is stored for a reconnect).
  case invalidClient
  /// The Google flow's own wording (`authorizationDenied` / `tokenExchangeFailed` name Notion); only `GoogleConnector` throws these.
  case googleAuthorizationDenied, googleTokenExchangeFailed
  case network(String)
  case keychain(Int32)

  public var message: String? {
    switch self {
    case .cancelled: nil
    case .discoveryFailed: "Notion に接続できませんでした。ネットワークを確認してください。"
    case .registrationFailed: "Notion にこのアプリを登録できませんでした。"
    case .authorizationDenied: "Notion での許可が得られませんでした。"
    case .tokenExchangeFailed: "Notion の認証を完了できませんでした。"
    case .googleAuthorizationDenied: "Google での許可が得られませんでした。"
    case .googleTokenExchangeFailed: "Google の認証を完了できませんでした。"
    case .invalidToken: "トークンが正しくありません。User OAuth Token を確認してください。"
    case .invalidClient: "クライアント ID またはクライアントシークレットが正しくありません。"
    case .network(let detail): "ネットワークエラー: \(detail)"
    case .keychain(let status): "キーチェーンに保存できませんでした (\(status))"
    }
  }
}

/// A title lookup failure, already mapped to the persisted `link.error` code.
public struct LinkResolveError: Error, Sendable, Hashable {
  public let code: LinkErrorCode

  public init(code: LinkErrorCode) { self.code = code }
}

extension ConnectError {
  /// What an error thrown by the injected `WebAuthorizer` means: closing the sheet is a cancellation, anything else is
  /// reported with its description.
  static func fromAuthorizer(_ error: any Error) -> ConnectError {
    if error is CancellationError { return .cancelled }
    let ns = error as NSError
    if ns.domain == "com.apple.AuthenticationServices.WebAuthenticationSession" && ns.code == 1 { return .cancelled }
    if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return .cancelled }
    return .network(ns.localizedDescription)
  }
}

// MARK: - Notion (hosted MCP + OAuth 2.1 public client)

/// What the Keychain holds for Notion: ONE item, so a half-written credential cannot exist.
struct NotionCredential: Codable, Sendable, Equatable {
  var client: ClientRegistration
  var tokens: TokenSet
  var tokenEndpoint: String
  var revocationEndpoint: String?
  /// RFC 8707 resource indicator (the MCP URL) sent with every grant.
  var resource: String
  /// The workspace name for the Settings row (`接続済み (<workspace>)`), when the server told us.
  var workspace: String?
  /// A refresh was rejected: the user must connect again.
  var needsReauth: Bool

  init(
    client: ClientRegistration, tokens: TokenSet, tokenEndpoint: String, revocationEndpoint: String?, resource: String,
    workspace: String?, needsReauth: Bool = false
  ) {
    self.client = client
    self.tokens = tokens
    self.tokenEndpoint = tokenEndpoint
    self.revocationEndpoint = revocationEndpoint
    self.resource = resource
    self.workspace = workspace
    self.needsReauth = needsReauth
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    client = try container.decode(ClientRegistration.self, forKey: .client)
    tokens = try container.decode(TokenSet.self, forKey: .tokens)
    tokenEndpoint = try container.decode(String.self, forKey: .tokenEndpoint)
    revocationEndpoint = try container.decodeIfPresent(String.self, forKey: .revocationEndpoint)
    resource = try container.decode(String.self, forKey: .resource)
    workspace = try container.decodeIfPresent(String.self, forKey: .workspace)
    needsReauth = try container.decodeIfPresent(Bool.self, forKey: .needsReauth) ?? false
  }
}

/// Flow (all internal):
///  1. `GET /.well-known/oauth-protected-resource` for the MCP URL gives the authorization server (RFC 9728), then its
///     `/.well-known/oauth-authorization-server` (RFC 8414). Measured: registration_endpoint present, S256 supported,
///     token_endpoint_auth_methods_supported contains "none".
///  2. DCR (RFC 7591): `{client_name:"Gnome", redirect_uris:["dev.gnome.app:/oauth/notion"],
///     grant_types:["authorization_code","refresh_token"], token_endpoint_auth_method:"none"}` gives a client_id,
///     registered once and kept in the Keychain with the tokens (re-registered only if the server forgets it).
///  3. PKCE S256 + `state`; the authorize URL carries `resource=<MCP URL>` (RFC 8707) to the `WebAuthorizer`
///     (private-use scheme per RFC 8252 section 7.1); validate `state`; take the code.
///  4. Token exchange; store `{client, tokens(expiresAt), tokenEndpoint, workspace}` in ONE Keychain item.
///  5. `title(for:)`: an MCP session (initialize, notifications/initialized, tools/call `notion-fetch {id:url}`), the
///     result goes through `notionTitleFromResult` (ported verbatim, vectors from the oracle). A 401 refreshes once
///     (single-flight: concurrent callers share one refresh task) and retries once; a rejected refresh sets
///     `.needsReauth` and the code `needs_reauth`. No credential: `notion_not_connected`.
/// Open risk: whether Notion's DCR accepts a private-use scheme; the fallback is a loopback redirect (RFC 8252 section
/// 7.3), inside this actor only (see `LoopbackListener`: the same `WebAuthorizer` contract, the same callback scheme).
public actor NotionConnector: NotionTitleResolver {
  // SAFETY: a compile-time constant, valid URL syntax.
  public static let mcpEndpoint = URL(string: "https://mcp.notion.com/mcp")!
  public static let callbackScheme = "dev.gnome.app"
  static let callbackPath = "/oauth/notion"

  private let secrets: any SecretStore
  private let endpoint: URL
  private let scheme: String
  private let transport: OAuthTransport
  private let session: URLSession
  private let timeouts: Timeouts

  private var credential: NotionCredential?
  private var loaded = false
  private var connecting = false
  /// Bumped on every credential change, so a caller that saw a 401 can tell whether someone already refreshed.
  private var generation = 0
  private var refreshTask: Task<Void, any Error>?
  private var mcp: MCPHTTPSession?

  public init(secrets: any SecretStore, session: URLSession = .shared) {
    self.init(secrets: secrets, session: session, endpoint: Self.mcpEndpoint, callbackScheme: Self.callbackScheme)
  }

  /// Seconds each kind of request may take.
  struct Timeouts: Sendable {
    var oauth: TimeInterval = 20
    var workspaceName: TimeInterval = 8
    var mcp: TimeInterval = 60
  }

  /// Tests point the connector at a fake server and may use another scheme. A test that is not about a timeout raises
  /// them: the parallel pass can stall every fake request for longer than these on a 3-core runner.
  init(
    secrets: any SecretStore, session: URLSession, endpoint: URL, callbackScheme: String,
    timeouts: Timeouts = Timeouts()
  ) {
    self.secrets = secrets
    self.session = session
    self.endpoint = endpoint
    self.timeouts = timeouts
    scheme = callbackScheme
    transport = OAuthTransport(session: session, timeout: timeouts.oauth)
  }

  // MARK: Status

  private func loadIfNeeded() {
    guard !loaded else { return }
    loaded = true
    if let data = try? secrets.read(.notionCredential),
      let stored = try? JSONDecoder().decode(NotionCredential.self, from: data)
    {
      credential = stored
    }
  }

  public func status() -> ConnectorStatus {
    loadIfNeeded()
    guard let credential else { return .notConnected }
    return credential.needsReauth ? .needsReauth : .connected(account: credential.workspace)
  }

  // MARK: Connect

  /// Idempotent: connecting while connected re-authorizes and replaces the stored credential.
  public func connect(authorize: WebAuthorizer) async throws(ConnectError) -> ConnectorStatus {
    loadIfNeeded()
    guard !connecting else { throw .cancelled }
    connecting = true
    defer { connecting = false }

    let (server, resource) = try await OAuthFlow.discover(mcp: endpoint, transport: transport)
    guard let tokenEndpoint = server.token_endpoint.flatMap(URL.init(string:)) else { throw .discoveryFailed }

    // Registration: the private-use redirect first; a server that refuses it gets the loopback redirect.
    var redirectURI = "\(scheme):\(Self.callbackPath)"
    var loopback: LoopbackListener?
    defer { loopback?.shutdown() }
    let clientID: String
    if let stored = credential?.client, stored.redirectURI == redirectURI {
      clientID = stored.clientID
    } else {
      do {
        clientID = try await OAuthFlow.register(server, redirectURI: redirectURI, transport: transport)
      } catch .rejected {
        guard let listener = LoopbackListener() else { throw .registrationFailed }
        loopback = listener
        redirectURI = listener.redirectURI
        do {
          clientID = try await OAuthFlow.register(server, redirectURI: redirectURI, transport: transport)
        } catch {
          throw .registrationFailed
        }
      } catch {
        throw .registrationFailed
      }
    }

    // Authorization: PKCE S256, state, resource.
    let pkce = PKCE.make()
    let state = OAuthFlow.randomToken(byteCount: 16)
    guard
      let url = OAuthFlow.authorizationURL(
        server, clientID: clientID, redirectURI: redirectURI, state: state, pkce: pkce, resource: resource)
    else { throw .discoveryFailed }
    let hop = loopback
    let scheme = scheme
    let served = hop.map { listener in
      Task {
        await listener.serveOnce(timeout: .seconds(600)) { query in
          "\(scheme):\(Self.callbackPath)" + (query.isEmpty ? "" : "?\(query)")
        }
      }
    }
    let callback: URL
    do {
      callback = try await authorize(url, scheme)
    } catch {
      hop?.shutdown()
      served?.cancel()
      throw ConnectError.fromAuthorizer(error)
    }
    let items = OAuthFlow.queryItems(of: callback)
    guard items["error"] == nil, items["state"] == state, let code = items["code"], !code.isEmpty else {
      throw .authorizationDenied
    }
    // RFC 9207: a server that identifies itself in the response (Notion does) must be the one we asked.
    if let issuer = items["iss"], let expected = server.issuer, issuer != expected { throw .authorizationDenied }

    // Token exchange.
    let tokens: TokenSet
    do {
      tokens = try await OAuthFlow.exchange(
        code: code, redirectURI: redirectURI, clientID: clientID, verifier: pkce.verifier, resource: resource,
        tokenEndpoint: tokenEndpoint, transport: transport, now: Date())
    } catch {
      if case .rejected(let reason) = error, reason == "invalid_client" { forgetCredential() }
      throw .tokenExchangeFailed
    }
    var stored = NotionCredential(
      client: ClientRegistration(clientID: clientID, redirectURI: redirectURI), tokens: tokens,
      tokenEndpoint: tokenEndpoint.absoluteString, revocationEndpoint: server.revocation_endpoint, resource: resource,
      workspace: nil)
    stored.workspace = await workspaceName(accessToken: tokens.accessToken)
    do {
      try persist(stored)
    } catch {
      throw .keychain(error.status)
    }
    credential = stored
    generation += 1
    mcp = nil
    return status()
  }

  /// `notion-get-self` answers with the bot user, including its workspace; best effort, nil on any trouble.
  private func workspaceName(accessToken: String) async -> String? {
    let client = MCPHTTPSession(
      endpoint: endpoint, clientName: "Gnome", requestTimeout: timeouts.workspaceName, bearer: { accessToken },
      session: session)
    guard let result = try? await client.callTool("notion-get-self", arguments: [:]), !result.isError else {
      return nil
    }
    var candidates: [JSONValue] = []
    if let structured = result.structuredContent { candidates.append(structured) }
    for text in result.content.compactMap({ $0["text"]?.stringValue }) {
      if let parsed = try? JSON.parse(text) { candidates.append(parsed) }
    }
    for candidate in candidates {
      if let name = Self.firstString(forKey: "workspace_name", in: candidate), !name.trim().isEmpty {
        return name.trim().string
      }
    }
    return nil
  }

  /// The first string under `key`, depth first.
  private static func firstString(forKey key: JSString, in value: JSONValue) -> JSString? {
    switch value {
    case .object(let object):
      if let direct = object[key]?.stringValue { return direct }
      for child in object.entries.map(\.value) {
        if let found = firstString(forKey: key, in: child) { return found }
      }
      return nil
    case .array(let items):
      for item in items {
        if let found = firstString(forKey: key, in: item) { return found }
      }
      return nil
    default:
      return nil
    }
  }

  private func persist(_ stored: NotionCredential) throws(SecretStoreError) {
    guard let data = try? JSONEncoder().encode(stored) else { throw SecretStoreError(status: -50) }
    try secrets.write(data, for: .notionCredential)
  }

  private func forgetCredential() {
    try? secrets.delete(.notionCredential)
    credential = nil
    mcp = nil
    generation += 1
  }

  // MARK: Disconnect

  /// Deletes the Keychain item (and best-effort revokes if the server advertises revocation). Idempotent.
  public func disconnect() async {
    loadIfNeeded()
    if let stored = credential, let revocation = stored.revocationEndpoint.flatMap(URL.init(string:)) {
      let token = stored.tokens.refreshToken ?? stored.tokens.accessToken
      let hint = stored.tokens.refreshToken == nil ? "access_token" : "refresh_token"
      await OAuthFlow.revoke(
        token: token, hint: hint, clientID: stored.client.clientID, endpoint: revocation, transport: transport)
    }
    forgetCredential()
  }

  // MARK: Titles

  public func title(for url: HTTPURL) async throws(LinkResolveError) -> JSString {
    try await title(href: url.href)
  }

  func title(href: JSString) async throws(LinkResolveError) -> JSString {
    loadIfNeeded()
    guard let current = credential else { throw LinkResolveError(code: .notionNotConnected) }
    guard !current.needsReauth else { throw LinkResolveError(code: .needsReauth) }
    var retried = false
    while true {
      let used = generation
      let result: MCPHTTPSession.ToolResult
      do {
        result = try await client().callTool("notion-fetch", arguments: ["id": .string(href)])
      } catch {
        guard case .unauthorized = error else { throw LinkResolveError(code: .fetchFailed) }
        guard !retried else {
          markNeedsReauth()
          throw LinkResolveError(code: .needsReauth)
        }
        retried = true
        do {
          try await refresh(ifGenerationIs: used)
        } catch {
          throw LinkResolveError(code: (error as? RefreshError) == .unavailable ? .fetchFailed : .needsReauth)
        }
        continue
      }
      if result.isError { throw LinkResolveError(code: .fetchFailed) }
      guard let title = LinkTitles.notionTitle(payload: result.structuredContent, content: result.content) else {
        throw LinkResolveError(code: .noTitle)
      }
      return title
    }
  }

  private func client() -> MCPHTTPSession {
    if let mcp { return mcp }
    let created = MCPHTTPSession(
      endpoint: endpoint, clientName: "Gnome", requestTimeout: timeouts.mcp,
      bearer: { [weak self] in
        guard let self else { throw RefreshError.rejected }
        return try await self.accessToken()
      }, session: session)
    mcp = created
    return created
  }

  // MARK: Tokens

  enum RefreshError: Error, Sendable, Equatable { case rejected, unavailable }

  /// The Bearer for the next request: the stored access token, refreshed first when it has expired.
  private func accessToken() async throws -> String {
    loadIfNeeded()
    guard let stored = credential, !stored.needsReauth else { throw RefreshError.rejected }
    if let expiry = stored.tokens.expiresAt, expiry <= Date() { try await refresh(ifGenerationIs: generation) }
    guard let fresh = credential, !fresh.needsReauth else { throw RefreshError.rejected }
    return fresh.tokens.accessToken
  }

  /// Single flight: concurrent callers share one refresh task; a caller whose token is already older than the current
  /// generation does not refresh again (someone just did).
  private func refresh(ifGenerationIs seen: Int) async throws {
    if generation != seen { return }
    if let running = refreshTask {
      try await running.value
      return
    }
    let task = Task { try await self.performRefresh() }
    refreshTask = task
    defer { refreshTask = nil }
    try await task.value
  }

  private func performRefresh() async throws {
    guard let stored = credential, let refreshToken = stored.tokens.refreshToken,
      let tokenEndpoint = URL(string: stored.tokenEndpoint)
    else {
      markNeedsReauth()
      throw RefreshError.rejected
    }
    do {
      let tokens = try await OAuthFlow.refresh(
        refreshToken: refreshToken, clientID: stored.client.clientID, resource: stored.resource,
        tokenEndpoint: tokenEndpoint, transport: transport, now: Date())
      guard var updated = credential else { return }
      updated.tokens = tokens
      updated.needsReauth = false
      credential = updated
      generation += 1
      try? persist(updated)
    } catch OAuthFlow.TokenFailure.rejected {
      markNeedsReauth()
      throw RefreshError.rejected
    } catch {
      throw RefreshError.unavailable
    }
  }

  private func markNeedsReauth() {
    guard var stored = credential, !stored.needsReauth else { return }
    stored.needsReauth = true
    credential = stored
    mcp = nil
    try? persist(stored)
  }
}

// MARK: - Slack (Web API with the user's own app token)

/// What the Keychain holds for Slack.
struct SlackCredential: Codable, Sendable, Equatable {
  var token: String
  var team: String?
  var needsReauth: Bool

  init(token: String, team: String?, needsReauth: Bool = false) {
    self.token = token
    self.team = team
    self.needsReauth = needsReauth
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    token = try container.decode(String.self, forKey: .token)
    team = try container.decodeIfPresent(String.self, forKey: .team)
    needsReauth = try container.decodeIfPresent(Bool.self, forKey: .needsReauth) ?? false
  }
}

/// Slack's hosted MCP has no dynamic registration and requires a client secret, so a one-click public client is
/// impossible. The minimal native path is the User OAuth Token (`xoxp-...`) of an app the user creates in their
/// workspace; `createAppURL` deep-links Slack's "create from manifest" with the four read scopes pre-filled, so the
/// setup is: click, Install, copy the token, paste.
///  - connect: `auth.test` (validates, yields the team) then the Keychain.
///  - title: `parseSlackTarget(url)` (`/archives/<C...>/p<16 digits>`, else `unsupported`), then
///    `conversations.replies?channel=&ts=&limit=1` gives `{messages:[{text}]}`, then `slackTitleFromResult` (ported
///    verbatim; empty: "Slackメッセージ", more than 80 code points: 80 + "…"). `invalid_auth` / `token_revoked` (and the
///    other dead-token errors, `missing_scope`): `needs_reauth`; `channel_not_found` / `thread_not_found` /
///    `message_not_found` / `not_in_channel`: `slack_not_found`; no token: `slack_not_connected`; anything else
///    (rate limits, network): `fetch_failed`.
/// Not built: OAuth with the user's own Slack app (client id and secret); token paste is the whole connector for now. A
/// later `connect(clientID:secret:authorize:)` would sit beside `connect(userToken:)` and store the same credential.
public actor SlackConnector: SlackTitleResolver {
  public static let userScopes = ["channels:history", "groups:history", "im:history", "mpim:history"]

  /// `https://api.slack.com/apps?new_app=1&manifest_json=<url-encoded manifest>` (open risk: verify that parameter).
  public static var createAppURL: URL {
    let manifest =
      #"{"display_information":{"name":"Gnome link titles","description":"Reads message text so Gnome can title Slack links"},"#
      + #""oauth_config":{"scopes":{"user":["# + userScopes.map { "\"\($0)\"" }.joined(separator: ",") + #"]}},"#
      + #""settings":{"org_deploy_enabled":false,"socket_mode_enabled":false,"token_rotation_enabled":false}}"#
    let query = "new_app=1&manifest_json=" + OAuthFlow.percentEncode(manifest)
    // SAFETY: scheme, host and path are constants and the query is fully percent-encoded.
    return URL(string: "https://api.slack.com/apps?" + query)!
  }

  private let secrets: any SecretStore
  private let session: URLSession
  private let apiBase: String
  private let requestTimeout: TimeInterval
  private var credential: SlackCredential?
  private var loaded = false

  public init(secrets: any SecretStore, session: URLSession = .shared) {
    self.init(secrets: secrets, session: session, apiBase: "https://slack.com/api")
  }

  /// Tests point the connector at a fake Slack API. A test that is not about the timeout raises it: the parallel pass can
  /// stall every fake request for longer than 15 s on a 3-core runner.
  init(secrets: any SecretStore, session: URLSession, apiBase: String, requestTimeout: TimeInterval = 15) {
    self.secrets = secrets
    self.session = session
    self.apiBase = apiBase
    self.requestTimeout = requestTimeout
  }

  private func loadIfNeeded() {
    guard !loaded else { return }
    loaded = true
    if let data = try? secrets.read(.slackUserToken),
      let stored = try? JSONDecoder().decode(SlackCredential.self, from: data)
    {
      credential = stored
    }
  }

  public func status() -> ConnectorStatus {
    loadIfNeeded()
    guard let credential else { return .notConnected }
    return credential.needsReauth ? .needsReauth : .connected(account: credential.team)
  }

  /// One Slack Web API call: the decoded body when HTTP succeeded and the body is JSON.
  private func call(_ method: String, token: String, query: [(String, String)] = []) async throws -> JSONValue {
    var text = "\(apiBase)/\(method)"
    if !query.isEmpty { text += "?" + OAuthFlow.formEncoded(query) }
    guard let url = URL(string: text) else { throw URLError(.badURL) }
    var request = URLRequest(url: url)
    request.timeoutInterval = requestTimeout
    request.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
    request.setValue("application/json", forHTTPHeaderField: "accept")
    let (data, response) = try await session.data(for: request, delegate: RefuseHTTPRedirects())
    guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
      throw URLError(.badServerResponse)
    }
    return try JSON.parse(JSString(utf8Decoding: data))
  }

  /// Validates with `auth.test` and stores `{token, team}` in the Keychain.
  public func connect(userToken: String) async throws(ConnectError) -> ConnectorStatus {
    loadIfNeeded()
    let token = userToken.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !token.isEmpty, !token.contains(where: \.isWhitespace) else { throw .invalidToken }
    let body: JSONValue
    do {
      body = try await call("auth.test", token: token)
    } catch {
      throw .network((error as NSError).localizedDescription)
    }
    guard body["ok"]?.boolValue == true else { throw .invalidToken }
    let team = body["team"]?.stringValue.flatMap { $0.isEmpty ? nil : $0.string }
    let stored = SlackCredential(token: token, team: team)
    do {
      try persist(stored)
    } catch {
      throw .keychain(error.status)
    }
    credential = stored
    return status()
  }

  private func persist(_ stored: SlackCredential) throws(SecretStoreError) {
    guard let data = try? JSONEncoder().encode(stored) else { throw SecretStoreError(status: -50) }
    try secrets.write(data, for: .slackUserToken)
  }

  public func disconnect() async {
    loadIfNeeded()
    try? secrets.delete(.slackUserToken)
    credential = nil
  }

  /// Slack errors that mean the token itself is no good (reconnecting fixes them).
  private static let deadTokenErrors: Set<String> = [
    "invalid_auth", "not_authed", "token_revoked", "token_expired", "account_inactive", "missing_scope",
  ]
  private static let notFoundErrors: Set<String> = [
    "channel_not_found", "thread_not_found", "message_not_found", "not_in_channel",
  ]

  public func title(for url: HTTPURL) async throws(LinkResolveError) -> JSString {
    try await title(href: url.href)
  }

  func title(href: JSString) async throws(LinkResolveError) -> JSString {
    guard let target = LinkTitles.parseSlackTarget(href) else { throw LinkResolveError(code: .unsupported) }
    loadIfNeeded()
    guard let stored = credential else { throw LinkResolveError(code: .slackNotConnected) }
    guard !stored.needsReauth else { throw LinkResolveError(code: .needsReauth) }
    let body: JSONValue
    do {
      body = try await call(
        "conversations.replies", token: stored.token,
        query: [("channel", target.channel.string), ("ts", target.ts.string), ("limit", "1")])
    } catch {
      throw LinkResolveError(code: .fetchFailed)
    }
    guard body["ok"]?.boolValue == true else {
      let reason = body["error"]?.stringValue?.string ?? ""
      if Self.deadTokenErrors.contains(reason) {
        markNeedsReauth()
        throw LinkResolveError(code: .needsReauth)
      }
      throw LinkResolveError(code: Self.notFoundErrors.contains(reason) ? .slackNotFound : .fetchFailed)
    }
    return LinkTitles.slackTitle(payload: body, content: [])
  }

  private func markNeedsReauth() {
    guard var stored = credential, !stored.needsReauth else { return }
    stored.needsReauth = true
    credential = stored
    try? persist(stored)
  }
}
