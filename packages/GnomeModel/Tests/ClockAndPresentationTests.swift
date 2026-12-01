// Local time: the minute clock, due labels and overdue at minute rollover (time zone injected), the timeline's `M/d HH:mm`,
// line-end carets, and the inspector projection.

import Foundation
import JSCompat
import Synchronization
import TaskboardCore
import Testing

@testable import GnomeModel

private func calendar(_ zone: String) -> Calendar {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = TimeZone(identifier: zone)!
  return calendar
}

private func instant(
  _ zone: String, _ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0
)
  -> Date
{
  calendar(zone).date(
    from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
}

@MainActor
@Suite("The minute clock")
struct MinuteClockTests {
  private func boardGnome(clock: LocalClock) -> Gnome {
    var builder = TestBoard()
    builder.add("Timed", due: "2026-11-30T09:00")
    builder.add("Day", due: "2026-11-30")
    builder.add("Done", status: .done, due: "2026-11-01")
    let gnome = makeGnome(clock: clock)
    deliver(gnome, builder.board)
    return gnome
  }

  private func mark(_ gnome: Gnome, _ id: Int) -> Presentation.DueMark {
    let card = gnome.index.card(issue(id))!
    return Presentation.dueMark(card.due!, status: card.status, now: gnome.clock.now)
  }

  @Test func aTimedDueTurnsOverdueTheMinuteAfterItsTime() {
    let now = Mutex(instant("Asia/Tokyo", 2026, 11, 30, 8, 59, 30))
    let clock = LocalClock(calendar: calendar("Asia/Tokyo"), source: { now.withLock { $0 } })
    let gnome = boardGnome(clock: clock)
    #expect(mark(gnome, 1).text == "今日 09:00" && !mark(gnome, 1).isOverdue)

    now.withLock { $0 = instant("Asia/Tokyo", 2026, 11, 30, 9, 0, 40) }
    clock.refresh()
    #expect(clock.now == LocalMinute(year: 2026, month: 11, day: 30, hour: 9, minute: 0))
    #expect(!mark(gnome, 1).isOverdue)  // 09:00 is not before 09:00

    now.withLock { $0 = instant("Asia/Tokyo", 2026, 11, 30, 9, 1, 0) }
    clock.refresh()
    #expect(mark(gnome, 1).isOverdue)
    #expect(mark(gnome, 1).accessibilityLabel == "期限切れ 2026/11/30 09:00")
  }

  @Test func aDateOnlyDueTurnsOverdueAtMidnightAndTodayBecomesAPastDate() {
    let now = Mutex(instant("Asia/Tokyo", 2026, 11, 30, 23, 59, 30))
    let clock = LocalClock(calendar: calendar("Asia/Tokyo"), source: { now.withLock { $0 } })
    let gnome = boardGnome(clock: clock)
    #expect(mark(gnome, 2).text == "今日" && !mark(gnome, 2).isOverdue)

    now.withLock { $0 = instant("Asia/Tokyo", 2026, 12, 1, 0, 0, 5) }
    clock.refresh()
    #expect(mark(gnome, 2).isOverdue)
    #expect(mark(gnome, 2).text == "11/30")
  }

  @Test func aDoneIssueIsNeverOverdue() {
    let now = Mutex(instant("Asia/Tokyo", 2026, 12, 25, 12, 0))
    let clock = LocalClock(calendar: calendar("Asia/Tokyo"), source: { now.withLock { $0 } })
    #expect(!mark(boardGnome(clock: clock), 3).isOverdue)
  }

  @Test func theSameInstantIsADifferentMinuteInAnotherZone() {
    let moment = instant("UTC", 2026, 11, 30, 23, 59, 30)  // 08:59 on the 1st in Tokyo, 18:59 in New York
    let utc = LocalClock(calendar: calendar("UTC"), source: { moment })
    let tokyo = LocalClock(calendar: calendar("Asia/Tokyo"), source: { moment })
    let newYork = LocalClock(calendar: calendar("America/New_York"), source: { moment })
    #expect(utc.now == LocalMinute(year: 2026, month: 11, day: 30, hour: 23, minute: 59))
    #expect(tokyo.now == LocalMinute(year: 2026, month: 12, day: 1, hour: 8, minute: 59))
    #expect(newYork.now == LocalMinute(year: 2026, month: 11, day: 30, hour: 18, minute: 59))
    // the due 2026-11-30 09:00 is "today" on the 30th, and a past date a day later
    #expect(mark(boardGnome(clock: utc), 1).text == "今日 09:00")
    #expect(mark(boardGnome(clock: newYork), 1).text == "今日 09:00")
    #expect(mark(boardGnome(clock: tokyo), 1).text == "11/30 09:00")
  }

  @Test func theTickSleepsToTheNextMinuteBoundary() {
    let at = Mutex(instant("Asia/Tokyo", 2026, 11, 30, 8, 59, 30))
    let clock = LocalClock(calendar: calendar("Asia/Tokyo"), source: { at.withLock { $0 } })
    #expect(clock.untilNextMinute() == .milliseconds(30_050))
    at.withLock { $0 = instant("Asia/Tokyo", 2026, 11, 30, 9, 0, 0) }
    #expect(clock.untilNextMinute() == .milliseconds(60_050))
  }

  @Test func onlyAChangeOfMinuteNotifiesObservers() {
    let at = Mutex(instant("Asia/Tokyo", 2026, 11, 30, 8, 59, 10))
    let clock = LocalClock(calendar: calendar("Asia/Tokyo"), source: { at.withLock { $0 } })
    let fired = Mutex(0)
    withObservationTracking {
      _ = clock.now
    } onChange: {
      fired.withLock { $0 += 1 }
    }
    at.withLock { $0 = instant("Asia/Tokyo", 2026, 11, 30, 8, 59, 50) }
    clock.refresh()  // the same minute: no notification
    #expect(fired.withLock { $0 } == 0)
    at.withLock { $0 = instant("Asia/Tokyo", 2026, 11, 30, 9, 0, 1) }
    clock.refresh()
    #expect(fired.withLock { $0 } == 1)
  }

  @Test func aCardLabelFollowsTheMinuteOnlyWhenTheCardHasADue() {
    let at = Mutex(instant("Asia/Tokyo", 2026, 11, 30, 8, 59, 10))
    let clock = LocalClock(calendar: calendar("Asia/Tokyo"), source: { at.withLock { $0 } })
    var builder = TestBoard()
    builder.add("Timed", due: "2026-11-30T09:00")
    builder.add("Undated")
    let gnome = makeGnome(clock: clock)
    deliver(gnome, builder.board)

    func notifications(of id: Int, whenTheClockMovesTo minute: Int) -> Int {
      let card = gnome.index.card(issue(id))!
      let fired = Mutex(0)
      withObservationTracking {
        _ = Presentation.cardAccessibilityLabel(card, now: clock.now)
      } onChange: {
        fired.withLock { $0 += 1 }
      }
      at.withLock { $0 = instant("Asia/Tokyo", 2026, 11, 30, 9, minute, 1) }
      clock.refresh()
      return fired.withLock { $0 }
    }
    #expect(notifications(of: 2, whenTheClockMovesTo: 0) == 0)  // a card without a due never reads the clock
    #expect(notifications(of: 1, whenTheClockMovesTo: 1) == 1)
  }

  @Test func theProcessCalendarHonoursTZ() {
    #expect(LocalClock.processCalendar(environment: ["TZ": "Asia/Tokyo"]).timeZone.identifier == "Asia/Tokyo")
    #expect(
      LocalClock.processCalendar(environment: ["TZ": ":America/New_York"]).timeZone.identifier == "America/New_York")
    #expect(LocalClock.processCalendar(environment: ["TZ": "Not/AZone"]).timeZone == Calendar.current.timeZone)
    #expect(LocalClock.processCalendar(environment: [:]).timeZone == Calendar.current.timeZone)
  }

  @Test func theEditorConvertsBetweenDatesAndDueValues() {
    let tokyo = LocalClock(calendar: calendar("Asia/Tokyo"), source: { Date() })
    let day = instant("Asia/Tokyo", 2026, 12, 3, 0, 0)
    let time = instant("Asia/Tokyo", 2026, 1, 1, 14, 30)
    #expect(tokyo.due(day: day, time: nil) == DueValue(year: 2026, month: 12, day: 3))
    #expect(tokyo.due(day: day, time: time) == DueValue(year: 2026, month: 12, day: 3, hour: 14, minute: 30))
    #expect(
      tokyo.date(DueValue(year: 2026, month: 12, day: 3, hour: 14, minute: 30)!)
        == instant("Asia/Tokyo", 2026, 12, 3, 14, 30))
  }
}

@MainActor
@Suite("Presentation of time and text")
struct TimePresentationTests {
  private let tokyo = JSFixedOffsetTimeZone(offsetMilliseconds: 9 * 3_600_000)

  private func stamp(_ iso: String) -> Timestamp {
    Timestamp(validating: JSString(iso), in: JSFixedOffsetTimeZone.utc)!
  }

  @Test func shortTimeIsMonthDayWithoutPaddingAndTwentyFourHourClock() {
    #expect(Presentation.shortTime(stamp("2026-11-29T14:05:00.000Z"), in: tokyo) == "11/29 23:05")
    // across midnight, hour padded
    #expect(Presentation.shortTime(stamp("2026-11-30T23:05:00.000Z"), in: tokyo) == "12/1 08:05")
    // midnight is 00, not 24
    #expect(Presentation.shortTime(stamp("2026-01-02T15:00:00.000Z"), in: tokyo) == "1/3 00:00")
    #expect(Presentation.shortTime(stamp("2026-11-29T14:05:00.000Z"), in: JSFixedOffsetTimeZone.utc) == "11/29 14:05")
  }

  @Test func lineEndOffsetsAreUTF16AndStopBeforeACarriageReturn() {
    #expect(Presentation.lineEndOffsets("ab\ncde\r\n\nf") == [2, 6, 8, 10])
    #expect(Presentation.lineEndOffsets("") == [0])
    #expect(Presentation.lineEndOffsets("😀\nx") == [2, 4])  // a surrogate pair is two UTF-16 units
    #expect(Presentation.lineEndOffset("ab\ncde", line: 1) == 6)
    #expect(Presentation.lineEndOffset("ab\ncde", line: 9) == 6)  // past the end: the end of the text
  }

  @Test func descriptionRowsClassifyChecklistLinesAndKeepFencedOnesLiteral() {
    let rows = Presentation.descriptionRows("intro\n- [x] done\n  * [ ] nested\n```\n- [ ] fenced\n```\n\n")
    #expect(
      rows == [
        .text(line: 0, text: "intro", caretOffset: 5),
        .checkbox(line: 1, indent: 0, checked: true, text: "done"),
        .checkbox(line: 2, indent: 2, checked: false, text: "nested"),
        .text(line: 3, text: "```", caretOffset: 35),
        .text(line: 4, text: "- [ ] fenced", caretOffset: 48),  // inside the fence: literal, not a checkbox
        .text(line: 5, text: "```", caretOffset: 52),
        .text(line: 6, text: "", caretOffset: 53),
        .text(line: 7, text: "", caretOffset: 54),
      ])
  }
}

@MainActor
@Suite("Inspector projection")
struct InspectorProjectionTests {
  @Test func theInspectorShowsTheIssueItsParentSubIssuesLinksAndTimeline() throws {
    var builder = TestBoard()
    let parent = builder.add("Parent", status: .inProgress)
    let child = builder.add(
      "Child", description: "  \n- [ ] a\n- [x] b", tags: ["Bug"],
      links: ["https://example.com/p", "http://plain.example/"],
      due: "2026-12-03", parent: parent)
    builder.add("Sibling", status: .done, parent: parent)
    builder.apply(.setLinkMeta(child.raw, url: "https://example.com/p", LinkMeta(title: "A page", state: .ok)))
    builder.apply(
      .setLinkMeta(child.raw, url: "http://plain.example/", LinkMeta(title: nil, state: .error(code: "fetch_failed"))))
    builder.apply(.addComment(child.raw, body: "  first\n- [x] shown\n"))
    builder.apply(
      .recordRun(
        child.raw, runRecord(thread: "th-9", provider: "claude", model: "sonnet", url: "t3code://threads/e/th-9")))
    builder.apply(.updateTask(child.raw, .status(.done)))
    let gnome = makeGnome()
    deliver(gnome, builder.board)
    gnome.open(IssueID(child))
    let facts = try #require(gnome.inspector)

    #expect(facts.idText == "TB-2" && facts.title == "Child" && facts.status == .done)
    #expect(facts.parent == ParentCrumb(id: IssueID(parent), idText: "TB-1", title: "Parent"))
    #expect(facts.due == DueValue(year: 2026, month: 12, day: 3))
    #expect(facts.tags.map(\.label) == ["Bug"])
    #expect(facts.descriptionIsBlank == false)
    #expect(facts.links.map(\.label) == ["A page", "plain.example"])
    #expect(facts.links.map(\.isClickable) == [true, false])  // only https is clickable
    #expect(facts.links[0].errorHelp == nil)
    #expect(facts.links[1].errorHelp == L10n(.ja).linkErrorHelp("fetch_failed"))

    // the run's provider is unknown to an empty cache: raw ids, no logo key
    let kinds = facts.timeline.map { row -> String in
      switch row {
      case .created: "created"
      case .run(_, _, let label, let key, let name, let url): "run \(label) | \(key) | \(name) | \(url ?? "-")"
      case .completed(_, _, let report): "completed \(report.count)"
      case .reopened: "reopened"
      case .comment(_, _, let body): "comment \(body.count)"
      case .automation: "automation"
      }
    }
    #expect(
      kinds == [
        "created", "comment 2", "run claude / sonnet |  | claude | t3code://threads/e/th-9", "completed 0",
      ])

    // the cached catalog names the provider and the model, and picks the logo key
    gnome.catalog = TestCatalog.standard
    if case .run(_, _, let label, let key, let name, _)? = gnome.inspector?.timeline.dropFirst(2).first {
      #expect((label, key, name) == ("Claude / Sonnet", "claudeAgent", "Claude"))
    } else {
      Issue.record("the run is the third row")
    }

    // the parent shows its children and their progress
    gnome.open(IssueID(parent))
    #expect(gnome.inspector?.subIssues.map(\.title) == ["Child", "Sibling"])
    #expect(gnome.inspector?.subIssues.map(\.accessibilityLabel) == ["Child, TB-2, 完了", "Sibling, TB-3, 完了"])
    gnome.preferences.language = .en
    #expect(gnome.inspector?.subIssues.map(\.accessibilityLabel) == ["Child, TB-2, Done", "Sibling, TB-3, Done"])
    #expect(gnome.inspector?.subIssueProgress == ChecklistFraction(done: 2, total: 2))
  }

  @Test func theDescriptionIsBlankByJavaScriptTrimNotFoundations() {
    var builder = TestBoard()
    builder.add("A", description: "\u{FEFF}")  // U+FEFF is whitespace to JS `trim()`, not to Swift
    builder.add("B", description: "\u{0085}")  // U+0085 is whitespace to Swift, not to JS `trim()`
    let gnome = makeGnome()
    deliver(gnome, builder.board)
    gnome.open(issue(1))
    #expect(gnome.inspector?.descriptionIsBlank == true)
    gnome.open(issue(2))
    #expect(gnome.inspector?.descriptionIsBlank == false)
  }

  @Test func providerLogoKeysFollowTheDriverAndTheRegistryAgentId() {
    let names = T3CatalogNames(TestCatalog.standard)
    #expect(names.providers["codex"]?.logoKey == "codex")
    #expect(names.providers["acpRegistry_devin"]?.logoKey == "acpRegistry:devin")
    #expect(names.providers["claude"]?.modelLabels == ["sonnet": "Sonnet", "opus": "Opus"])
  }
}
