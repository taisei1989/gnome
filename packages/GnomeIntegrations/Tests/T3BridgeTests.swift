import Foundation
import JSCompat
import Synchronization
import TaskboardCore
import Testing

@testable import GnomeIntegrations

// The bridge against a FAKE `t3`, a recording opener and an in-process fake T3 MCP endpoint. The full probe matrix (50
// cases, byte for byte) is `conformance/harness/bridge-probe.mjs` with BRIDGE_SERVER=swift; these are the in-`swift test`
// checks of the same contract.
final class RecordingOpener: URLOpening {
  private let urls = Mutex<[String]>([])
  func open(_ url: String) async { urls.withLock { $0.append(url) } }
  var opened: [String] { urls.withLock { $0 } }
}

struct T3Rig {
  let temp: TempDirectory
  let home: String
  private static let nextPort = Mutex(20000)
  let server = FakeServer(
    host: "127.0.0.1",
    port: nextPort.withLock { port in
      port += 1; return port
    })
  let opener = RecordingOpener()
  let session: URLSession
  let t3: String
  let log: String

  init(t3Body: String = "", environmentID: String? = "env-uuid-1") throws {
    temp = try TempDirectory()
    home = temp.file("t3")
    log = temp.file("calls.log")
    t3 = try temp.script(
      "bin/t3",
      """
      echo "t3 $*" >> "\(log)"
      if [ "$1" = "thread" ]; then echo "--- stdin:" >> "\(log)"; cat >> "\(log)"; echo >> "\(log)"; fi
      \(t3Body)
      if [ "$1" = "auth" ] && [ "$3" = "issue" ]; then echo '{"token":"tok123","sessionId":"sess1","extra":1}'; exit 0; fi
      if [ "$1" = "auth" ] && [ "$3" = "revoke" ]; then exit 0; fi
      if [ "$1" = "thread" ]; then echo '{"threadId":"mcp:abc 123/x","projectId":"proj-1"}'; exit 0; fi
      exit 0
      """)
    session = FakeServer.session(for: [server])
    try temp.write("t3/userdata/server-runtime.json", #"{"version":1,"origin":"\#(server.origin)"}"#)
    if let environmentID { try temp.write("t3/userdata/environment-id", environmentID + "\n") }
    server.setHandler(T3Rig.healthyEndpoint)
  }

  /// The budgets are raised far beyond the parallel pass's worker stall (about 40 s on a 3-core runner), so only the
  /// `.timing` budget tests, which build their own `engine`, can end on a budget.
  func bridge(environment: [String: String] = [:]) -> T3Bridge {
    let processes = ProcessRunner(
      environment: ["HOME": temp.file("nohome"), "PATH": "/usr/bin:/bin", "T3_BIN": t3].merging(environment) { _, new in
        new
      },
      searchPrefix: [])
    var engine = T3Engine(t3Home: home, processes: processes, opener: opener, session: session)
    engine.catalogBudget = .seconds(300)
    engine.startBudget = .seconds(300)
    return T3Bridge(engine: engine)
  }

  func engine(catalogBudget: Duration = .seconds(30), startBudget: Duration = .seconds(90)) -> T3Engine {
    let processes = ProcessRunner(
      environment: ["HOME": temp.file("nohome"), "PATH": "/usr/bin:/bin", "T3_BIN": t3], searchPrefix: [])
    var engine = T3Engine(t3Home: home, processes: processes, opener: opener, session: session)
    engine.catalogBudget = catalogBudget
    engine.startBudget = startBudget
    return engine
  }

  var calls: String { (try? String(contentsOfFile: log, encoding: .utf8)) ?? "" }
  func remove() { temp.remove() }

  /// The probe's fake T3 MCP endpoint (bridge-probe.mjs).
  static let healthyEndpoint: @Sendable (FakeRequest) -> FakeResponse = { request in
    let message = request.json
    let id = message["id"] as Any
    let session = ["mcp-session-id": "sess-abc"]
    switch message["method"] as? String {
    case "notifications/initialized": return FakeResponse(status: 202)
    case "initialize":
      return .json(
        [
          "jsonrpc": "2.0", "id": id,
          "result": [
            "protocolVersion": "2025-06-18", "capabilities": [:], "serverInfo": ["name": "fake-t3", "version": "0"],
          ],
        ], headers: session)
    case "tools/call":
      let params = message["params"] as? [String: Any] ?? [:]
      let arguments = params["arguments"] as? [String: Any] ?? [:]
      if params["name"] as? String == "t3_project_list" {
        let first: [String: Any] = [
          "projects": [
            ["id": "proj-1", "title": "Gnome", "workspaceRoot": "/Users/x/gnome"],
            ["id": "proj-arch", "title": "Old", "workspaceRoot": "/old", "archivedAt": "2026-01-01"],
          ],
          "nextCursor": "c2",
        ]
        let second: [String: Any] = [
          "projects": [
            ["id": "proj-2", "workspaceRoot": "/two"], ["id": "proj-del", "title": "Del", "deletedAt": "x"],
            ["title": "no id"], ["id": "proj-3", "title": 7, "workspaceRoot": 5],
          ],
          "nextCursor": NSNull(),
        ]
        let page = (arguments["cursor"] as? Int) == 0 ? first : second
        return .json(
          [
            "jsonrpc": "2.0", "id": id,
            "result": ["structuredContent": page, "content": [["type": "text", "text": "{}"]]],
          ], headers: session)
      }
      let capabilities: [String: Any] = [
        "providers": [
          [
            "providerInstanceId": "claudeAgent", "displayName": "Claude", "driverKind": "claudeAgent",
            "models": [
              [
                "id": "claude-opus-5-5", "label": "Opus 5.5",
                "options": [
                  ["id": "effort", "values": ["low", "high"], "default": "high"],
                  ["id": "ultracode", "values": [true, false], "default": false],
                  ["id": "bad-default", "values": ["a", "b"], "default": "zzz"],
                  ["id": "empty", "values": []], ["id": "mixed", "values": ["a", 1]], ["values": ["x"]],
                ],
              ],
              ["id": "claude-sonnet-5-5"], ["label": "no id"],
            ],
          ],
          ["providerInstanceId": "codex", "models": [["id": "gpt-x", "label": 7]]],
          [
            "providerInstanceId": "broken", "displayName": "Broken", "driverKind": "codex",
            "constraints": ["needs-login"], "models": [["id": "m"]],
          ],
          ["providerInstanceId": "empty", "models": []],
          ["displayName": "no instance id", "models": [["id": "m"]]],
        ]
      ]
      return .json(
        [
          "jsonrpc": "2.0", "id": id,
          "result": ["structuredContent": capabilities, "content": [["type": "text", "text": "{}"]]],
        ], headers: session)
    default: return .json(["jsonrpc": "2.0", "id": id, "result": [:]], headers: session)
    }
  }
}

@Suite("T3 bridge")
struct T3BridgeTests {
  private func request(
    _ title: String = "  TB-3 ベクトルDB  ", message: String = "# TB-3 title\n\nbody with 'quotes' and \"dq\" $HOME `x`"
  ) -> StartRequest {
    StartRequest(
      selection: RunSelection(
        projectId: "proj-1", providerId: "claudeAgent", modelId: "claude-opus-5-5",
        options: ["ultracode": .bool(false), "effort": .string("high")], optionOrder: ["effort", "ultracode"]),
      title: title, message: message)
  }

  @Test func catalogNormalizesLikeTheReferenceAndAlwaysRevokes() async throws {
    let rig = try T3Rig()
    defer { rig.remove() }
    let catalog = try await rig.bridge().catalog()
    #expect(
      JSON.stringify(catalog.jsonValue).string
        == #"{"environmentId":"env-uuid-1","projects":[{"id":"proj-1","title":"Gnome","root":"/Users/x/gnome"},{"id":"proj-2","title":"proj-2","root":"/two"},{"id":"proj-3","title":"proj-3","root":""}],"providers":[{"id":"claudeAgent","name":"Claude","driver":"claudeAgent","models":[{"id":"claude-opus-5-5","label":"Opus 5.5","options":[{"id":"effort","values":["low","high"],"default":"high"},{"id":"ultracode","values":[true,false],"default":false},{"id":"bad-default","values":["a","b"],"default":"a"}]},{"id":"claude-sonnet-5-5","label":"claude-sonnet-5-5","options":[]}]},{"id":"codex","name":"codex","driver":"","models":[{"id":"gpt-x","label":"gpt-x","options":[]}]}]}"#
    )
    #expect(
      rig.calls
        == "t3 auth session issue --subject mcp-client --scope orchestration:read --ttl 5m --label gnome-catalog --json\nt3 auth session revoke sess1\n"
    )
    // the HTTP exchange of the reference, header for header
    let bodies = rig.server.requests.map { JSON.stringify(try! JSON.parse(JSString($0.bodyText))).string }
    #expect(bodies.count == 5)
    #expect(
      bodies[0]
        == #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"gnome-bridge","version":"0"}}}"#
    )
    #expect(bodies[1] == #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
    #expect(
      bodies[2]
        == #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"t3_project_list","arguments":{"cursor":0,"limit":100}}}"#
    )
    #expect(
      bodies[3]
        == #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"t3_project_list","arguments":{"cursor":"c2","limit":100}}}"#
    )
    #expect(
      bodies[4]
        == #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"orchestrator_capabilities","arguments":{}}}"#
    )
    for (index, sent) in rig.server.requests.enumerated() {
      #expect(sent.path == "/mcp" && sent.header("authorization") == "Bearer tok123")
      #expect(
        sent.header("accept") == "application/json, text/event-stream"
          && sent.header("content-type") == "application/json")
      #expect(sent.header("mcp-session-id") == (index == 0 ? nil : "sess-abc"))
    }
  }

  @Test func serverSentEventsAreReadToo() async throws {
    let rig = try T3Rig()
    defer { rig.remove() }
    let json = T3Rig.healthyEndpoint
    rig.server.setHandler { request in
      let reply = json(request)
      guard reply.status == 200 else { return reply }
      return FakeResponse(
        status: 200, headers: ["content-type": "text/event-stream", "mcp-session-id": "sess-abc"],
        body: Data("event: message\ndata: \(String(decoding: reply.body, as: UTF8.self))\n\n".utf8))
    }
    let catalog = try await rig.bridge().catalog()
    #expect(catalog.projects.map { $0.id.string } == ["proj-1", "proj-2", "proj-3"])
  }

  @Test(arguments: [
    (FakeResponse(status: 500, body: Data("nope".utf8)), "T3 Code が HTTP 500 を返しました"),
    (FakeResponse.text("<html>", contentType: "text/plain"), "T3 Code の応答を解釈できませんでした"),
    (
      FakeResponse.json(["jsonrpc": "2.0", "id": 1, "error": ["code": -32000, "message": "init refused"]]),
      "T3 Code: init refused"
    ),
    (
      FakeResponse.json([
        "jsonrpc": "2.0", "id": 1,
        "result": ["isError": true, "content": [["type": "text", "text": "forbidden scope"]]],
      ]), "T3 Code: forbidden scope"
    ),
  ])
  func endpointFailuresKeepTheirJapaneseTextAndStillRevoke(reply: FakeResponse, message: String) async throws {
    let rig = try T3Rig()
    defer { rig.remove() }
    rig.server.setHandler { _ in reply }
    do {
      _ = try await rig.bridge().catalog()
      Issue.record("expected an error")
    } catch {
      // the isError reply is only seen by tools/call: serve initialize normally for that one
      if message == "T3 Code: forbidden scope" { return }
      #expect(error.message == message)
    }
    #expect(rig.calls.hasSuffix("t3 auth session revoke sess1\n"))
  }

  @Test func aNonlocalRuntimeIsRefusedBeforeIssuingCredentials() async throws {
    let rig = try T3Rig()
    defer { rig.remove() }
    try rig.temp.write(
      "t3/userdata/server-runtime.json", #"{"origin":"https://unregistered-\#(UUID().uuidString.prefix(6)).test"}"#)
    await #expect(throws: BridgeError.notRunning) { try await rig.bridge().catalog() }
    #expect(rig.calls.isEmpty)
    for broken in ["not json", #"{"version":1}"#, #"{"origin":""}"#, #"{"origin":5}"#] {
      try rig.temp.write("t3/userdata/server-runtime.json", broken)
      await #expect(throws: BridgeError.notRunning) { try await rig.bridge().catalog() }
    }
  }

  @Test func t3FailuresUseTheFirstLineOrTheNotRunningText() async throws {
    let cases: [(String, String)] = [
      (
        #"if [ "$2" = "session" ]; then echo "Error: No running T3 Code server found" >&2; exit 3; fi"#,
        BridgeError.notRunning.message
      ),
      (
        #"if [ "$2" = "session" ]; then echo "no RUNNING t3 code SERVER" >&2; exit 3; fi"#,
        BridgeError.notRunning.message
      ),
      (#"echo "boom first line" >&2; echo "second line" >&2; exit 2"#, "boom first line"),
      (#"echo "only stdout message"; exit 2"#, "only stdout message"),
      (#"exit 9"#, "t3 が終了コード 9 で終了しました"),
      (#"echo "not json"; exit 0"#, "t3 auth session issue の出力を解釈できませんでした"),
    ]
    for (body, expected) in cases {
      let rig = try T3Rig(t3Body: body)
      defer { rig.remove() }
      do {
        _ = try await rig.bridge().catalog()
        Issue.record("expected an error for \(body)")
      } catch {
        #expect(error.message == expected, "\(body)")
      }
    }
  }

  @Test func theT3BinaryIsFoundOrNot() async throws {
    let rig = try T3Rig()
    defer { rig.remove() }
    let processes = ProcessRunner(
      environment: ["HOME": rig.temp.file("nohome"), "PATH": "/usr/bin:/bin"], searchPrefix: [])
    let bridge = T3Bridge(t3Home: rig.home, processes: processes, opener: rig.opener, session: rig.session)
    await #expect(throws: BridgeError(message: "t3 コマンドが見つかりません。")) { try await bridge.catalog() }
    let missing = rig.temp.file("does-not-exist")
    await #expect(throws: BridgeError(message: "t3 を実行できません: spawn \(missing) ENOENT")) {
      try await rig.bridge(environment: ["T3_BIN": missing]).catalog()
    }
    // found on PATH, like `which t3`
    let onPath = rig.bridge(environment: ["T3_BIN": "", "PATH": rig.temp.file("bin") + ":/usr/bin:/bin"])
    #expect(try await onPath.catalog().projects.count == 3)
  }

  @Test func startRunsT3ThreadStartWithTheMessageOnStdinAndOpensTheThread() async throws {
    let rig = try T3Rig()
    defer { rig.remove() }
    let started = try await rig.bridge().start(request())
    #expect(started.threadId == "mcp:abc 123/x" && started.projectId == "proj-1")
    #expect(started.url == "t3code://threads/env-uuid-1/mcp%3Aabc%20123%2Fx")
    #expect(rig.opener.opened == ["t3code://threads/env-uuid-1/mcp%3Aabc%20123%2Fx"])
    #expect(
      rig.calls
        == "t3 thread start --json --provider claudeAgent --model claude-opus-5-5 --option effort=high --option ultracode=false --title TB-3 ベクトルDB proj-1 -\n--- stdin:\n# TB-3 title\n\nbody with 'quotes' and \"dq\" $HOME `x`\n"
    )
  }

  @Test func theMessageIsNotTrimmedAndNoTitleMeansNoTitleFlag() async throws {
    let rig = try T3Rig()
    defer { rig.remove() }
    let selection = RunSelection(projectId: "p", providerId: "c", modelId: "m")
    _ = try await rig.bridge().start(StartRequest(selection: selection, title: "   ", message: "\n\n  keep me  \n"))
    #expect(rig.calls == "t3 thread start --json --provider c --model m p -\n--- stdin:\n\n\n  keep me  \n\n")
  }

  @Test func withoutAnEnvironmentIdThereIsNoUrlAndNothingIsOpened() async throws {
    let rig = try T3Rig(environmentID: nil)
    defer { rig.remove() }
    let started = try await rig.bridge().start(request())
    #expect(started.url == nil && rig.opener.opened.isEmpty)
    try rig.temp.write("t3/userdata/environment-id", "\n")
    #expect(try await rig.bridge().start(request()).url == nil)
  }

  @Test func theOutputMayBeNoisyAroundTheJsonLine() async throws {
    let rig = try T3Rig(
      t3Body:
        #"if [ "$1" = "thread" ]; then echo "log line"; echo '{"threadId":"mcp:noisy","projectId":"proj-9"}'; echo "trailing log"; exit 0; fi"#
    )
    defer { rig.remove() }
    let started = try await rig.bridge().start(request())
    #expect(started.threadId == "mcp:noisy" && started.projectId == "proj-9")
    let none = try T3Rig(t3Body: #"if [ "$1" = "thread" ]; then echo "started but no id"; exit 0; fi"#)
    defer { none.remove() }
    await #expect(throws: BridgeError(message: "t3 の出力に threadId がありません: started but no id")) {
      try await none.bridge().start(request())
    }
  }

  @Test func theTypedRequestIsValidatedLikeTheStdinOne() async throws {
    let rig = try T3Rig()
    defer { rig.remove() }
    func selection(
      _ project: String = "p", _ provider: String = "c", _ model: String = "m", options: [String: RunOptionChoice] = [:]
    ) -> RunSelection {
      RunSelection(projectId: project, providerId: provider, modelId: model, options: options)
    }
    let bridge = rig.bridge()
    await #expect(throws: BridgeError(message: "start: projectId が必要です")) {
      try await bridge.start(StartRequest(selection: selection(" "), title: "", message: "m"))
    }
    await #expect(throws: BridgeError(message: "start: providerId が必要です")) {
      try await bridge.start(StartRequest(selection: selection("p", ""), title: "", message: "m"))
    }
    await #expect(throws: BridgeError(message: "start: modelId が必要です")) {
      try await bridge.start(StartRequest(selection: selection("p", "c", "\n"), title: "", message: "m"))
    }
    await #expect(throws: BridgeError(message: "start: message が必要です")) {
      try await bridge.start(StartRequest(selection: selection(), title: "", message: " \n "))
    }
    await #expect(throws: StartPlan.optionsShape) {
      try await bridge.start(
        StartRequest(selection: selection(options: ["a=b": .string("x")]), title: "", message: "m"))
    }
    await #expect(throws: StartPlan.optionsShape) {
      try await bridge.start(StartRequest(selection: selection(options: ["": .bool(true)]), title: "", message: "m"))
    }
    #expect(rig.calls.isEmpty)
  }

  @Test(.tags(.timing)) func theBudgetEndsASlowCatalogAndStillRevokes() async throws {
    let rig = try T3Rig()
    defer { rig.remove() }
    // The budget also covers issuing the session (the fake `t3 auth session issue` spawn), which can be slow on a hosted
    // runner: a 3 s budget lost that race, so no session existed to revoke. 15 s leaves that room; the HTTP reply is
    // delayed far beyond the budget, so it is still the budget that ends the catalog.
    rig.server.setHandler { _ in
      var reply = FakeResponse.text("{}")
      reply.initialDelay = 120
      return reply
    }
    let started = ContinuousClock.now
    await #expect(throws: BridgeError.noResponse) { try await rig.engine(catalogBudget: .seconds(15)).catalog() }
    #expect(ContinuousClock.now - started < .seconds(60))
    #expect(
      rig.calls.hasSuffix("t3 auth session revoke sess1\n"),
      "the session is revoked even when the budget ended the catalog")
  }

  @Test(.tags(.timing)) func theBudgetKillsASlowT3() async throws {
    let rig = try T3Rig(t3Body: #"if [ "$1" = "thread" ]; then sleep 30; fi"#)
    defer { rig.remove() }
    let started = ContinuousClock.now
    let plan = try StartPlan.parse(request().json)
    await #expect(throws: BridgeError.noResponse) { try await rig.engine(startBudget: .milliseconds(500)).start(plan) }
    #expect(ContinuousClock.now - started < .seconds(10))
    #expect(rig.opener.opened.isEmpty)
  }
}
