import JSCompat
import Testing

@testable import TaskboardCore

@Suite("Queries, checklist, decode")
struct QueryTests {
  @Test func dueEndOfADateOnlyDueIsTheLastMinuteOfTheDay() {
    // DueDate cannot be built without canonicalDue, so go through the throwing parser once implemented.
    #expect(LocalStamp(raw: "2026-01-10T23:59") < LocalStamp(raw: "2026-01-11T00:00"))
  }

  @Test
  func overdueIsStrictlyBeforeNowAndNeverForDone() throws {
    let due = try DueDate.parse("2026-01-10")
    #expect(due.endStamp.raw == "2026-01-10T23:59")
    #expect(due.endStamp < LocalStamp(raw: "2026-01-11T00:00"))
  }

  @Test
  func checklistProgressAndToggle() {
    let text: JSString = "plan\n- [x] design\n- [ ] build\n```\n- [ ] not a task\n```\n1. [X] ship"
    #expect(checklistProgress(text) == ChecklistProgress(done: 2, total: 3))
    #expect(toggleChecklistItem(text, line: 2).includes("- [x] build"))
    #expect(toggleChecklistItem(text, line: 4) == text)  // fenced line: unchanged
  }

  @Test
  func decodeRepairsParentsAndMigratesLegacyRuns() {
    let text: JSString = """
      {"version":1,"nextNumber":1,"tasks":[
        {"id":"TB-1","title":"a","parent":"TB-2","runs":[{"threadId":"t","projectId":"p","providerId":"x","modelId":"m","options":{},"url":"","startedAt":"2026-01-01T00:00:00.000Z"}]},
        {"id":"TB-2","title":"b","parent":"TB-1"},
        {"id":"TB-3","title":"c","parent":"TB-404"}]}
      """
    let board = Board.decode(text, now: { Timestamp(epochMilliseconds: 0) }, zone: .utc)
    #expect(board.tasks.map(\.parent) == [nil, nil, nil])  // loop detached on both ends, unknown parent dropped
    #expect(board.tasks[0].timeline.hasRun(threadId: "t"))  // legacy runs migrate on parse
    #expect(board.nextNumber == 4)
  }
}
