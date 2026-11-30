// TaskboardMCP: the MCP wire contract of server "taskboard" 0.2.0, byte-compatible with the
// frozen reference (conformance/reference/mcp-server.mjs). Public surface: MCPServer +
// MCPEnvironment + LineSink. That is all.
//
// Why hand-rolled JSON-RPC instead of modelcontextprotocol/swift-sdk: the contract includes
// behaviours an SDK normalizes away: ids of ANY JSON type echoed through a JS round-trip
// (1.0 -> 1, [1] -> [1]), "no reply" for id-less garbage, -32600 only when an id is present,
// tool errors as `result.isError` (not JSON-RPC errors) except the two -32602 cases, concurrent
// out-of-order replies, lenient `jsonrpc` field, initialize version echo. ~200 lines buys exactness.
//
// MARK: Usage
//
//   // apps/mcp/Sources/MCPCommand: the whole server process
//   let env = ProcessInfo.processInfo.environment
//   let store = TaskboardStore(location: .fromEnvironment(env))
//   try await MCPServer(store: store, environment: .fromProcess(env, location: store.location))
//     .run(chunks: StdinChunks(), output: StdoutSink())
//   // conformance: same server, frozen clock + seeded Math.random (ConformanceKit)
//   let store = TaskboardStore(location: loc, clock: FrozenClock(), zone: SystemTimeZone(identifier: "Asia/Tokyo"), random: FreezeLCG())

public import JSCompat
internal import Synchronization
internal import TaskboardCore
public import TaskboardStore

public protocol LineSink: Sendable {
  /// Writes one compact JSON line + "\n" atomically w.r.t. other lines.
  func write(_ line: JSString) async
}

public struct MCPEnvironment: Sendable {
  /// `TASKBOARD_FILE` verbatim if non-empty, else the default board path: shown in `instructions`.
  public let boardFileForInstructions: String
  /// `Number(process.env.TASKBOARD_NOTIFY_WAIT_MS) || 4000`, evaluated once at start.
  public let notifyWait: Duration

  public init(boardFileForInstructions: String, notifyWait: Duration) {
    self.boardFileForInstructions = boardFileForInstructions
    self.notifyWait = notifyWait
  }

  public static func fromProcess(_ env: [String: String], location: StoreLocation) -> MCPEnvironment {
    // Number(undefined) is NaN, Number("") is 0, "abc" is NaN: all falsy, so the default applies. A negative
    // value is truthy (the notify poll then returns after its first tick); Infinity waits forever.
    let parsed = env["TASKBOARD_NOTIFY_WAIT_MS"].map { JSNumber.parse(JSString($0)) } ?? .nan
    let milliseconds = JSNumber.isTruthy(parsed) ? parsed : 4000
    let bounded = min(max(milliseconds, -1e15), 1e15)
    return MCPEnvironment(boardFileForInstructions: location.boardFile, notifyWait: .milliseconds(bounded))
  }
}

public struct MCPServer: Sendable {
  let store: TaskboardStore
  let environment: MCPEnvironment
  /// What `initialize` told us about the client. The reference keeps no session state; only `set_context` reads this.
  private let client = ClientSession()

  public init(store: TaskboardStore, environment: MCPEnvironment) {
    self.store = store
    self.environment = environment
  }

  /// Reads stdin chunks until EOF; every non-blank line is handled like the reference's `handleLine`, at EOF the
  /// server waits for the in-flight requests, flushes, returns.
  ///
  /// Why chunks and not bytes: Node's readline emits all the lines of one `data` chunk in one synchronous loop, and
  /// every `await` in a handler resumes only after that loop. So within a chunk the replies that need no `await`
  /// (parse error, invalid request, method not found) are written first, then the replies of `initialize`, `ping`,
  /// `tools/list` and of a `tools/call` that fails its argument checks, in line order, then the replies of the
  /// tool calls in completion order (concurrent, like the reference). The goldens record exactly that order.
  public func run(chunks: some AsyncSequence<[UInt8], any Error> & Sendable, output: some LineSink) async throws {
    var splitter = LineSplitter()
    try await withThrowingTaskGroup(of: Void.self) { group in
      for try await chunk in chunks { await handle(splitter.feed(chunk), output: output, in: &group) }
      if let last = splitter.finish() { await handle([last], output: output, in: &group) }
      try await group.waitForAll()
    }
  }

  private func handle(
    _ lines: [JSString], output: some LineSink, in group: inout ThrowingTaskGroup<Void, any Error>
  ) async {
    var ordered: [JSString] = []
    var calls: [PendingCall] = []
    for line in lines where !line.trim().isEmpty {
      switch classify(line) {
      case .silent: break
      case .immediate(let reply): await output.write(reply)
      case .ordered(let reply): if let reply { ordered.append(reply) }
      case .toolCall(let call): calls.append(call)
      }
    }
    for reply in ordered { await output.write(reply) }
    for call in calls {
      group.addTask {
        let result = await execute(call.tool, call.arguments, store: store, env: environment, client: call.client)
        if let id = call.id { await output.write(Self.encode(["id": id, "result": result])) }
      }
    }
  }

  /// `handleLine` up to its first `await`.
  func classify(_ line: JSString) -> Handling {
    let message: JSONValue
    do {
      message = try JSON.parse(line)
    } catch {
      return .immediate(Self.encodeError(id: .null, code: -32700, message: "Parse error"))
    }
    // `!msg || typeof msg !== 'object' || typeof msg.method !== 'string'`
    guard case .object(let object) = message, case .string(let methodName)? = object["method"] else {
      if case .object(let object) = message, let id = object["id"] {
        return .immediate(Self.encodeError(id: id, code: -32600, message: "Invalid Request"))
      }
      return .silent
    }
    // isRequest = id !== undefined && id !== null. (`nil` would be `.null` for a `JSONValue`, so no flatMap here.)
    var id: JSONValue?
    if let raw = object["id"], !raw.isNull { id = raw }
    guard let method = Method(rawValue: methodName.string) else {
      guard let id else { return .silent }
      return .immediate(Self.encodeError(id: id, code: -32601, message: "Method not found: " + methodName))
    }
    let params = object["params"]
    switch method {
    case .initialize:
      client.record(initializeParams: params)
      return .ordered(id.map { Self.encode(["id": $0, "result": initializeResult(params)]) })
    case .ping: return .ordered(id.map { Self.encode(["id": $0, "result": [:]]) })
    case .toolsList:
      return .ordered(
        id.map { Self.encode(["id": $0, "result": ["tools": .array(ToolName.allCases.map(\.listing))]]) })
    case .toolsCall:
      do {
        let (tool, arguments) = try prepareCall(params)
        return .toolCall(PendingCall(id: id, tool: tool, arguments: arguments, client: client.name))
      } catch let failure {
        return .ordered(id.map { Self.encodeError(id: $0, code: failure.code, message: failure.message) })
      }
    }
  }

  /// `callTool` up to its first `await`: the tool lookup and the `arguments` check, whose failures are JSON-RPC
  /// errors (-32602), evaluated before the MCP-off gate.
  func prepareCall(_ params: JSONValue?) throws(RPCFailure) -> (ToolName, JSObject) {
    let name = params?["name"]
    guard case .string(let text)? = name, let tool = ToolName(rawValue: text.string) else {
      // `Unknown tool: ${params?.name}` (ToString of any value; a TypeError there becomes -32603)
      let described: JSString
      do {
        described = try name?.jsToString() ?? "undefined"
      } catch {
        throw RPCFailure(code: -32603, message: error.message)
      }
      throw RPCFailure(code: -32602, message: "Unknown tool: " + described)
    }
    switch params?["arguments"] {
    case nil, .null?: return (tool, JSObject())
    case .object(let object)?: return (tool, object)
    default: throw RPCFailure(code: -32602, message: "arguments must be an object")
    }
  }

  /// The one JSON-RPC line: `JSON.stringify({jsonrpc: '2.0', ...message})`.
  static func encode(_ message: JSONValue) -> JSString {
    var object = JSObject()
    object["jsonrpc"] = "2.0"
    if case .object(let fields) = message { for (key, value) in fields.entries { object[key] = value } }
    return JSON.stringify(.object(object))
  }

  static func encodeError(id: JSONValue, code: Int, message: JSString) -> JSString {
    encode(["id": id, "error": ["code": .number(Double(code)), "message": .string(message)]])
  }
}

/// What the reference does with one line, split by WHEN it replies (see `MCPServer.run`).
enum Handling {
  /// No reply.
  case silent
  /// Replied synchronously by the reference: written first.
  case immediate(JSString)
  /// Replied after one `await` (a microtask): written after the chunk's immediate replies, in line order.
  case ordered(JSString?)
  /// A `tools/call` that passed its argument checks: concurrent work, the reply comes when it finishes.
  case toolCall(PendingCall)
}

struct PendingCall: Sendable {
  /// nil for a notification (`id` absent or null): the call still runs, nothing is answered.
  let id: JSONValue?
  let tool: ToolName
  let arguments: JSObject
  /// The client name as of this line, so a call is never attributed to an `initialize` that came after it.
  let client: JSString
}

enum Method: String {
  case initialize, ping
  case toolsList = "tools/list"
  case toolsCall = "tools/call"
}

struct RPCFailure: Error {
  let code: Int
  let message: JSString
}

/// The client name of the last `initialize` (`clientInfo.name`), bounded; empty until one arrives or when it names no
/// one. Written while a chunk is classified in line order, read there too, so the Mutex is only for crossing tasks.
final class ClientSession: Sendable {
  private let current = Mutex<JSString>("")

  var name: JSString { current.withLock { $0 } }

  func record(initializeParams params: JSONValue?) {
    let raw = params?["clientInfo"]?["name"]?.stringValue ?? ""
    current.withLock { $0 = ClientName.bounded(raw) }
  }
}

/// A client name is untrusted text that ends up in a file the owner reads, so it is one short line.
enum ClientName {
  static let maxLength = 64

  /// Line terminators removed, trimmed, at most 64 UTF-16 units (never ending in half a surrogate pair).
  static func bounded(_ raw: JSString) -> JSString {
    let oneLine = JSString(units: raw.units.filter { !isLineTerminator($0) }).trim()
    guard oneLine.length > maxLength else { return oneLine }
    var units = oneLine.units.prefix(maxLength)
    if let last = units.last, (0xD800...0xDBFF).contains(last) { units.removeLast() }
    return JSString(units: units).trim()
  }

  /// ECMA-262 LineTerminator: LF, CR, U+2028, U+2029.
  private static func isLineTerminator(_ unit: UInt16) -> Bool {
    unit == 0x0A || unit == 0x0D || unit == 0x2028 || unit == 0x2029
  }
}

/// Splits stdin like Node readline on "\n" (and strips one trailing "\r"), but NOT on a lone "\r" and NOT on
/// U+2028/U+2029 (divergence D1: the reference's readline splits a JSON line containing a raw U+2028, which
/// `JSON.stringify` emits, into two parse errors and never answers).
struct LineSplitter {
  private var pending: [UInt8] = []

  /// Appends `chunk` and returns the lines it completed.
  mutating func feed(_ chunk: [UInt8]) -> [JSString] {
    var lines: [JSString] = []
    var start = chunk.startIndex
    for index in chunk.indices where chunk[index] == 0x0A {
      pending.append(contentsOf: chunk[start..<index])
      lines.append(takeLine())
      start = index + 1
    }
    pending.append(contentsOf: chunk[start...])
    return lines
  }

  /// At EOF: readline emits an unterminated last line.
  mutating func finish() -> JSString? { pending.isEmpty ? nil : takeLine() }

  private mutating func takeLine() -> JSString {
    if pending.last == 0x0D { pending.removeLast() }
    defer { pending.removeAll(keepingCapacity: true) }
    return JSString(utf8Decoding: pending)
  }
}

extension MCPServer {
  func initializeResult(_ params: JSONValue?) -> JSONValue {
    let asked = params?["protocolVersion"]?.stringValue
    let version =
      asked.flatMap { ServerText.supportedProtocols.contains($0) ? $0 : nil } ?? ServerText.supportedProtocols[0]
    return [
      "protocolVersion": .string(version),
      "capabilities": ["tools": [:]],
      "serverInfo": ServerText.serverInfo,
      "instructions": .string(ServerText.instructions(boardFile: JSString(environment.boardFileForInstructions))),
    ]
  }
}
