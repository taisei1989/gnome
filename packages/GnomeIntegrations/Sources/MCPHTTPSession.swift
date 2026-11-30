// MCP Streamable HTTP client (one session), internal: shared by `NotionConnector` (`notion-fetch`) and
// `T3Bridge.catalog` (same framing as t3-bridge.mjs `mcpClient`). Wire types are `internal` (rule I6): the app module
// cannot depend on a transport type, and an agent cannot "just call the endpoint" from a view.
//
// MARK: Usage
//
//   let session = MCPHTTPSession(endpoint: NotionConnector.mcpEndpoint, clientName: "Gnome",
//                                bearer: { try await credential.accessToken() }, session: .shared)
//   let result = try await session.callTool("notion-fetch", arguments: ["id": .string(url)])
//   if result.isError { ... } else { let payload = result.structuredContent ?? ... }

internal import Foundation
internal import JSCompat

/// JSON or `text/event-stream` responses (the response whose `id` matches, else the last `data:` line), the
/// `mcp-session-id` header carried, a Bearer from `bearer()`, re-initialize on 404 (session expired).
///
/// The request sequence is the bridge's, byte for byte: `initialize`, the `notifications/initialized` notification
/// (no id, no params), then `tools/call`; ids count requests only (1, 2, 3, ...).
actor MCPHTTPSession {
  enum Failure: Error, Sendable, Equatable {
    /// No response at all (connection refused, DNS, TLS, timeout).
    case unreachable
    /// HTTP 401 (or the bearer could not be produced): the caller refreshes the credential and retries once.
    case unauthorized
    case http(Int)
    /// The body is neither JSON nor an SSE stream of JSON.
    case malformed
    /// A JSON-RPC `error`: its `message`, else the error object as JSON.
    case rpc(String)
    /// Internal: HTTP 404 with a session id, handled by re-initializing; never escapes `callTool`.
    case sessionExpired
  }

  struct ToolResult: Sendable {
    /// `result.structuredContent` (nil when absent or null).
    let structuredContent: JSONValue?
    /// `result.content`, the raw blocks.
    let content: [JSONValue]
    /// `result.isError` is truthy.
    let isError: Bool

    /// `content[i]?.text` for every block, `""` when a block has none (`(b?.text ?? '')`, the reference's join).
    var texts: [String] {
      content.map { block in
        guard let text = block["text"], !text.isNull else { return "" }
        return ((try? text.jsToString()) ?? "").string
      }
    }

    /// `content[0].text` as a JS string, nil when there is none (`result.content?.[0]?.text`).
    var firstText: JSString? { content.first?["text"]?.stringValue }

    /// `result.structuredContent ?? JSON.parse(result.content?.[0]?.text ?? 'null')`; nil when the text is not JSON.
    var payload: JSONValue? {
      if let structuredContent { return structuredContent }
      return try? JSON.parse(firstText ?? "null")
    }
  }

  static let protocolVersion: JSString = "2025-06-18"

  private let endpoint: URL
  private let clientName: String
  private let clientVersion: String
  private let bearer: @Sendable () async throws -> String
  private let session: URLSession
  private let requestTimeout: TimeInterval
  private var sessionID: String?
  /// The protocol version the server answered `initialize` with; sent as `MCP-Protocol-Version` on every later request
  /// (2025-06-18 transport rule; harmless to servers that ignore it).
  private var negotiatedVersion: String?
  private var nextID = 0
  private var ready = false
  private var starting: Task<Void, any Error>?

  init(
    endpoint: URL, clientName: String, clientVersion: String = "0", requestTimeout: TimeInterval = 60,
    bearer: @escaping @Sendable () async throws -> String, session: URLSession
  ) {
    self.endpoint = endpoint
    self.clientName = clientName
    self.clientVersion = clientVersion
    self.requestTimeout = requestTimeout
    self.bearer = bearer
    self.session = session
  }

  func callTool(_ name: String, arguments: JSONValue) async throws(Failure) -> ToolResult {
    do {
      return try await call(name, arguments, allowReinitialize: true)
    } catch let failure as Failure {
      throw failure
    } catch {
      throw .unreachable
    }
  }

  // MARK: Session

  private func call(_ name: String, _ arguments: JSONValue, allowReinitialize: Bool) async throws -> ToolResult {
    try await ensureInitialized()
    do {
      let params: JSONValue = ["name": .string(JSString(name)), "arguments": arguments]
      guard let result = try await rpc("tools/call", params) else { throw Failure.malformed }
      return ToolResult(
        structuredContent: result["structuredContent"].nonNull,
        content: result["content"]?.arrayValue ?? [],
        isError: result["isError"]?.jsTruthy ?? false)
    } catch Failure.sessionExpired where allowReinitialize {
      ready = false
      starting = nil
      sessionID = nil
      negotiatedVersion = nil
      return try await call(name, arguments, allowReinitialize: false)
    } catch Failure.sessionExpired {
      throw Failure.http(404)
    }
  }

  private func ensureInitialized() async throws {
    if ready { return }
    if let starting {
      try await withTaskCancellationHandler {
        try await starting.value
      } onCancel: {
        starting.cancel()
      }
      return
    }
    let task = Task { try await self.initialize() }
    starting = task
    do {
      // The initialization is its own task (concurrent callers share it), so cancelling a caller must cancel it
      // explicitly: the bridge's budget depends on a cancelled catalog returning at once.
      try await withTaskCancellationHandler {
        try await task.value
      } onCancel: {
        task.cancel()
      }
      ready = true
      starting = nil
    } catch {
      starting = nil
      throw error
    }
  }

  private func initialize() async throws {
    let info: JSONValue = ["name": .string(JSString(clientName)), "version": .string(JSString(clientVersion))]
    let answer = try await rpc(
      "initialize", ["protocolVersion": .string(Self.protocolVersion), "capabilities": [:], "clientInfo": info])
    negotiatedVersion = answer?["protocolVersion"]?.stringValue?.string ?? Self.protocolVersion.string
    _ = try await send(["jsonrpc": "2.0", "method": "notifications/initialized"], expecting: nil)
  }

  // MARK: Wire

  /// One request with an id; returns `message.result`.
  private func rpc(_ method: String, _ params: JSONValue) async throws -> JSONValue? {
    nextID += 1
    let id = nextID
    let body: JSONValue = [
      "jsonrpc": "2.0", "id": .number(Double(id)), "method": .string(JSString(method)), "params": params,
    ]
    guard let message = try await send(body, expecting: Double(id)) else { throw Failure.malformed }
    if let error = message["error"], error.jsTruthy {
      let text = error["message"].nonNull
      let rendered = (try? text?.jsToString()) ?? JSON.stringify(error)
      throw Failure.rpc(rendered.string)
    }
    return message["result"]
  }

  /// POSTs `body`. A notification (`expecting == nil`) returns nil after the status check; a request returns the
  /// parsed JSON-RPC message.
  private func send(_ body: JSONValue, expecting id: Double?) async throws -> JSONValue? {
    var request = URLRequest(url: endpoint)
    request.httpMethod = "POST"
    request.timeoutInterval = requestTimeout
    request.setValue("application/json", forHTTPHeaderField: "content-type")
    request.setValue("application/json, text/event-stream", forHTTPHeaderField: "accept")
    let token: String
    do { token = try await bearer() } catch { throw Failure.unauthorized }
    request.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
    if let sessionID { request.setValue(sessionID, forHTTPHeaderField: "mcp-session-id") }
    if let negotiatedVersion { request.setValue(negotiatedVersion, forHTTPHeaderField: "mcp-protocol-version") }
    request.httpBody = Data(JSON.stringify(body).utf8Bytes)

    let data: Data
    let response: URLResponse
    do { (data, response) = try await session.data(for: request, delegate: RefuseHTTPRedirects()) } catch {
      throw Failure.unreachable
    }
    guard let http = response as? HTTPURLResponse else { throw Failure.malformed }
    let hadSession = sessionID != nil
    sessionID = http.value(forHTTPHeaderField: "mcp-session-id") ?? sessionID
    guard (200...299).contains(http.statusCode) else {
      if http.statusCode == 401 { throw Failure.unauthorized }
      if http.statusCode == 404 && hadSession { throw Failure.sessionExpired }
      throw Failure.http(http.statusCode)
    }
    guard let id else { return nil }
    return try Self.message(in: data, id: id)
  }

  /// `text.trimStart().startsWith('{') ? text : text.split('\n').filter(l => l.startsWith('data:')).map(l =>
  /// l.slice(5).trim()).pop()`, then `JSON.parse`. With several `data:` lines the one answering `id` wins (the
  /// reference takes the last; a server that sends progress notifications first is read correctly either way).
  static func message(in data: Data, id: Double) throws -> JSONValue {
    var units = JSString(utf8Decoding: data).units
    if units.first == 0xFEFF { units.removeFirst() }  // `Response.text()` strips a BOM
    let text = JSString(units: units)
    let trimmed = text.trim()
    if trimmed.startsWith("{") {
      return try parse(text)
    }
    let candidates = text.split("\n").filter { $0.startsWith("data:") }.map { $0.slice(5).trim() }
    for candidate in candidates.reversed() {
      if let value = try? JSON.parse(candidate), value["id"]?.numberValue == id { return value }
    }
    guard let last = candidates.last else { throw Failure.malformed }
    return try parse(last)
  }

  private static func parse(_ text: JSString) throws -> JSONValue {
    do { return try JSON.parse(text) } catch { throw Failure.malformed }
  }
}

// Authenticated service endpoints are exact. A redirect becomes an ordinary non-success HTTP response.
final class RefuseHTTPRedirects: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest
  ) async -> URLRequest? { nil }
}
