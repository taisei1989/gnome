import JSCompat
import Testing

@testable import TaskboardCore

private let zone: any JSTimeZone = .utc
private let epoch: Double = 1_767_225_600_000
private func at(_ s: Double) -> Timestamp { Timestamp(epochMilliseconds: epoch + s * 1000) }

private func board(_ inputs: [NewTask]) throws -> Board {
  var board = Board.empty
  for (i, input) in inputs.enumerated() {
    board = try board.applying(.addTask(input), now: at(Double(i)), zone: zone).board
  }
  return board
}

@Suite("TaskFilter, sorting, tag counts, labels")
struct FilterTests {
  let noon = LocalStamp(year: 2026, month: 3, day: 15, hour: 12, minute: 0)

  @Test func statusTagAndQueryUseTheReferencesRules() throws {
    let b = try board([
      NewTask(title: "Alpha", description: "line1", tags: ["Bug"]),
      NewTask(title: "Gamma", status: "done", tags: ["ΑΣ"]),
      NewTask(title: "gamma 2"),
    ])
    func ids(_ f: TaskFilter) -> [String] { b.tasks(matching: f, now: noon).map { $0.id.raw.string } }
    #expect(ids(TaskFilter(status: .done)) == ["TB-2"])
    #expect(ids(TaskFilter(tag: "bug")) == ["TB-1"])
    #expect(ids(TaskFilter(tag: " bug")).isEmpty)  // the tag is not trimmed
    #expect(ids(TaskFilter(tag: "ας")) == ["TB-2"])  // final sigma: ΑΣ lowercases to ας
    #expect(ids(TaskFilter(tag: "")) == ["TB-1", "TB-2", "TB-3"])  // empty means no filter
    #expect(ids(TaskFilter(query: "  GAMMA ")) == ["TB-2", "TB-3"])
    #expect(ids(TaskFilter(query: "tb-1")) == ["TB-1"])
    #expect(ids(TaskFilter(query: "Alpha\nline1")) == ["TB-1"])  // fields are joined with a newline
    #expect(ids(TaskFilter(query: "   ")) == ["TB-1", "TB-2", "TB-3"])
  }

  @Test func sourceSourcePrefixOverdueAndDueBy() throws {
    let b = try board([
      NewTask(title: "a", due: "2026-03-14", source: "gcal:1"),
      NewTask(title: "b", due: "2026-03-15T11:59", source: "gcal:2"),
      NewTask(title: "c", status: "done", due: "2026-03-01", source: "slack:x"),
      NewTask(title: "d", due: "2026-03-15T12:00"),
      NewTask(title: "e", due: "2026-03-15", source: "😀x"), NewTask(title: "f"),
    ])
    func ids(_ f: TaskFilter) -> [String] { b.tasks(matching: f, now: noon).map { $0.id.raw.string } }
    #expect(ids(TaskFilter(source: "gcal:1")) == ["TB-1"])
    #expect(ids(TaskFilter(sourcePrefix: "gcal:")) == ["TB-1", "TB-2"])
    #expect(ids(TaskFilter(sourcePrefix: "GCAL")).isEmpty)  // case-sensitive
    // a lone high surrogate matches an emoji (UTF-16 prefix)
    #expect(ids(TaskFilter(sourcePrefix: JSString(units: [0xD83D]))) == ["TB-5"])
    #expect(ids(TaskFilter(source: "")).count == 6)
    // overdue: strict, a bare date ends at 23:59, done is never overdue
    #expect(ids(TaskFilter(overdue: true)) == ["TB-1", "TB-2"])
    #expect(ids(TaskFilter(overdue: false)) == ["TB-3", "TB-4", "TB-5", "TB-6"])
    // due_by: inclusive, tasks without due never match, done tasks are not excluded
    #expect(ids(TaskFilter(dueBy: try DueDate.parse("2026-03-14"))) == ["TB-1", "TB-3"])
    #expect(ids(TaskFilter(dueBy: try DueDate.parse("2026-03-15T12:00"))) == ["TB-1", "TB-2", "TB-3", "TB-4"])
  }

  @Test func appSearchAgainstAPrecomputedHaystackEqualsTheFullFilter() throws {
    let b = try board([NewTask(title: "Alpha", tags: ["Bug"]), NewTask(title: "Beta", status: "done")])
    let filter = TaskFilter(status: .done, query: "BET")
    for task in b.tasks {
      #expect(filter.matches(task, haystack: task.searchHaystack) == filter.matches(task, now: noon))
    }
    #expect(b.tasks[0].searchHaystack == "tb-1\nalpha\n\nbug")
  }

  @Test func sortIsUpdatedDescendingAndStableForTies() throws {
    var b = try board([NewTask(title: "a"), NewTask(title: "b"), NewTask(title: "c")])
    b = try b.applying(.updateTask("TB-1", TaskPatch()), now: at(10), zone: zone).board
    b = try b.applying(.updateTask("TB-3", TaskPatch()), now: at(10), zone: zone).board
    #expect(b.tasks.sortedByUpdatedDescending().map { $0.id.raw.string } == ["TB-1", "TB-3", "TB-2"])
  }

  @Test func tagCountsKeepTheFirstSpellingInBoardOrder() throws {
    let b = try board([
      NewTask(title: "a", tags: ["Bug", "ui"]), NewTask(title: "b", tags: ["BUG"]),
      NewTask(title: "c", tags: ["Ui", "x"]),
    ])
    #expect(b.tagCounts().map { "\($0.tag.string)=\($0.count)" } == ["Bug=2", "ui=2", "x=1"])
  }

  @Test func tagColourIdentityIsTheReferencesHash() {
    // h = h*31 + codePoint over the lowercased tag, uint32, index = h % 8 (app.js tagColor)
    #expect(tagPaletteIndex("a") == 97 % 8)
    #expect(tagPaletteIndex("A") == 97 % 8)
    #expect(tagPaletteIndex("ab") == (97 * 31 + 98) % 8)
    #expect(tagPaletteIndex("😀") == 0x1F600 % 8)
  }

  @Test func labelsAndTicketPrompt() throws {
    #expect(hostPathLabel("https://www.example.com/a/b/") == "example.com/a/b")
    #expect(hostPathLabel("https://example.com/?") == "example.com")
    #expect(
      // 28 units
      hostPathLabel("https://example.com/xxxxxxxxxxxxxxxxxxxxxxxxxxx") == "example.com/xxxxxxxxxxxxxxxxxxxxxxxxxxx")
    #expect(
      hostPathLabel("https://example.com/xxxxxxxxxxxxxxxxxxxxxxxxxxxx") == "example.com/xxxxxxxxxxxxxxxxxxxxxxxxxx…")
    #expect(hostPathLabel("https://user:pw@example.com:8080/p") == "example.com/p")
    #expect(hostPathLabel("https://[::1]:8080/p") == "[::1]/p")
    #expect(hostPathLabel("not a url") == "not a url")
    #expect(hostPathLabel("https://日本.jp/パス") == "xn--wgv71a.jp/%E3%83%91%E3%82%B9")
    var b = try board([
      NewTask(
        title: "Title", description: "line1\nline2\n", tags: ["a", "b c"],
        links: ["https://x.test/", "https://y.test/"])
    ])
    b = try b.applying(
      .setLinkMeta("TB-1", url: "https://x.test/", LinkMeta(title: "X Title", state: .ok)), now: at(9), zone: zone
    ).board
    #expect(
      ticketPrompt(b.tasks[0]).string
        == "# TB-1 Title\n\nline1\nline2\n\nTags: a, b c\n\nLinks:\n- X Title: https://x.test/\n- https://y.test/")
    #expect(ticketPrompt(try board([NewTask(title: "T", description: "  \n")]).tasks[0]) == "# TB-1 T")
    #expect(linkLabel(b.tasks[0].links[0]) == "X Title" && linkLabel(b.tasks[0].links[1]) == "y.test")
  }
}

@Suite("DueDate, TaskSource, LocalStamp")
struct DueAndSourceTests {
  @Test func canonicalDueAcceptsTheDocumentedForms() {
    #expect(DueDate(canonicalizing: "2026-03-15")?.raw == "2026-03-15")
    #expect(DueDate(canonicalizing: " 2026-03-15T09:30 ")?.raw == "2026-03-15T09:30")
    #expect(DueDate(canonicalizing: "2026-03-15 09:30:59")?.raw == "2026-03-15T09:30")  // space ok, seconds dropped
    #expect(DueDate(canonicalizing: "0000-02-29")?.raw == "0000-02-29")  // year 0 is a leap year
    #expect(DueDate(canonicalizing: "2000-02-29") != nil)
    for bad: JSString in [
      "", "   ", "2026-02-29", "1900-02-29", "2100-02-29", "2026-13-01", "2026-00-10", "2026-01-00", "2026-04-31",
      "2026-03-15T24:00",
      "2026-03-15T09:60", "2026-03-15T09:30:60", "2026-03-15t09:30", "2026-03-15  09:30", "2026-03-15T09:30Z",
      "2026-03-15T09:30.5",
      "2026-3-15", "２０２６-03-15", "2026-03-15\u{200B}",
    ] {
      #expect(DueDate(canonicalizing: bad) == nil, "\(bad)")
    }
    #expect(DueDate(canonicalizing: "\u{FEFF}2026-03-15\u{3000}") != nil)  // JS trim, not Foundation's
  }

  @Test func parseDueErrorQuotesTheFirst80UnitsOfTheRawValue() {
    let long = JSString(String(repeating: "x", count: 100))
    #expect(throws: TaskboardError.invalidDue(JSString(String(repeating: "x", count: 80)))) { try DueDate.parse(long) }
    #expect(TaskboardError.invalidDue("bad").message == "due must be YYYY-MM-DD or YYYY-MM-DDTHH:MM (local time): bad")
  }

  @Test func endOfADayAndOverdueSemantics() throws {
    let day = try DueDate.parse("2026-03-15")
    #expect(day.endStamp.raw == "2026-03-15T23:59")
    let timed = try DueDate.parse("2026-03-15T09:30")
    let during = LocalStamp(year: 2026, month: 3, day: 15, hour: 9, minute: 30)
    let after = LocalStamp(year: 2026, month: 3, day: 15, hour: 9, minute: 31)
    #expect(!timed.isOverdue(status: .todo, now: during))  // not overdue during the due minute
    #expect(timed.isOverdue(status: .todo, now: after))
    #expect(!timed.isOverdue(status: .done, now: after))  // done is never overdue
    #expect(day.isOverdue(status: .todo, now: LocalStamp(year: 2026, month: 3, day: 16, hour: 0, minute: 0)))
    #expect(!day.isOverdue(status: .inProgress, now: LocalStamp(year: 2026, month: 3, day: 15, hour: 23, minute: 59)))
  }

  @Test func localStampPadsLikeTheReference() {
    #expect(LocalStamp(year: 7, month: 1, day: 2, hour: 3, minute: 4).raw == "0007-01-02T03:04")
    #expect(LocalStamp(epochMilliseconds: 1_767_225_600_000, in: .utc).raw == "2026-01-01T00:00")
    #expect(
      LocalStamp(epochMilliseconds: 1_767_225_600_000, in: JSFixedOffsetTimeZone(offsetMilliseconds: 9 * 3_600_000)).raw
        == "2026-01-01T09:00")
  }

  @Test func sourceRules() throws {
    #expect(try TaskSource.parse("  gcal:1  ")?.value == "gcal:1")
    #expect(try TaskSource.parse("   ") == nil && TaskSource.parse("") == nil)
    let emoji100 = JSString(String(repeating: "😀", count: 100))  // 200 units
    #expect(try TaskSource.parse(emoji100)?.value == emoji100)
    #expect(throws: TaskboardError.sourceTooLong) { try TaskSource.parse(JSString(String(repeating: "😀", count: 101))) }
    // measured AFTER trim; a stored too-long value is dropped (not truncated)
    #expect(try TaskSource.parse(" " + JSString(String(repeating: "a", count: 200)) + " ") != nil)
    #expect(TaskSource(stored: .string(JSString(String(repeating: "a", count: 201)))) == nil)
    #expect(TaskSource(stored: .number(5)) == nil && TaskSource(stored: nil) == nil)
    #expect(TaskboardError.sourceTooLong.message == "source must be at most 200 characters")
  }
}
