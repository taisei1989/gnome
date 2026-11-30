import CryptoKit
import Foundation
import Synchronization

@testable import GnomeIntegrations

// An in-process HTTP "server" for tests: a `URLProtocol` that answers requests for registered fake hosts, records them,
// and never opens a socket. A session built by `FakeServer.session` sees only these hosts (no real network).
//
//   let server = FakeServer { request in .json(["ok": true]) }
//   let session = FakeServer.session(for: [server])
//   // ... use `session` ... then `server.requests` has everything that was sent

struct FakeRequest: Sendable {
  let method: String
  let url: URL
  let headers: [String: String]
  let body: Data

  var path: String { url.path }
  var bodyText: String { String(decoding: body, as: UTF8.self) }
  func header(_ name: String) -> String? { headers.first { $0.key.lowercased() == name.lowercased() }?.value }

  /// `application/x-www-form-urlencoded` fields.
  var form: [String: String] {
    var out: [String: String] = [:]
    for pair in bodyText.split(separator: "&") {
      let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      guard parts.count == 2 else { continue }
      out[String(parts[0]).removingPercentEncoding ?? ""] = String(parts[1]).removingPercentEncoding ?? ""
    }
    return out
  }

  var json: [String: Any] { (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:] }

  var query: [String: String] {
    var out: [String: String] = [:]
    for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
      out[item.name] = item.value
    }
    return out
  }
}

/// Holds a response back until the test opens it: ordering by hand instead of by sleeping.
final class Gate: Sendable {
  private let state = Mutex<(isOpen: Bool, waiting: [@Sendable () -> Void])>((false, []))

  func open() {
    let waiting = state.withLock { state -> [@Sendable () -> Void] in
      state.isOpen = true
      defer { state.waiting = [] }
      return state.waiting
    }
    for work in waiting { work() }
  }

  func whenOpen(_ work: @escaping @Sendable () -> Void) {
    let now = state.withLock { state -> Bool in
      if !state.isOpen { state.waiting.append(work) }
      return state.isOpen
    }
    if now { work() }
  }
}

struct FakeResponse: Sendable {
  var status = 200
  var headers: [String: String] = [:]
  var body = Data()
  /// Seconds before anything is sent, and seconds between the body and the end of the response.
  var initialDelay = 0.0
  var trailingDelay = 0.0
  /// Nothing is sent until the gate opens.
  var gate: Gate?

  static func json(_ object: Any, status: Int = 200, headers: [String: String] = [:]) -> FakeResponse {
    let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    return FakeResponse(
      status: status, headers: headers.merging(["content-type": "application/json"]) { a, _ in a }, body: data)
  }

  static func text(
    _ text: String, status: Int = 200, contentType: String = "text/html", headers: [String: String] = [:]
  )
    -> FakeResponse
  {
    FakeResponse(
      status: status, headers: headers.merging(["content-type": contentType]) { a, _ in a }, body: Data(text.utf8))
  }

  static func bytes(_ data: Data, status: Int = 200, contentType: String = "image/png") -> FakeResponse {
    FakeResponse(status: status, headers: ["content-type": contentType], body: data)
  }

  static let notFound = FakeResponse(status: 404, headers: [:], body: Data("not found".utf8))
}

final class FakeServer: Sendable {
  let host: String
  let port: Int?
  private struct State {
    var requests: [FakeRequest] = []
    var handler: @Sendable (FakeRequest) -> FakeResponse
  }
  private let state: Mutex<State>

  init(
    host: String = "fake-\(UUID().uuidString.prefix(8).lowercased()).test",
    port: Int? = nil, handler: @escaping @Sendable (FakeRequest) -> FakeResponse = { _ in .notFound }
  ) {
    self.host = host
    self.port = port
    state = Mutex(State(handler: handler))
    FakeRegistry.servers.withLock { $0[authority] = self }
  }

  var requests: [FakeRequest] { state.withLock { $0.requests } }
  func requests(path: String) -> [FakeRequest] { requests.filter { $0.path == path } }

  func setHandler(_ handler: @escaping @Sendable (FakeRequest) -> FakeResponse) {
    state.withLock { $0.handler = handler }
  }

  fileprivate func answer(_ request: FakeRequest) -> FakeResponse {
    let handler = state.withLock { state -> @Sendable (FakeRequest) -> FakeResponse in
      state.requests.append(request)
      return state.handler
    }
    return handler(request)
  }

  private var authority: String { host + (port.map { ":\($0)" } ?? "") }
  var origin: String { "https://\(authority)" }

  /// A session whose only reachable hosts are the fake servers registered so far.
  static func session(for servers: [FakeServer] = []) -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [FakeURLProtocol.self]
    return URLSession(configuration: configuration)
  }
}

private enum FakeRegistry {
  static let servers = Mutex<[String: FakeServer]>([:])
}

final class FakeURLProtocol: URLProtocol {
  /// Claims EVERY request of a fake session, so an unregistered host fails (`cannotFindHost`) instead of reaching the
  /// real network.
  override class func canInit(with request: URLRequest) -> Bool { true }

  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url, let host = url.host,
      let server = FakeRegistry.servers.withLock({ $0[host + (url.port.map { ":\($0)" } ?? "")] })
    else {
      client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
      return
    }
    var body = request.httpBody ?? Data()
    if let stream = request.httpBodyStream {
      stream.open()
      var buffer = [UInt8](repeating: 0, count: 4096)
      while stream.hasBytesAvailable {
        let count = stream.read(&buffer, maxLength: buffer.count)
        if count <= 0 { break }
        body.append(contentsOf: buffer[0..<count])
      }
      stream.close()
    }
    var headers: [String: String] = [:]
    for (name, value) in request.allHTTPHeaderFields ?? [:] { headers[name] = value }
    let reply = server.answer(
      FakeRequest(method: request.httpMethod ?? "GET", url: url, headers: headers, body: body))
    guard
      let response = HTTPURLResponse(
        url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)
    else {
      client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
      return
    }
    // A 3xx with a Location is followed by the session, like the real network does.
    if request.value(forHTTPHeaderField: "X-Fixture-Single-Hop") == nil, (301...308).contains(reply.status),
      let location = reply.headers["Location"],
      let target = URL(string: location, relativeTo: url)?.absoluteURL
    {
      client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
      return
    }
    let me = SendableBox(self)
    let deliver: @Sendable () -> Void = {
      let protocolInstance = me.value
      if protocolInstance.stopped.withLock({ $0 }) { return }
      protocolInstance.client?.urlProtocol(protocolInstance, didReceive: response, cacheStoragePolicy: .notAllowed)
      protocolInstance.client?.urlProtocol(protocolInstance, didLoad: reply.body)
      DispatchQueue.global().asyncAfter(deadline: .now() + reply.trailingDelay) {
        let finishing = me.value
        if finishing.stopped.withLock({ $0 }) { return }
        finishing.client?.urlProtocolDidFinishLoading(finishing)
      }
    }
    if let gate = reply.gate {
      gate.whenOpen { deliver() }
    } else if reply.initialDelay > 0 {
      DispatchQueue.global().asyncAfter(deadline: .now() + reply.initialDelay, execute: deliver)
    } else {
      deliver()
    }
  }

  fileprivate let stopped = Mutex(false)

  override func stopLoading() { stopped.withLock { $0 = true } }
}

// MARK: - A fake Notion: authorization server + hosted MCP in one

/// The whole Notion side of the OAuth 2.1 + MCP flow, for the connector tests. Behaviour knobs are set before a test
/// runs; everything it receives is in `server.requests`.
final class FakeNotion: Sendable {
  struct State: Sendable {
    var acceptsPrivateUseScheme = true
    var protectedResourceAtRoot = true
    var codes: [String: (challenge: String, redirectURI: String, clientID: String)] = [:]
    var accessToken = "at-1"
    var refreshToken = "rt-1"
    var tokenSerial = 1
    var rejectRefresh = false
    var registeredClients: [String: [String]] = [:]
    var titles: [String: String] = [:]
    var failTitleFetch = false
    var workspace: String? = "Acme workspace"
    /// Access tokens the MCP endpoint treats as expired (401).
    var revokedAccessTokens: Set<String> = []
  }

  let server: FakeServer
  let state = Mutex(State())

  var host: String { server.host }
  var mcpURL: URL { URL(string: "https://\(host)/mcp")! }

  init() {
    server = FakeServer()
    server.setHandler { [unowned self] request in self.handle(request) }
  }

  func update(_ change: (inout State) -> Void) { state.withLock { change(&$0) } }
  var snapshot: State { state.withLock { $0 } }

  private func handle(_ request: FakeRequest) -> FakeResponse {
    let origin = server.origin
    switch (request.method, request.path) {
    case ("GET", "/.well-known/oauth-protected-resource"):
      guard snapshot.protectedResourceAtRoot else { return .notFound }
      return .json(["resource": "\(origin)/mcp", "authorization_servers": [origin]])
    case ("GET", "/.well-known/oauth-authorization-server"):
      return .json([
        "issuer": origin, "authorization_endpoint": "\(origin)/authorize", "token_endpoint": "\(origin)/token",
        "registration_endpoint": "\(origin)/register", "revocation_endpoint": "\(origin)/revoke",
        "code_challenge_methods_supported": ["S256"], "token_endpoint_auth_methods_supported": ["none"],
        "grant_types_supported": ["authorization_code", "refresh_token"],
      ])
    case ("POST", "/register"):
      let body = request.json
      let uris = body["redirect_uris"] as? [String] ?? []
      guard body["token_endpoint_auth_method"] as? String == "none", let first = uris.first else {
        return .json(["error": "invalid_client_metadata"], status: 400)
      }
      if !first.hasPrefix("http://127.0.0.1") && !snapshot.acceptsPrivateUseScheme {
        return .json(["error": "invalid_redirect_uri"], status: 400)
      }
      let id = "client-\(snapshot.registeredClients.count + 1)"
      update { $0.registeredClients[id] = uris }
      return .json(["client_id": id, "redirect_uris": uris], status: 201)
    case ("POST", "/token"):
      return token(request)
    case ("POST", "/revoke"):
      return FakeResponse(status: 200)
    case ("POST", "/mcp"):
      return mcp(request)
    default:
      return .notFound
    }
  }

  /// What the browser step does: validates the authorization request and returns the redirect target with a code.
  func authorize(_ url: URL) -> URL? {
    let items = FakeRequest(method: "GET", url: url, headers: [:], body: Data()).query
    guard items["response_type"] == "code", items["code_challenge_method"] == "S256",
      let challenge = items["code_challenge"], let redirect = items["redirect_uri"], let state = items["state"],
      let client = items["client_id"], items["resource"] == "\(server.origin)/mcp",
      snapshot.registeredClients[client]?.contains(redirect) == true
    else { return nil }
    let code = "code-\(UUID().uuidString.prefix(6))"
    update { $0.codes[code] = (challenge, redirect, client) }
    return URL(string: "\(redirect)?code=\(code)&state=\(state)&iss=\(server.origin)")
  }

  private func token(_ request: FakeRequest) -> FakeResponse {
    let form = request.form
    switch form["grant_type"] {
    case "authorization_code":
      guard let code = form["code"], let issued = snapshot.codes[code], form["redirect_uri"] == issued.redirectURI,
        form["client_id"] == issued.clientID, let verifier = form["code_verifier"],
        form["resource"] == "\(server.origin)/mcp"
      else { return .json(["error": "invalid_grant"], status: 400) }
      let digest = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(
          of: "=", with: "")
      guard digest == issued.challenge else { return .json(["error": "invalid_grant"], status: 400) }
      update { $0.codes[code] = nil }
      return issueTokens()
    case "refresh_token":
      guard !snapshot.rejectRefresh, form["refresh_token"] == snapshot.refreshToken else {
        return .json(["error": "invalid_grant"], status: 400)
      }
      return issueTokens()
    default:
      return .json(["error": "unsupported_grant_type"], status: 400)
    }
  }

  private func issueTokens() -> FakeResponse {
    let serial = snapshot.tokenSerial + 1
    update {
      $0.tokenSerial = serial
      $0.accessToken = "at-\(serial)"
      $0.refreshToken = "rt-\(serial)"
    }
    return .json([
      "access_token": "at-\(serial)", "refresh_token": "rt-\(serial)", "expires_in": 3600, "token_type": "Bearer",
    ])
  }

  private func mcp(_ request: FakeRequest) -> FakeResponse {
    let current = snapshot
    guard request.header("authorization") == "Bearer \(current.accessToken)",
      !current.revokedAccessTokens.contains(current.accessToken)
    else { return FakeResponse(status: 401, headers: ["www-authenticate": "Bearer"], body: Data()) }
    let message = request.json
    let id = message["id"]
    let sessionHeader = ["mcp-session-id": "sess-notion"]
    switch message["method"] as? String {
    case "initialize":
      return .json(
        [
          "jsonrpc": "2.0", "id": id as Any,
          "result": [
            "protocolVersion": "2025-06-18", "capabilities": [:], "serverInfo": ["name": "notion", "version": "1"],
          ],
        ],
        headers: sessionHeader)
    case "notifications/initialized":
      return FakeResponse(status: 202)
    case "tools/call":
      let params = message["params"] as? [String: Any] ?? [:]
      let arguments = params["arguments"] as? [String: Any] ?? [:]
      switch params["name"] as? String {
      case "notion-fetch":
        if current.failTitleFetch {
          return .json([
            "jsonrpc": "2.0", "id": id as Any,
            "result": ["isError": true, "content": [["type": "text", "text": "page not found"]]],
          ])
        }
        let url = arguments["id"] as? String ?? ""
        let title = current.titles[url] ?? "Untitled"
        let text = "{\"metadata\":{\"type\":\"page\"},\"title\":\"\(title)\",\"url\":\"\(url)\",\"text\":\"body\"}"
        return .json(["jsonrpc": "2.0", "id": id as Any, "result": ["content": [["type": "text", "text": text]]]])
      case "notion-get-self":
        let workspace = current.workspace.map { "{\"type\":\"bot\",\"bot\":{\"workspace_name\":\"\($0)\"}}" } ?? "{}"
        return .json(["jsonrpc": "2.0", "id": id as Any, "result": ["content": [["type": "text", "text": workspace]]]])
      default:
        return .json(["jsonrpc": "2.0", "id": id as Any, "error": ["code": -32601, "message": "unknown tool"]])
      }
    default:
      return .json(["jsonrpc": "2.0", "id": id as Any, "error": ["code": -32601, "message": "unknown method"]])
    }
  }
}

/// Test-only: URLProtocol instances are touched from the loading thread and a timer; the fake serialises nothing else.
struct SendableBox<T>: @unchecked Sendable {
  let value: T
  init(_ value: T) { self.value = value }
}

extension PreviewClient {
  // URLProtocol owns every fixture request in this session and returns each redirect to the policy.
  static func fixture(_ session: URLSession) -> Self {
    Self(
      resolve: { _, _ in ["93.184.216.34"] },
      hop: { url, _, _, _ in
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 Gnome", forHTTPHeaderField: "User-Agent")
        request.setValue("1", forHTTPHeaderField: "X-Fixture-Single-Hop")
        guard let (data, response) = try? await session.data(for: request) else { return .empty }
        return Reply(data: data, response: response as? HTTPURLResponse)
      })
  }
}
