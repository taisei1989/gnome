// LocalClock: the local minute that due labels and overdue colours depend on. Replaces the reference's 1.5 s
// `refreshDueMarks` polling with a minute-aligned tick plus the events that can change "now" discontinuously (wake
// from sleep, time-zone change, clock change). Only views that read `now` (cards and rows WITH a due) re-render on a
// tick: Observation tracks per property, and `now` is assigned only when the minute actually differs.
//
// `recentCutoff` is the same idea one level coarser: the start of the oldest local day the Done column shows. It is
// assigned only when that instant differs, so the columns that read it re-evaluate once a day, not once a minute. `today`
// is the local day itself, assigned only when it changes, for text that needs the year (a list row's created date).
//
// The Created filter's "past N" presets are rolling windows that end at `now` (`cutoff(for:)`: calendar arithmetic in the
// clock's own calendar, so a month is a calendar month and a DST day is a day); its custom range converts the picker's
// `Date`s to local days and back (`day(of:)`, `date(_:)`).
//
// MARK: Usage
//
//   Presentation.dueMark(due, status: card.status, now: gnome.clock.now)
//   gnome.clock.date(due)                          // native DatePicker value (local zone)
//   gnome.clock.due(day: pickedDay, time: nil)     // back to a DueValue
//   gnome.clock.recentCutoff                       // Done cards completed before it are outside the 7-day window
//   gnome.clock.cutoff(for: .pastWeek)             // the earliest instant "created in the past week" admits
//   shell: NSWorkspace.didWakeNotification -> gnome.clock.refresh()   (AppKit stays out of this module)
//   model: `Gnome.start()` runs `tick()` on a model-owned task and `observeSystemChanges()` once
//   tests: LocalClock(calendar: tokyo, source: { box.date }) then `box.date = ...; clock.refresh()`

public import Foundation
public import Observation

@MainActor @Observable
public final class LocalClock {
  /// How many local days the Done column shows by default: today and the days before it.
  nonisolated public static let recentDays = 7

  public private(set) var now: LocalMinute
  /// The local day of `now`. Written only where `now` is, and only when the day changes.
  public private(set) var today: LocalDay
  /// The start of the oldest local day of the recent window (today and the `recentDays - 1` before it). Written only
  /// where `now` is, and only when it changes, which is when the local day does (or the zone does).
  public private(set) var recentCutoff: Date
  @ObservationIgnored private let calendar: Calendar
  /// "Now" as an instant. The system clock in the app; a settable box in tests.
  @ObservationIgnored private let source: @Sendable () -> Date
  @ObservationIgnored private var observers: [any NSObjectProtocol] = []

  /// Live clock on `calendar`, or on the process zone when none is given: `TZ` when it names a zone (what the store's
  /// `SystemTimeZone` honours, so a `TZ=Asia/Tokyo` run agrees with itself), else the system setting.
  public init(calendar: Calendar = LocalClock.processCalendar(), source: @escaping @Sendable () -> Date = { Date() }) {
    self.calendar = calendar
    self.source = source
    let minute = LocalClock.minute(of: source(), in: calendar)
    now = minute
    today = LocalClock.day(of: minute)
    recentCutoff = LocalClock.windowStart(of: minute, in: calendar)
  }

  /// Frozen clock for snapshot tests and previews.
  public init(fixed: LocalMinute) {
    calendar = .current
    source = { Date() }
    now = fixed
    today = LocalClock.day(of: fixed)
    recentCutoff = LocalClock.windowStart(of: fixed, in: .current)
  }

  isolated deinit {
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
  }

  /// The Gregorian calendar of the process zone: `TZ` (an IANA name, optionally ":"-prefixed) when it names a zone, else
  /// the system zone.
  nonisolated public static func processCalendar(environment: [String: String] = ProcessInfo.processInfo.environment)
    -> Calendar
  {
    var calendar = Calendar.current
    if var name = environment["TZ"], !name.isEmpty {
      if name.hasPrefix(":") { name.removeFirst() }
      if let zone = TimeZone(identifier: name) { calendar.timeZone = zone }
    }
    return calendar
  }

  /// Recompute `now` (wake, zone change, clock change, minute boundary). Assigns only when the minute changed, so a
  /// redundant refresh re-renders nothing; `recentCutoff` likewise changes only with the day.
  public func refresh() {
    let next = LocalClock.minute(of: source(), in: calendar)
    if next != now { now = next }
    let day = LocalClock.day(of: next)
    if day != today { today = day }
    let cutoff = LocalClock.windowStart(of: next, in: calendar)
    if cutoff != recentCutoff { recentCutoff = cutoff }
  }

  /// How long until the next minute boundary, plus a margin so the next read is past it (never zero).
  func untilNextMinute() -> Duration {
    let seconds = calendar.component(.second, from: source())
    let fraction = source().timeIntervalSince1970.truncatingRemainder(dividingBy: 1)
    return .milliseconds(Int((60 - Double(seconds) - fraction) * 1000) + 50)
  }

  /// The minute-aligned tick: sleep to the next boundary, refresh, repeat. Runs on a model-owned task (`Gnome.start`).
  func tick() async {
    while !Task.isCancelled {
      try? await Task.sleep(for: untilNextMinute())
      refresh()
    }
  }

  /// Time-zone and clock changes move "now" discontinuously: refresh on both (wake is forwarded by the shell).
  func observeSystemChanges() {
    guard observers.isEmpty else { return }
    for name in [Notification.Name.NSSystemTimeZoneDidChange, Notification.Name.NSSystemClockDidChange] {
      observers.append(
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.refresh() }  // SAFETY: delivered on the main queue (`queue: .main`)
        })
    }
  }

  // Conversions for the native DatePicker (local zone; the core never sees a Date).
  public func date(_ due: DueValue) -> Date {
    let parts = DateComponents(
      year: due.year, month: due.month, day: due.day, hour: due.time?.hour ?? 0, minute: due.time?.minute ?? 0)
    return calendar.date(from: parts) ?? Date()
  }

  /// A nil `time` is a whole-day due. A day that is not a valid core due (year out of range) falls back to today.
  public func due(day: Date, time: Date?) -> DueValue {
    let date = calendar.dateComponents([.year, .month, .day], from: day)
    let clock = time.map { calendar.dateComponents([.hour, .minute], from: $0) }
    return DueValue(
      year: date.year ?? now.year, month: date.month ?? now.month, day: date.day ?? now.day, hour: clock?.hour,
      minute: clock?.minute)
      ?? DueValue(year: now.year, month: now.month, day: now.day)!  // SAFETY: today is a valid calendar date
  }

  // Conversions for the Created filter (local zone; the core never sees a Date).

  /// The local calendar day `date` falls on.
  public func day(of date: Date) -> LocalDay {
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    return LocalDay(year: parts.year ?? 1970, month: parts.month ?? 1, day: parts.day ?? 1)
      ?? LocalDay(validated: 1970, 1, 1)
  }

  /// The first instant of `day` (what a native `DatePicker` holds for it). A day the calendar cannot form is today's start.
  public func date(_ day: LocalDay) -> Date { startOfDay(day) ?? calendar.startOfDay(for: source()) }

  /// The first instant of `day`, nil for a day the calendar cannot form.
  func startOfDay(_ day: LocalDay) -> Date? {
    // Noon first, so a day with no midnight (a DST jump at 00:00) still resolves to its own first instant.
    calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: 12))
      .map { calendar.startOfDay(for: $0) }
  }

  /// The earliest instant the preset admits: `now` stepped back by the preset's calendar amount (a day, a week, a calendar
  /// month), inclusive. A moment the calendar cannot form admits everything (`.distantPast`).
  func cutoff(for preset: CreatedPreset) -> Date {
    let moment = DateComponents(
      year: now.year, month: now.month, day: now.day, hour: now.hour, minute: now.minute)
    let step = preset.step
    guard let current = calendar.date(from: moment),
      let earlier = calendar.date(byAdding: step.component, value: -step.value, to: current)
    else { return .distantPast }
    return earlier
  }

  private static func day(of minute: LocalMinute) -> LocalDay {
    LocalDay(year: minute.year, month: minute.month, day: minute.day) ?? LocalDay(validated: 1970, 1, 1)
  }

  /// The start of the local day `recentDays - 1` days before `minute`'s day. Measured from noon so that a day with no
  /// midnight (a DST jump at 00:00) still resolves to its own first instant.
  private static func windowStart(of minute: LocalMinute, in calendar: Calendar) -> Date {
    let noon = DateComponents(year: minute.year, month: minute.month, day: minute.day, hour: 12)
    guard let today = calendar.date(from: noon),
      let first = calendar.date(byAdding: .day, value: 1 - recentDays, to: today)
    else { return .distantPast }  // a date the calendar cannot form: no window, nothing is hidden
    return calendar.startOfDay(for: first)
  }

  private static func minute(of date: Date, in calendar: Calendar) -> LocalMinute {
    let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
    return LocalMinute(
      year: parts.year ?? 1970, month: parts.month ?? 1, day: parts.day ?? 1, hour: parts.hour ?? 0,
      minute: parts.minute ?? 0)
  }
}
