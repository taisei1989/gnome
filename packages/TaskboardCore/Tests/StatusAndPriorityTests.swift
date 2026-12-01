import JSCompat
import Testing

@testable import TaskboardCore

// The two extensions of the frozen contract: seven statuses (D19) and the optional priority (D20). The conformance
// registry rewrites the goldens for them (`conformance/divergences.json`); these tests pin the domain behaviour the
// rewrites describe, and the goldens (unchanged) pin that a board using neither is byte-identical to the reference.

private let zone: any JSTimeZone = .utc
private let epoch: Double = 1_767_225_600_000
private func at(_ seconds: Double) -> Timestamp { Timestamp(epochMilliseconds: epoch + seconds * 1000) }
private func now() -> Timestamp { Timestamp(epochMilliseconds: 1_900_000_000_000) }

private func decode(_ text: JSString) -> Board { Board.decode(text, now: now, zone: zone) }

private func board(_ inputs: [NewTask]) throws -> Board {
  var board = Board.empty
  for (i, input) in inputs.enumerated() {
    board = try board.applying(.addTask(input), now: at(Double(i)), zone: zone).board
  }
  return board
}

private func update(_ board: Board, _ id: JSString, _ patch: TaskPatch, tick: Double = 100) throws -> Board {
  try board.applying(.updateTask(id, patch), now: at(tick), zone: zone).board
}

private func kinds(_ task: BoardTask) -> [String] {
  task.timeline.map { item -> String in
    switch item {
    case .completed: "completed"
    case .reopened: "reopened"
    case .comment: "comment"
    case .run: "run"
    }
  }
}

@Suite("Seven statuses (D19)")
struct ExtraStatusTests {
  @Test func everyStatusDecodesFromItsWireIdAndEncodesBackToIt() {
    let tasks = Status.allCases.enumerated().map { index, status in
      #"{"id":"TB-\#(index + 1)","title":"t","status":"\#(status.id.string)"}"#
    }
    let board = decode(JSString(#"{"tasks":[\#(tasks.joined(separator: ","))]}"#))
    #expect(board.tasks.map(\.status) == Status.allCases)
    let again = decode(board.encodedForDisk())
    #expect(again.tasks.map(\.status) == Status.allCases)
    #expect(again == board)
  }

  @Test func anUnknownStatusStillRepairsToTodo() {
    let board = decode(
      #"{"tasks":[{"id":"TB-1","title":"a","status":"cancelled"},{"id":"TB-2","title":"b","status":"In_Review"}]}"#)
    #expect(board.tasks.map(\.status) == [.todo, .todo])
  }

  @Test func theInvalidStatusErrorListsAllSeven() {
    #expect(
      TaskboardError.invalidStatus("x").message
        == "Invalid status \"x\". Use one of: backlog, todo, in_progress, in_review, done, canceled, duplicate")
  }

  @Test func canceledAndDuplicateAreNeverOverdueButOpenStatusesAre() throws {
    let due = try DueDate.parse("2026-03-14")
    let later = LocalStamp(year: 2026, month: 3, day: 16, hour: 0, minute: 0)
    for status in Status.allCases {
      #expect(due.isOverdue(status: status, now: later) == !status.isClosed, "\(status)")
    }
    #expect(due.isOverdue(status: .inReview, now: later))
    #expect(!due.isOverdue(status: .canceled, now: later))
    #expect(!due.isOverdue(status: .duplicate, now: later))
    // the filter agrees (one rule: `BoardTask.isOverdue`)
    let b = try board(
      Status.allCases.map { NewTask(title: "t", status: $0.id, due: "2026-03-14") })
    let ids = b.tasks(matching: TaskFilter(overdue: true), now: later).map(\.status)
    #expect(ids == [.backlog, .todo, .inProgress, .inReview])
  }

  @Test func addAndUpdateAcceptTheNewIds() throws {
    var b = try board([NewTask(title: "a", status: "in_review"), NewTask(title: "b", status: "canceled")])
    #expect(b.tasks.map(\.status) == [.inReview, .canceled])
    b = try update(b, "TB-1", TaskPatch(status: "duplicate"))
    #expect(b.task(id: "TB-1")?.status == .duplicate)
    #expect(throws: TaskboardError.invalidStatus("cancelled")) { try update(b, "TB-1", TaskPatch(status: "cancelled")) }
  }

  @Test func onlyDoneIsACompletionAndLeavingDoneIsAReopen() throws {
    var b = try board([NewTask(title: "a")])
    // moving between the open statuses and into canceled / duplicate is silent
    for (tick, status) in [Status.inReview, .canceled, .duplicate, .todo].enumerated() {
      b = try update(b, "TB-1", .status(status), tick: Double(tick + 1))
    }
    #expect(kinds(b.tasks[0]).isEmpty)
    // entering done completes, whatever the previous status was (here a canceled task)
    b = try update(b, "TB-1", .status(.canceled), tick: 10)
    b = try update(b, "TB-1", .status(.done), tick: 11)
    #expect(kinds(b.tasks[0]) == ["completed"])
    // leaving done for canceled is a reopen like any move out of done; canceled to todo afterwards is silent
    b = try update(b, "TB-1", .status(.canceled), tick: 12)
    b = try update(b, "TB-1", .status(.todo), tick: 13)
    #expect(kinds(b.tasks[0]) == ["completed", "reopened"])
  }

  @Test func completeTaskStillMovesToDoneFromEveryStatus() throws {
    for status in Status.allCases where status != .done {
      var b = try board([NewTask(title: "a", status: status.id)])
      b = try b.applying(.completeTask("TB-1", report: "r"), now: at(5), zone: zone).board
      #expect(b.tasks[0].status == .done, "\(status)")
      #expect(kinds(b.tasks[0]) == ["completed"], "\(status)")
    }
  }

  @Test func aRecordedRunStillMovesOnlyBacklogAndTodoToInProgress() throws {
    let record = RunRecord(
      raw: [
        "threadId": "t", "projectId": "p", "providerId": "pr", "modelId": "m", "options": [:], "url": "t3code://t/1",
        "at": "2026-01-01T00:00:10.000Z",
      ])
    for status in Status.allCases {
      var b = try board([NewTask(title: "a", status: status.id)])
      b = try b.applying(.recordRun("TB-1", record), now: at(5), zone: zone).board
      #expect(b.tasks[0].status == (status.isUnstarted ? .inProgress : status), "\(status)")
    }
  }

  // MARK: counts

  @Test func countsAlwaysCarryTheReferencesFourInOrder() throws {
    let empty = [BoardTask]().statusCounts()
    #expect(empty.map(\.status) == [.backlog, .todo, .inProgress, .done])
    #expect(empty.map(\.count) == [0, 0, 0, 0])
    let b = try board([NewTask(title: "a", status: "done"), NewTask(title: "b"), NewTask(title: "c")])
    let counts = b.tasks.statusCounts()
    #expect(counts.map(\.status) == [.backlog, .todo, .inProgress, .done])
    #expect(counts.map(\.count) == [0, 2, 0, 1])
  }

  @Test func theExtendedCountsAppearOnlyWhenATaskHoldsThemInAllCasesOrder() throws {
    let b = try board([
      NewTask(title: "a", status: "duplicate"), NewTask(title: "b", status: "in_review"),
      NewTask(title: "c", status: "duplicate"), NewTask(title: "d", status: "done"),
    ])
    let counts = b.tasks.statusCounts()
    #expect(counts.map(\.status) == [.backlog, .todo, .inProgress, .inReview, .done, .duplicate])
    #expect(counts.map(\.count) == [0, 0, 0, 1, 1, 2])
    // canceled has no task: still absent; an in_review task alone adds only in_review
    let only = try board([NewTask(title: "x", status: "canceled")]).tasks.statusCounts()
    #expect(only.map(\.status) == [.backlog, .todo, .inProgress, .done, .canceled])
  }

  @Test func countsFollowTheTasksTheyAreGiven() throws {
    let b = try board([NewTask(title: "a", status: "canceled"), NewTask(title: "b", status: "todo")])
    let filtered = b.tasks(
      matching: TaskFilter(status: .todo), now: LocalStamp(year: 2026, month: 1, day: 1, hour: 0, minute: 0))
    #expect(filtered.statusCounts().map(\.status) == [.backlog, .todo, .inProgress, .done])
  }
}

@Suite("Priority (D20)")
struct PriorityTests {
  @Test func idsAndLabelsDeriveFromAllCasesInOrderOfImportance() {
    #expect(Priority.allCases.map { $0.id.string } == ["urgent", "high", "medium", "low"])
    #expect(Priority.allCases.map { $0.label.string } == ["Urgent", "High", "Medium", "Low"])
    #expect(Priority(id: "high") == .high)
    #expect(Priority(id: "High") == nil && Priority(id: "none") == nil && Priority(id: "") == nil)
  }

  @Test func parseTakesIdsAndNoneAndNothingElse() throws {
    #expect(try Priority.parse("urgent") == .urgent)
    #expect(try Priority.parse("none") == nil)
    for bad: JSString in ["", " low", "Low", "normal", "NONE"] {
      #expect(throws: TaskboardError.invalidPriority(bad)) { try Priority.parse(bad) }
    }
    #expect(try PriorityMatch.parse("low") == .only(.low))
    #expect(try PriorityMatch.parse("none") == .unset)
    #expect(throws: TaskboardError.invalidPriority("")) { try PriorityMatch.parse("") }
  }

  @Test func theErrorTextDerivesFromAllCasesPlusNone() {
    #expect(
      TaskboardError.invalidPriority("x").message
        == "Invalid priority \"x\". Use one of: urgent, high, medium, low, none")
  }

  // MARK: disk and wire shape

  @Test func aTaskWithoutPriorityHasNoPriorityKeyAnywhere() throws {
    let b = try board([NewTask(title: "a")])
    #expect(b.tasks[0].priority == nil)
    #expect(!b.encodedForDisk().string.contains("priority"))
    #expect(b.tasks[0].jsonValue["priority"] == nil)
    #expect(b.jsonValue["tasks"]?.arrayValue?[0]["priority"] == nil)
  }

  @Test func priorityIsWrittenRightAfterStatusAndOnlyWhenSet() throws {
    let b = try board([NewTask(title: "a", status: "in_review", priority: "high")])
    let task = b.tasks[0]
    #expect(task.priority == .high)
    let tree = task.jsonValue
    #expect(tree.objectValue?.keys.map(\.string).prefix(5) == ["id", "title", "description", "status", "priority"])
    let disk = b.encodedForDisk().string
    #expect(disk.contains("\"status\": \"in_review\",\n      \"priority\": \"high\",\n      \"tags\": []"))
    // the streamed encoding and the tree encoding are the same text
    #expect(b.encodedForDisk() == JSON.stringify(b.jsonValue, indent: 2) + "\n")
  }

  @Test func priorityRoundTripsThroughTheFile() throws {
    var b = try board(Priority.allCases.map { NewTask(title: "t", priority: $0.id) } + [NewTask(title: "none")])
    #expect(b.tasks.map(\.priority) == [.urgent, .high, .medium, .low, nil])
    let again = decode(b.encodedForDisk())
    #expect(again == b)
    b = again
    #expect(b.tasks.map(\.priority) == [.urgent, .high, .medium, .low, nil])
  }

  @Test func aBadStoredPriorityIsRepairedToNone() {
    let board = decode(
      """
      {"tasks":[{"id":"TB-1","title":"a","priority":"urgent"},{"id":"TB-2","title":"b","priority":"Urgent"},
      {"id":"TB-3","title":"c","priority":"none"},{"id":"TB-4","title":"d","priority":null},
      {"id":"TB-5","title":"e","priority":2},{"id":"TB-6","title":"f","priority":["high"]},{"id":"TB-7","title":"g"},
      {"id":"TB-8","title":"h","priority":""}]}
      """)
    #expect(board.tasks.map(\.priority) == [.urgent, nil, nil, nil, nil, nil, nil, nil])
    // and the repair is persisted without the key
    let text = board.encodedForDisk().string
    #expect(text.matches(of: /"priority"/).count == 1)  // only TB-1 keeps one
  }

  // MARK: commands

  @Test func addTaskValidatesPriorityAfterStatusAndBeforeLinks() throws {
    #expect(throws: TaskboardError.invalidPriority("normal")) {
      try board([NewTask(title: "a", priority: "normal")])
    }
    // status first
    #expect(throws: TaskboardError.invalidStatus("bogus")) {
      try board([NewTask(title: "a", status: "bogus", priority: "normal")])
    }
    // then priority, before the links
    #expect(throws: TaskboardError.invalidPriority("normal")) {
      try board([NewTask(title: "a", priority: "normal", links: ["ftp://x"])])
    }
    // "" is not "none" for add_task (like status), "none" is no priority
    #expect(throws: TaskboardError.invalidPriority("")) { try board([NewTask(title: "a", priority: "")]) }
    #expect(try board([NewTask(title: "a", priority: "none")]).tasks[0].priority == nil)
    // a failed add writes nothing
    #expect(throws: TaskboardError.self) {
      try Board.empty.applying(.addTask(NewTask(title: "a", priority: "x")), now: at(0), zone: zone)
    }
  }

  @Test func updateTaskSetsChangesAndClearsPriority() throws {
    var b = try board([NewTask(title: "a"), NewTask(title: "b", priority: "low")])
    b = try update(b, "TB-1", .priority(.urgent))
    #expect(b.task(id: "TB-1")?.priority == .urgent)
    b = try update(b, "TB-1", TaskPatch(priority: .set("medium")))
    #expect(b.task(id: "TB-1")?.priority == .medium)
    // absent keeps it
    b = try update(b, "TB-1", TaskPatch(title: "renamed"))
    #expect(b.task(id: "TB-1")?.priority == .medium)
    // null, "" and "none" clear it, `.priority(nil)` too
    for patch in [
      TaskPatch(priority: .clear), TaskPatch(priority: .set("")), TaskPatch(priority: .set("none")), .priority(nil),
    ] {
      var withPriority = try update(b, "TB-1", .priority(.high))
      withPriority = try update(withPriority, "TB-1", patch)
      #expect(withPriority.task(id: "TB-1")?.priority == nil, "\(patch)")
    }
    #expect(b.task(id: "TB-2")?.priority == .low)  // the other task is untouched
  }

  @Test func updateTaskValidatesPriorityAfterStatusAndBeforeDue() throws {
    let b = try board([NewTask(title: "a")])
    #expect(throws: TaskboardError.invalidPriority("normal")) {
      try update(b, "TB-1", TaskPatch(priority: .set("normal"), due: .set("bad")))
    }
    #expect(throws: TaskboardError.invalidStatus("bogus")) {
      try update(b, "TB-1", TaskPatch(status: "bogus", priority: .set("normal")))
    }
    // not-found is still first
    #expect(throws: TaskboardError.taskNotFound("TB-9")) { try update(b, "TB-9", TaskPatch(priority: .set("normal"))) }
  }

  @Test func aPriorityChangeBumpsUpdatedAtAndAddsNoTimelineItem() throws {
    var b = try board([NewTask(title: "a")])
    let before = b.tasks[0]
    b = try update(b, "TB-1", .priority(.high), tick: 50)
    let after = b.tasks[0]
    #expect(after.updatedAt == at(50) && after.updatedAt != before.updatedAt)
    #expect(after.timeline.isEmpty && after.createdAt == before.createdAt)
    // setting the same priority again still bumps updatedAt, like any other update
    b = try update(b, "TB-1", .priority(.high), tick: 60)
    #expect(b.tasks[0].updatedAt == at(60))
  }

  @Test func completeTaskKeepsThePriority() throws {
    var b = try board([NewTask(title: "a", priority: "urgent")])
    b = try b.applying(.completeTask("TB-1", report: "done"), now: at(1), zone: zone).board
    #expect(b.tasks[0].status == .done && b.tasks[0].priority == .urgent)
  }

  // MARK: filter

  @Test func theFilterMatchesAPriorityOrTheirAbsence() throws {
    let b = try board([
      NewTask(title: "a", priority: "urgent"), NewTask(title: "b"), NewTask(title: "c", priority: "low"),
      NewTask(title: "d", status: "done", priority: "urgent"),
    ])
    let noon = LocalStamp(year: 2026, month: 3, day: 15, hour: 12, minute: 0)
    func ids(_ f: TaskFilter) -> [String] { b.tasks(matching: f, now: noon).map { $0.id.raw.string } }
    #expect(ids(TaskFilter(priority: .only(.urgent))) == ["TB-1", "TB-4"])
    #expect(ids(TaskFilter(priority: .only(.medium))).isEmpty)
    #expect(ids(TaskFilter(priority: .unset)) == ["TB-2"])
    // AND with the other filters
    #expect(ids(TaskFilter(status: .done, priority: .only(.urgent))) == ["TB-4"])
    #expect(ids(TaskFilter(priority: .only(.urgent), query: "a")) == ["TB-1"])
    #expect(ids(TaskFilter()).count == 4)
  }

  @Test func theAppsHaystackPathAppliesThePriorityFilterToo() throws {
    let b = try board([NewTask(title: "a", priority: "high"), NewTask(title: "b")])
    let filter = TaskFilter(priority: .only(.high))
    #expect(b.tasks.filter { filter.matches($0, haystack: $0.searchHaystack) }.map { $0.id.raw.string } == ["TB-1"])
    #expect(filter.with(status: .done).priority == .only(.high))
  }
}
