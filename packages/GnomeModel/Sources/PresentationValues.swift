// The PRESENTATION BOUNDARY (ADR 0002 synthesis graft 2). GnomeUI depends only on GnomeModel and GnomeDesign, so
// every value a view can read is declared here: plain, `Equatable`, `Sendable`, free of `JSString`, `BoardTask`,
// `TaskID`, `Status`, `Board` and every store/connector type. They are produced once per snapshot by `BoardIndex`
// (cards, columns, sidebar rows) or on demand by `Gnome.inspector` (the open issue), so SwiftUI diffs cards on every
// poll tick and a view never walks the board.
//
// Core types appear only as INTERNAL members (`StatusID.core`, `PriorityID.core`, `IssueID.core`, `DueValue.core`, `TagKey.key`):
// that is how the model converts back without the UI ever naming a core type.
//
// MARK: Usage
//
//   let column = gnome.index.column(.inProgress, matching: gnome.filter)        // ColumnFacts
//   ForEach(column.cards) { CardView(card: $0) }                                // CardFacts: Identifiable, Equatable
//   Text(verbatim: gnome.index.sidebarIssues.title)                              // SidebarRow
//   if let issue = gnome.inspector { IssueInspector(issue: issue).id(issue.id) } // InspectorFacts
//   gnome.setStatus(card.id, .done)                                              // StatusID, IssueID

public import Foundation
internal import GnomeIntegrations
internal import JSCompat
internal import TaskboardCore

// MARK: - Identity

/// The columns. A presentation mirror of the core `Status`: the same cases in the same order, derived from it
/// (`init(_:)` and `core` are exhaustive switches, a test asserts `allCases` agrees with `Status.allCases`), never a
/// second list of status names.
nonisolated public enum StatusID: CaseIterable, Hashable, Sendable, Identifiable {
  case backlog, todo, inProgress, inReview, done, canceled, duplicate

  public var id: Self { self }
  public static let `default`: StatusID = .todo

  /// "Backlog", "Todo", "In Progress", "In Review", "Done", "Canceled", "Duplicate" (the core's labels).
  public var label: String { core.label.string }

  /// Backlog or Todo (`Status.isUnstarted`): the cards that offer a hand-off to an agent.
  public var isUnstarted: Bool { core.isUnstarted }

  /// Done, Canceled or Duplicate (`Status.isClosed`): never overdue.
  public var isClosed: Bool { core.isClosed }

  init(_ status: Status) {
    switch status {
    case .backlog: self = .backlog
    case .todo: self = .todo
    case .inProgress: self = .inProgress
    case .inReview: self = .inReview
    case .done: self = .done
    case .canceled: self = .canceled
    case .duplicate: self = .duplicate
    }
  }

  var core: Status {
    switch self {
    case .backlog: .backlog
    case .todo: .todo
    case .inProgress: .inProgress
    case .inReview: .inReview
    case .done: .done
    case .canceled: .canceled
    case .duplicate: .duplicate
    }
  }

  /// The wire id of the status (`in_progress`): the stable spelling a preference stores, derived from the core's.
  var persistentID: String { core.id.string }

  init?(persistentID: String) {
    guard let status = Status(id: JSString(persistentID)) else { return nil }
    self.init(status)
  }
}

/// An issue's priority. A presentation mirror of the core `Priority`, in the same order (the order of importance); "no
/// priority" is `nil` everywhere (`CardFacts.priority`, `Gnome.setPriority`), never a case, exactly as in the core. The
/// names are the core's (`label`) and the table's (`L10n.priority`, Japanese and English).
nonisolated public enum PriorityID: CaseIterable, Hashable, Sendable, Identifiable {
  case urgent, high, medium, low

  public var id: Self { self }

  /// "Urgent", "High", "Medium", "Low" (the core's labels).
  public var label: String { core.label.string }

  /// The digit that picks it in the priority palette and shows trailing its row: 1 Urgent ... 4 Low (0 is "No priority").
  public var shortcutDigit: Int {
    switch self {
    case .urgent: 1
    case .high: 2
    case .medium: 3
    case .low: 4
    }
  }

  init(_ priority: Priority) {
    switch priority {
    case .urgent: self = .urgent
    case .high: self = .high
    case .medium: self = .medium
    case .low: self = .low
    }
  }

  var core: Priority {
    switch self {
    case .urgent: .urgent
    case .high: .high
    case .medium: .medium
    case .low: .low
    }
  }

  /// The wire id of the priority (`urgent`): the stable spelling, derived from the core's.
  var persistentID: String { core.id.string }

  init?(persistentID: String) {
    guard let priority = Priority(id: JSString(persistentID)) else { return nil }
    self.init(priority)
  }
}

/// An issue id as the UI sees it: `TB-12`. Opaque to views (equality, hashing, drag payload text). Ids are never
/// reused (`nextNumber` is monotonic), so a deleted issue's id can never resurrect.
nonisolated public struct IssueID: Hashable, Sendable, Comparable {
  public let text: String

  /// For the drag payload round trip; the model validates when it resolves the id (a bad id resolves to nothing).
  public init(text: String) { self.text = text }

  init(_ id: TaskID) { text = id.raw.string }

  /// The wire form handed to commands; the core validates it under the lock (`taskNotFound`).
  var raw: JSString { JSString(text) }

  public static func < (l: IssueID, r: IssueID) -> Bool { l.raw < r.raw }
}

/// Case-insensitive tag identity (`toLowerCase()` key) with the first-seen display spelling. Equality and hashing use
/// the key only, exactly like the reference's filter, count and remove rules.
nonisolated public struct TagKey: Hashable, Sendable {
  let key: JSString
  public let display: String

  init(_ tag: JSString) {
    key = TagList.key(tag)
    display = tag.string
  }

  public static func == (l: TagKey, r: TagKey) -> Bool { l.key == r.key }
  public func hash(into hasher: inout Hasher) { hasher.combine(key) }
}

/// The app's filter: the facets of the Filter menu (statuses, priorities, labels, created date) and the search query, all
/// ANDed; the values inside one facet are ORed. The query has the same semantics as MCP `list_tasks` (one `TaskFilter`,
/// shared with the server), plus the Done column's age window. The UI never uses source/overdue/dueBy
/// (docs/spec/03 section F).
nonisolated public struct BoardFilter: Hashable, Sendable {
  /// Empty = every status. A column of a status outside a non-empty set is empty.
  public var statuses: Set<StatusID>
  /// Empty = any priority. `nil` in the set is "No priority".
  public var priorities: Set<PriorityID?>
  /// Empty = any label. Case-insensitive label identity (`TagKey`).
  public var labels: Set<TagKey>
  /// A "past N days / weeks / months" preset, resolved by the model to the earliest instant it admits (inclusive); nil = none.
  public var createdSince: Date?
  /// A custom range, in local calendar days, both ends inclusive; either may be nil.
  public var createdFrom: LocalDay?
  public var createdTo: LocalDay?
  public var query: String
  /// The Done column leaves out the issues completed before this instant and counts them in `ColumnFacts.hiddenCount`;
  /// nil = no age window. No other column reads it, and it is not part of `TaskFilter` (MCP `list_tasks` has no such rule).
  public var completedSince: Date?

  public init(
    statuses: Set<StatusID> = [], priorities: Set<PriorityID?> = [], labels: Set<TagKey> = [],
    createdSince: Date? = nil, createdFrom: LocalDay? = nil, createdTo: LocalDay? = nil, query: String = "",
    completedSince: Date? = nil
  ) {
    self.statuses = statuses
    self.priorities = priorities
    self.labels = labels
    self.createdSince = createdSince
    self.createdFrom = createdFrom
    self.createdTo = createdTo
    self.query = query
    self.completedSince = completedSince
  }

  /// What the core's `TaskFilter` can express: the query. The facets are multi-valued and read the card's presentation
  /// values (`admits`), because `TaskFilter` holds one status, one priority and one tag at most.
  var taskFilter: TaskFilter { TaskFilter(status: nil, tag: nil, query: JSString(query)) }

  /// Whether a column of `status` can show anything at all.
  func admits(_ status: StatusID) -> Bool { statuses.isEmpty || statuses.contains(status) }

  /// The facets (everything but the query and the Done window) against one card.
  func admits(_ card: CardFacts) -> Bool {
    if !priorities.isEmpty, !priorities.contains(card.priority) { return false }
    if !labels.isEmpty, !labels.contains(where: { card.tagKeys.contains($0.key) }) { return false }
    if let createdSince {
      guard let at = card.createdAt, at >= createdSince else { return false }
    }
    if createdFrom != nil || createdTo != nil {
      guard let day = card.createdDay else { return false }
      if let createdFrom, day < createdFrom { return false }
      if let createdTo, day > createdTo { return false }
    }
    return true
  }
}

// MARK: - Time

/// A due value in LOCAL time: a date, optionally with a time ("a time without a date" cannot be represented, which
/// is the reference's rule: clearing the date clears the due). Built from a core `DueDate` (canonical form) or, for
/// the editor, from components (`init?`), validated by the core's `canonicalDue`.
nonisolated public struct DueValue: Hashable, Sendable {
  public struct Time: Hashable, Sendable {
    public let hour: Int
    public let minute: Int
  }

  public let year: Int
  public let month: Int
  public let day: Int
  /// nil = a whole-day due (ends at 23:59).
  public let time: Time?
  /// The canonical `YYYY-MM-DD` / `YYYY-MM-DDTHH:MM` form: what `setDue` writes, and what `isOverdue` compares.
  let raw: JSString

  /// Slices the canonical `YYYY-MM-DD[THH:MM]` form (the core guarantees it).
  init(_ due: DueDate) {
    let text = due.raw.string
    func number(_ range: Range<Int>) -> Int {
      let start = text.index(text.startIndex, offsetBy: range.lowerBound)
      let end = text.index(text.startIndex, offsetBy: range.upperBound)
      return Int(text[start..<end]) ?? 0
    }
    year = number(0..<4)
    month = number(5..<7)
    day = number(8..<10)
    time = due.isDateOnly ? nil : Time(hour: number(11..<13), minute: number(14..<16))
    raw = due.raw
  }

  /// nil when the components are not a valid calendar date/time (month 1-12, day within the month by the Gregorian
  /// leap rule, hour <= 23, minute <= 59, year 0-9999): the same checks as the core's `canonicalDue`, which stays the
  /// authority on STORED values (a due read from disk arrives through `init(_: DueDate)`). Editor input only.
  public init?(year: Int, month: Int, day: Int, hour: Int? = nil, minute: Int? = nil) {
    func pad(_ n: Int, _ width: Int) -> String {
      let digits = String(n)
      return String(repeating: "0", count: max(0, width - digits.count)) + digits
    }
    let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
    let monthLengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
    guard (0...9999).contains(year), (1...12).contains(month), (1...monthLengths[month - 1]).contains(day) else {
      return nil
    }
    var text = pad(year, 4) + "-" + pad(month, 2) + "-" + pad(day, 2)
    var parsedTime: Time?
    switch (hour, minute) {
    case (let hour?, let minute?):
      guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }
      text += "T" + pad(hour, 2) + ":" + pad(minute, 2)
      parsedTime = Time(hour: hour, minute: minute)
    case (nil, nil): break
    default: return nil  // a half time is not a time
    }
    self.year = year
    self.month = month
    self.day = day
    time = parsedTime
    raw = JSString(text)
  }

  /// `DueDate.isOverdue`, restated on the presentation value so a view-facing mark needs no core object: not closed and
  /// the due's end (a date-only due ends at 23:59) is before `now`, by `YYYY-MM-DDTHH:MM` string order.
  func isOverdue(status: StatusID, now: LocalMinute) -> Bool {
    !status.isClosed && (time == nil ? raw + "T23:59" : raw) < now.stamp.raw
  }
}

/// The current local minute, produced by `LocalClock` (the core reads no clock). Compared with a due's end as the
/// reference does: by `YYYY-MM-DDTHH:MM` string order.
nonisolated public struct LocalMinute: Hashable, Sendable {
  public let year: Int
  public let month: Int
  public let day: Int
  public let hour: Int
  public let minute: Int
  let stamp: LocalStamp

  public init(year: Int, month: Int, day: Int, hour: Int, minute: Int) {
    self.year = year
    self.month = month
    self.day = day
    self.hour = hour
    self.minute = minute
    stamp = LocalStamp(year: year, month: month, day: day, hour: hour, minute: minute)
  }
}

/// A calendar day in LOCAL time, with no time of day: the unit of the custom created-date range and of a card's created
/// date. Built from components (`init?` checks the Gregorian calendar like `DueValue`) or by `LocalClock.day(of:)`.
nonisolated public struct LocalDay: Hashable, Sendable, Comparable {
  public let year: Int
  public let month: Int
  public let day: Int

  /// nil when the components are not a valid calendar day (year 0-9999, month 1-12, day within the month).
  public init?(year: Int, month: Int, day: Int) {
    guard DueValue(year: year, month: month, day: day) != nil else { return nil }
    self.year = year
    self.month = month
    self.day = day
  }

  /// For a day that is valid by construction (a literal, a calendar's own components).
  init(validated year: Int, _ month: Int, _ day: Int) {
    self.year = year
    self.month = month
    self.day = day
  }

  public static func < (l: LocalDay, r: LocalDay) -> Bool {
    (l.year, l.month, l.day) < (r.year, r.month, r.day)
  }
}

/// "Past day, 3 days, week, 2 weeks, month, 3 months" of the Created date filter: rolling windows that end now. The
/// model resolves one to the earliest instant it admits (`LocalClock.cutoff(for:)`, calendar arithmetic in the local zone).
nonisolated public enum CreatedPreset: CaseIterable, Hashable, Sendable, Identifiable {
  case pastDay, past3Days, pastWeek, past2Weeks, pastMonth, past3Months

  public var id: Self { self }

  /// The calendar step back from now: days, or months for the two longest.
  var step: (component: Calendar.Component, value: Int) {
    switch self {
    case .pastDay: (.day, 1)
    case .past3Days: (.day, 3)
    case .pastWeek: (.day, 7)
    case .past2Weeks: (.day, 14)
    case .pastMonth: (.month, 1)
    case .past3Months: (.month, 3)
    }
  }
}

/// The Created facet's value: a preset, or a custom range of local days (either end may be open).
nonisolated public enum CreatedFilter: Hashable, Sendable {
  case preset(CreatedPreset)
  case range(from: LocalDay?, to: LocalDay?)
}

/// The four facets of the Filter menu, in menu order.
nonisolated public enum FilterFacet: CaseIterable, Hashable, Sendable, Identifiable {
  case status, priority, label, created

  public var id: Self { self }
}

/// What the Filter menu has selected. Transient (not persisted, like the search query): written only by the filter
/// intents of `Gnome`. A label that leaves the board is dropped (`Gnome.receive`).
nonisolated public struct FilterSelection: Hashable, Sendable {
  public internal(set) var statuses: Set<StatusID> = []
  public internal(set) var priorities: Set<PriorityID?> = []
  public internal(set) var labels: Set<TagKey> = []
  public internal(set) var created: CreatedFilter?

  public init() {}

  public func isActive(_ facet: FilterFacet) -> Bool {
    switch facet {
    case .status: !statuses.isEmpty
    case .priority: !priorities.isEmpty
    case .label: !labels.isEmpty
    case .created: created != nil
    }
  }

  /// Any facet at all.
  public var isActive: Bool { FilterFacet.allCases.contains(where: isActive) }

  mutating func clear(_ facet: FilterFacet) {
    switch facet {
    case .status: statuses = []
    case .priority: priorities = []
    case .label: labels = []
    case .created: created = nil
    }
  }
}

/// The two ways the board window lays the issues out (View menu, toolbar segmented control). Persisted
/// (`Preferences.layout`, "gnome-layout"); the Board is the default.
nonisolated public enum BoardLayout: String, CaseIterable, Hashable, Sendable, Identifiable {
  case board, list

  public var id: Self { self }
}

// MARK: - Board

nonisolated public struct ChecklistFraction: Hashable, Sendable {
  public let done: Int
  public let total: Int
  public var isComplete: Bool { done == total }
}

nonisolated public struct TagChip: Hashable, Sendable {
  public let label: String
  public let paletteIndex: Int
}

nonisolated public struct LinkChip: Hashable, Sendable {
  /// `linkLabel(link)`: the title, else `hostPathLabel(url)`.
  public let label: String
  /// Tooltip line 2.
  public let url: String
  /// `FaviconKey.of(url)`: the key of its icon in `Gnome.favicons`.
  public let faviconKey: String
}

/// Everything a card draws, precomputed. Equatable so SwiftUI skips unchanged cards on a poll. The due LABEL and the
/// overdue colour depend on the clock, so views compute them from `due` + `gnome.clock.now`
/// (`Presentation.dueMark`), which makes only cards WITH a due re-render on a minute tick.
nonisolated public struct CardFacts: Identifiable, Hashable, Sendable {
  public let id: IssueID
  public let idText: String
  public let title: String
  public let status: StatusID
  /// nil = no priority.
  public let priority: PriorityID?
  /// The agent glyph and its tooltip "エージェント実行 N件".
  public let runCount: Int
  /// nil: the description has no checklist items, so no progress item.
  public let checklist: ChecklistFraction?
  public let due: DueValue?
  public let tags: [TagChip]
  public let links: [LinkChip]
  /// The local calendar day the issue was created, in the model's zone (`Presentation.createdText` words it); nil when the
  /// stamp cannot be placed.
  public let createdDay: LocalDay?
  /// `createdAt` as an instant, for the "past N days" presets of the Created filter; nil when the stamp cannot be placed.
  let createdAt: Date?
  /// `BoardTask.searchHaystack`, for the query filter.
  let haystack: JSString
  let tagKeys: Set<JSString>
  /// When a Done issue was completed (`CardFacts.completionInstant`), for the Done column's age window. nil: not Done, or
  /// no instant to compare (an unparsable stamp, a fixture card): such a card is never hidden by the window.
  let completedAt: Date?
}

/// One board column, already filtered and ordered (`updatedAt` descending, stable).
nonisolated public struct ColumnFacts: Hashable, Sendable, Identifiable {
  public let status: StatusID
  /// The cards to draw: what matches the filter, less the Done cards its age window hides.
  public let cards: [CardFacts]
  /// Cards that match the filter and that the age window hides (always 0 outside the Done column).
  public let hiddenCount: Int
  public var id: StatusID { status }
  /// Every card that matches the filter, hidden ones included: what the column header says.
  public var count: Int { cards.count + hiddenCount }

  init(status: StatusID, cards: [CardFacts], hiddenCount: Int = 0) {
    self.status = status
    self.cards = cards
    self.hiddenCount = hiddenCount
  }
}

/// The row at the end of the Done column body: what the age window hides, or that it is lifted. Produced by
/// `Gnome.footer(of:)`; the view draws the text and the command button for the case.
nonisolated public enum ColumnFooter: Hashable, Sendable {
  /// `count` completed issues older than the window are not listed (`すべて表示` offered).
  case hidden(count: Int)
  /// Every completed issue is listed (`最近7日間のみ表示` offered).
  case showingAll
}

nonisolated public enum SidebarItem: Hashable, Sendable {
  case issues
}

nonisolated public struct SidebarRow: Identifiable, Hashable, Sendable {
  public let item: SidebarItem
  public let title: String
  public let count: Int
  public var id: SidebarItem { item }
}

/// One label on the board, for the Filter menu's Labels submenu: the first-seen spelling, how many issues carry it and
/// its swatch. `key` is what `Gnome.toggleLabelFilter(_:)` takes.
nonisolated public struct LabelOption: Identifiable, Hashable, Sendable {
  public let key: TagKey
  public let label: String
  public let count: Int
  public let paletteIndex: Int
  public var id: TagKey { key }
}

nonisolated public struct LinkErrorCount: Hashable, Sendable {
  public let code: String
  public let count: Int
}

// MARK: - Inspector

/// One line of a description, a report or a comment, classified (fence-aware checklist parse of the core).
nonisolated public enum DescriptionRow: Hashable, Sendable, Identifiable {
  /// `caretOffset`: UTF-16 offset at the END of the source line (tapping the line enters edit mode there).
  case text(line: Int, text: String, caretOffset: Int)
  /// `indent` is the indentation width (space 1, tab 4), NOT capped; `Presentation.checklistIndent` caps it.
  case checkbox(line: Int, indent: Int, checked: Bool, text: String)

  public var id: Int {
    switch self {
    case .text(let line, _, _), .checkbox(let line, _, _, _): line
    }
  }
}

nonisolated public struct ParentCrumb: Hashable, Sendable {
  public let id: IssueID
  public let idText: String
  public let title: String
}

nonisolated public struct SubIssueRow: Identifiable, Hashable, Sendable {
  public let id: IssueID
  public let idText: String
  public let title: String
  public let status: StatusID
  /// "title, TB-n, status" (VoiceOver).
  public let accessibilityLabel: String
}

nonisolated public struct LinkRow: Identifiable, Hashable, Sendable {
  /// The normalized href (also the key of `removeLink`).
  public let url: String
  public let label: String
  /// `FaviconKey.of(url)`: the key of its icon in `Gnome.favicons`.
  public let faviconKey: String
  /// Only https links are clickable (reference).
  public let isClickable: Bool
  /// Non-nil when the link is in the error state: the tooltip text for "取得失敗".
  public let errorHelp: String?
  public var id: String { url }
}

/// One entry of the Activity feed, display-ready (docs/spec/03 section G Timeline). `id` is stable within one issue.
nonisolated public enum TimelineRow: Identifiable, Hashable, Sendable {
  case created(id: String, time: String)
  /// `{provider name | providerId} / {model label | modelId}`; `threadURL` only when it is a `t3code://` URL.
  case run(id: String, time: String, label: String, providerKey: String, providerName: String, threadURL: String?)
  /// `report` empty: no card (a task moved to Done in the app has no report yet).
  case completed(id: String, time: String, report: [DescriptionRow])
  case reopened(id: String, time: String)
  case comment(id: String, time: String, body: [DescriptionRow])
  /// A scheduler changed this card (docs/AUTOMATIONS.md): `<name> が更新`, when, and what it came from. Opens that run in the
  /// 定期実行 settings tab (`Gnome.showAutomations(scheduler:run:)`). Read-only: it is not on the stored timeline.
  case automation(id: String, time: String, label: String, source: String, schedulerID: String, runID: String)

  public var id: String {
    switch self {
    case .created(let id, _), .run(let id, _, _, _, _, _), .completed(let id, _, _), .reopened(let id, _),
      .comment(let id, _, _), .automation(let id, _, _, _, _, _):
      id
    }
  }
}

/// The open issue, as the inspector renders it (header, title, description, properties, sub-issues, activity).
nonisolated public struct InspectorFacts: Identifiable, Hashable, Sendable {
  public let id: IssueID
  public let idText: String
  public let title: String
  /// The raw text for the editor (verbatim, not trimmed).
  public let description: String
  public let descriptionIsBlank: Bool
  public let descriptionRows: [DescriptionRow]
  public let status: StatusID
  /// nil = no priority.
  public let priority: PriorityID?
  public let due: DueValue?
  public let tags: [TagChip]
  public let links: [LinkRow]
  public let parent: ParentCrumb?
  public let subIssues: [SubIssueRow]
  /// nil when there are no sub-issues.
  public let subIssueProgress: ChecklistFraction?
  /// `作成` first, then the stored timeline (sorted by the core).
  public let timeline: [TimelineRow]

  /// Built from the index (O(1) lookups; sub-issues from the children map) and the cached T3 catalog (run labels).
  /// `zone` formats the timeline's `M/d HH:mm` times (the process zone in the app, injected in tests).
  init(
    task: BoardTask, index: BoardIndex, catalog: T3CatalogNames?, zone: any JSTimeZone, language: AppLanguage = .ja,
    automation: [AutomationTouchEntry] = []
  ) {
    let issue = IssueID(task.id)
    let subs = index.subIssues(of: issue)
    id = issue
    idText = task.id.raw.string
    title = task.title.value.string
    description = task.description.string
    descriptionIsBlank = task.description.trim().isEmpty  // JS `trim()`, which is not Foundation's whitespace set
    descriptionRows = Presentation.descriptionRows(task.description)
    status = StatusID(task.status)
    priority = task.priority.map(PriorityID.init)
    due = task.due.map(DueValue.init)
    tags = task.tags.map { TagChip(label: $0.string, paletteIndex: tagPaletteIndex($0)) }
    links = task.links.map { LinkRow($0, language: language) }
    parent = index.parent(of: task).map {
      ParentCrumb(id: IssueID($0.id), idText: $0.id.raw.string, title: $0.title.value.string)
    }
    subIssues = subs.map { SubIssueRow($0, language: language) }
    subIssueProgress =
      subs.isEmpty ? nil : ChecklistFraction(done: subs.filter { $0.status == .done }.count, total: subs.count)
    timeline = InspectorFacts.timeline(
      of: task, catalog: catalog, zone: zone, automation: automation, l10n: L10n(language))
  }

  /// `作成` first (synthetic, never stored), then the stored timeline in its sorted order (reference `syncPanel`).
  private static func timeline(
    of task: BoardTask, catalog: T3CatalogNames?, zone: any JSTimeZone, automation: [AutomationTouchEntry],
    l10n: L10n
  ) -> [TimelineRow] {
    var rows: [TimelineRow] = [.created(id: "created", time: Presentation.shortTime(task.createdAt, in: zone))]
    // Stored rows and scheduler rows merge by time (`Date.parse`); on a tie the stored row comes first.
    var extra = automation.sorted { $0.at.epochMilliseconds(in: zone) < $1.at.epochMilliseconds(in: zone) }
    func flush(before limit: Double) {
      while let next = extra.first, next.at.epochMilliseconds(in: zone) < limit {
        extra.removeFirst()
        rows.append(automationRow(next, position: rows.count, zone: zone, l10n: l10n))
      }
    }
    for (position, item) in task.timeline.enumerated() {
      flush(before: item.at.epochMilliseconds(in: zone))
      let time = Presentation.shortTime(item.at, in: zone)
      switch item {
      case .run(let run):
        let providerID = run.providerId.value.string
        let provider = catalog?.providers[providerID]
        let model = provider?.modelLabels[run.modelId.value.string] ?? run.modelId.value.string
        let providerName = provider?.name ?? providerID
        rows.append(
          .run(
            id: "run-" + run.threadId.value.string, time: time, label: providerName + " / " + model,
            providerKey: provider?.logoKey ?? "", providerName: providerName,
            threadURL: run.url.isEmpty ? nil : run.url.string))
      case .completed(_, let report):
        // An empty report has no card (a task moved to Done in the app has none yet).
        rows.append(
          .completed(
            id: "completed-\(position)", time: time, report: report.isEmpty ? [] : Presentation.descriptionRows(report))
        )
      case .reopened:
        rows.append(.reopened(id: "reopened-\(position)", time: time))
      case .comment(_, let body):
        rows.append(.comment(id: "comment-\(position)", time: time, body: Presentation.descriptionRows(body)))
      }
    }
    flush(before: .infinity)
    return rows
  }

  private static func automationRow(
    _ touch: AutomationTouchEntry, position: Int, zone: any JSTimeZone, l10n: L10n
  ) -> TimelineRow {
    .automation(
      id: "automation-\(position)", time: Presentation.shortTime(touch.at, in: zone),
      label: l10n.automationsTimeline(name: touch.schedulerName, action: touch.action), source: touch.source ?? "",
      schedulerID: touch.schedulerID, runID: touch.runAt)
  }
}

nonisolated extension LinkRow {
  /// `linkRowHtml`: the title or `hostPathLabel`, clickable only for https, the error help for a failed resolution.
  init(_ link: Link, language: AppLanguage = .ja) {
    let href = link.url.href
    url = href.string
    label = linkLabel(link).string
    faviconKey = FaviconKey.of(link.url).string
    isClickable = href.startsWith("https://")
    if case .error(let code) = link.state {
      errorHelp = L10n(language).linkErrorHelp(code?.string ?? LinkErrorCode.failed.rawValue)
    } else {
      errorHelp = nil
    }
  }
}

nonisolated extension SubIssueRow {
  init(_ task: BoardTask, language: AppLanguage = .ja) {
    let title = task.title.value.string
    let idText = task.id.raw.string
    let status = StatusID(task.status)
    self.init(
      id: IssueID(task.id), idText: idText, title: title, status: status,
      accessibilityLabel: L10n(language).subIssueRow(title, idText, status))
  }
}

nonisolated extension CardFacts {
  /// When a Done task was completed: the `at` of its LAST `completed` timeline item (a task completed, reopened and
  /// completed again counts from the second time), else `updatedAt`. `Date.parse` semantics, so a zone-less stamp is read
  /// in `zone`. nil when the task is not Done or the stamp does not parse.
  static func completionInstant(of task: BoardTask, in zone: any JSTimeZone) -> Date? {
    guard task.status == .done else { return nil }
    let stamp = task.timeline.last { if case .completed = $0 { true } else { false } }?.at ?? task.updatedAt
    let milliseconds = stamp.epochMilliseconds(in: zone)
    return milliseconds.isNaN ? nil : Date(timeIntervalSince1970: milliseconds / 1000)
  }

  /// Everything a card draws, derived once per snapshot by `BoardIndex`: the checklist progress is nil without items,
  /// the run count is the number of `run` timeline items, and the haystack is the one the MCP `list_tasks` query uses.
  init(task: BoardTask, zone: any JSTimeZone) {
    let progress = checklistProgress(task.description)
    let created = CardFacts.createdInstant(of: task, in: zone)
    self.init(
      id: IssueID(task.id), idText: task.id.raw.string, title: task.title.value.string,
      status: StatusID(task.status), priority: task.priority.map(PriorityID.init),
      runCount: task.timeline.filter { if case .run = $0 { true } else { false } }.count,
      checklist: progress.total > 0 ? ChecklistFraction(done: progress.done, total: progress.total) : nil,
      due: task.due.map(DueValue.init),
      tags: task.tags.map { TagChip(label: $0.string, paletteIndex: tagPaletteIndex($0)) },
      links: task.links.map {
        LinkChip(
          label: linkLabel($0).string, url: $0.url.href.string, faviconKey: FaviconKey.of($0.url).string)
      },
      createdDay: created.day, createdAt: created.instant,
      haystack: task.searchHaystack, tagKeys: Set(task.tags.map { TagList.key($0) }),
      completedAt: CardFacts.completionInstant(of: task, in: zone))
  }

  /// When the task was created: the instant, and the local calendar day it falls on in `zone` (`Date.parse` semantics, so
  /// a zone-less stamp is read in `zone`). Both nil when the stamp does not parse.
  static func createdInstant(of task: BoardTask, in zone: any JSTimeZone) -> (instant: Date?, day: LocalDay?) {
    let milliseconds = task.createdAt.epochMilliseconds(in: zone)
    guard !milliseconds.isNaN else { return (nil, nil) }
    // "<year>-MM-DDTHH:MM" (the year may have more than four digits): the day is everything before the "T".
    let stamp = JSDate.localStamp(epochMilliseconds: milliseconds, in: zone).string
    let parts = stamp.prefix { $0 != "T" }.split(separator: "-", omittingEmptySubsequences: false)
    guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else {
      return (Date(timeIntervalSince1970: milliseconds / 1000), nil)
    }
    return (Date(timeIntervalSince1970: milliseconds / 1000), LocalDay(year: year, month: month, day: day))
  }
}

/// Provider and model display names from the cached T3 catalog (the part of `T3Catalog` the timeline needs): by provider
/// id, the display name, the logo key and the model labels. Built once when the catalog is cached.
struct T3CatalogNames: Sendable {
  struct Provider: Sendable {
    let name: String
    /// `providerIconKey`: the driver, or `acpRegistry:<id>` for a registry agent.
    let logoKey: String
    let modelLabels: [String: String]
  }

  let providers: [String: Provider]

  init(_ catalog: T3Catalog) {
    var providers: [String: Provider] = [:]
    for provider in catalog.providers {
      providers[provider.id.string] = Provider(
        name: provider.name.string, logoKey: T3CatalogNames.logoKey(id: provider.id, driver: provider.driver),
        modelLabels: Dictionary(
          provider.models.map { ($0.id.string, $0.label.string) }, uniquingKeysWith: { first, _ in first }))
    }
    self.providers = providers
  }

  /// `providerIconKey({id, driver})`: T3's default instance id of a registry agent is `acpRegistry_<agent id>`.
  static func logoKey(id: JSString, driver: JSString) -> String {
    guard driver == "acpRegistry" else { return driver.string }
    let prefix: JSString = "acpRegistry_"
    return "acpRegistry:" + (id.startsWith(prefix) ? id.slice(prefix.length) : id).string
  }
}
