import JSCompat
import Testing

@testable import TaskboardCore

// Executable spec of Board.applying for reference v0.2.0. Every test here is disabled until the
// interpreter is implemented: remove the trait as each piece lands (rule R10: a bug fix starts with a
// failing test; an MCP-visible rule is pinned by a golden scenario, these are the unit-level mirrors).

private let zone: any JSTimeZone = .utc
private let epoch: Double = 1_767_225_600_000  // 2026-01-01T00:00:00.000Z, the frozen clock's base

private func at(_ seconds: Double) -> Timestamp { Timestamp(epochMilliseconds: epoch + seconds * 1000) }

private func add(_ board: Board, _ input: NewTask, tick: Double = 0) throws -> Board {
  try board.applying(.addTask(input), now: at(tick), zone: zone).board
}

@Suite("Board.applying")
struct CommandTests {
  @Test
  func addTaskAssignsSequentialIdsAndAppends() throws {
    var board = try add(.empty, NewTask(title: "  a  "))
    board = try add(board, NewTask(title: "b"), tick: 1)
    #expect(board.tasks.map { $0.id.raw.string } == ["TB-1", "TB-2"])
    #expect(board.tasks[0].title.value == "a")  // trimmed
    #expect(board.nextNumber == 3)
  }

  @Test
  func updateTaskChecksExistenceBeforeAnyField() {
    #expect(throws: TaskboardError.taskNotFound("TB-9")) {
      try Board.empty.applying(.updateTask("TB-9", TaskPatch(title: "")), now: at(0), zone: zone)
    }
  }

  @Test
  func statusMovesRecordTheTimeline() throws {
    var board = try add(.empty, NewTask(title: "a"))
    board = try board.applying(.updateTask("TB-1", .status(.done)), now: at(1), zone: zone).board
    board = try board.applying(.updateTask("TB-1", .status(.todo)), now: at(2), zone: zone).board
    board = try board.applying(.updateTask("TB-1", .status(.inProgress)), now: at(3), zone: zone).board
    let kinds = board.tasks[0].timeline.map { item -> String in
      switch item {
      case .completed: "completed"
      case .reopened: "reopened"
      case .comment: "comment"
      case .run: "run"
      }
    }
    #expect(kinds == ["completed", "reopened"])  // entering done completes, leaving reopens, the rest is silent
  }

  @Test
  func completeTaskIsIdempotentAndGuardsTheReport() throws {
    var board = try add(.empty, NewTask(title: "a"))
    board = try board.applying(.completeTask("TB-1", report: "  Did X.  "), now: at(1), zone: zone).board
    let again = try board.applying(.completeTask("TB-1", report: "Did X."), now: at(2), zone: zone)
    #expect(again.board == board)  // same report after trim: no change, updatedAt untouched
    #expect(throws: TaskboardError.alreadyCompleted("TB-1")) {
      try board.applying(.completeTask("TB-1", report: "Other"), now: at(3), zone: zone)
    }
  }

  @Test
  func deleteTaskDetachesChildren() throws {
    var board = try add(.empty, NewTask(title: "parent"))
    board = try add(board, NewTask(title: "child", parent: "TB-1"), tick: 1)
    #expect(board.subIssues(of: TaskID(validating: "TB-1")!).count == 1)
    board = try board.applying(.deleteTask("TB-1"), now: at(2), zone: zone).board
    #expect(board.tasks.count == 1)
    #expect(board.tasks[0].parent == nil)
    #expect(board.nextNumber == 3)  // ids are never reused
  }

  @Test
  func dueIsCanonicalizedAndPatchedTriState() throws {
    var board = try add(.empty, NewTask(title: "a", due: "2026-02-03 09:15:30"))
    #expect(board.tasks[0].due?.raw == "2026-02-03T09:15")  // seconds dropped
    #expect(throws: TaskboardError.invalidDue("2026-02-30")) { try add(.empty, NewTask(title: "b", due: "2026-02-30")) }
    board = try board.applying(.updateTask("TB-1", TaskPatch(title: "a2")), now: at(1), zone: zone).board
    #expect(board.tasks[0].due != nil)  // .keep
    board = try board.applying(.updateTask("TB-1", TaskPatch(due: .clear)), now: at(2), zone: zone).board
    #expect(board.tasks[0].due == nil)  // JSON null
  }

  @Test
  func sourceIsTrimmedAndBounded() throws {
    let board = try add(.empty, NewTask(title: "a", source: "  gcal:evt-1  "))
    #expect(board.tasks[0].source?.value == "gcal:evt-1")
    let long = JSString(units: [UInt16](repeating: 0x61, count: 201))
    #expect(throws: TaskboardError.sourceTooLong) { try add(.empty, NewTask(title: "b", source: long)) }
  }

  @Test
  func recordRunMovesBacklogAndTodoToInProgress() throws {
    var board = try add(.empty, NewTask(title: "a"))
    let run: JSONValue = [
      "threadId": "t1", "projectId": "p1", "providerId": "claudeAgent", "modelId": "m", "options": [:],
      "url": "t3code://threads/e/t1", "at": "2026-01-01T00:00:09.000Z",
    ]
    board = try board.applying(.recordRun("TB-1", RunRecord(raw: run)), now: at(9), zone: zone).board
    #expect(board.tasks[0].status == .inProgress)
    #expect(board.tasks[0].timeline.hasRun(threadId: "t1"))
  }
}

@Suite("Board.applying: app-only commands and edge rules")
struct AppCommandTests {
  private func seeded() throws -> Board {
    var board = try add(.empty, NewTask(title: "t", description: "intro\n- [ ] write tests\n- [x] ship"))
    board = try add(
      board, NewTask(title: "other", links: ["https://example.com/a", "https://github.com/o/r/issues/1"]), tick: 1)
    return board
  }

  @Test func toggleFlipsOnlyTheGuardedLine() throws {
    let board = try seeded()
    let result = try board.applying(
      .toggleChecklistItem("TB-1", line: 1, expectedText: "write tests"), now: at(5), zone: zone)
    #expect(result.task?.description == "intro\n- [x] write tests\n- [x] ship")
    #expect(result.task?.updatedAt == at(5))
  }

  @Test func staleToggleThrowsAndChangesNothing() throws {
    let board = try seeded()
    #expect(throws: TaskboardError.checklistItemChanged(task: "TB-1", line: 1)) {
      try board.applying(.toggleChecklistItem("TB-1", line: 1, expectedText: "something else"), now: at(5), zone: zone)
    }
    #expect(throws: TaskboardError.checklistItemChanged(task: "TB-1", line: 0)) {  // a text line is not an item
      try board.applying(.toggleChecklistItem("TB-1", line: 0, expectedText: "intro"), now: at(5), zone: zone)
    }
    #expect(throws: TaskboardError.checklistItemChanged(task: "TB-1", line: 99)) {
      try board.applying(.toggleChecklistItem("TB-1", line: 99, expectedText: "x"), now: at(5), zone: zone)
    }
    #expect(throws: TaskboardError.taskNotFound("TB-9")) {
      try board.applying(.toggleChecklistItem("TB-9", line: 1, expectedText: "x"), now: at(5), zone: zone)
    }
  }

  @Test func checklistConflictMessageNamesTheTaskAndTheOneBasedLine() {
    #expect(
      TaskboardError.checklistItemChanged(task: "TB-12", line: 3).message
        == "The checklist of TB-12 changed (line 4): the description was edited elsewhere")
  }

  @Test func addCommentAppendsToTheTimelineAndBumpsUpdatedAt() throws {
    let board = try seeded()
    let result = try board.applying(.addComment("TB-1", body: "  hello  "), now: at(7), zone: zone)
    #expect(result.task?.timeline.map(\.at) == [at(7)])
    guard case .comment(_, let body)? = result.task?.timeline.last else { Issue.record("no comment"); return }
    #expect(body == "hello")
    #expect(result.task?.updatedAt == at(7))
    #expect(throws: TaskboardError.commentEmpty) {
      try board.applying(.addComment("TB-1", body: " \u{FEFF} "), now: at(7), zone: zone)
    }
  }

  @Test func setLinkMetaReplacesInPlaceAndNeverBumpsUpdatedAt() throws {
    let board = try seeded()
    let url: JSString = "https://github.com/o/r/issues/1"
    let result = try board.applying(
      .setLinkMeta("TB-2", url: url, LinkMeta(title: "Issue 1", state: .ok)), now: at(9), zone: zone)
    let task = try #require(result.task)
    #expect(task.updatedAt == at(1))  // untouched
    #expect(task.links.map(\.title) == [nil, "Issue 1"])
    #expect(task.links[1].state == .ok)
    let failed = try result.board.applying(
      .setLinkMeta("TB-2", url: url, LinkMeta(title: nil, state: .error(code: "not_found"))), now: at(10), zone: zone)
    #expect(failed.task?.links[1].state == .error(code: "not_found"))
    #expect(failed.task?.links[1].title == nil)
    #expect(throws: TaskboardError.linkNotFound(task: "TB-2", url: "https://example.com/none")) {
      try board.applying(
        .setLinkMeta("TB-2", url: "https://example.com/none", LinkMeta(title: nil, state: .ok)), now: at(9), zone: zone)
    }
  }

  @Test func resetLinkMetaClearsEveryLinkAndReturnsNoTask() throws {
    var board = try seeded()
    board = try board.applying(
      .setLinkMeta("TB-2", url: "https://example.com/a", LinkMeta(title: "A", state: .ok)), now: at(2), zone: zone
    ).board
    let result = try board.applying(.resetLinkMeta, now: at(3), zone: zone)
    #expect(result.task == nil)
    #expect(result.board.tasks[1].links.allSatisfy { $0.title == nil && $0.state == .pending })
    #expect(result.board.tasks[1].updatedAt == at(1))
  }

  @Test func recordRunDedupesByThreadAndMovesOnlyBacklogAndTodo() throws {
    var board = try add(.empty, NewTask(title: "a", status: "done"))
    let run: JSONValue = [
      "threadId": "t1", "projectId": "p", "providerId": "x", "modelId": "m",
      "options": ["effort": "high", "n": 3, "fast": true],
      "url": "t3code://threads/e/t1", "at": "2026-01-01T00:00:09.000Z",
    ]
    board = try board.applying(.recordRun("TB-1", RunRecord(raw: run)), now: at(9), zone: zone).board
    #expect(board.tasks[0].status == .done)  // done stays done
    board = try board.applying(.recordRun("TB-1", RunRecord(raw: run)), now: at(10), zone: zone).board
    #expect(board.tasks[0].timeline.count == 1)  // same thread: no second item
    guard case .run(let item)? = board.tasks[0].timeline.first else { Issue.record("no run"); return }
    #expect(item.options.object.keys == ["effort", "fast"])  // the number is dropped
    #expect(throws: TaskboardError.invalidRun) {
      try board.applying(
        .recordRun("TB-1", RunRecord(raw: ["threadId": "t2", "startedAt": "2026-01-01T00:00:09.000Z"])), now: at(11),
        zone: zone)
    }
  }

  @Test func deleteTaskKeepsNextNumberAndDetachesOnlyDirectChildren() throws {
    var board = try add(.empty, NewTask(title: "root"))
    board = try add(board, NewTask(title: "child", parent: "TB-1"), tick: 1)
    board = try add(board, NewTask(title: "grandchild", parent: "TB-2"), tick: 2)
    let result = try board.applying(.deleteTask("TB-2"), now: at(3), zone: zone)
    #expect(result.task?.id.raw == "TB-2")
    #expect(result.board.tasks.map { $0.id.raw.string } == ["TB-1", "TB-3"])
    #expect(result.board.tasks[1].parent == nil)
    #expect(result.board.tasks[1].updatedAt == at(2))  // children are not touched
    #expect(result.board.nextNumber == 4)
  }

  @Test func aStalledNextNumberNeverOverwritesAnExistingTask() throws {
    // 2^53: `Number + 1` stops growing, so the second add would mint the same id again (divergence D12)
    let stalled = Board.decode(
      #"{"nextNumber":9007199254740992,"tasks":[]}"#, now: { Timestamp(epochMilliseconds: 0) }, zone: .utc)
    let first = try stalled.applying(.addTask(NewTask(title: "A")), now: at(0), zone: zone).board
    #expect(first.tasks.map { $0.id.raw.string } == ["TB-9007199254740992"])
    #expect(throws: TaskboardError.taskIdInUse("TB-9007199254740992")) {
      try first.applying(.addTask(NewTask(title: "B")), now: at(1), zone: zone)
    }
    #expect(first.tasks.map { $0.title.value.string } == ["A"])
    // other validation errors keep their priority over the collision
    #expect(throws: TaskboardError.titleEmpty) {
      try first.applying(.addTask(NewTask(title: "")), now: at(1), zone: zone)
    }
  }

  @Test func addTaskValidationOrderIsTheContract() {
    // title, status, tags, links, due, source, parent: the first failing check wins
    func fails(_ input: NewTask) -> TaskboardError? {
      do { _ = try Board.empty.applying(.addTask(input), now: at(0), zone: zone) } catch { return error }
      return nil
    }
    #expect(fails(NewTask(title: " ", status: "bogus")) == .titleEmpty)
    #expect(fails(NewTask(title: "x", status: "bogus", links: ["ftp://x"])) == .invalidStatus("bogus"))
    #expect(fails(NewTask(title: "x", links: ["ftp://x"], due: "bad")) == .invalidLink("ftp://x"))
    #expect(
      fails(NewTask(title: "x", due: "bad", source: String(repeating: "a", count: 201).jsString)) == .invalidDue("bad"))
    #expect(
      fails(NewTask(title: "x", source: String(repeating: "a", count: 201).jsString, parent: "TB-9")) == .sourceTooLong)
    #expect(fails(NewTask(title: "x", parent: "TB-9")) == .taskNotFound("TB-9"))
    #expect(fails(NewTask(title: "x", status: "")) == .invalidStatus(""))
  }

  @Test func updateTaskOrderAndAtomicity() throws {
    let board = try add(.empty, NewTask(title: "a", status: "todo"))
    // a bad due after a valid status change aborts the whole patch (nothing is half-applied)
    #expect(throws: TaskboardError.invalidDue("nope")) {
      try board.applying(.updateTask("TB-1", TaskPatch(status: "done", due: .set("nope"))), now: at(1), zone: zone)
    }
    #expect(board.tasks[0].status == .todo)
    // not-found wins over a bad title; an empty patch still bumps updatedAt
    #expect(throws: TaskboardError.taskNotFound("TB-5")) {
      try board.applying(.updateTask("TB-5", TaskPatch(title: "")), now: at(1), zone: zone)
    }
    let touched = try board.applying(.updateTask("TB-1", TaskPatch()), now: at(4), zone: zone)
    #expect(touched.task?.updatedAt == at(4))
  }

  @Test func removeThenAddOfTheSameLinkYieldsAFreshPendingRecord() throws {
    var board = try add(.empty, NewTask(title: "a", links: ["https://example.com/x"]))
    board = try board.applying(
      .setLinkMeta("TB-1", url: "https://example.com/x", LinkMeta(title: "X", state: .ok)), now: at(1), zone: zone
    ).board
    let patched = try board.applying(
      .updateTask(
        "TB-1",
        TaskPatch(
          addLinks: ["https://example.com/y", "HTTPS://EXAMPLE.COM/x"],
          removeLinks: ["https://example.com/x", "not a url"])),
      now: at(2), zone: zone)
    // removeLinks runs before addLinks: x is re-added as a brand-new record, after y
    #expect(patched.task?.links.map { $0.url.href.string } == ["https://example.com/y", "https://example.com/x"])
    #expect(patched.task?.links.allSatisfy { $0.title == nil && $0.state == .pending } == true)
  }

  @Test func completeTaskMatrixRows() throws {
    var board = try add(.empty, NewTask(title: "a"))
    board = try board.applying(.completeTask("TB-1", report: nil), now: at(1), zone: zone).board
    // done with an empty report: the report is attached to the existing item (its `at` is kept)
    let attached = try board.applying(.completeTask("TB-1", report: " R "), now: at(2), zone: zone)
    #expect(attached.task?.timeline.count == 1)
    #expect(attached.task?.timeline.first?.at == at(1))
    #expect(attached.task?.updatedAt == at(2))
    // a blank report on a done task is a no-op: the very same board comes back
    let noop = try board.applying(.completeTask("TB-1", report: "  "), now: at(3), zone: zone)
    #expect(noop.board == board)
    // reopened last: a new completed item is appended
    var reopened = try board.applying(.updateTask("TB-1", .status(.todo)), now: at(4), zone: zone).board
    reopened = try reopened.applying(.updateTask("TB-1", .status(.done)), now: at(5), zone: zone).board
    #expect(reopened.tasks[0].timeline.count == 3)
    let again = try reopened.applying(.completeTask("TB-1", report: "final"), now: at(6), zone: zone)
    #expect(again.task?.timeline.count == 3)  // attached to the last (empty) completed item
  }
}

extension String {
  var jsString: JSString { JSString(self) }
}
