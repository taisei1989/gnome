import ConformanceKit
import Foundation
import JSCompat
import TaskboardCore
import TaskboardStore
import Testing

@testable import TaskboardMCP

/// Runs the production server in process over a temp directory.
struct Harness {
  let directory: String
  let store: TaskboardStore
  let server: MCPServer

  init(notifyWait: String? = "250", configure: (String) -> Void = { _ in }) {
    directory = NSTemporaryDirectory() + "gnome-mcp-test-" + UUID().uuidString
    try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    configure(directory)
    var env = ["TASKBOARD_FILE": directory + "/board.json"]
    if let notifyWait { env["TASKBOARD_NOTIFY_WAIT_MS"] = notifyWait }
    let location = StoreLocation.fromEnvironment(env)
    store = TaskboardStore(
      location: location, clock: FrozenClock(), zone: SystemTimeZone(identifier: "UTC"), random: FreezeLCG())
    server = MCPServer(store: store, environment: .fromProcess(env, location: location))
  }

  /// Feeds each element of `chunks` as one stdin chunk, closes stdin, returns the reply lines in arrival order.
  func run(chunks: [String]) async throws -> [String] {
    let sink = CollectingSink()
    let (stream, input) = AsyncThrowingStream.makeStream(of: [UInt8].self, throwing: (any Error).self)
    for chunk in chunks { input.yield(Array(chunk.utf8)) }
    input.finish()
    try await server.run(chunks: stream, output: sink)
    return await sink.lines
  }

  func run(_ lines: String...) async throws -> [String] {
    try await run(chunks: [lines.joined(separator: "\n") + "\n"])
  }

  func cleanup() { try? FileManager.default.removeItem(atPath: directory) }
}

func call(_ id: Int, _ name: String, _ arguments: String = "{}") -> String {
  #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"\#(name)","arguments":\#(arguments)}}"#
}

/// The numeric JSON-RPC id of a reply line.
func id(_ reply: String) -> Double? { (try? JSON.parse(JSString(reply)))?["id"]?.numberValue }

/// The `text` of a tool result's first content block.
func toolText(_ reply: String) -> String? {
  guard let value = try? JSON.parse(JSString(reply)),
    let text = value["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue
  else { return nil }
  return text.string
}

@Suite("Line framing")
struct FramingTests {
  @Test func splitsOnLineFeedAndStripsOneTrailingCarriageReturn() {
    var splitter = LineSplitter()
    #expect(splitter.feed(Array("a\r\nb\nc".utf8)).map(\.string) == ["a", "b"])
    #expect(splitter.feed(Array("d\n\n".utf8)).map(\.string) == ["cd", ""])  // a partial line carries over
    #expect(splitter.finish() == nil)
    var tail = LineSplitter()
    _ = tail.feed(Array("last".utf8))
    #expect(tail.finish()?.string == "last")  // an unterminated final line is still a line (readline emits it at EOF)
  }

  @Test func aLoneCarriageReturnAndUnicodeLineSeparatorsDoNotSplit() {
    // divergence D1: the reference (readline) splits on all of these
    var splitter = LineSplitter()
    let lines = splitter.feed(Array("a\rb\u{2028}c\u{2029}d\n".utf8)).map(\.string)
    #expect(lines == ["a\rb\u{2028}c\u{2029}d"])
  }

  @Test func multiByteCharactersSplitAcrossChunksAreDecodedWhole() {
    var splitter = LineSplitter()
    let bytes = Array("通知\n".utf8)
    #expect(splitter.feed(Array(bytes[0..<4])).isEmpty)
    #expect(splitter.feed(Array(bytes[4...])).map(\.string) == ["通知"])
  }

  @Test func aBOMAtTheStartOfALineIsAParseError() async throws {
    let h = Harness()
    defer { h.cleanup() }
    let replies = try await h.run("\u{FEFF}{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}")
    #expect(replies == [#"{"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":"Parse error"}}"#])
  }
}

@Suite("JSON-RPC classification")
struct RPCTests {
  @Test func parseErrorInvalidRequestAndMethodNotFound() async throws {
    let h = Harness()
    defer { h.cleanup() }
    let replies = try await h.run(
      "{nope", "5", "[]", #"{"id":1}"#, #"{"id":null}"#, #"{"id":2,"method":5}"#, #"{"method":5}"#,
      #"{"jsonrpc":"2.0","id":3,"method":"nope"}"#,
      #"{"jsonrpc":"2.0","method":"nope"}"#, #"{"jsonrpc":"2.0","id":4,"method":"constructor"}"#)
    #expect(
      replies == [
        #"{"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":"Parse error"}}"#,
        #"{"jsonrpc":"2.0","id":1,"error":{"code":-32600,"message":"Invalid Request"}}"#,
        #"{"jsonrpc":"2.0","id":null,"error":{"code":-32600,"message":"Invalid Request"}}"#,
        #"{"jsonrpc":"2.0","id":2,"error":{"code":-32600,"message":"Invalid Request"}}"#,
        #"{"jsonrpc":"2.0","id":3,"error":{"code":-32601,"message":"Method not found: nope"}}"#,
        // divergence D2
        #"{"jsonrpc":"2.0","id":4,"error":{"code":-32601,"message":"Method not found: constructor"}}"#,
      ])
  }

  @Test func idsAreEchoedThroughAJSONRoundTrip() async throws {
    let h = Harness()
    defer { h.cleanup() }
    let replies = try await h.run(
      #"{"id":1.0,"method":"ping"}"#, #"{"id":1e2,"method":"ping"}"#, #"{"id":-0,"method":"ping"}"#,
      #"{"id":12345678901234567890,"method":"ping"}"#, #"{"id":"a","id":"b","method":"ping"}"#,
      #"{"id":[1,2],"method":"ping"}"#,
      #"{"id":false,"method":"ping"}"#, #"{"id":0,"method":"ping"}"#, #"{"id":null,"method":"ping"}"#,
      #"{"method":"ping"}"#)
    let ids = replies.compactMap { try? JSON.parse(JSString($0))["id"] }.map { JSON.stringify($0).string }
    // null/absent ids get no reply
    #expect(ids == ["1", "100", "0", "12345678901234567000", "\"b\"", "[1,2]", "false", "0"])
  }

  @Test func initializeEchoesOnlySupportedProtocolVersions() async throws {
    let h = Harness()
    defer { h.cleanup() }
    let replies = try await h.run(
      #"{"id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05"}}"#,
      #"{"id":2,"method":"initialize","params":{"protocolVersion":"2099-01-01"}}"#,
      #"{"id":3,"method":"initialize","params":"abc"}"#,
      #"{"id":4,"method":"initialize"}"#, #"{"id":5,"method":"initialize","params":{"protocolVersion":20250618}}"#)
    let versions = replies.compactMap {
      try? JSON.parse(JSString($0))["result"]?["protocolVersion"]?.stringValue?.string
    }
    #expect(versions == ["2024-11-05", "2025-06-18", "2025-06-18", "2025-06-18", "2025-06-18"])
    let text = try #require(replies.first)
    #expect(text.contains("\"serverInfo\":{\"name\":\"taskboard\",\"version\":\"0.2.0\"}"))
    // D19: the statuses sentence lists all seven
    #expect(
      text.contains(
        "Kanban board stored at \(h.directory)/board.json. Statuses: backlog, todo, in_progress, in_review, done, canceled, duplicate. "
      ))
  }

  @Test func repliesThatNeedNoAwaitComeFirstThenTheOthersInLineOrder() async throws {
    let h = Harness()
    defer { h.cleanup() }
    // one chunk, like Node's readline loop: the synchronous replies (parse error, unknown method) overtake the awaited ones
    let replies = try await h.run(
      #"{"id":1,"method":"ping"}"#, #"{"id":2,"method":"nope"}"#, #"{"id":3,"method":"ping"}"#, "{garbage",
      call(4, "no_such_tool"))
    let ids = replies.compactMap { try? JSON.parse(JSString($0))["id"] }.map { JSON.stringify($0).string }
    #expect(ids == ["2", "null", "1", "3", "4"])
  }

  @Test func eachLineInItsOwnChunkIsAnsweredInOrder() async throws {
    let h = Harness()
    defer { h.cleanup() }
    let replies = try await h.run(chunks: [#"{"id":1,"method":"ping"}"# + "\n", #"{"id":2,"method":"nope"}"# + "\n"])
    #expect(replies.count == 2 && replies[0].contains("\"id\":1") && replies[1].contains("\"id\":2"))
  }

  @Test func theLastLineWithoutANewlineIsStillHandled() async throws {
    let h = Harness()
    defer { h.cleanup() }
    let replies = try await h.run(chunks: [#"{"id":1,"method":"ping"}"#])
    #expect(replies == [#"{"jsonrpc":"2.0","id":1,"result":{}}"#])
  }

  @Test func blankLinesAreIgnoredAndTooDeepNestingIsAParseError() async throws {
    let h = Harness()
    defer { h.cleanup() }
    let deep = String(repeating: "[", count: 200) + String(repeating: "]", count: 200)
    let replies = try await h.run("", "   ", "\t", "{\"id\":1,\"method\":\"ping\",\"params\":" + deep + "}")
    // divergence D11: V8 accepts the nesting, the Swift server answers -32700 instead of risking its stack
    #expect(replies.count == 1)
  }
}

@Suite("Tool calls")
struct ToolCallTests {
  @Test func unknownToolAndBadArgumentsAreJSONRPCErrorsBeforeTheGate() async throws {
    let h = Harness {
      try? #"{"mcp":{"enabled":false}}"#.write(toFile: $0 + "/config.json", atomically: false, encoding: .utf8)
    }
    defer { h.cleanup() }
    let replies = try await h.run(
      call(1, "nope"), #"{"id":2,"method":"tools/call","params":{"name":["a","b"]}}"#,
      #"{"id":3,"method":"tools/call"}"#,
      #"{"id":4,"method":"tools/call","params":{"name":{"x":1}}}"#,
      #"{"id":5,"method":"tools/call","params":{"name":{"toString":1}}}"#,
      call(6, "list_tasks", "[]"), call(7, "list_tasks", #""x""#), call(8, "list_tasks", "5"),
      #"{"id":9,"method":"tools/call","params":{"name":"list_tasks","arguments":null}}"#, call(10, "get_task", "{}"))
    func message(_ line: String) -> String? {
      try? JSON.parse(JSString(line))["error"]?["message"]?.stringValue?.string
    }
    func code(_ line: String) -> Double? { try? JSON.parse(JSString(line))["error"]?["code"]?.numberValue }
    #expect(replies.count == 10)
    #expect(message(replies[0]) == "Unknown tool: nope" && code(replies[0]) == -32602)
    #expect(message(replies[1]) == "Unknown tool: a,b")
    #expect(message(replies[2]) == "Unknown tool: undefined")
    #expect(message(replies[3]) == "Unknown tool: [object Object]")
    #expect(message(replies[4]) == "Cannot convert object to primitive value" && code(replies[4]) == -32603)
    for index in 5...7 {
      #expect(message(replies[index]) == "arguments must be an object" && code(replies[index]) == -32602)
    }
    // `arguments: null` is {}: the MCP-off gate answers (isError result), not a JSON-RPC error
    #expect(toolText(replies[8]) == "Gnome の設定で MCP がオフになっています")
    #expect(toolText(replies[9]) == "Gnome の設定で MCP がオフになっています")  // beats "id is required"
  }

  @Test func resultEnvelopes() async throws {
    let h = Harness(notifyWait: "1")
    defer { h.cleanup() }
    let unordered = try await h.run(chunks: [
      call(1, "add_task", #"{"title":"é/\u2028\ud83d"}"#) + "\n", call(2, "get_task", #"{"id":"TB-9"}"#) + "\n",
      call(3, "notify", #"{"message":"hi"}"#) + "\n",
    ])
    // concurrent calls answer in completion order: look them up by id
    let replies = unordered.sorted { (id($0) ?? 0) < (id($1) ?? 0) }
    let add = try JSON.parse(JSString(replies[0]))["result"]
    #expect(add?["structuredContent"]?["title"]?.stringValue == JSString(units: Array("é/\u{2028}".utf16) + [0xD83D]))
    // the text is JSON.stringify(value, null, 2): raw non-ASCII, "/" unescaped, U+2028 raw, lone surrogate as \ud83d
    let text = try #require(add?["content"]?.arrayValue?.first?["text"]?.stringValue)
    #expect(text.string.contains("\"title\": \"é/\u{2028}\\ud83d\""))
    #expect(try JSON.parse(text)["id"]?.stringValue == "TB-1")
    let missing = try JSON.parse(JSString(replies[1]))["result"]
    #expect(missing?["isError"] == true && missing?["structuredContent"] == nil)
    #expect(toolText(replies[1]) == "Task TB-9 not found")
    let notify = try JSON.parse(JSString(replies[2]))["result"]
    #expect(notify?["structuredContent"] == nil && notify?["isError"] == nil)
    #expect(toolText(replies[2]) == "Gnome アプリが開いていないため、次に開いたときに表示します")
  }

  @Test func aToolCallWithoutAnIdStillRunsButIsNotAnswered() async throws {
    let h = Harness()
    defer { h.cleanup() }
    let replies = try await h.run(
      #"{"method":"tools/call","params":{"name":"add_task","arguments":{"title":"silent"}}}"#,
      #"{"id":null,"method":"tools/call","params":{"name":"add_task","arguments":{"title":"also silent"}}}"#)
    #expect(replies.isEmpty)
    // the two calls run concurrently, so their order on the board is not fixed
    #expect(try await h.store.readBoard().tasks.map { $0.title.value.string }.sorted() == ["also silent", "silent"])
  }

  @Test func listTasksChecksArgumentsInSchemaOrderBeforeReadingTheBoard() async throws {
    let h = Harness {
      try? FileManager.default.createDirectory(atPath: $0 + "/board.json", withIntermediateDirectories: false)
    }
    defer { h.cleanup() }
    func message(_ arguments: String) async throws -> String? {
      toolText(try await h.run(call(1, "list_tasks", arguments))[0])
    }
    #expect(
      try await message(#"{"status":"bogus","tag":5}"#)
        == "Invalid status \"bogus\". Use one of: backlog, todo, in_progress, in_review, done, canceled, duplicate")
    #expect(try await message(#"{"status":5,"tag":5}"#) == "status must be a string")
    #expect(try await message(#"{"due_by":5,"tag":5}"#) == "due_by must be a string")  // due_by is checked before tag
    #expect(try await message(#"{"tag":5,"query":5}"#) == "tag must be a string")
    #expect(try await message(#"{"overdue":1,"due_by":"bad"}"#) == "overdue must be a boolean")
    #expect(try await message(#"{"due_by":"bad"}"#) == "due must be YYYY-MM-DD or YYYY-MM-DDTHH:MM (local time): bad")
    #expect(try await message(#"{"due_by":"   "}"#)?.hasPrefix("due must be") == true)
    // all type checks pass: only now is the board read (here: board.json is a directory)
    #expect(
      try await message(#"{"due_by":""}"#)
        == "EISDIR: illegal operation on a directory, read '\(h.directory)/board.json'")
  }

  @Test func addAndUpdateChecksTheArgumentTypesInKeyOrderBeforeTheLock() async throws {
    let h = Harness()
    defer { h.cleanup() }
    func message(_ line: String) async throws -> String? { toolText(try await h.run(line)[0]) }
    #expect(try await message(call(1, "add_task", #"{"title":"","description":5}"#)) == "description must be a string")
    #expect(try await message(call(1, "add_task", #"{"title":"","status":"bogus"}"#)) == "title must not be empty")
    #expect(
      try await message(call(1, "add_task", #"{"title":"x","due":5,"tags":5}"#)) == "tags must be an array of strings")
    #expect(try await message(call(1, "add_task", #"{"title":"x","due":5,"source":5}"#)) == "due must be a string")
    #expect(try await message(call(1, "add_task", #"{}"#)) == "title is required")
    #expect(try await message(call(1, "add_task", #"{"title":null}"#)) == "title must be a string")
    #expect(try await message(call(1, "update_task", #"{"id":"TB-99","due":5}"#)) == "due must be a string or null")
    // not-found first
    #expect(try await message(call(1, "update_task", #"{"id":"TB-99","due":"bad"}"#)) == "Task TB-99 not found")
    #expect(try await message(call(1, "complete_task", #"{"id":"TB-99","report":5}"#)) == "report must be a string")
    #expect(try await message(call(1, "complete_task", #"{"id":5,"report":5}"#)) == "id must be a string")
    #expect(try await message(call(1, "notify", #"{"message":5}"#)) == "message must be a string")
    #expect(try await message(call(1, "notify", #"{"message":"  "}"#)) == "message must not be empty")
    #expect(try await h.store.readBoard() == .empty)
  }

  @Test func theConfigIsReadOnEveryCall() async throws {
    let h = Harness()
    defer { h.cleanup() }
    #expect(toolText(try await h.run(call(1, "list_tasks"))[0])?.contains("\"total\": 0") == true)
    try await h.store.setMCPEnabled(false)
    #expect(toolText(try await h.run(call(2, "list_tasks"))[0]) == "Gnome の設定で MCP がオフになっています")
    // never gated
    #expect(try await h.run(#"{"id":3,"method":"tools/list"}"#, #"{"id":4,"method":"ping"}"#).count == 2)
    try await h.store.setMCPEnabled(true)
    #expect(toolText(try await h.run(call(5, "list_tasks"))[0])?.contains("\"total\": 0") == true)
  }

  @Test func listTasksSummaryProjectionAndCounts() async throws {
    let h = Harness()
    defer { h.cleanup() }
    _ = try await h.run(
      call(
        1, "add_task",
        #"{"title":"a","tags":["x"],"links":["https://example.com/"],"due":"2026-03-01","source":"s:1","description":"d"}"#
      ))
    _ = try await h.run(call(2, "add_task", #"{"title":"b","status":"done"}"#))
    let list = try JSON.parse(
      JSString(try #require(toolText(try await h.run(call(3, "list_tasks", #"{"status":"todo"}"#))[0]))))
    // counts over the FILTERED set
    #expect(list["total"] == 1 && list["counts"]?["todo"] == 1 && list["counts"]?["done"] == 0)
    let summary = try #require(list["tasks"]?.arrayValue?.first?.objectValue)
    #expect(
      summary.keys.map(\.string) == [
        "id", "title", "status", "tags", "links", "due", "source", "description", "updatedAt",
      ])
    #expect(JSON.stringify(summary["links"] ?? .null).string == #"[{"url":"https://example.com/","title":null}]"#)
  }
}

@Suite("Environment")
struct EnvironmentTests {
  @Test func notifyWaitIsNumberOrFourSecondsLikeTheReference() {
    let location = StoreLocation(boardFile: "/tmp/x/board.json")
    func wait(_ value: String?) -> Duration {
      var env: [String: String] = [:]
      if let value { env["TASKBOARD_NOTIFY_WAIT_MS"] = value }
      return MCPEnvironment.fromProcess(env, location: location).notifyWait
    }
    #expect(wait(nil) == .milliseconds(4000))
    for falsy in ["", "0", "abc", "NaN", "-0"] { #expect(wait(falsy) == .milliseconds(4000), "\(falsy)") }
    #expect(wait("-5") == .milliseconds(-5))  // truthy: the poll returns after its first tick
    #expect(
      wait("1e3") == .milliseconds(1000) && wait(" 500 ") == .milliseconds(500) && wait("0x1F4") == .milliseconds(500))
    #expect(wait("Infinity") > .seconds(1_000_000))
    #expect(
      MCPEnvironment.fromProcess(
        ["TASKBOARD_FILE": "/odd/path.json"], location: StoreLocation(boardFile: "/odd/path.json")
      ).boardFileForInstructions == "/odd/path.json")
  }
}
