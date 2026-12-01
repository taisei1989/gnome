// The Filter menu's model: four facets (statuses, priorities, labels, created date), OR inside a facet, AND across facets
// and with the query; the Created facet's presets and custom range at day edges in a fixed zone; the chips the active-filter
// bar shows in both languages.

import Foundation
import JSCompat
import Observation
import Synchronization
import TaskboardCore
import Testing

@testable import GnomeModel

/// Tokyo, the zone every instant below is placed in (+9, no DST).
private let tokyo: Calendar = {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = TimeZone(identifier: "Asia/Tokyo") ?? .gmt
  return calendar
}()

/// An ISO-8601 instant (UTC, `Z`).
private func instant(_ iso: String) -> Date {
  let formatter = ISO8601DateFormatter()
  formatter.formatOptions = [.withInternetDateTime]
  return formatter.date(from: iso) ?? .distantPast
}

private func milliseconds(_ iso: String) -> Double { instant(iso).timeIntervalSince1970 * 1000 }

/// A clock frozen at `iso` on `calendar`.
@MainActor
private func clock(_ iso: String, calendar: Calendar = tokyo) -> LocalClock {
  let date = instant(iso)
  return LocalClock(calendar: calendar, source: { date })
}

/// Four issues spread over every facet, created around the Tokyo day edge of 2026-11-30 / 12-01:
///   TB-1 alpha  todo        urgent  [bug]        created 2026-11-30 00:00 JST
///   TB-2 beta   backlog     -       [docs]       created 2026-11-30 23:59:59 JST
///   TB-3 gamma  in_progress high    [bug, docs]  created 2026-12-01 00:00 JST
///   TB-4 delta  done        low     []           created 2026-11-01 09:00 JST
@MainActor
private func filterBoard(clockAt now: String = "2026-12-01T03:00:00Z") -> (Gnome, Board) {
  var builder = TestBoard()
  func add(_ title: String, _ status: Status, _ priority: Priority?, _ tags: [String], created: String) {
    builder.travel(toMilliseconds: milliseconds(created))
    let id = builder.add(title, status: status, tags: tags, tickFirst: false)
    if let priority { builder.update(id, .priority(priority)) }
  }
  add("alpha", .todo, .urgent, ["bug"], created: "2026-11-29T15:00:00Z")
  add("beta", .backlog, nil, ["docs"], created: "2026-11-30T14:59:59Z")
  add("gamma", .inProgress, .high, ["bug", "docs"], created: "2026-11-30T15:00:00Z")
  add("delta", .done, .low, [], created: "2026-11-01T00:00:00Z")
  let gnome = makeGnome(clock: clock(now))
  deliver(gnome, builder.board)
  return (gnome, builder.board)
}

@MainActor
@Suite("Filter facets")
struct FilterTests {
  /// The ids on the board under the current filter, columns in order (the Done age window is lifted: the board is dated
  /// a month before... see `CompletedWindowTests` for the window itself).
  private func ids(_ gnome: Gnome) -> [String] { visibleIDs(gnome) }

  private func label(_ gnome: Gnome, _ name: String) -> TagKey {
    gnome.index.labelOptions.first { $0.label == name }?.key ?? TagKey(JSString(name))
  }

  // MARK: Facets

  @Test func nothingIsFilteredByDefault() {
    let (gnome, _) = filterBoard()
    #expect(!gnome.filterSelection.isActive)
    #expect(ids(gnome) == ["TB-2", "TB-1", "TB-3", "TB-4"])
    #expect(gnome.filterFacts.chips.isEmpty && !gnome.filterFacts.isActive)
    #expect(gnome.filter == BoardFilter(completedSince: gnome.clock.recentCutoff))
  }

  @Test func theStatusFacetIsOrWithinAndKeepsOnlyTheSelectedColumns() {
    let (gnome, _) = filterBoard()
    gnome.setStatusFilter(.todo, selected: true)
    gnome.setStatusFilter(.inProgress, selected: true)
    #expect(ids(gnome) == ["TB-1", "TB-3"])
    #expect(gnome.visibleStatuses == [.todo, .inProgress], "a status filter shows only the selected statuses' columns")
    gnome.setStatusFilter(.todo, selected: false)
    #expect(ids(gnome) == ["TB-3"])
    #expect(gnome.visibleStatuses == [.inProgress])
  }

  @Test func theStatusFacetNeverUnhidesAColumn() {
    let (gnome, _) = filterBoard()
    #expect(gnome.hiddenColumns == [.canceled, .duplicate])
    gnome.setStatusFilter(.canceled, selected: true)
    #expect(gnome.visibleStatuses.isEmpty, "Canceled is hidden: filtering by it does not bring its column back")
    #expect(gnome.hiddenStatuses == [.canceled])
    gnome.setStatusFilter(.todo, selected: true)
    #expect(gnome.visibleStatuses == [.todo] && gnome.hiddenStatuses == [.canceled])
  }

  @Test func thePriorityFacetTreatsNilAsNoPriorityAndIsOrWithin() {
    let (gnome, _) = filterBoard()
    gnome.setPriorityFilter(.urgent, selected: true)
    #expect(ids(gnome) == ["TB-1"])
    gnome.setPriorityFilter(nil, selected: true)
    #expect(ids(gnome) == ["TB-2", "TB-1"], "No priority (TB-2) or Urgent (TB-1)")
    gnome.setPriorityFilter(.high, selected: true)
    gnome.setPriorityFilter(.low, selected: true)
    gnome.setPriorityFilter(.medium, selected: true)
    #expect(ids(gnome) == ["TB-2", "TB-1", "TB-3", "TB-4"])
  }

  @Test func theLabelFacetIsOrWithinAndCaseInsensitive() {
    let (gnome, _) = filterBoard()
    gnome.setLabelFilter(label(gnome, "bug"), selected: true)
    #expect(ids(gnome) == ["TB-1", "TB-3"])
    gnome.setLabelFilter(label(gnome, "docs"), selected: true)
    #expect(ids(gnome) == ["TB-2", "TB-1", "TB-3"])
    // the key is the identity: another spelling selects the same label
    gnome.setLabelFilter(label(gnome, "bug"), selected: false)
    gnome.setLabelFilter(TagKey(JSString("DOCS")), selected: false)
    #expect(!gnome.filterSelection.isActive(.label))
  }

  @Test func aLabelThatIsNotOnTheBoardCannotBeSelected() {
    let (gnome, _) = filterBoard()
    gnome.setLabelFilter(TagKey(JSString("nowhere")), selected: true)
    #expect(!gnome.filterSelection.isActive(.label))
  }

  @Test func facetsAndTheQueryAreAnded() {
    let (gnome, _) = filterBoard()
    gnome.setPriorityFilter(.high, selected: true)
    gnome.setLabelFilter(label(gnome, "bug"), selected: true)
    #expect(ids(gnome) == ["TB-3"])
    gnome.setStatusFilter(.todo, selected: true)
    #expect(ids(gnome).isEmpty, "TB-3 is In Progress: the status facet now excludes it")
    gnome.setStatusFilter(.todo, selected: false)
    #expect(ids(gnome) == ["TB-3"])
    gnome.query = "gamma"
    #expect(ids(gnome) == ["TB-3"])
    gnome.query = "alpha"
    #expect(ids(gnome).isEmpty)
  }

  // MARK: Created date: custom range (local calendar days, both ends inclusive)

  @Test func aCustomRangeIncludesBothEndDaysInTheModelsZone() {
    let (gnome, _) = filterBoard()
    func day(_ y: Int, _ m: Int, _ d: Int) -> LocalDay { LocalDay(year: y, month: m, day: d)! }
    gnome.setCreatedRange(from: day(2026, 11, 30), to: day(2026, 11, 30))
    #expect(ids(gnome) == ["TB-2", "TB-1"], "00:00:00 and 23:59:59 JST are the same day; 12/1 00:00 JST is the next")
    gnome.setCreatedRange(from: day(2026, 12, 1), to: nil)
    #expect(ids(gnome) == ["TB-3"], "from: only the later day")
    gnome.setCreatedRange(from: nil, to: day(2026, 11, 29))
    #expect(ids(gnome) == ["TB-4"], "to: everything up to the end of that day")
    gnome.setCreatedRange(from: day(2026, 11, 1), to: day(2026, 12, 1))
    #expect(ids(gnome) == ["TB-2", "TB-1", "TB-3", "TB-4"])
  }

  @Test func aUtcInstantThatIsTheNextDayInTokyoIsMatchedByItsTokyoDay() {
    let (gnome, _) = filterBoard()
    // TB-1 was created at 2026-11-29T15:00:00Z: the 29th in UTC, the 30th in Tokyo
    #expect(gnome.index.card(issue(1))?.createdDay == LocalDay(year: 2026, month: 11, day: 30))
    #expect(gnome.index.card(issue(3))?.createdDay == LocalDay(year: 2026, month: 12, day: 1))
    gnome.setCreatedRange(from: LocalDay(year: 2026, month: 11, day: 29), to: LocalDay(year: 2026, month: 11, day: 29))
    #expect(ids(gnome).isEmpty)
  }

  @Test func rangeEndsInTheWrongOrderArePutRightAndBothNilClears() {
    let (gnome, _) = filterBoard()
    let early = LocalDay(year: 2026, month: 11, day: 1)
    let late = LocalDay(year: 2026, month: 11, day: 30)
    gnome.setCreatedRange(from: late, to: early)
    #expect(gnome.filterSelection.created == .range(from: early, to: late))
    gnome.setCreatedRange(from: nil, to: nil)
    #expect(gnome.filterSelection.created == nil)
    #expect(!gnome.filterSelection.isActive)
  }

  // MARK: Created date: presets (rolling windows that end now)

  @Test func theWindowsOfThePresetsEndNowInTheClocksCalendar() {
    // now = 2026-12-01 12:00 JST
    let (gnome, _) = filterBoard(clockAt: "2026-12-01T03:00:00Z")
    let expected: [(CreatedPreset, String)] = [
      (.pastDay, "2026-11-30T03:00:00Z"), (.past3Days, "2026-11-28T03:00:00Z"), (.pastWeek, "2026-11-24T03:00:00Z"),
      (.past2Weeks, "2026-11-17T03:00:00Z"), (.pastMonth, "2026-11-01T03:00:00Z"),
      (.past3Months, "2026-09-01T03:00:00Z"),
    ]
    for (preset, cutoff) in expected {
      #expect(gnome.clock.cutoff(for: preset) == instant(cutoff), "\(preset)")
    }
  }

  @Test func aPresetKeepsWhatWasCreatedInsideItsWindow() {
    let (gnome, _) = filterBoard(clockAt: "2026-12-01T03:00:00Z")
    gnome.setCreatedPreset(.pastDay)  // since 2026-11-30 12:00 JST: TB-2 (23:59:59), TB-3 (12/1 00:00)
    #expect(ids(gnome) == ["TB-2", "TB-3"])
    gnome.setCreatedPreset(.pastWeek)  // since 11/24
    #expect(ids(gnome) == ["TB-2", "TB-1", "TB-3"])
    gnome.setCreatedPreset(.pastMonth)  // since 11/01 12:00 JST: TB-4 was created at 11/01 09:00 JST, just outside
    #expect(ids(gnome) == ["TB-2", "TB-1", "TB-3"])
    gnome.setCreatedPreset(.past3Months)
    #expect(ids(gnome) == ["TB-2", "TB-1", "TB-3", "TB-4"])
  }

  @Test func aPresetWindowIsCalendarArithmeticNotAFixedNumberOfHours() {
    var newYork = Calendar(identifier: .gregorian)
    newYork.timeZone = TimeZone(identifier: "America/New_York") ?? .gmt
    // 2026-03-08 12:00 EDT: the clocks went forward at 02:00 that day, so yesterday noon (EST) is 25 hours earlier
    let spring = clock("2026-03-08T16:00:00Z", calendar: newYork)
    #expect(spring.cutoff(for: .pastDay) == instant("2026-03-07T17:00:00Z"))
    // a month back is a calendar month: from 31 December, the 30th of November
    let newYear = clock("2026-12-31T03:00:00Z")
    #expect(newYear.cutoff(for: .pastMonth) == instant("2026-11-30T03:00:00Z"))
    #expect(newYear.cutoff(for: .past3Months) == instant("2026-09-30T03:00:00Z"))
  }

  @Test func theClockConvertsDaysAndDatesBothWays() {
    let clock = clock("2026-12-01T03:00:00Z")
    let day = LocalDay(year: 2026, month: 12, day: 1)!
    #expect(clock.today == day)
    #expect(clock.date(day) == instant("2026-11-30T15:00:00Z"), "the first instant of 12/1 in Tokyo")
    #expect(clock.day(of: instant("2026-11-30T14:59:59Z")) == LocalDay(year: 2026, month: 11, day: 30))
    #expect(clock.day(of: instant("2026-11-30T15:00:00Z")) == day)
    #expect(LocalDay(year: 2026, month: 2, day: 29) == nil && LocalDay(year: 2028, month: 2, day: 29) != nil)
    #expect(LocalDay(year: 2026, month: 11, day: 30)! < LocalDay(year: 2026, month: 12, day: 1)!)
  }

  @Test func todayChangesOnlyWhenTheDayDoes() {
    let box = Mutex(instant("2026-12-01T03:00:00Z"))
    let clock = LocalClock(calendar: tokyo, source: { box.withLock { $0 } })
    #expect(clock.today == LocalDay(year: 2026, month: 12, day: 1))
    let fired = Mutex(false)
    withObservationTracking {
      _ = clock.today
    } onChange: {
      fired.withLock { $0 = true }
    }
    box.withLock { $0 = instant("2026-12-01T10:00:00Z") }  // 19:00 JST: same day
    clock.refresh()
    #expect(!fired.withLock { $0 }, "a minute tick does not touch `today`")
    box.withLock { $0 = instant("2026-12-01T15:00:00Z") }  // 00:00 JST on the 2nd
    clock.refresh()
    #expect(fired.withLock { $0 })
    #expect(clock.today == LocalDay(year: 2026, month: 12, day: 2))
  }

  // MARK: The Done window and the facets

  @Test func noFacetLiftsTheDoneWindow() {
    let (gnome, _) = filterBoard()
    gnome.setPriorityFilter(.low, selected: true)
    gnome.setCreatedPreset(.past3Months)
    gnome.setLabelFilter(label(gnome, "bug"), selected: true)
    #expect(gnome.filter.completedSince == gnome.clock.recentCutoff)
    gnome.query = "x"
    #expect(gnome.filter.completedSince == nil, "a search still lifts it")
  }

  // MARK: Facts: menu rows and chips

  @Test func theMenuFactsListEveryOptionInMenuOrderWithItsSelection() {
    let (gnome, _) = filterBoard()
    gnome.setStatusFilter(.done, selected: true)
    gnome.setPriorityFilter(nil, selected: true)
    gnome.setCreatedPreset(.pastWeek)
    let facts = gnome.filterFacts
    #expect(facts.statuses.map(\.status) == StatusID.allCases)
    #expect(facts.statuses.filter(\.isSelected).map(\.status) == [.done])
    #expect(facts.priorities.map(\.priority) == [nil, .urgent, .high, .medium, .low])
    #expect(facts.priorities.map(\.label) == ["優先度なし", "緊急", "高", "中", "低"])
    #expect(facts.priorities.filter(\.isSelected).map(\.priority) == [nil])
    #expect(facts.labels.map(\.option.label) == ["bug", "docs"])
    #expect(facts.labels.map(\.option.count) == [2, 2])
    #expect(facts.presets.map(\.preset) == CreatedPreset.allCases)
    #expect(facts.presets.map(\.label) == ["過去1日", "過去3日", "過去1週間", "過去2週間", "過去1ヶ月", "過去3ヶ月"])
    #expect(facts.presets.filter(\.isSelected).map(\.preset) == [.pastWeek])
    #expect(!facts.isCustomRange)
    #expect(Set(facts.priorities.map(\.id)).count == 5)
  }

  @Test func theChipsReadLikeTheOwnersExamplesInJapanese() {
    let (gnome, _) = filterBoard()
    gnome.setStatusFilter(.todo, selected: true)
    gnome.setStatusFilter(.inProgress, selected: true)
    gnome.setPriorityFilter(.urgent, selected: true)
    gnome.setLabelFilter(label(gnome, "bug"), selected: true)
    gnome.setLabelFilter(label(gnome, "docs"), selected: true)
    gnome.setCreatedPreset(.pastWeek)
    let chips = gnome.filterFacts.chips
    #expect(chips.map(\.facet) == [.status, .priority, .label, .created], "menu order")
    #expect(
      chips.map(\.text) == ["ステータス: 未着手, 進行中", "優先度: 緊急", "ラベル: bug, docs", "作成日: 過去1週間"])
    #expect(chips.map(\.clearLabel) == ["ステータスの絞り込みを解除", "優先度の絞り込みを解除", "ラベルの絞り込みを解除", "作成日の絞り込みを解除"])
    #expect(chips[0].title == "ステータス" && chips[0].value == "未着手, 進行中")
    gnome.setCreatedRange(from: LocalDay(year: 2026, month: 11, day: 1), to: LocalDay(year: 2026, month: 11, day: 30))
    #expect(gnome.filterFacts.chips.last?.text == "作成日: 2026/11/01 – 2026/11/30")
    #expect(gnome.filterFacts.isCustomRange)
    #expect(gnome.filterFacts.customFrom == LocalDay(year: 2026, month: 11, day: 1))
  }

  @Test func theChipsReadNaturallyInEnglishToo() {
    var builder = TestBoard()
    builder.add("a", tags: ["bug"])
    let gnome = makeGnome(clock: clock("2026-12-01T03:00:00Z"), defaults: englishDefaults())
    deliver(gnome, builder.board)
    gnome.setStatusFilter(.todo, selected: true)
    gnome.setStatusFilter(.inProgress, selected: true)
    gnome.setPriorityFilter(nil, selected: true)
    gnome.setPriorityFilter(.high, selected: true)
    gnome.setLabelFilter(gnome.index.labelOptions[0].key, selected: true)
    gnome.setCreatedPreset(.past3Days)
    #expect(
      gnome.filterFacts.chips.map(\.text) == [
        "Status: Todo, In Progress", "Priority: No priority, High", "Labels: bug", "Created: Past 3 days",
      ])
    gnome.setCreatedRange(from: LocalDay(year: 2026, month: 11, day: 1), to: nil)
    #expect(gnome.filterFacts.chips.last?.text == "Created: From 2026/11/01")
    gnome.setCreatedRange(from: nil, to: LocalDay(year: 2026, month: 11, day: 30))
    #expect(gnome.filterFacts.chips.last?.text == "Created: Until 2026/11/30")
    #expect(
      gnome.filterFacts.presets.map(\.label) == [
        "Past day", "Past 3 days", "Past week", "Past 2 weeks", "Past month", "Past 3 months",
      ])
    #expect(L10n(.en).customRange == "Custom range…" && L10n(.ja).customRange == "カスタム期間…")
  }

  private func englishDefaults() -> UserDefaults {
    let defaults = freshDefaults()
    defaults.set("en", forKey: "gnome-language")
    return defaults
  }

  // MARK: Intents

  @Test func everyFilterIntentIsIdempotent() {
    let (gnome, _) = filterBoard()
    let fired = Mutex(false)
    func watch(_ change: () -> Void) -> Bool {
      fired.withLock { $0 = false }
      withObservationTracking {
        _ = gnome.filterSelection
      } onChange: {
        fired.withLock { $0 = true }
      }
      change()
      return fired.withLock { $0 }
    }
    #expect(watch { gnome.setStatusFilter(.todo, selected: true) })
    #expect(!watch { gnome.setStatusFilter(.todo, selected: true) }, "selected twice is one change")
    #expect(!watch { gnome.setStatusFilter(.done, selected: false) }, "deselecting what is not selected is none")
    #expect(!watch { gnome.clearFilter(.priority) })
    #expect(watch { gnome.setCreatedPreset(.pastDay) })
    #expect(!watch { gnome.setCreatedPreset(.pastDay) })
    #expect(watch { gnome.clearFilters() })
    #expect(!watch { gnome.clearFilters() })
  }

  @Test func theClearCommandsClearAFacetOrEveryFacetButNotTheQuery() {
    let (gnome, _) = filterBoard()
    gnome.setStatusFilter(.todo, selected: true)
    gnome.setPriorityFilter(.urgent, selected: true)
    gnome.setCreatedPreset(.pastWeek)
    gnome.query = "alpha"
    gnome.perform(.clearFilter(.priority))
    #expect(gnome.filterSelection.statuses == [.todo] && gnome.filterSelection.priorities.isEmpty)
    #expect(gnome.filterSelection.created == .preset(.pastWeek))
    gnome.perform(.clearFilters)
    #expect(!gnome.filterSelection.isActive)
    #expect(gnome.query == "alpha")
    // "Issues" in the sidebar clears the facets AND the query
    gnome.setStatusFilter(.todo, selected: true)
    gnome.selectSidebar(.issues)
    #expect(!gnome.filterSelection.isActive && gnome.query.isEmpty)
  }

  @Test func theFacetsAreTransientAndNotPersisted() {
    let defaults = freshDefaults()
    let first = makeGnome(defaults: defaults)
    first.setStatusFilter(.todo, selected: true)
    first.setCreatedPreset(.pastWeek)
    #expect(first.filterSelection.isActive)
    let reopened = makeGnome(defaults: defaults)  // a launch on the same preferences
    #expect(!reopened.filterSelection.isActive)
  }

  @Test func theFixtureFiltersLikeTheRealBoard() {
    let gnome = previewGnome(.withEveryStatus)
    gnome.setPriorityFilter(.high, selected: true)
    #expect(
      StatusID.allCases.flatMap { gnome.index.column($0, matching: gnome.filter).cards.map(\.idText) }
        == ["TB-7", "TB-5", "TB-13"])
    gnome.clearFilters()
    gnome.setCreatedRange(from: LocalDay(year: 2026, month: 11, day: 30), to: nil)
    #expect(
      StatusID.allCases.flatMap { gnome.index.column($0, matching: gnome.filter).cards.map(\.idText) } == ["TB-13"])
  }
}
