// The T3 Code bridge: `t3-bridge.mjs` ported with its CLI contract intact. `catalog` asks the running T3 Code server for
// its projects and provider models; `start` begins a thread for a ticket and focuses it in the desktop app.
//
// UI-free on purpose: opening a URL (NSWorkspace) goes through the injected `URLOpening`, so this module never imports
// AppKit and the testhost can record instead of opening. The CLI contract (stdout JSON, first line of the error on
// stderr, exit code 1, every Japanese string verbatim) is `T3BridgeCLI`, proven by `conformance/harness/bridge-probe.mjs`
// run against `taskboard-testhost t3-bridge catalog|start`.
//
// MARK: Usage
//
//   // Run dialog
//   let bridge = T3Bridge(t3Home: "\(home)/.t3", processes: ProcessRunner(), opener: WorkspaceOpener())
//   let catalog = try await bridge.catalog()                                   // 30 s budget
//   let selection = reconcileRun(catalog, wanted: prefs.savedRunSelection)     // always valid or nil
//   let started = try await bridge.start(.init(selection: selection!, title: "TB-12 Fix", message: text))   // 90 s
//   try await store.apply(.recordRun("TB-12", started.runRecord(selection: selection!, at: now)))

internal import Darwin
public import Foundation
internal import JSCompat
internal import Synchronization
public import TaskboardCore

public struct StartRequest: Sendable {
  public let selection: RunSelection
  public let title: String
  public let message: String

  public init(selection: RunSelection, title: String, message: String) {
    self.selection = selection
    self.title = title
    self.message = message
  }
}

public struct StartedThread: Sendable {
  public let threadId: String
  public let projectId: String
  public let url: String?

  public init(threadId: String, projectId: String, url: String?) {
    self.threadId = threadId
    self.projectId = projectId
    self.url = url
  }

  /// `{...selection, threadId, projectId, url: url ?? '', at}`: validated by `Run(parsing:in:)` in
  /// the core when the `.recordRun` command is applied (v0.2.0 field name is `at`, not `startedAt`).
  /// Key order is the spread's: projectId, providerId, modelId, options, threadId, url, at.
  public func runRecord(selection: RunSelection, at: Timestamp) -> RunRecord {
    var options = JSObject()
    for (id, value) in selection.orderedOptions {
      switch value {
      case .string(let text): options[JSString(id)] = .string(JSString(text))
      case .bool(let flag): options[JSString(id)] = .bool(flag)
      }
    }
    var record = JSObject()
    record["projectId"] = .string(JSString(selection.projectId))
    record["providerId"] = .string(JSString(selection.providerId))
    record["modelId"] = .string(JSString(selection.modelId))
    record["options"] = .object(options)
    record["threadId"] = .string(JSString(threadId))
    record["projectId"] = .string(JSString(projectId))
    record["url"] = .string(JSString(url ?? ""))
    record["at"] = .string(at.raw)
    return RunRecord(raw: .object(record))
  }
}

/// Error text is shown verbatim in the run dialog (first line only), e.g.
/// "T3 Code が起動していません。アプリを開いてからやり直してください。", "t3 コマンドが見つかりません。".
public struct BridgeError: Error, Sendable, Hashable {
  public let message: String

  public init(message: String) { self.message = message }

  init(_ text: JSString) { message = text.string }
  init(_ text: String) { message = text }

  static let notRunning = BridgeError("T3 Code が起動していません。アプリを開いてからやり直してください。")
  /// The app's text for a bridge that did not answer within its budget (the reference's killed child).
  static let noResponse = BridgeError("T3 Code の応答がありませんでした")
  static let unparsableResponse = BridgeError("T3 Code の応答を解釈できませんでした")
}

public protocol T3Bridging: Sendable {
  func catalog() async throws(BridgeError) -> T3Catalog
  func start(_ request: StartRequest) async throws(BridgeError) -> StartedThread
}

/// Opens a URL in the user's session (`open` / NSWorkspace). The app injects the real one.
public protocol URLOpening: Sendable { func open(_ url: String) async }

/// catalog: server-runtime.json origin, then `t3 auth session issue --subject mcp-client --scope
/// orchestration:read --ttl 5m --label gnome-catalog --json`, then the HTTP MCP (initialize,
/// initialized, t3_project_list paged, orchestrator_capabilities; JSON or last SSE `data:` line),
/// ALWAYS revoking the session afterwards.
/// start: `t3 thread start --json --provider ... --model ... [--option id=v]... [--title ...] <project> -`
/// with the message on stdin gives the threadId, then url `t3code://threads/<enc env>/<enc thread>`, then `opener.open`.
public struct T3Bridge: T3Bridging {
  let engine: T3Engine

  /// `session` carries the HTTP MCP calls (default: a private ephemeral session; tests inject a fake transport).
  public init(t3Home: String, processes: ProcessRunner, opener: any URLOpening, session: URLSession? = nil) {
    engine = T3Engine(t3Home: t3Home, processes: processes, opener: opener, session: session ?? T3Engine.makeSession())
  }

  /// Tests wrap an engine whose budgets they chose: a test that is not about the budget raises it, because the parallel
  /// pass can stall every worker thread for about 40 s on a 3-core runner, longer than the 30 s catalog budget.
  init(engine: T3Engine) { self.engine = engine }

  public func catalog() async throws(BridgeError) -> T3Catalog { try await engine.catalog() }

  public func start(_ request: StartRequest) async throws(BridgeError) -> StartedThread {
    try await engine.start(try StartPlan.parse(request.json))
  }
}

// MARK: - The start request (parseStartRequest)

extension StartRequest {
  /// The request as the bridge's stdin JSON, so the typed API and the CLI share ONE validation.
  var json: JSONValue {
    var options = JSObject()
    for (id, value) in selection.orderedOptions {
      switch value {
      case .string(let text): options[JSString(id)] = .string(JSString(text))
      case .bool(let flag): options[JSString(id)] = .bool(flag)
      }
    }
    return [
      "projectId": .string(JSString(selection.projectId)), "providerId": .string(JSString(selection.providerId)),
      "modelId": .string(JSString(selection.modelId)), "options": .object(options),
      "title": .string(JSString(title)), "message": .string(JSString(message)),
    ]
  }
}

/// A validated `start` request: what `t3 thread start` is given.
struct StartPlan: Sendable {
  let projectId, providerId, modelId: JSString
  /// `--option id=value`, in JS object order.
  let options: [(id: JSString, value: RunOptionValue)]
  /// Trimmed; empty means no `--title`.
  let title: JSString
  /// NOT trimmed.
  let message: JSString

  static let optionsShape = BridgeError("start: options は {id: 文字列または真偽値} の形で指定してください")

  /// `parseStartRequest(text)` after `JSON.parse`. The order is part of the contract: the `options` check runs
  /// before any `need()` (and `null` input fails with the raw TypeError text), then projectId, providerId, modelId,
  /// message.
  static func parse(_ raw: JSONValue) throws(BridgeError) -> StartPlan {
    if raw.isNull { throw BridgeError("Cannot read properties of null (reading 'options')") }
    let given = raw["options"].nonNull ?? [:]
    guard case .object(let object) = given else { throw optionsShape }
    var entries: [(id: JSString, value: RunOptionValue)] = []
    for (key, value) in object.entries {
      guard !key.isEmpty, !key.includes("="), let option = Self.optionValue(value) else { throw optionsShape }
      entries.append((key, option))
    }
    func need(_ key: JSString) throws(BridgeError) -> JSString {
      guard let text = raw[key]?.stringValue, !text.isEmpty, !text.trim().isEmpty else {
        throw BridgeError("start: \(key.string) が必要です")
      }
      return text
    }
    let projectId = try need("projectId")
    let providerId = try need("providerId")
    let modelId = try need("modelId")
    let title = raw["title"]?.stringValue?.trim() ?? ""
    let message = try need("message")
    return StartPlan(
      projectId: projectId, providerId: providerId, modelId: modelId, options: entries, title: title, message: message)
  }

  private static func optionValue(_ value: JSONValue) -> RunOptionValue? {
    switch value {
    case .string(let text): .string(text)
    case .bool(let flag): .bool(flag)
    default: nil
    }
  }
}

// MARK: - The engine

/// Budgets of the reference's `runBridge`: the app killed the bridge after 30 s (catalog) and 90 s (start).
struct T3Engine: Sendable {
  let t3Home: String
  let processes: ProcessRunner
  let opener: any URLOpening
  let session: URLSession
  var catalogBudget: Duration = .seconds(30)
  var startBudget: Duration = .seconds(90)

  init(t3Home: String, processes: ProcessRunner, opener: any URLOpening, session: URLSession) {
    self.t3Home = t3Home
    self.processes = processes
    self.opener = opener
    self.session = session
  }

  static func makeSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.connectionProxyDictionary = [
      "HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0, "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0,
    ]
    configuration.urlCredentialStorage = nil
    configuration.httpCookieStorage = nil
    configuration.httpShouldSetCookies = false
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    return URLSession(configuration: configuration)
  }

  // MARK: Files

  private func userdata(_ name: String) -> String { "\(t3Home)/userdata/\(name)" }

  /// `(await fs.readFile(file, 'utf8')).trim()`, nil when it cannot be read.
  private func readText(_ file: String) -> JSString? {
    var info = stat()
    guard stat(file, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
      let data = FileManager.default.contents(atPath: file)
    else { return nil }
    return JSString(utf8Decoding: data).trim()
  }

  private func serverOrigin() throws(BridgeError) -> JSString {
    guard let text = readText(userdata("server-runtime.json")),
      let json = try? JSON.parse(text),
      let origin = json["origin"]?.stringValue, !origin.isEmpty
    else { throw .notRunning }
    return origin
  }

  /// `$T3_BIN` as is, else the first executable `t3` in `$PATH`, `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`.
  private func findT3() throws(BridgeError) -> String {
    if let bin = processes.environment["T3_BIN"], !bin.isEmpty { return bin }
    let directories =
      (processes.environment["PATH"] ?? "").split(separator: ":", omittingEmptySubsequences: true).map(String.init)
      + processes.searchPrefix
    for directory in directories {
      let file = "\(directory)/t3"
      if access(file, X_OK) == 0 { return file }
    }
    throw BridgeError("t3 コマンドが見つかりません。")
  }

  // MARK: t3

  private func t3(_ arguments: [String], input: String? = nil, deadline: Deadline) async throws(BridgeError) -> JSString
  {
    let file = try findT3()
    let outcome = await processes.run(file, arguments, stdin: input, timeout: deadline.remaining)
    if let failure = outcome.launchFailure { throw BridgeError("t3 を実行できません: spawn \(file) \(failure)") }
    if outcome.timedOut { throw .noResponse }
    let stdout = JSString(outcome.stdout)
    guard outcome.code == 0 else {
      let stderr = JSString(outcome.stderr)
      if JS.containsIgnoringASCIICase(stderr + "\n" + stdout, "No running T3 Code server") { throw .notRunning }
      let first = JS.firstLine(stderr)
      if !first.isEmpty { throw BridgeError(first) }
      let second = JS.firstLine(stdout)
      if !second.isEmpty { throw BridgeError(second) }
      throw BridgeError("t3 が終了コード \(outcome.code) で終了しました")
    }
    return stdout
  }

  // MARK: catalog

  func catalog() async throws(BridgeError) -> T3Catalog {
    try await Budget.run(catalogBudget) { deadline throws(BridgeError) in try await self.catalogBody(deadline) }
  }

  private func catalogBody(_ deadline: Deadline) async throws(BridgeError) -> T3Catalog {
    let url = try endpoint(origin: serverOrigin())
    let issued = try await issueReadToken(deadline)
    let result: T3Catalog
    do {
      result = try await readCatalog(url: url, token: issued.token)
    } catch {
      await revoke(issued.sessionID)
      throw error
    }
    await revoke(issued.sessionID)
    return result
  }

  private func issueReadToken(_ deadline: Deadline) async throws(BridgeError) -> (token: String, sessionID: String) {
    let out = try await t3(
      [
        "auth", "session", "issue", "--subject", "mcp-client", "--scope", "orchestration:read", "--ttl", "5m",
        "--label", "gnome-catalog", "--json",
      ], deadline: deadline)
    guard let issued = try? JSON.parse(out), let token = issued["token"]?.stringValue, !token.isEmpty,
      let sessionID = issued["sessionId"]?.stringValue, !sessionID.isEmpty
    else { throw BridgeError("t3 auth session issue の出力を解釈できませんでした") }
    return (token.string, sessionID.string)
  }

  /// `t3 auth session revoke <id>`, errors ignored; runs detached so a cancelled catalog still revokes.
  private func revoke(_ sessionID: String) async {
    guard let file = try? findT3() else { return }
    let processes = processes
    await Task.detached {
      _ = await processes.run(file, ["auth", "session", "revoke", sessionID], timeout: .seconds(10))
    }.value
  }

  /// The runtime file selects a local port. Normalize localhost to a numeric peer before issuing the bearer.
  private func endpoint(origin: JSString) throws(BridgeError) -> URL {
    guard let base = JSURL(origin) else { throw BridgeError("Invalid URL") }
    guard var parts = URLComponents(string: base.href.string),
      parts.scheme == "http" || parts.scheme == "https", parts.user == nil, parts.password == nil,
      let host = parts.host, ["127.0.0.1", "[::1]", "localhost"].contains(host),
      parts.port.map({ (1...65535).contains($0) }) ?? true
    else { throw .notRunning }
    if host == "localhost" { parts.host = "127.0.0.1" }
    parts.path = "/mcp"
    parts.query = nil
    parts.fragment = nil
    guard let url = parts.url else { throw .notRunning }
    return url
  }

  private func readCatalog(url: URL, token: String) async throws(BridgeError) -> T3Catalog {
    let client = MCPHTTPSession(endpoint: url, clientName: "gnome-bridge", bearer: { token }, session: session)
    var projects: [JSONValue] = []
    var cursor: JSONValue? = .number(0)
    var pages = 0
    while let current = cursor, !current.isNull, pages < 1000 {
      pages += 1
      let page = try await call(client, "t3_project_list", ["cursor": current, "limit": 100])
      projects.append(contentsOf: page["projects"]?.arrayValue ?? [])
      cursor = page["nextCursor"]
    }
    let capabilities = try await call(client, "orchestrator_capabilities", [:])
    return T3Catalog.normalized(
      environmentID: readText(userdata("environment-id")).flatMap { $0.isEmpty ? nil : $0 }, projects: projects,
      providers: capabilities["providers"]?.arrayValue ?? [])
  }

  private func call(_ client: MCPHTTPSession, _ name: String, _ arguments: JSONValue) async throws(BridgeError)
    -> JSONValue
  {
    let result: MCPHTTPSession.ToolResult
    do {
      result = try await client.callTool(name, arguments: arguments)
    } catch {
      switch error {
      case .unreachable: throw .notRunning
      case .unauthorized: throw BridgeError("T3 Code が HTTP 401 を返しました")
      case .http(let status): throw BridgeError("T3 Code が HTTP \(status) を返しました")
      case .malformed: throw .unparsableResponse
      case .rpc(let message): throw BridgeError("T3 Code: \(message)")
      case .sessionExpired: throw BridgeError("T3 Code が HTTP 404 を返しました")
      }
    }
    if result.isError { throw BridgeError("T3 Code: \((result.firstText ?? JSString(name)).string)") }
    guard let payload = result.payload else { throw .unparsableResponse }
    return payload
  }

  // MARK: start

  func start(_ plan: StartPlan) async throws(BridgeError) -> StartedThread {
    try await Budget.run(startBudget) { deadline throws(BridgeError) in try await self.startBody(plan, deadline) }
  }

  private func startBody(_ plan: StartPlan, _ deadline: Deadline) async throws(BridgeError) -> StartedThread {
    var arguments = ["thread", "start", "--json", "--provider", plan.providerId.string, "--model", plan.modelId.string]
    for (id, value) in plan.options {
      let text: String
      switch value {
      case .string(let string): text = string.string
      case .bool(let flag): text = flag ? "true" : "false"
      }
      arguments += ["--option", "\(id.string)=\(text)"]
    }
    if !plan.title.isEmpty { arguments += ["--title", plan.title.string] }
    arguments += [plan.projectId.string, "-"]
    let stdout = try await t3(arguments, input: plan.message.string, deadline: deadline)
    let output = try Self.threadOutput(stdout)
    let url: JSString?
    if let environmentID = readText(userdata("environment-id")), !environmentID.isEmpty {
      guard let env = JS.encodeURIComponent(environmentID), let thread = JS.encodeURIComponent(output.threadID) else {
        throw BridgeError("URI malformed")
      }
      url = "t3code://threads/" + env + "/" + thread
    } else {
      url = nil
    }
    if let url { await opener.open(url.string) }
    return StartedThread(
      threadId: output.threadID.string, projectId: (output.projectID ?? plan.projectId).string, url: url?.string)
  }

  /// `parseThreadOutput`: the whole trimmed stdout, then each line that starts with `{` from the last to the first;
  /// the first that parses to an object with a non-empty string `threadId` wins.
  static func threadOutput(_ stdout: JSString) throws(BridgeError) -> (threadID: JSString, projectID: JSString?) {
    let lines = stdout.split("\n").map { $0.trim() }.filter { $0.startsWith("{") }.reversed()
    for text in [stdout.trim()] + lines {
      guard let value = try? JSON.parse(text), let threadID = value["threadId"]?.stringValue, !threadID.isEmpty else {
        continue
      }
      let project = value["projectId"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
      return (threadID, project)
    }
    throw BridgeError("t3 の出力に threadId がありません: \(JS.firstLine(stdout).string)")
  }
}

// MARK: - Budgets

/// A point in time an operation must finish by; the remaining time is what each child process may still use.
struct Deadline: Sendable {
  let end: ContinuousClock.Instant

  var remaining: Duration { max(end - .now, .milliseconds(1)) }
}

enum Budget {
  /// Runs `operation` with `budget`; when the budget ends first, the operation is cancelled (its child processes are
  /// killed, its cleanup still runs) and the result is "T3 Code の応答がありませんでした".
  static func run<T: Sendable>(
    _ budget: Duration, _ operation: @escaping @Sendable (Deadline) async throws(BridgeError) -> T
  ) async throws(BridgeError) -> T {
    let deadline = Deadline(end: .now + budget)
    let expired = ExpiryFlag()
    let work = Task { try await operation(deadline) }
    let timer = Task {
      try? await Task.sleep(for: budget)
      expired.set()
      work.cancel()
    }
    let result = await withTaskCancellationHandler {
      await work.result
    } onCancel: {
      work.cancel()
    }
    timer.cancel()
    if expired.isSet { throw .noResponse }
    switch result {
    case .success(let value): return value
    case .failure(let error): throw (error as? BridgeError) ?? .noResponse
    }
  }
}

final class ExpiryFlag: Sendable {
  private let flag = Mutex(false)
  func set() { flag.withLock { $0 = true } }
  var isSet: Bool { flag.withLock { $0 } }
}
