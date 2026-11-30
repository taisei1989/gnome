import Foundation
import JSCompat
import TaskboardCore
import TaskboardStore
import Testing

@testable import TaskboardMCP

private func initialize(_ id: Int, client: String? = nil) -> String {
  let info =
    client.map { #","clientInfo":{"name":\#(JSON.stringify(.string(JSString($0))).string),"version":"1"}"# } ?? ""
  return
    #"{"jsonrpc":"2.0","id":\#(id),"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{}\#(info)}}"#
}

private func setContext(_ id: Int, _ key: String, _ value: String) -> String {
  call(id, "set_context", #"{"key":\#(quoted(key)),"value":\#(quoted(value))}"#)
}

private func quoted(_ text: String) -> String { JSON.stringify(.string(JSString(text))).string }

private func reply(_ wanted: Int, in replies: [String]) throws -> JSONValue {
  let line = try #require(replies.first { id($0) == Double(wanted) })
  return try JSON.parse(JSString(line))
}

private func payload(_ id: Int, in replies: [String]) throws -> JSONValue {
  let text = try #require(try reply(id, in: replies)["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue)
  return try JSON.parse(text)
}

private func errorText(_ id: Int, in replies: [String]) throws -> String? {
  let result = try reply(id, in: replies)["result"]
  guard result?["isError"]?.boolValue == true else { return nil }
  return result?["content"]?.arrayValue?.first?["text"]?.stringValue?.string
}

private func writeContext(_ directory: String, _ text: String) {
  FileManager.default.createFile(atPath: directory + "/context.json", contents: Data(text.utf8))
}

private let sample = """
  {"version":1,"entries":[
  {"key":"20","value":"second numerically, first in the file","updatedAt":"2026-01-01T00:00:00.000Z","by":"you"},
  {"key":"role","value":"solo developer","updatedAt":"2026-02-01T00:00:00.000Z","by":"agent:codex"},
  {"key":"3","value":"third key, integer-like","updatedAt":"2026-01-15T00:00:00.000Z","by":"agent"}]}
  """

@Suite("list_tasks context")
struct ListContextTests {
  @Test func anUnfilteredListCarriesTheContextInTheOwnersOrder() async throws {
    let h = Harness { writeContext($0, sample) }
    defer { h.cleanup() }
    let replies = try await h.run(call(1, "list_tasks"))
    let context = try #require(try payload(1, in: replies)["context"])
    #expect(context["updatedAt"]?.stringValue?.string == "2026-02-01T00:00:00.000Z")
    let entries = try #require(context["entries"]?.arrayValue)
    // An object keyed by `key` would enumerate "3" before "20" before "role"; the array keeps the file's order.
    #expect(entries.compactMap { $0["key"]?.stringValue?.string } == ["20", "role", "3"])
    #expect(entries[1]["value"]?.stringValue?.string == "solo developer")
    #expect(entries[1]["updatedAt"]?.stringValue?.string == "2026-02-01T00:00:00.000Z")
    #expect(entries[1]["by"]?.stringValue?.string == "agent:codex")
    #expect(entries[2]["by"]?.stringValue?.string == "agent")
  }

  @Test(arguments: [
    #"{"status":"todo"}"#, #"{"tag":"a"}"#, #"{"query":"a"}"#, #"{"source":"s"}"#, #"{"source_prefix":"s"}"#,
    #"{"overdue":false}"#, #"{"due_by":"2030-01-01"}"#,
  ])
  func anyFilterArgumentOmitsTheContext(arguments: String) async throws {
    let h = Harness { writeContext($0, sample) }
    defer { h.cleanup() }
    let replies = try await h.run(call(1, "list_tasks", arguments))
    let result = try payload(1, in: replies)
    #expect(result["total"] != nil)
    #expect(result["context"] == nil)
  }

  @Test func anEmptyArgumentsObjectIsUnfiltered() async throws {
    let h = Harness { writeContext($0, sample) }
    defer { h.cleanup() }
    let replies = try await h.run(call(1, "list_tasks", "{}"))
    #expect(try payload(1, in: replies)["context"] != nil)
  }

  @Test(arguments: [
    "not json", "[]", #"{"version":2,"entries":[]}"#, #"{"version":1,"entries":[{"key":"a"}]}"#, "",
    #"{"version":1,"entries":[]}"#,
  ])
  func aMissingEmptyOrCorruptContextIsOmittedAndTheBoardStillAnswers(file: String) async throws {
    let h = Harness { writeContext($0, file) }
    defer { h.cleanup() }
    let replies = try await h.run(call(1, "list_tasks"))
    let result = try payload(1, in: replies)
    #expect(result["total"]?.numberValue == 0)
    #expect(result["context"] == nil)
  }

  @Test func noContextFileOmitsTheContext() async throws {
    let h = Harness()
    defer { h.cleanup() }
    let replies = try await h.run(call(1, "list_tasks"))
    #expect(try payload(1, in: replies)["context"] == nil)
  }

  @Test func anUnreadableContextFileDoesNotFailTheBoard() async throws {
    // A directory where the file should be: reading it fails with something other than ENOENT.
    let h = Harness {
      try? FileManager.default.createDirectory(atPath: $0 + "/context.json", withIntermediateDirectories: false)
    }
    defer { h.cleanup() }
    let replies = try await h.run(call(1, "list_tasks"))
    let result = try payload(1, in: replies)
    #expect(result["total"]?.numberValue == 0)
    #expect(result["context"] == nil)
  }

  @Test func theContextNeverReachesGetTask() async throws {
    let h = Harness { writeContext($0, sample) }
    defer { h.cleanup() }
    let replies = try await h.run(call(1, "get_task", #"{"id":"TB-1"}"#))
    #expect(try errorText(1, in: replies) != nil)
  }
}

@Suite("set_context")
struct SetContextToolTests {
  private func stored(_ h: Harness) async throws -> UserContext {
    guard case .ok(let context) = try await h.store.context() else {
      Issue.record("no valid context file")
      return .empty
    }
    return context
  }

  @Test func setsANewKeyAttributedToTheClient() async throws {
    let h = Harness()
    defer { h.cleanup() }
    let replies = try await h.run(initialize(1, client: "claude-code"), setContext(2, "focus", "  gnome  "))
    let result = try payload(2, in: replies)
    #expect(result["entry"]?["key"]?.stringValue?.string == "focus")
    #expect(result["entry"]?["value"]?.stringValue?.string == "gnome")
    #expect(result["entry"]?["by"]?.stringValue?.string == "agent:claude-code")
    #expect(result["count"]?.numberValue == 1)
    let context = try await stored(h)
    #expect(context.entries.map(\.value.string) == ["gnome"])
  }

  @Test func theSameValueAgainChangesNothingNotEvenTheAuthor() async throws {
    let h = Harness { writeContext($0, sample) }
    defer { h.cleanup() }
    let before = try await stored(h)
    let replies = try await h.run(initialize(1, client: "other"), setContext(2, "role", " solo developer "))
    let entry = try #require(try payload(2, in: replies)["entry"])
    #expect(entry["by"]?.stringValue?.string == "agent:codex")
    #expect(entry["updatedAt"]?.stringValue?.string == "2026-02-01T00:00:00.000Z")
    #expect(try await stored(h) == before)
  }

  @Test func aDifferentValueReplacesItAndKeepsThePosition() async throws {
    let h = Harness { writeContext($0, sample) }
    defer { h.cleanup() }
    let replies = try await h.run(initialize(1, client: "other"), setContext(2, "role", "designer"))
    #expect(try payload(2, in: replies)["entry"]?["by"]?.stringValue?.string == "agent:other")
    let context = try await stored(h)
    #expect(context.entries.map(\.key.value.string) == ["20", "role", "3"])
    #expect(context.entries[1].value.string == "designer")
  }

  @Test func anEmptyValueDeletesTheKey() async throws {
    let h = Harness { writeContext($0, sample) }
    defer { h.cleanup() }
    let replies = try await h.run(setContext(1, "role", "  "))
    let result = try payload(1, in: replies)
    #expect(result["removed"]?.stringValue?.string == "role")
    #expect(result["entry"] == nil)
    #expect(result["count"]?.numberValue == 2)
    #expect(try await stored(h).entries.map(\.key.value.string) == ["20", "3"])
  }

  @Test func aClientWithoutANameIsJustAgent() async throws {
    let h = Harness()
    defer { h.cleanup() }
    let replies = try await h.run(initialize(1), setContext(2, "a", "1"), setContext(3, "b", "2"))
    #expect(try payload(2, in: replies)["entry"]?["by"]?.stringValue?.string == "agent")
    #expect(try payload(3, in: replies)["entry"]?["by"]?.stringValue?.string == "agent")
  }

  @Test func aCallWithoutAnyInitializeIsJustAgent() async throws {
    let h = Harness()
    defer { h.cleanup() }
    let replies = try await h.run(setContext(1, "a", "1"))
    #expect(try payload(1, in: replies)["entry"]?["by"]?.stringValue?.string == "agent")
  }

  @Test func aCallIsAttributedToTheInitializeThatPrecededIt() async throws {
    let h = Harness()
    defer { h.cleanup() }
    // One chunk: classification runs in line order, so the second initialize must not rename the first call.
    let replies = try await h.run(
      initialize(1, client: "first"), setContext(2, "a", "1"), initialize(3, client: "second"), setContext(4, "b", "2"))
    #expect(try payload(2, in: replies)["entry"]?["by"]?.stringValue?.string == "agent:first")
    #expect(try payload(4, in: replies)["entry"]?["by"]?.stringValue?.string == "agent:second")
  }

  @Test func theClientNameIsOneBoundedLine() async throws {
    let h = Harness()
    defer { h.cleanup() }
    let long = String(repeating: "x", count: 100)
    let replies = try await h.run(initialize(1, client: "a\nb\u{2028}c " + long), setContext(2, "a", "1"))
    let by = try #require(try payload(2, in: replies)["entry"]?["by"]?.stringValue?.string)
    #expect(by.hasPrefix("agent:abc x"))
    #expect(by.count == "agent:".count + 64)
  }

  @Test func anInvalidKeyIsAToolErrorWithTheCoreText() async throws {
    let h = Harness()
    defer { h.cleanup() }
    let tooLong = String(repeating: "k", count: ContextKey.maxLength + 1)
    let replies = try await h.run(setContext(1, "  ", "x"), setContext(2, "a\nb", "x"), setContext(3, tooLong, "x"))
    let want = TaskboardError.contextKeyInvalid.message.string
    for id in 1...3 { #expect(try errorText(id, in: replies) == want) }
    #expect(!FileManager.default.fileExists(atPath: h.directory + "/context.json"))
  }

  @Test func anOverLimitValueIsAToolErrorWithTheCoreText() async throws {
    let h = Harness()
    defer { h.cleanup() }
    let value = String(repeating: "v", count: UserContext.maxValueLength + 1)
    let replies = try await h.run(setContext(1, "a", value))
    #expect(try errorText(1, in: replies) == TaskboardError.contextValueTooLong.message.string)
    #expect(!FileManager.default.fileExists(atPath: h.directory + "/context.json"))
  }

  @Test func aFullContextRefusesANewKeyButStillAcceptsAnExistingOne() async throws {
    let h = Harness()
    defer { h.cleanup() }
    var lines = [initialize(0, client: "c")]
    for number in 1...UserContext.maxEntries { lines.append(setContext(number, "k\(number)", "v")) }
    lines.append(setContext(1000, "one-more", "v"))
    lines.append(setContext(1001, "k1", "changed"))
    let replies = try await h.run(chunks: [lines.joined(separator: "\n") + "\n"])
    #expect(try errorText(1000, in: replies) == TaskboardError.contextFull.message.string)
    #expect(try errorText(1001, in: replies) == nil)
  }

  @Test func aCorruptFileIsReportedAndLeftUntouched() async throws {
    let h = Harness { writeContext($0, "not json") }
    defer { h.cleanup() }
    let replies = try await h.run(setContext(1, "a", "1"))
    #expect(try errorText(1, in: replies) == TaskboardError.contextCorrupt.message.string)
    #expect(try String(contentsOfFile: h.directory + "/context.json", encoding: .utf8) == "not json")
  }

  @Test func neverTouchesTheBoard() async throws {
    let h = Harness()
    defer { h.cleanup() }
    _ = try await h.run(setContext(1, "a", "1"))
    #expect(!FileManager.default.fileExists(atPath: h.directory + "/board.json"))
  }

  @Test func theMissingArgumentsAreTheUsualArgumentErrors() async throws {
    let h = Harness()
    defer { h.cleanup() }
    let replies = try await h.run(call(1, "set_context", #"{"key":"a"}"#), call(2, "set_context", #"{"value":"a"}"#))
    #expect(try errorText(1, in: replies) != nil)
    #expect(try errorText(2, in: replies) != nil)
  }

  @Test func theListedToolIsTheSeventhAndNotReadOnly() {
    #expect(ToolName.allCases.last == .setContext)
    #expect(!ToolName.setContext.isReadOnly)
  }
}

@Suite("context.json that is not a regular file")
struct NonRegularContextToolTests {
  private func fifo(_ directory: String) { _ = mkfifo(directory + "/context.json", 0o600) }

  @Test(.timeLimit(.minutes(1)))
  func aFifoAtContextJsonDoesNotHangListTasks() async throws {
    let h = Harness(configure: fifo)
    defer { h.cleanup() }
    let replies = try await h.run(call(1, "list_tasks"))
    let result = try payload(1, in: replies)
    #expect(result["total"]?.numberValue == 0)
    #expect(result["context"] == nil)
  }

  @Test(.timeLimit(.minutes(1)))
  func aFifoAtContextJsonMakesSetContextFailInsteadOfHanging() async throws {
    let h = Harness(configure: fifo)
    defer { h.cleanup() }
    let replies = try await h.run(setContext(1, "a", "b"))
    #expect(try errorText(1, in: replies) == TaskboardError.contextUnavailable.message.string)
  }
}
