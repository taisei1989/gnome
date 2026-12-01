import JSCompat
import Testing

@testable import TaskboardCore

@Suite("Status")
struct StatusTests {
  /// D19: the reference's four keep their relative order, the three owner-added ones slot in around them.
  @Test func columnOrderIsTheContract() {
    #expect(
      Status.allCases.map { $0.id.string }
        == ["backlog", "todo", "in_progress", "in_review", "done", "canceled", "duplicate"])
    #expect(
      Status.allCases.map { $0.label.string }
        == ["Backlog", "Todo", "In Progress", "In Review", "Done", "Canceled", "Duplicate"])
    #expect(Status.default == .todo)
    #expect(Status.allCases.filter(\.isReference) == [.backlog, .todo, .inProgress, .done])
  }

  @Test func closedStatusesAreDoneCanceledAndDuplicate() {
    #expect(Status.allCases.filter(\.isClosed) == [.done, .canceled, .duplicate])
  }

  @Test func theNewStatusesAreLookedUpByTheirWireIds() {
    #expect(Status(id: "in_review") == .inReview)
    #expect(Status(id: "canceled") == .canceled)
    #expect(Status(id: "duplicate") == .duplicate)
    #expect(Status(id: "cancelled") == nil && Status(id: "in review") == nil && Status(id: "In_Review") == nil)
  }

  @Test func onlyBacklogAndTodoAreUnstarted() {
    #expect(Status.allCases.filter(\.isUnstarted) == [.backlog, .todo])
  }

  @Test func lookupIsExactAndCaseSensitive() {
    #expect(Status(id: "in_progress") == .inProgress)
    #expect(Status(id: "Todo") == nil)
    #expect(Status(id: "") == nil)
  }
}

@Suite("Naming and shape")
struct ShapeTests {
  @Test func emptyBoardStartsAtOne() {
    #expect(Board.empty.nextNumber == 1)
    #expect(Board.empty.tasks.isEmpty)
  }

  @Test func sourceLimitIs200Units() {
    #expect(TaskSource.maxLength == 200)
    #expect(NoticeList.max == 300 && NoticeList.keep == 50)
  }

  @Test func fieldPatchHasThreeDistinctStates() {
    let states: [FieldPatch<JSString>] = [.keep, .clear, .set("")]
    #expect(Set(states).count == 3)  // absent, null and "" can never be confused
  }
}
