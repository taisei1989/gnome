// The Done column's age window: only the issues completed in the last 7 local days are listed, the header still counts
// all of them, and the rest is one command away.

import Foundation
import JSCompat
import Observation
import Synchronization
import TaskboardCore
import Testing

@testable import GnomeModel

private func calendar(_ zone: String) -> Calendar {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = TimeZone(identifier: zone)!
  return calendar
}

private func instant(_ zone: String, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
  calendar(zone).date(
    from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute, second: second))!
}

/// A settable "now" for a `LocalClock` under test.
private final class Moment: Sendable {
  private let value: Mutex<Date>
  init(_ date: Date) { value = Mutex(date) }
  var date: Date { value.withLock { $0 } }
  func set(_ date: Date) { value.withLock { $0 = date } }
}

/// 2026-11-25T00:00+09:00: the start of the oldest day of the window at Tokyo on 2026-12-01.
private let cutoff = 1_795_532_400_000.0
private let day = 86_400_000.0

@MainActor
@Suite("The Done column's recent window")
struct CompletedWindowTests {
  /// Tokyo, 2026-12-01 10:00: today and the six days before are 11/25 to 12/1.
  private let nowAtTokyo = instant("Asia/Tokyo", 12, 1, 10, 0)

  private func gnome(_ builder: TestBoard, now: Moment? = nil) -> Gnome {
    let moment = now ?? Moment(nowAtTokyo)
    let gnome = makeGnome(clock: LocalClock(calendar: calendar("Asia/Tokyo"), source: { moment.date }))
    deliver(gnome, builder.board)
    return gnome
  }

  /// A task completed at `milliseconds` (created a minute earlier).
  @discardableResult
  private func completed(
    _ builder: inout TestBoard, _ title: String, at milliseconds: Double, tags: [String] = []
  ) -> TaskID {
    builder.travel(toMilliseconds: milliseconds - 60_000)
    let id = builder.add(title, tags: tags, tickFirst: false)
    builder.travel(toMilliseconds: milliseconds)
    builder.apply(.completeTask(id.raw, report: nil), tickFirst: false)
    return id
  }

  private func done(_ gnome: Gnome) -> ColumnFacts { gnome.index.column(.done, matching: gnome.filter) }

  // MARK: The window

  @Test func theCutoffIsTheStartOfTheLocalDaySixDaysBack() {
    let clock = LocalClock(calendar: calendar("Asia/Tokyo"), source: { instant("Asia/Tokyo", 12, 1, 10, 0) })
    #expect(clock.recentCutoff == Date(timeIntervalSince1970: cutoff / 1000))
    #expect(LocalClock.recentDays == 7)
  }

  @Test func aDayWithoutMidnightOrWithAnExtraHourStillStartsAtItsOwnMidnight() {
    // New York left daylight time on 2026-11-01: 11/3 minus six days is 10/28, 00:00 EDT (04:00Z), 7 x 24 h + 1 h ago.
    let clock = LocalClock(
      calendar: calendar("America/New_York"), source: { instant("America/New_York", 11, 3, 12, 0) })
    #expect(clock.recentCutoff == instant("America/New_York", 10, 28, 0, 0))
    #expect(clock.recentCutoff == Date(timeIntervalSince1970: 1_793_160_000))
  }

  @Test func anIssueCompletedExactlyAtTheCutoffIsShownAndOneMillisecondBeforeIsHidden() {
    var builder = TestBoard()
    let edge = completed(&builder, "edge", at: cutoff)
    completed(&builder, "before", at: cutoff - 1)
    let column = done(gnome(builder))
    #expect(column.cards.map(\.idText) == [edge.raw.string])
    #expect(column.hiddenCount == 1)
  }

  @Test func theLastCompletionDecidesWhenAnIssueWasReopenedAndCompletedAgain() {
    var builder = TestBoard()
    let id = completed(&builder, "again", at: cutoff - 5 * day)  // first completed long ago
    builder.travel(toMilliseconds: cutoff - 4 * day)
    builder.apply(.updateTask(id.raw, .status(.todo)), tickFirst: false)  // reopened
    builder.travel(toMilliseconds: cutoff + 2 * day)
    builder.apply(.updateTask(id.raw, .status(.done)), tickFirst: false)  // completed again, inside the window
    let column = done(gnome(builder))
    #expect(column.cards.map(\.idText) == [id.raw.string])
    #expect(column.hiddenCount == 0)
  }

  @Test func laterActivityDoesNotMakeAnOldCompletionRecent() {
    var builder = TestBoard()
    let id = completed(&builder, "commented", at: cutoff - 3 * day)
    builder.travel(toMilliseconds: cutoff + 3 * day)
    builder.apply(.addComment(id.raw, body: "a note today"), tickFirst: false)  // bumps updatedAt, not the completion
    #expect(done(gnome(builder)).cards.isEmpty)
    #expect(done(gnome(builder)).hiddenCount == 1)
  }

  @Test func anIssueDoneWithoutACompletionRecordFallsBackToItsUpdatedAt() {
    var builder = TestBoard()
    builder.travel(toMilliseconds: cutoff + day)
    let recent = builder.add("created done, recently", status: .done, tickFirst: false)
    builder.travel(toMilliseconds: cutoff - day)
    builder.add("created done, long ago", status: .done, tickFirst: false)
    let column = done(gnome(builder))
    #expect(column.cards.map(\.idText) == [recent.raw.string])
    #expect(column.hiddenCount == 1)
  }

  @Test func onlyTheDoneColumnHasAWindow() {
    var builder = TestBoard()
    builder.travel(toMilliseconds: cutoff - 30 * day)
    builder.add("old todo", status: .todo, tickFirst: false)
    builder.add("old progress", status: .inProgress, tickFirst: false)
    builder.add("old backlog", status: .backlog, tickFirst: false)
    let gnome = gnome(builder)
    for status in [StatusID.backlog, .todo, .inProgress] {
      let column = gnome.index.column(status, matching: gnome.filter)
      #expect(column.cards.count == 1 && column.hiddenCount == 0, "\(status)")
    }
  }

  // MARK: Counting

  @Test func theHeaderCountIncludesWhatTheWindowHides() {
    var builder = TestBoard()
    completed(&builder, "recent", at: cutoff + day)
    for index in 0..<5 { completed(&builder, "old \(index)", at: cutoff - Double(index + 1) * day) }
    let column = done(gnome(builder))
    #expect(column.cards.count == 1)
    #expect(column.hiddenCount == 5)
    #expect(column.count == 6)
  }

  @Test func theLabelFacetCountsAndHidesWithinItsOwnMatches() {
    var builder = TestBoard()
    completed(&builder, "recent bug", at: cutoff + day, tags: ["bug"])
    completed(&builder, "old bug", at: cutoff - day, tags: ["bug"])
    completed(&builder, "old docs", at: cutoff - day, tags: ["docs"])
    let gnome = gnome(builder)
    gnome.setLabelFilter(gnome.index.labelOptions.first { $0.label == "bug" }!.key, selected: true)
    let column = done(gnome)
    #expect(column.cards.count == 1, "a label facet does not lift the window")
    #expect(column.hiddenCount == 1, "the docs issue does not carry the label, so it is not counted as hidden")
    #expect(column.count == 2)
  }

  // MARK: Search

  @Test func aSearchLooksThroughTheWholeColumn() {
    var builder = TestBoard()
    completed(&builder, "recent", at: cutoff + day)
    let old = completed(&builder, "ancient wombat", at: cutoff - 90 * day)
    let gnome = gnome(builder)
    #expect(done(gnome).hiddenCount == 1)
    gnome.query = "wombat"
    #expect(done(gnome).cards.map(\.idText) == [old.raw.string])
    #expect(done(gnome).hiddenCount == 0)
    gnome.query = "   "  // blank by the JS trim rule: still no search
    #expect(done(gnome).hiddenCount == 1)
    gnome.query = ""
    #expect(done(gnome).hiddenCount == 1)
  }

  // MARK: Show all

  @Test func showingAllIsATransientToggleThatTheCommandsDrive() {
    var builder = TestBoard()
    completed(&builder, "recent", at: cutoff + day)
    completed(&builder, "old", at: cutoff - day)
    let gnome = gnome(builder)
    #expect(!gnome.showsAllCompleted)
    #expect(gnome.filter.completedSince == gnome.clock.recentCutoff)
    #expect(gnome.isEnabled(.showAllCompleted) && !gnome.isEnabled(.showRecentCompleted))

    gnome.perform(.showAllCompleted)
    #expect(gnome.showsAllCompleted)
    #expect(gnome.filter.completedSince == nil)
    #expect(done(gnome).cards.count == 2 && done(gnome).hiddenCount == 0)
    #expect(!gnome.isEnabled(.showAllCompleted) && gnome.isEnabled(.showRecentCompleted))

    gnome.perform(.showRecentCompleted)
    #expect(!gnome.showsAllCompleted)
    #expect(done(gnome).cards.count == 1 && done(gnome).hiddenCount == 1)
  }

  @Test func theFooterAppearsOnlyInDoneAndOnlyWhileSomethingIsHiddenOrEverythingIsShown() {
    var builder = TestBoard()
    completed(&builder, "recent", at: cutoff + day)
    let old = completed(&builder, "old", at: cutoff - day)
    builder.add("a todo")
    let gnome = gnome(builder)
    func footer(_ status: StatusID) -> ColumnFooter? {
      gnome.footer(of: gnome.index.column(status, matching: gnome.filter))
    }

    #expect(footer(.done) == .hidden(count: 1))
    #expect(footer(.todo) == nil && footer(.backlog) == nil && footer(.inProgress) == nil)
    gnome.showAllCompleted()
    #expect(footer(.done) == .showingAll, "the way back stays offered even with nothing hidden")
    #expect(footer(.todo) == nil)
    gnome.showRecentCompleted()
    gnome.query = "old"  // the search lifts the window: nothing is hidden, so no footer
    #expect(gnome.index.column(.done, matching: gnome.filter).cards.map(\.idText) == [old.raw.string])
    #expect(footer(.done) == nil)
    gnome.query = ""
    #expect(footer(.done) == .hidden(count: 1))
  }

  @Test func aNewModelStartsTidyWhateverTheLastOneShowed() {
    let defaults = freshDefaults()
    let first = makeGnome(defaults: defaults)
    first.showAllCompleted()
    #expect(makeGnome(defaults: defaults).showsAllCompleted == false)
  }

  // MARK: Day granularity

  @Test func theFilterChangesWhenTheDayDoesAndNotOnAMinuteTick() {
    let now = Moment(instant("Asia/Tokyo", 12, 1, 10, 0))
    let gnome = gnome(TestBoard(), now: now)
    let tracked = Mutex(false)
    func watch() {
      tracked.withLock { $0 = false }
      withObservationTracking {
        _ = gnome.filter
      } onChange: {
        tracked.withLock { $0 = true }
      }
    }

    watch()
    now.set(instant("Asia/Tokyo", 12, 1, 10, 1))
    gnome.clock.refresh()
    #expect(gnome.clock.now.minute == 1)
    #expect(!tracked.withLock { $0 }, "a minute tick re-evaluates no column")
    now.set(instant("Asia/Tokyo", 12, 1, 23, 59, 30))
    gnome.clock.refresh()
    #expect(!tracked.withLock { $0 }, "nor does the rest of the day")

    now.set(instant("Asia/Tokyo", 12, 2, 0, 0, 30))
    gnome.clock.refresh()
    #expect(tracked.withLock { $0 }, "the new day moves the cutoff")
    #expect(gnome.filter.completedSince == instant("Asia/Tokyo", 11, 26, 0, 0))
  }

  @Test func anIssueAgesOutOfTheWindowWhenTheCutoffPassesIt() {
    var builder = TestBoard()
    let id = completed(&builder, "borderline", at: cutoff + 60 * 60_000)  // 11/25 01:00 JST
    let now = Moment(instant("Asia/Tokyo", 12, 1, 10, 0))
    let gnome = gnome(builder, now: now)
    #expect(done(gnome).cards.map(\.idText) == [id.raw.string])
    now.set(instant("Asia/Tokyo", 12, 2, 9, 0))
    gnome.clock.refresh()
    #expect(done(gnome).cards.isEmpty && done(gnome).hiddenCount == 1)
  }

  // MARK: Facts

  @Test func aCardKnowsWhenItWasCompletedOnlyWhileItIsDone() {
    var builder = TestBoard()
    let id = completed(&builder, "facts", at: cutoff + day)
    builder.apply(.updateTask(id.raw, .status(.todo)))
    let todo = gnome(builder).index.card(issue(1))
    #expect(todo?.completedAt == nil)
    builder.apply(.updateTask(id.raw, .status(.done)))
    #expect(gnome(builder).index.card(issue(1))?.completedAt != nil)
  }

  @Test func theFixtureBoardHidesItsOldCompletionsTheSameWay() {
    let gnome = Gnome.preview(.withOldCompletions)
    let column = done(gnome)
    #expect(column.cards.map(\.idText) == ["TB-6", "TB-8"])
    #expect(column.hiddenCount == 3)
    #expect(column.count == 5)
    gnome.showAllCompleted()
    #expect(done(gnome).cards.count == 5 && done(gnome).hiddenCount == 0)
    gnome.showRecentCompleted()
    gnome.query = "リリースノート"
    #expect(done(gnome).cards.map(\.idText) == ["TB-11"])
  }

  @Test func aCardMovedToDoneInTheFixtureIsNewlyCompleted() {
    let gnome = Gnome.preview(.withOldCompletions)
    gnome.setStatus(issue(1), .done)
    #expect(done(gnome).cards.first?.idText == "TB-1")
    #expect(done(gnome).hiddenCount == 3)
  }
}
