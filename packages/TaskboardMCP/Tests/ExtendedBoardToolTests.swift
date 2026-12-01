import Foundation
import JSCompat
import TaskboardCore
import TaskboardStore
import Testing

@testable import TaskboardMCP

// D19 (seven statuses) and D20 (priority) on the wire. The conformance registry rewrites the goldens for them; these
// tests pin the exact text and shapes the rewrites claim, and that a call without either is unchanged.

private func result(_ wanted: Int, in replies: [String]) throws -> JSONValue {
  let line = try #require(replies.first { id($0) == Double(wanted) })
  return try #require(try JSON.parse(JSString(line))["result"])
}

/// The structured payload of a successful tool call.
private func structured(_ wanted: Int, in replies: [String]) throws -> JSONValue {
  try #require(try result(wanted, in: replies)["structuredContent"])
}

private func isError(_ wanted: Int, in replies: [String]) throws -> String? {
  let value = try result(wanted, in: replies)
  guard value["isError"]?.boolValue == true else { return nil }
  return value["content"]?.arrayValue?.first?["text"]?.stringValue?.string
}

/// The lines one after the other, each answered before the next is sent: the calls of one stdin chunk run
/// concurrently (M6), and these tests need ids and updates in order.
private func inOrder(_ h: Harness, _ lines: String...) async throws -> [String] {
  var replies: [String] = []
  for line in lines { replies += try await h.run(line) }
  return replies
}

private func keys(_ value: JSONValue?) -> [String] { value?.objectValue?.keys.map(\.string) ?? [] }

private func tool(_ name: String, in replies: [String], id wanted: Int = 1) throws -> JSONValue {
  let tools = try #require(try result(wanted, in: replies)["tools"]?.arrayValue)
  return try #require(tools.first { $0["name"]?.stringValue == JSString(name) })
}

private let statusEnum = ["backlog", "todo", "in_progress", "in_review", "done", "canceled", "duplicate"]
private let statusDescription = "Backlog / Todo / In Progress / In Review / Done / Canceled / Duplicate"

@Suite("tools/list (D19, D20)")
struct ExtendedSchemaTests {
  private func listing() async throws -> [String] {
    let h = Harness()
    defer { h.cleanup() }
    return try await h.run(#"{"id":1,"method":"tools/list"}"#)
  }

  @Test func theStatusEnumAndDescriptionListAllSevenInTheThreeToolsThatTakeOne() async throws {
    let replies = try await listing()
    for name in ["list_tasks", "add_task", "update_task"] {
      let status = try #require(try tool(name, in: replies)["inputSchema"]?["properties"]?["status"])
      #expect(status["enum"]?.arrayValue?.compactMap { $0.stringValue?.string } == statusEnum, "\(name)")
      #expect(status["description"]?.stringValue?.string == statusDescription, "\(name)")
    }
    // the overdue description names every closed status
    let overdue = try #require(try tool("list_tasks", in: replies)["inputSchema"]?["properties"]?["overdue"])
    #expect(
      overdue["description"]?.stringValue?.string
        == "true: only overdue tasks (due has passed and status is not done, canceled or duplicate). false: leave overdue tasks out"
    )
  }

  @Test func priorityIsAnOptionalPropertyRightAfterStatusInTheThreeTools() async throws {
    let replies = try await listing()
    func properties(_ name: String) throws -> JSONValue {
      try #require(try tool(name, in: replies)["inputSchema"]?["properties"])
    }
    func after(_ key: String, _ name: String) throws -> String? {
      let all = keys(try properties(name))
      return all.firstIndex(of: key).flatMap { all.indices.contains($0 + 1) ? all[$0 + 1] : nil }
    }
    #expect(try after("status", "add_task") == "priority" && after("priority", "add_task") == "tags")
    #expect(try after("status", "update_task") == "priority" && after("priority", "update_task") == "due")
    #expect(try after("status", "list_tasks") == "priority" && after("priority", "list_tasks") == "tag")
    // never required
    for name in ["add_task", "update_task", "list_tasks"] {
      let required = try tool(name, in: replies)["inputSchema"]?["required"]?.arrayValue?.compactMap {
        $0.stringValue?.string
      }
      #expect(required?.contains("priority") != true, "\(name)")
    }
  }

  @Test func addTaskTakesTheFourIds() async throws {
    let property = try #require(
      try tool("add_task", in: try await listing())["inputSchema"]?["properties"]?["priority"])
    #expect(keys(property) == ["type", "enum", "description"])
    #expect(property["type"]?.stringValue == "string")
    #expect(property["enum"]?.arrayValue?.compactMap { $0.stringValue?.string } == ["urgent", "high", "medium", "low"])
    #expect(
      property["description"]?.stringValue?.string
        == "Priority: urgent / high / medium / low. Leave it out for no priority.")
  }

  @Test func updateTaskTakesAnIdOrNullOrNoneToClear() async throws {
    let property = try #require(
      try tool("update_task", in: try await listing())["inputSchema"]?["properties"]?["priority"])
    // nullable like due and source: no enum, since "" and "none" clear it too
    #expect(keys(property) == ["type", "description"])
    #expect(property["type"]?.arrayValue?.compactMap { $0.stringValue?.string } == ["string", "null"])
    #expect(
      property["description"]?.stringValue?.string
        == #"Priority: urgent / high / medium / low. null, "" or "none" clears it."#)
  }

  @Test func listTasksFiltersByAnIdOrNone() async throws {
    let property = try #require(
      try tool("list_tasks", in: try await listing())["inputSchema"]?["properties"]?["priority"])
    #expect(
      property["enum"]?.arrayValue?.compactMap { $0.stringValue?.string } == [
        "urgent", "high", "medium", "low", "none",
      ])
    #expect(
      property["description"]?.stringValue?.string
        == #"Only tasks with this priority: urgent / high / medium / low, or "none" for tasks without one"#)
  }

  @Test func theToolDescriptionsStayVerbatim() async throws {
    let replies = try await listing()
    #expect(
      try tool("update_task", in: replies)["description"]?.stringValue
        == "Update a task. Changing status moves it between columns; to finish a task with a completion report, use complete_task instead. Set due or source to null (or an empty string) to clear it; leave them out to keep them. タスクを更新する(主な用途はstatus変更、due/sourceはnullか空文字で解除。完了報告つきで終えるときはcomplete_task)。"
    )
    #expect(
      try tool("add_task", in: replies)["description"]?.stringValue?.string.hasPrefix(
        "Add a task to the board (default status: todo).") == true)
  }
}

@Suite("add_task, update_task, get_task, complete_task (D20)")
struct PriorityToolTests {
  @Test func addTaskWithAPrioritySetsItRightAfterStatus() async throws {
    let h = Harness()
    defer { h.cleanup() }
    let replies = try await h.run(
      call(1, "add_task", #"{"title":"a","status":"in_review","priority":"high","due":"2030-01-01"}"#))
    let task = try structured(1, in: replies)
    #expect(task["priority"]?.stringValue == "high" && task["status"]?.stringValue == "in_review")
    #expect(
      keys(task) == [
        "id", "title", "description", "status", "priority", "tags", "links", "timeline", "due", "source", "parent",
        "createdAt", "updatedAt",
      ])
    // the text block is the same JSON, pretty printed
    let text = try #require(toolText(replies[0]))
    #expect(text.contains("\"status\": \"in_review\",\n  \"priority\": \"high\",\n  \"tags\": []"))
    // and board.json has it in the same place
    let file = try String(contentsOfFile: h.directory + "/board.json", encoding: .utf8)
    #expect(file.contains("\"status\": \"in_review\",\n      \"priority\": \"high\",\n      \"tags\": []"))
  }

  @Test func addTaskWithoutAPriorityHasNoPriorityKeyAtAll() async throws {
    let h = Harness()
    defer { h.cleanup() }
    let replies = try await inOrder(
      h,
      call(1, "add_task", #"{"title":"a"}"#), call(2, "add_task", #"{"title":"b","priority":"none"}"#))
    for number in [1, 2] {
      #expect(!keys(try structured(number, in: replies)).contains("priority"))
      #expect(!(try #require(toolText(replies[number - 1]))).contains("priority"))
    }
    let file = try String(contentsOfFile: h.directory + "/board.json", encoding: .utf8)
    #expect(!file.contains("priority"))
  }

  @Test func addTaskRejectsABadPriorityAfterStatusAndWritesNothing() async throws {
    let h = Harness()
    defer { h.cleanup() }
    let replies = try await h.run(
      call(1, "add_task", #"{"title":"a","priority":"normal"}"#),
      call(2, "add_task", #"{"title":"a","priority":""}"#),
      call(3, "add_task", #"{"title":"a","status":"bogus","priority":"normal"}"#),
      call(4, "add_task", #"{"title":"a","priority":"Urgent","links":["ftp://x"]}"#),
      call(5, "add_task", #"{"title":"","priority":"normal"}"#))
    let expected = "Use one of: urgent, high, medium, low, none"
    #expect(try isError(1, in: replies) == "Invalid priority \"normal\". " + expected)
    #expect(try isError(2, in: replies) == "Invalid priority \"\". " + expected)
    #expect(
      try isError(3, in: replies)
        == "Invalid status \"bogus\". Use one of: backlog, todo, in_progress, in_review, done, canceled, duplicate")
    #expect(try isError(4, in: replies) == "Invalid priority \"Urgent\". " + expected)  // before the links
    #expect(try isError(5, in: replies) == "title must not be empty")
    #expect(try await h.store.readBoard() == .empty)
  }

  @Test func theArgumentTypeChecksRunInSchemaOrderWithPriorityAfterStatus() async throws {
    let h = Harness()
    defer { h.cleanup() }
    let replies = try await h.run(
      call(1, "add_task", #"{"title":"a","priority":5,"tags":5}"#),
      call(2, "add_task", #"{"title":"a","priority":null}"#),
      call(3, "update_task", #"{"id":"TB-9","priority":5,"due":5}"#),
      call(4, "update_task", #"{"id":"TB-9","status":5,"priority":5}"#),
      call(5, "update_task", #"{"id":"TB-9","priority":"normal"}"#),
      call(6, "list_tasks", #"{"priority":5,"due_by":5}"#),
      call(7, "list_tasks", #"{"status":"bogus","priority":5}"#),
      call(8, "list_tasks", #"{"priority":"normal","due_by":5}"#))
    #expect(try isError(1, in: replies) == "priority must be a string")  // before tags
    #expect(try isError(2, in: replies) == "priority must be a string")  // null is the wrong type for add_task
    #expect(try isError(3, in: replies) == "priority must be a string or null")  // before due
    #expect(try isError(4, in: replies) == "status must be a string")
    #expect(try isError(5, in: replies) == "Task TB-9 not found")  // the task is looked up before any field
    #expect(try isError(6, in: replies) == "priority must be a string")  // before due_by
    #expect(try isError(7, in: replies)?.hasPrefix("Invalid status") == true)  // status membership first
    #expect(try isError(8, in: replies) == #"Invalid priority "normal". Use one of: urgent, high, medium, low, none"#)
  }

  @Test func updateTaskSetsChangesKeepsAndClearsThePriority() async throws {
    let h = Harness()
    defer { h.cleanup() }
    let replies = try await inOrder(
      h,
      call(1, "add_task", #"{"title":"a"}"#),
      call(2, "update_task", #"{"id":"TB-1","priority":"urgent"}"#),
      call(3, "update_task", #"{"id":"TB-1","title":"renamed"}"#),
      call(4, "update_task", #"{"id":"TB-1","priority":"low","status":"in_review"}"#),
      call(5, "update_task", #"{"id":"TB-1","priority":null}"#),
      call(6, "update_task", #"{"id":"TB-1","priority":"high"}"#),
      call(7, "update_task", #"{"id":"TB-1","priority":""}"#),
      call(8, "update_task", #"{"id":"TB-1","priority":"medium"}"#),
      call(9, "update_task", #"{"id":"TB-1","priority":"none"}"#),
      call(10, "update_task", #"{"id":"TB-1","priority":"bogus"}"#))
    #expect(try structured(2, in: replies)["priority"]?.stringValue == "urgent")
    #expect(try structured(3, in: replies)["priority"]?.stringValue == "urgent")  // absent keeps it
    let moved = try structured(4, in: replies)
    #expect(moved["priority"]?.stringValue == "low" && moved["status"]?.stringValue == "in_review")
    for number in [5, 7, 9] {  // null, "" and "none" clear it: the key disappears
      let cleared = try structured(number, in: replies)
      #expect(!keys(cleared).contains("priority"), "call \(number)")
      #expect(keys(cleared) == keys(try structured(1, in: replies)), "call \(number)")
    }
    #expect(try structured(6, in: replies)["priority"]?.stringValue == "high")
    #expect(try structured(8, in: replies)["priority"]?.stringValue == "medium")
    #expect(try isError(10, in: replies) == #"Invalid priority "bogus". Use one of: urgent, high, medium, low, none"#)
    // the failed update changed nothing
    #expect(try await h.store.readBoard().tasks[0].priority == nil)
  }

  @Test func getTaskAndCompleteTaskCarryThePriority() async throws {
    let h = Harness()
    defer { h.cleanup() }
    let replies = try await inOrder(
      h,
      call(1, "add_task", #"{"title":"a","priority":"urgent"}"#), call(2, "add_task", #"{"title":"b"}"#),
      call(3, "get_task", #"{"id":"TB-1"}"#), call(4, "get_task", #"{"id":"TB-2"}"#),
      call(5, "complete_task", #"{"id":"TB-1","report":"ok"}"#))
    #expect(try structured(3, in: replies)["priority"]?.stringValue == "urgent")
    #expect(!keys(try structured(4, in: replies)).contains("priority"))
    let completed = try structured(5, in: replies)
    #expect(completed["priority"]?.stringValue == "urgent" && completed["status"]?.stringValue == "done")
    #expect(keys(completed).prefix(5) == ["id", "title", "description", "status", "priority"])
  }

  @Test func aFileStoredPriorityIsReadAndABadOneIsRepairedAway() async throws {
    let h = Harness {
      let board =
        #"{"nextNumber":3,"tasks":[{"id":"TB-1","title":"a","priority":"low"},{"id":"TB-2","title":"b","priority":"LOW"}]}"#
      FileManager.default.createFile(atPath: $0 + "/board.json", contents: Data(board.utf8))
    }
    defer { h.cleanup() }
    let replies = try await inOrder(h, call(1, "get_task", #"{"id":"TB-1"}"#), call(2, "get_task", #"{"id":"TB-2"}"#))
    #expect(try structured(1, in: replies)["priority"]?.stringValue == "low")
    #expect(!keys(try structured(2, in: replies)).contains("priority"))
  }
}

@Suite("list_tasks (D19, D20)")
struct ExtendedListTests {
  private func seeded() async throws -> (Harness, [String]) {
    let h = Harness()
    let replies = try await inOrder(
      h,
      call(1, "add_task", #"{"title":"a","priority":"urgent"}"#),
      call(2, "add_task", #"{"title":"b","status":"in_review"}"#),
      call(3, "add_task", #"{"title":"c","priority":"low","status":"done"}"#),
      call(4, "add_task", #"{"title":"d","priority":"urgent","status":"canceled","due":"2000-01-01"}"#),
      call(5, "add_task", #"{"title":"e","status":"duplicate","due":"2000-01-01"}"#),
      call(6, "add_task", #"{"title":"f","due":"2000-01-01"}"#))
    for number in 1...6 { #expect(try isError(number, in: replies) == nil) }
    return (h, replies)
  }

  private func list(_ h: Harness, _ arguments: String = "{}") async throws -> JSONValue {
    try structured(1, in: try await h.run(call(1, "list_tasks", arguments)))
  }

  private func ids(_ value: JSONValue) -> [String] {
    (value["tasks"]?.arrayValue ?? []).compactMap { $0["id"]?.stringValue?.string }.sorted()
  }

  @Test func thePriorityFilterTakesIdsAndNone() async throws {
    let (h, _) = try await seeded()
    defer { h.cleanup() }
    #expect(ids(try await list(h, #"{"priority":"urgent"}"#)) == ["TB-1", "TB-4"])
    #expect(ids(try await list(h, #"{"priority":"low"}"#)) == ["TB-3"])
    #expect(ids(try await list(h, #"{"priority":"medium"}"#)).isEmpty)
    #expect(ids(try await list(h, #"{"priority":"none"}"#)) == ["TB-2", "TB-5", "TB-6"])
    // AND with the others
    #expect(ids(try await list(h, #"{"priority":"urgent","status":"canceled"}"#)) == ["TB-4"])
    #expect(ids(try await list(h, #"{"priority":"none","overdue":true}"#)) == ["TB-6"])
    let total = try await list(h, #"{"priority":"urgent"}"#)["total"]?.numberValue
    #expect(total == 2)
  }

  @Test func anInvalidPriorityFilterIsAnErrorBeforeTheBoardIsRead() async throws {
    let h = Harness {
      try? FileManager.default.createDirectory(atPath: $0 + "/board.json", withIntermediateDirectories: false)
    }
    defer { h.cleanup() }
    for bad in ["normal", "", "Urgent"] {
      let replies = try await h.run(call(1, "list_tasks", #"{"priority":"\#(bad)"}"#))
      #expect(
        try isError(1, in: replies) == "Invalid priority \"\(bad)\". Use one of: urgent, high, medium, low, none")
    }
  }

  @Test func theSummaryCarriesPriorityOnlyWhenSetRightAfterStatus() async throws {
    let (h, _) = try await seeded()
    defer { h.cleanup() }
    let value = try await list(h)
    let tasks = try #require(value["tasks"]?.arrayValue)
    for task in tasks {
      let hasPriority = task["id"]?.stringValue.map { ["TB-1", "TB-3", "TB-4"].contains($0.string) } ?? false
      let expected =
        hasPriority
        ? ["id", "title", "status", "priority", "tags", "links", "due", "source", "description", "updatedAt"]
        : ["id", "title", "status", "tags", "links", "due", "source", "description", "updatedAt"]
      #expect(keys(task) == expected, "\(task["id"]?.stringValue?.string ?? "?")")
    }
    let urgent = try #require(tasks.first { $0["id"]?.stringValue == "TB-1" })
    #expect(urgent["priority"]?.stringValue == "urgent")
  }

  @Test func theNewPriorityFilterCountsAsAFilterSoTheContextIsOmitted() async throws {
    let h = Harness {
      let context =
        #"{"version":1,"entries":[{"key":"role","value":"dev","updatedAt":"2026-02-01T00:00:00.000Z","by":"you"}]}"#
      FileManager.default.createFile(atPath: $0 + "/context.json", contents: Data(context.utf8))
    }
    defer { h.cleanup() }
    #expect(try await list(h)["context"] != nil)
    for argument in ["urgent", "none"] {
      #expect(try await list(h, #"{"priority":"\#(argument)"}"#)["context"] == nil, Comment(rawValue: argument))
    }
  }

  @Test func countsAlwaysHaveTheFourReferenceKeysAndTheOthersOnlyWhenHeld() async throws {
    let (h, _) = try await seeded()
    defer { h.cleanup() }
    let all = try await list(h)
    #expect(keys(all["counts"]) == ["backlog", "todo", "in_progress", "in_review", "done", "canceled", "duplicate"])
    #expect(all["counts"]?["in_review"]?.numberValue == 1 && all["counts"]?["canceled"]?.numberValue == 1)
    // filtered down to todo: only the reference's four, canceled and friends vanish
    let todo = try await list(h, #"{"status":"todo"}"#)
    #expect(keys(todo["counts"]) == ["backlog", "todo", "in_progress", "done"])
    #expect(todo["counts"]?["todo"]?.numberValue == 2)  // TB-1 and TB-6
    // a filter that leaves one in_review task shows in_review and nothing else extra
    let review = try await list(h, #"{"status":"in_review"}"#)
    #expect(keys(review["counts"]) == ["backlog", "todo", "in_progress", "in_review", "done"])
    // the priority filter narrows the counted tasks too: urgent tasks are one todo and one canceled
    let urgent = try await list(h, #"{"priority":"urgent"}"#)
    #expect(keys(urgent["counts"]) == ["backlog", "todo", "in_progress", "done", "canceled"])
  }

  @Test func anEmptyOrReferenceOnlyBoardHasExactlyTheReferencesCounts() async throws {
    let h = Harness()
    defer { h.cleanup() }
    let empty = try await list(h)
    #expect(keys(empty["counts"]) == ["backlog", "todo", "in_progress", "done"])
    _ = try await h.run(call(1, "add_task", #"{"title":"a","status":"done"}"#))
    let one = try await list(h)
    #expect(keys(one["counts"]) == ["backlog", "todo", "in_progress", "done"])
    // the text block is the pretty-printed twin of the structured value
    let reply = try await h.run(call(1, "list_tasks"))
    let text = try #require(toolText(reply[0]))
    #expect(
      text.contains(
        "\"counts\": {\n    \"backlog\": 0,\n    \"todo\": 0,\n    \"in_progress\": 0,\n    \"done\": 1\n  }"))
  }

  @Test func canceledAndDuplicateTasksAreNeverOverdue() async throws {
    let (h, _) = try await seeded()
    defer { h.cleanup() }
    // TB-4 (canceled), TB-5 (duplicate) and TB-6 (todo) all have a due date in 2000; only the todo one is overdue
    #expect(ids(try await list(h, #"{"overdue":true}"#)) == ["TB-6"])
    #expect(ids(try await list(h, #"{"overdue":false}"#)) == ["TB-1", "TB-2", "TB-3", "TB-4", "TB-5"])
  }
}
