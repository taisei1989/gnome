// The OAuth 2.1 public-client wire layer behind `NotionConnector` (internal: rule I6). Discovery (RFC 9728 protected
// resource metadata, then RFC 8414 authorization server metadata), dynamic client registration (RFC 7591), PKCE S256
// (RFC 7636), the authorization URL with `state` and `resource` (RFC 8707), the token endpoint (authorization code and
// refresh token grants), and a loopback redirect hop for the case where the server refuses a private-use scheme
// (RFC 8252 sections 7.1 and 7.3). Nothing here touches the Keychain or the UI.
//
// MARK: Usage
//
//   let transport = OAuthTransport(session: session)
//   let server = try await OAuthFlow.discover(mcp: NotionConnector.mcpEndpoint, transport: transport)
//   let client = try await OAuthFlow.register(server, redirectURI: "dev.gnome.app:/oauth/notion", transport: transport)
//   let pkce = PKCE.make()
//   let url = OAuthFlow.authorizationURL(server, clientID: client, redirectURI: ..., state: state, pkce: pkce, resource: ...)

internal import CryptoKit
internal import Darwin
internal import Foundation
internal import Security
internal import Synchronization

// MARK: - Wire types

struct ProtectedResourceMetadata: Decodable, Sendable {
  let resource: String?
  let authorization_servers: [String]?
}

struct AuthorizationServerMetadata: Codable, Sendable {
  let issuer: String?
  let authorization_endpoint: String?
  let token_endpoint: String?
  let registration_endpoint: String?
  let revocation_endpoint: String?
  let code_challenge_methods_supported: [String]?
  let token_endpoint_auth_methods_supported: [String]?
}

struct ClientRegistration: Codable, Sendable, Equatable {
  var clientID: String
  /// The redirect URI this client was registered with (the authorization request must use exactly it).
  var redirectURI: String
}

struct TokenResponse: Decodable, Sendable {
  let access_token: String?
  let refresh_token: String?
  let expires_in: Double?
  let token_type: String?
  /// RFC 6749 section 3.3: the granted scopes, space-delimited. Google sends it on exchange and on refresh.
  let scope: String?
}

struct OAuthErrorBody: Decodable, Sendable {
  let error: String?
  let error_description: String?
}

/// `TokenSet` persisted inside the Notion credential. `expiresAt` = receipt time + expires_in - 60 s.
struct TokenSet: Codable, Sendable, Equatable {
  var accessToken: String
  var refreshToken: String?
  var expiresAt: Date?
  /// The `scope` of the answer these tokens came from (space-delimited), nil when it had none. Not persisted: a connector
  /// that cares (Google) copies it into its own credential.
  var grantedScope: String?

  private enum CodingKeys: String, CodingKey { case accessToken, refreshToken, expiresAt }

  init(accessToken: String, refreshToken: String?, expiresAt: Date?) {
    self.accessToken = accessToken
    self.refreshToken = refreshToken
    self.expiresAt = expiresAt
  }

  /// From a token endpoint answer; a refresh that returns no new refresh token keeps the old one.
  init?(_ response: TokenResponse, now: Date, keepingRefreshToken previous: String? = nil) {
    guard let access = response.access_token, !access.isEmpty else { return nil }
    accessToken = access
    refreshToken = response.refresh_token ?? previous
    expiresAt = response.expires_in.map { now.addingTimeInterval($0 - 60) }
    grantedScope = response.scope
  }
}

// MARK: - PKCE and randomness

struct PKCE: Sendable {
  /// 43-128 characters from SecRandomCopyBytes, base64url.
  let verifier: String
  /// base64url(SHA256(verifier)), method S256.
  let challenge: String

  static func make() -> PKCE {
    let verifier = OAuthFlow.randomToken(byteCount: 32)
    return PKCE(verifier: verifier, challenge: challenge(for: verifier))
  }

  static func challenge(for verifier: String) -> String {
    OAuthFlow.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
  }
}

// MARK: - Transport

struct OAuthTransport: Sendable {
  let session: URLSession
  var timeout: TimeInterval = 20

  struct Response: Sendable {
    let status: Int
    let data: Data
    /// The `WWW-Authenticate` header, if any.
    let challenge: String?

    var isSuccess: Bool { (200...299).contains(status) }
    var errorCode: String? { (try? JSONDecoder().decode(OAuthErrorBody.self, from: data))?.error }
  }

  func get(_ url: URL) async throws -> Response {
    var request = URLRequest(url: url)
    request.timeoutInterval = timeout
    request.setValue("application/json", forHTTPHeaderField: "accept")
    return try await send(request)
  }

  func postJSON(_ url: URL, _ body: Data) async throws -> Response {
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.timeoutInterval = timeout
    request.setValue("application/json", forHTTPHeaderField: "content-type")
    request.setValue("application/json", forHTTPHeaderField: "accept")
    request.httpBody = body
    return try await send(request)
  }

  func postForm(_ url: URL, _ fields: [(String, String)]) async throws -> Response {
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.timeoutInterval = timeout
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "content-type")
    request.setValue("application/json", forHTTPHeaderField: "accept")
    request.httpBody = Data(OAuthFlow.formEncoded(fields).utf8)
    return try await send(request)
  }

  private func send(_ request: URLRequest) async throws -> Response {
    guard let url = request.url, OAuthFlow.isSecureEndpoint(url) else { throw URLError(.badURL) }
    let (data, response) = try await session.data(for: request, delegate: RefuseHTTPRedirects())
    guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
    return Response(status: http.statusCode, data: data, challenge: http.value(forHTTPHeaderField: "www-authenticate"))
  }
}

// MARK: - The flow

enum OAuthFlow {
  /// Why registration failed: the server refused the client metadata (4xx; the redirect URI is the usual culprit), or
  /// something else (network, 5xx, a malformed answer).
  enum RegistrationFailure: Error, Sendable { case rejected(code: String?), unavailable }

  // MARK: encoding

  static func base64URL(_ data: Data) -> String {
    data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  static func randomToken(byteCount: Int) -> String {
    var bytes = [UInt8](repeating: 0, count: byteCount)
    if SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes) != errSecSuccess {
      var generator = SystemRandomNumberGenerator()
      for index in bytes.indices { bytes[index] = UInt8.random(in: 0...255, using: &generator) }
    }
    return base64URL(Data(bytes))
  }

  /// RFC 3986 unreserved characters only: nothing else is ever left unescaped in a query or form value.
  static func percentEncode(_ text: String) -> String {
    let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
  }

  static func formEncoded(_ fields: [(String, String)]) -> String {
    fields.map { "\(percentEncode($0.0))=\(percentEncode($0.1))" }.joined(separator: "&")
  }

  /// The query items of a callback URL (`code`, `state`, `error`).
  static func queryItems(of url: URL) -> [String: String] {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return [:] }
    var items: [String: String] = [:]
    for item in components.queryItems ?? [] where items[item.name] == nil { items[item.name] = item.value ?? "" }
    return items
  }

  // MARK: discovery (RFC 9728, RFC 8414)

  /// `/.well-known/<name>` inserted between the host and the path of `url` (RFC 8615, 9728 section 3, 8414 section 3).
  static func wellKnown(_ name: String, for url: URL, appendingPath: Bool) -> URL? {
    guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
    let path = components.path
    components.path = "/.well-known/\(name)" + (appendingPath && path != "/" ? path : "")
    components.query = nil
    components.fragment = nil
    return components.url
  }

  /// Validate discovered and previously stored endpoints before sending OAuth credentials.
  static func isSecureEndpoint(_ url: URL) -> Bool {
    url.scheme?.lowercased() == "https" && url.host?.isEmpty == false && url.user == nil && url.password == nil
  }

  /// The authorization server of `mcp` and its metadata. The protected resource metadata names the server
  /// (`authorization_servers[0]`); a server without it is its own authorization server (the 2025-03-26 MCP rule). The
  /// metadata must offer an authorization endpoint, a token endpoint, PKCE S256 and the `none` client authentication
  /// method (a public client), else discovery fails.
  static func discover(mcp: URL, transport: OAuthTransport) async throws(ConnectError) -> (
    server: AuthorizationServerMetadata, resource: String
  ) {
    guard isSecureEndpoint(mcp) else { throw .discoveryFailed }
    // Without protected resource metadata the server is its own authorization server, at its origin (the 2025-03-26
    // MCP rule: the base URL of the MCP endpoint with the path discarded).
    var issuer = URL(string: "/", relativeTo: mcp)?.absoluteURL ?? mcp
    var resource = mcp.absoluteString
    for candidate in [
      wellKnown("oauth-protected-resource", for: mcp, appendingPath: true),
      wellKnown("oauth-protected-resource", for: mcp, appendingPath: false),
    ] {
      guard let candidate, let response = try? await transport.get(candidate), response.isSuccess,
        let metadata = try? JSONDecoder().decode(ProtectedResourceMetadata.self, from: response.data)
      else { continue }
      if let first = metadata.authorization_servers?.first, let url = URL(string: first), isSecureEndpoint(url) {
        issuer = url
      }
      if let named = metadata.resource, let url = URL(string: named), isSecureEndpoint(url) { resource = named }
      break
    }
    for candidate in [
      wellKnown("oauth-authorization-server", for: issuer, appendingPath: true),
      wellKnown("openid-configuration", for: issuer, appendingPath: true),
    ] {
      guard let candidate, let response = try? await transport.get(candidate), response.isSuccess,
        let server = try? JSONDecoder().decode(AuthorizationServerMetadata.self, from: response.data)
      else { continue }
      guard let authURL = server.authorization_endpoint.flatMap(URL.init(string:)), isSecureEndpoint(authURL),
        let tokenURL = server.token_endpoint.flatMap(URL.init(string:)), isSecureEndpoint(tokenURL)
      else { continue }
      if let reg = server.registration_endpoint, let regURL = URL(string: reg), !isSecureEndpoint(regURL) { continue }
      if let methods = server.code_challenge_methods_supported, !methods.contains("S256") { throw .discoveryFailed }
      if let methods = server.token_endpoint_auth_methods_supported, !methods.contains("none") {
        throw .discoveryFailed
      }
      return (server, resource)
    }
    throw .discoveryFailed
  }

  // MARK: registration (RFC 7591)

  static func register(
    _ server: AuthorizationServerMetadata, redirectURI: String, transport: OAuthTransport
  ) async throws(RegistrationFailure) -> String {
    guard let endpoint = server.registration_endpoint.flatMap(URL.init(string:)), isSecureEndpoint(endpoint) else {
      throw .unavailable
    }
    let body: [String: Any] = [
      "client_name": "Gnome",
      "redirect_uris": [redirectURI],
      "grant_types": ["authorization_code", "refresh_token"],
      "response_types": ["code"],
      "token_endpoint_auth_method": "none",
    ]
    guard let data = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]) else {
      throw .unavailable
    }
    let response: OAuthTransport.Response
    do { response = try await transport.postJSON(endpoint, data) } catch { throw .unavailable }
    guard response.isSuccess else {
      if (400...499).contains(response.status) { throw .rejected(code: response.errorCode) }
      throw .unavailable
    }
    guard let object = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any],
      let clientID = object["client_id"] as? String, !clientID.isEmpty
    else { throw .unavailable }
    return clientID
  }

  // MARK: authorization request

  /// `resource` (RFC 8707) goes only to servers that implement it (Notion); `extra` carries a provider's own fields
  /// (Google: `scope`, `access_type`, `prompt`), after the standard ones.
  static func authorizationURL(
    _ server: AuthorizationServerMetadata, clientID: String, redirectURI: String, state: String, pkce: PKCE,
    resource: String?, extra: [(String, String)] = []
  ) -> URL? {
    guard let endpoint = server.authorization_endpoint else { return nil }
    return authorizationURL(
      endpoint: endpoint, clientID: clientID, redirectURI: redirectURI, state: state, pkce: pkce, resource: resource,
      extra: extra)
  }

  static func authorizationURL(
    endpoint: String, clientID: String, redirectURI: String, state: String, pkce: PKCE, resource: String?,
    extra: [(String, String)] = []
  ) -> URL? {
    guard var components = URLComponents(string: endpoint) else { return nil }
    var fields: [(String, String)] = [
      ("response_type", "code"), ("client_id", clientID), ("redirect_uri", redirectURI),
      ("code_challenge", pkce.challenge), ("code_challenge_method", "S256"), ("state", state),
    ]
    if let resource { fields.append(("resource", resource)) }
    fields += extra
    let existing = components.percentEncodedQuery.map { $0 + "&" } ?? ""
    components.percentEncodedQuery = existing + formEncoded(fields)
    return components.url
  }

  // MARK: tokens

  enum TokenFailure: Error, Sendable {
    /// The server refused the grant (`invalid_grant`, `invalid_client`, any 4xx but 429): the credential is dead.
    case rejected(code: String?)
    /// Network trouble or a server error: try again later, the credential may still be good.
    case unavailable
  }

  static func exchange(
    code: String, redirectURI: String, clientID: String, verifier: String, resource: String?, tokenEndpoint: URL,
    transport: OAuthTransport, now: Date, extra: [(String, String)] = []
  ) async throws(TokenFailure) -> TokenSet {
    var fields: [(String, String)] = [
      ("grant_type", "authorization_code"), ("code", code), ("redirect_uri", redirectURI), ("client_id", clientID),
      ("code_verifier", verifier),
    ]
    if let resource { fields.append(("resource", resource)) }
    return try await tokens(
      fields + extra, tokenEndpoint: tokenEndpoint, transport: transport, now: now, previousRefreshToken: nil)
  }

  static func refresh(
    refreshToken: String, clientID: String, resource: String?, tokenEndpoint: URL, transport: OAuthTransport,
    now: Date, extra: [(String, String)] = []
  ) async throws(TokenFailure) -> TokenSet {
    var fields: [(String, String)] = [
      ("grant_type", "refresh_token"), ("refresh_token", refreshToken), ("client_id", clientID),
    ]
    if let resource { fields.append(("resource", resource)) }
    return try await tokens(
      fields + extra, tokenEndpoint: tokenEndpoint, transport: transport, now: now,
      previousRefreshToken: refreshToken)
  }

  private static func tokens(
    _ fields: [(String, String)], tokenEndpoint: URL, transport: OAuthTransport, now: Date,
    previousRefreshToken: String?
  ) async throws(TokenFailure) -> TokenSet {
    let response: OAuthTransport.Response
    do { response = try await transport.postForm(tokenEndpoint, fields) } catch { throw .unavailable }
    guard response.isSuccess else {
      // 429 is "later", not "never": the credential is still good.
      if (400...499).contains(response.status), response.status != 429 { throw .rejected(code: response.errorCode) }
      throw .unavailable
    }
    guard let decoded = try? JSONDecoder().decode(TokenResponse.self, from: response.data),
      let set = TokenSet(decoded, now: now, keepingRefreshToken: previousRefreshToken)
    else { throw .unavailable }
    return set
  }

  /// RFC 7009: best effort, errors ignored.
  static func revoke(token: String, hint: String, clientID: String, endpoint: URL, transport: OAuthTransport) async {
    _ = try? await transport.postForm(endpoint, [("token", token), ("token_type_hint", hint), ("client_id", clientID)])
  }
}

// MARK: - Loopback redirect (RFC 8252 section 7.3)

/// A one-shot HTTP listener on 127.0.0.1. Used only when the authorization server refuses the private-use redirect
/// scheme: the registered redirect URI is `http://127.0.0.1:<port>/oauth/notion`; the browser sheet lands here after the
/// user approves, and the answer is a 302 to `dev.gnome.app:/oauth/notion?<same query>`, which the system web
/// authentication session intercepts. So the `WebAuthorizer` contract (a callback URL on the app's scheme) is the same in
/// both modes and the UI never knows which one ran.
final class LoopbackListener: Sendable {
  private struct State {
    var shutdown = false
    var serving = false
    var closed = false
  }

  let port: UInt16
  private let descriptor: Int32
  private let state = Mutex(State())

  /// The request path the browser lands on (Notion: `/oauth/notion`; Google's desktop clients: `/`).
  let path: String

  init?(path: String = "/oauth/notion") {
    self.path = path
    let descriptor = socket(AF_INET, SOCK_STREAM, 0)
    guard descriptor >= 0 else { return nil }
    var reuse: Int32 = 1
    setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = 0
    address.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard bound == 0, listen(descriptor, 4) == 0 else {
      close(descriptor)
      return nil
    }
    var assigned = sockaddr_in()
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let named = withUnsafeMutablePointer(to: &assigned) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
    }
    guard named == 0 else {
      close(descriptor)
      return nil
    }
    self.descriptor = descriptor
    port = UInt16(bigEndian: assigned.sin_port)
  }

  var redirectURI: String { "http://127.0.0.1:\(port)\(path)" }

  /// Stops waiting and releases the port: at once when nothing is serving, else when the serving loop notices (it is
  /// the only thread that may close a descriptor it is polling).
  func shutdown() {
    let closeNow = state.withLock { state -> Bool in
      state.shutdown = true
      return !state.serving && !state.closed
    }
    if closeNow { closeDescriptor() }
  }

  private func closeDescriptor() {
    let first = state.withLock { state -> Bool in
      defer { state.closed = true }
      return !state.closed
    }
    if first { close(descriptor) }
  }

  private var isShutDown: Bool { state.withLock { $0.shutdown } }

  /// Waits for the browser's request for `path` whose query `accepts`, answers it with a 302 to `location(query)`, and
  /// returns. Any other request (a favicon, a probe, a request the predicate refuses) gets a 404 and the wait continues.
  /// `false` on timeout or `shutdown()`.
  func serveOnce(
    timeout: Duration, accepts: @escaping @Sendable (String) -> Bool = { _ in true },
    location: @escaping @Sendable (String) -> String
  ) async -> Bool {
    let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
    let mayServe = state.withLock { state -> Bool in
      guard !state.shutdown, !state.closed else { return false }
      state.serving = true
      return true
    }
    guard mayServe else { return false }
    return await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        let served = self.serveBlocking(deadline: .now() + seconds, accepts: accepts, location: location)
        self.state.withLock { $0.serving = false }
        self.closeDescriptor()
        continuation.resume(returning: served)
      }
    }
  }

  private func serveBlocking(
    deadline: DispatchTime, accepts: (String) -> Bool, location: (String) -> String
  ) -> Bool {
    while !isShutDown && DispatchTime.now() < deadline {
      var pollDescriptor = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
      guard poll(&pollDescriptor, 1, 200) > 0, !isShutDown else { continue }
      let client = accept(descriptor, nil, nil)
      guard client >= 0 else { continue }
      var noSigPipe: Int32 = 1
      setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
      defer { close(client) }
      var received = Data()
      var buffer = [UInt8](repeating: 0, count: 4096)
      // Read until the end of the request line (the query is all that matters).
      while received.count < 16_384, !received.contains(0x0A) {
        var readable = pollfd(fd: client, events: Int16(POLLIN), revents: 0)
        guard poll(&readable, 1, 2000) > 0 else { break }
        let count = read(client, &buffer, buffer.count)
        guard count > 0 else { break }
        received.append(contentsOf: buffer[0..<count])
      }
      let line = String(decoding: received.prefix { $0 != 0x0A && $0 != 0x0D }, as: UTF8.self)
      let words = line.split(separator: " ")
      let notFound = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
      guard words.count >= 2, words[0] == "GET" else {
        respond(client, notFound)
        continue
      }
      let target = String(words[1])
      let parts = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
      guard parts.first.map(String.init) == path else {
        respond(client, notFound)
        continue
      }
      let query = parts.count > 1 ? String(parts[1]) : ""
      guard accepts(query) else {
        respond(client, notFound)
        continue
      }
      respond(
        client, "HTTP/1.1 302 Found\r\nLocation: \(location(query))\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
      return true
    }
    return false
  }

  private func respond(_ client: Int32, _ text: String) {
    let bytes = Array(text.utf8)
    _ = bytes.withUnsafeBytes { write(client, $0.baseAddress, $0.count) }
  }

  deinit {
    let needsClose = state.withLock { !$0.closed }
    if needsClose { close(descriptor) }
  }
}
