import JSCompat
import Testing

@testable import TaskboardCore

@Suite("Status")
struct StatusTests {
  @Test func columnOrderIsTheContract() {
    #expect(Status.allCases.map { $0.id.string } == ["backlog", "todo", "in_progress", "done"])
    #expect(Status.allCases.map { $0.label.string } == ["Backlog", "Todo", "In Progress", "Done"])
    #expect(Status.default == .todo)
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
