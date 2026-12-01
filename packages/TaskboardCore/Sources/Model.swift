// TaskboardCore: the taskboard domain, pure and Foundation-free (reference v0.2.0).
// Owns: every rule of the reference `core` IIFE that defines persisted data (parse/repair,
// normalization, mutation semantics, filter semantics, notices, config) and the on-disk JSON shape.
// Does NOT own: files, locks, clocks, processes, wire envelopes (see TaskboardStore / TaskboardMCP).
//
// MARK: Usage
//
//   // App: render columns (single filter semantics shared with MCP list_tasks)
//   let filter = TaskFilter(query: JSString(model.query))
//   for status in Status.allCases {
//     let cards = board.tasks(matching: filter.with(status: status), now: localNow).sortedByUpdatedDescending()
//   }
//   // Store: the ONLY mutation path: a closed command, interpreted purely, under the lock
//   let result = try board.applying(.updateTask("TB-12", .status(.done)), now: now, zone: zone)
//   // Lookup is O(1) and ids are unique by construction (OrderedDictionary keyed by raw id)
//   if let task = board.task(id: "TB-12") { ... }
//
// Naming: the domain's task is `BoardTask`, NOT `Task`. A module that exports a type named `Task`
// shadows `_Concurrency.Task` in every importer (`Task { }` and `Task.sleep` stop compiling, verified).

public import JSCompat
internal import OrderedCollections

/// Column order = schema enum order = `Invalid status` list order. Single source: `allCases`. Everything else derives
/// from it.
///
/// Seven statuses (D19): the four of the reference v0.2.0 (`backlog`, `todo`, `in_progress`, `done`) and the three
/// Linear-style ones the owner added (`in_review`, `canceled`, `duplicate`). The reference's four keep their relative
/// order, so a board that uses only them is unchanged on disk and on the wire.
public enum Status: CaseIterable, Sendable, Hashable {
  case backlog, todo, inProgress, inReview, done, canceled, duplicate

  public static let `default`: Status = .todo

  /// Backlog or Todo: work has not begun, so a recorded agent run moves the task to In Progress (and the app offers
  /// to hand it to an agent).
  public var isUnstarted: Bool { self == .backlog || self == .todo }

  /// Done, Canceled or Duplicate: the task is finished with, so it is never overdue. Only `done` is a completion
  /// (`complete_task`, the `completed` timeline item); a canceled or duplicate task was closed without being done.
  public var isClosed: Bool {
    switch self {
    case .done, .canceled, .duplicate: true
    case .backlog, .todo, .inProgress, .inReview: false
    }
  }

  /// One of the four statuses of the reference v0.2.0. `list_tasks` always reports the reference's four counts and
  /// reports the others only when a counted task holds one (`[BoardTask].statusCounts`, D19).
  public var isReference: Bool {
    switch self {
    case .backlog, .todo, .inProgress, .done: true
    case .inReview, .canceled, .duplicate: false
    }
  }

  public var id: JSString {
    switch self {
    case .backlog: Status.backlogID
    case .todo: Status.todoID
    case .inProgress: Status.inProgressID
    case .inReview: Status.inReviewID
    case .done: Status.doneID
    case .canceled: Status.canceledID
    case .duplicate: Status.duplicateID
    }
  }

  // Built once: `id` is read for every task on every encode and decode, and a literal is a new array per read.
  private static let backlogID: JSString = "backlog"
  private static let todoID: JSString = "todo"
  private static let inProgressID: JSString = "in_progress"
  private static let inReviewID: JSString = "in_review"
  private static let doneID: JSString = "done"
  private static let canceledID: JSString = "canceled"
  private static let duplicateID: JSString = "duplicate"

  public var label: JSString {
    switch self {
    case .backlog: "Backlog"
    case .todo: "Todo"
    case .inProgress: "In Progress"
    case .inReview: "In Review"
    case .done: "Done"
    case .canceled: "Canceled"
    case .duplicate: "Duplicate"
    }
  }

  /// `isStatus(v)`: exact, case-sensitive.
  public init?(id: JSString) {
    guard let s = Status.allCases.first(where: { $0.id == id }) else { return nil }
    self = s
  }
}

/// A task's priority, Linear style (D20). Not in the reference: a task has none unless one is set, and "no priority"
/// is `nil` (`BoardTask.priority`), never a case, so a board that sets no priority is unchanged on disk and on the wire.
/// `allCases` is the order of importance and the one source of the wire ids, the schema enums and the error text.
public enum Priority: CaseIterable, Sendable, Hashable {
  case urgent, high, medium, low

  public var id: JSString {
    switch self {
    case .urgent: Priority.urgentID
    case .high: Priority.highID
    case .medium: Priority.mediumID
    case .low: Priority.lowID
    }
  }

  private static let urgentID: JSString = "urgent"
  private static let highID: JSString = "high"
  private static let mediumID: JSString = "medium"
  private static let lowID: JSString = "low"

  public var label: JSString {
    switch self {
    case .urgent: "Urgent"
    case .high: "High"
    case .medium: "Medium"
    case .low: "Low"
    }
  }

  /// Exact, case-sensitive (like `Status(id:)`). Used on read: anything else is "no priority" there (repair).
  public init?(id: JSString) {
    guard let p = Priority.allCases.first(where: { $0.id == id }) else { return nil }
    self = p
  }

  /// The spelling of "no priority" in tool input (`update_task` clears with it, `list_tasks` filters on it).
  public static let noneID: JSString = "none"

  /// `priority` of `add_task` / `update_task` input: `none` is no priority, an id is that priority, anything else
  /// (case-sensitive, not trimmed) throws `.invalidPriority(raw)`.
  public static func parse(_ raw: JSString) throws(TaskboardError) -> Priority? {
    if raw == noneID { return nil }
    guard let priority = Priority(id: raw) else { throw .invalidPriority(raw) }
    return priority
  }
}

/// What `TaskFilter.priority` asks for. Two cases instead of a double optional (C3): "tasks of this priority" and
/// "tasks without one" (the `none` of `list_tasks`).
public enum PriorityMatch: Hashable, Sendable {
  case only(Priority)
  case unset

  /// `priority` of `list_tasks` input: `none` is `.unset`, an id is `.only`, anything else throws `.invalidPriority`.
  public static func parse(_ raw: JSString) throws(TaskboardError) -> PriorityMatch {
    if let priority = try Priority.parse(raw) { return .only(priority) }
    return .unset
  }

  func matches(_ priority: Priority?) -> Bool {
    switch self {
    case .only(let wanted): priority == wanted
    case .unset: priority == nil
    }
  }
}

/// `^TB-\d+$` (ASCII digits, leading zeros allowed and distinct: "TB-007" is not "TB-7").
public struct TaskID: Hashable, Sendable, Comparable {
  public let raw: JSString

  public init?(validating raw: JSString) {
    // "TB-" prefix, then >= 1 ASCII digit to the very end ("TB-1\n" is NOT valid: JS `$` without the m flag
    // matches only at the end of the input).
    let u = raw.units
    guard u.count >= 4, u[0] == 0x54, u[1] == 0x42, u[2] == 0x2D else { return nil }
    guard u[3...].allSatisfy(JSRegexClass.isDigit) else { return nil }
    self.raw = raw
  }

  /// The id of a task the reference creates: `"TB-" + nextNumber` (`Number::toString`). For a `nextNumber` of
  /// 1e21 or more that text is `TB-1e+21`, which `^TB-\d+$` rejects on the next read (the reference then drops the
  /// task); `addTask` still has to produce it to stay byte-identical, hence no validation here.
  init(minting number: Double) { raw = "TB-" + JSNumber.toString(number) }

  /// `Number(id.slice(3))`: a Double on purpose: "TB-9007199254740993" floors to ...992 like V8.
  public var number: Double {
    // Up to 15 digits are an exact integer below 2^53, the same Double `Number()` makes; longer ids lose
    // precision "like V8" and take the general parser.
    let units = raw.units
    guard units.count >= 3, units.count <= 18 else { return JSNumber.parse(raw.slice(3)) }
    var value = 0.0
    for unit in units[3...] {
      // a minted id such as "TB-1e+21" is not all digits
      guard unit >= 0x30 && unit <= 0x39 else { return JSNumber.parse(raw.slice(3)) }
      value = value * 10 + Double(unit - 0x30)
    }
    return value
  }

  public static func < (l: TaskID, r: TaskID) -> Bool { l.raw < r.raw }
}

/// A trimmed, non-empty title. The only way to get one is the reference's requireTitle rule.
public struct Title: Hashable, Sendable {
  public let value: JSString

  public init?(trimming raw: JSString) {
    let t = raw.trim()
    guard !t.isEmpty else { return nil }
    value = t
  }
}

/// A date string V8's `Date.parse` accepts, kept VERBATIM (never reformatted).
/// Everything Gnome writes is `toISOString()` form; hand-edited files may hold other spellings.
public struct Timestamp: Hashable, Sendable, Comparable {
  public let raw: JSString

  /// `!Number.isNaN(Date.parse(raw))`; the zone is an input because validity at the extremes of
  /// the time range depends on the local offset.
  public init?(validating raw: JSString, in zone: any JSTimeZone) {
    guard JSDate.isParsable(raw, in: zone) else { return nil }
    self.raw = raw
  }

  /// A raw string the caller already ran through `JSDate.parse` successfully.
  fileprivate init(validated raw: JSString) { self.raw = raw }

  /// `new Date(ms).toISOString()`: the form every Gnome write uses.
  public init(epochMilliseconds ms: Double) { raw = JSDate.isoString(epochMilliseconds: ms) }

  /// `Date.parse(raw)`. A validated timestamp parses (NaN is mapped to `.nan` only for a zone mismatch).
  public func epochMilliseconds(in zone: any JSTimeZone) -> Double { JSDate.parse(raw, in: zone) ?? .nan }

  /// Code-unit order; equals `localeCompare` for ISO-8601 (divergence D4 for hand-edited legacy forms).
  /// NOT the timeline order: the timeline sorts by `epochMilliseconds(in:)`.
  public static func < (l: Timestamp, r: Timestamp) -> Bool { l.raw < r.raw }
}

/// The reference's `localStamp()`: `YYYY-MM-DDTHH:MM` wall-clock minute in the process time zone.
/// A due date's end (`DueDate.endStamp`) and "now" are compared as strings, so both are this type.
public struct LocalStamp: Hashable, Sendable, Comparable {
  public let raw: JSString

  public init(epochMilliseconds ms: Double, in zone: any JSTimeZone) {
    raw = JSDate.localStamp(epochMilliseconds: ms, in: zone)
  }

  init(raw: JSString) { self.raw = raw }

  /// From wall-clock components (the app's clock reads `Calendar` and hands the minute over; the core reads no
  /// clock). Zero-padded exactly like `localStamp()`, so string order is time order.
  public init(year: Int, month: Int, day: Int, hour: Int, minute: Int) {
    func pad(_ n: Int, _ width: Int) -> JSString {
      let digits = String(n)
      return JSString(String(repeating: "0", count: max(0, width - digits.count)) + digits)
    }
    raw = pad(year, 4) + "-" + pad(month, 2) + "-" + pad(day, 2) + "T" + pad(hour, 2) + ":" + pad(minute, 2)
  }

  public static func < (l: LocalStamp, r: LocalStamp) -> Bool { l.raw < r.raw }
}

/// A deadline in LOCAL time without a zone: `YYYY-MM-DD` (whole day) or `YYYY-MM-DDTHH:MM`.
/// The only way to build one is `canonicalDue` (the reference's), so the stored value is always in
/// canonical form: calendar-valid, `T` separator (a space is accepted on input), seconds dropped.
public struct DueDate: Hashable, Sendable {
  public let raw: JSString

  /// `canonicalDue(raw)`: `raw.trim()` against
  /// `^(\d{4})-(\d{2})-(\d{2})(?:[T ](\d{2}):(\d{2})(?::(\d{2}))?)?$` (ASCII digits), then month 1-12,
  /// day within the month (Gregorian leap rule), hour <= 23, minute <= 59, second <= 59.
  /// Returns nil for anything else. Used on read (repair: invalid stored due becomes nil).
  public init?(canonicalizing raw: JSString) {
    let u = raw.trim().units
    func digits(_ from: Int, _ count: Int) -> Int? {
      guard from + count <= u.count else { return nil }
      var value = 0
      for i in from..<from + count {
        guard JSRegexClass.isDigit(u[i]) else { return nil }
        value = value * 10 + Int(u[i] - 0x30)
      }
      return value
    }
    // ^(\d{4})-(\d{2})-(\d{2})(?:[T ](\d{2}):(\d{2})(?::(\d{2}))?)?$
    guard u.count == 10 || u.count == 16 || u.count == 19 else { return nil }
    guard let year = digits(0, 4), u[4] == 0x2D, let month = digits(5, 2), u[7] == 0x2D, let day = digits(8, 2)
    else { return nil }
    guard month >= 1, month <= 12, day >= 1, day <= DueDate.daysInMonth(year: year, month: month) else { return nil }
    if u.count == 10 {
      self.raw = JSString(units: u)
      return
    }
    guard u[10] == 0x54 || u[10] == 0x20, let hour = digits(11, 2), u[13] == 0x3A, let minute = digits(14, 2)
    else { return nil }
    var second = 0
    if u.count == 19 {
      guard u[16] == 0x3A, let s = digits(17, 2) else { return nil }
      second = s
    }
    guard hour <= 23, minute <= 59, second <= 59 else { return nil }
    var canonical = Array(u[0..<16])
    canonical[10] = 0x54  // a space separator becomes T; seconds are dropped
    self.raw = JSString(units: canonical)
  }

  /// `daysInMonth(year, month)` with the Gregorian leap rule (`0000` is a leap year).
  private static func daysInMonth(year: Int, month: Int) -> Int {
    if month == 2 { return year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) ? 29 : 28 }
    return [4, 6, 9, 11].contains(month) ? 30 : 31
  }

  /// `parseDue(raw)` for command and tool input.
  /// Throws `.invalidDue(raw.slice(0, 80))`.
  public static func parse(_ raw: JSString) throws(TaskboardError) -> DueDate {
    guard let due = DueDate(canonicalizing: raw) else { throw .invalidDue(raw.slice(0, 80)) }
    return due
  }

  public var isDateOnly: Bool { raw.length == 10 }

  /// `dueEnd(due)`: a bare date means the end of that day (`T23:59`).
  public var endStamp: LocalStamp { isDateOnly ? LocalStamp(raw: raw + "T23:59") : LocalStamp(raw: raw) }

  /// `isOverdue(task, now)` for a task with this due: not closed (done, canceled or duplicate: D19) and the due's end
  /// is before `now`. The one rule: `BoardTask.isOverdue` and the app's due marks both call it.
  public func isOverdue(status: Status, now: LocalStamp) -> Bool { !status.isClosed && endStamp < now }
}

/// A provenance key (`gcal:<event_id>`): trimmed, non-empty, at most 200 UTF-16 units. Not unique:
/// tasks from one origin share it.
public struct TaskSource: Hashable, Sendable {
  public static let maxLength = 200
  public let value: JSString

  /// `storedSource(raw)` (repair on read): a string; trim; kept only if non-empty and <= 200 units.
  public init?(stored raw: JSONValue?) {
    guard let s = raw?.stringValue?.trim(), !s.isEmpty, s.length <= Self.maxLength else { return nil }
    value = s
  }

  /// `parseSource(raw)` for command and tool input: trim; > 200 units throws `.sourceTooLong`;
  /// empty after trim yields nil (that is how `""` and `"   "` clear a source).
  public static func parse(_ raw: JSString) throws(TaskboardError) -> TaskSource? {
    let s = raw.trim()
    if s.length > maxLength { throw .sourceTooLong }
    return s.isEmpty ? nil : TaskSource(trimmedNonEmpty: s)
  }

  private init(trimmedNonEmpty s: JSString) { value = s }
}

/// An http(s) URL in normalized `href` form. Constructible only through `normalizeUrl` semantics,
/// so dedupe-by-url and `linkKind` can never see an unnormalized string.
public struct HTTPURL: Hashable, Sendable {
  public let href: JSString
  /// `new URL(href).hostname.toLowerCase()`, read once at construction (the href is the identity; the host is a
  /// function of it).
  public let hostname: JSString

  /// `normalizeUrl(raw)`: `new URL(raw.trim())`, protocol http:/https: only, then href.
  public init?(normalizing raw: JSString) {
    let trimmed = raw.trim()
    if let same = JSURL.alreadyNormalizedHTTP(trimmed) {  // a link read back in href form: no WHATWG parse
      href = same.href
      hostname = same.hostname
      return
    }
    guard let url = JSURL(trimmed), url.scheme == "http:" || url.scheme == "https:" else { return nil }
    href = url.href
    hostname = url.hostname.toLowerCase()
  }

  /// Derived, never stored: the reference recomputes `kind` on every parse (a stored kind is ignored).
  public var kind: LinkKind { LinkKind(hostname: hostname) }
}

public enum LinkKind: Sendable, Hashable, CaseIterable {
  case github, notion, slack, web

  /// First hit wins in this order; host matches iff `host == h || host.endsWith("." + h)`.
  static let table: [(LinkKind, [JSString])] = [
    (.github, ["github.com"]), (.notion, ["notion.so", "notion.site", "app.notion.com"]), (.slack, ["slack.com"]),
  ]

  public init(hostname: JSString) {
    for (kind, hosts) in LinkKind.table where hosts.contains(where: { hostname == $0 || hostname.endsWith("." + $0) }) {
      self = kind
      return
    }
    self = .web
  }

  public var id: JSString {
    switch self {
    case .github: LinkKind.githubID
    case .notion: LinkKind.notionID
    case .slack: LinkKind.slackID
    case .web: LinkKind.webID
    }
  }

  private static let githubID: JSString = "github"
  private static let notionID: JSString = "notion"
  private static let slackID: JSString = "slack"
  private static let webID: JSString = "web"
}

/// `state` + optional `error` as ONE value: "error is present only when state == error" is a type
/// fact, not a runtime check. `.error(code: "")` is legal (the reference keeps `"error": ""`).
public enum LinkState: Hashable, Sendable {
  case pending, ok
  case error(code: JSString?)
}

public struct Link: Hashable, Sendable {
  public let url: HTTPURL
  /// Non-empty string or nil (`typeof raw.title === 'string' && raw.title ? raw.title : null`).
  public var title: JSString?
  public var state: LinkState
  public var kind: LinkKind { url.kind }

  public static func new(_ url: HTTPURL) -> Link { Link(url: url, title: nil, state: .pending) }
}

/// Ordered, unique-by-url list of links. First occurrence wins on insert, which is exactly the
/// reference's "dedupe, first wins" rule, so duplicates are unrepresentable.
public struct LinkList: Hashable, Sendable, RandomAccessCollection {
  private var storage: OrderedDictionary<HTTPURL, Link>

  public init(_ links: [Link]) {
    storage = [:]
    for link in links where storage[link.url] == nil { storage[link.url] = link }
  }

  public var startIndex: Int { 0 }
  public var endIndex: Int { storage.count }
  public subscript(i: Int) -> Link { storage.values[i] }
  public subscript(url url: HTTPURL) -> Link? { storage[url] }

  /// No-op if the url is already present.
  public func inserting(_ link: Link) -> LinkList { LinkList(Array(self) + [link]) }
  public func removing(urls: Set<HTTPURL>) -> LinkList { LinkList(filter { !urls.contains($0.url) }) }
  /// Same url, same position.
  public func replacing(_ link: Link) -> LinkList {
    LinkList(map { $0.url == link.url ? link : $0 })
  }
}

// MARK: - Timeline

public enum RunOptionValue: Hashable, Sendable { case string(JSString), bool(Bool) }

/// A run's options: string/boolean values only, in JS own-property order (array-index keys first).
public struct RunOptions: Hashable, Sendable {
  /// Values are guaranteed `.string` / `.bool`.
  public private(set) var object: JSObject

  /// `Object.fromEntries(Object.entries(raw).filter(([, v]) => typeof v === 'string' || typeof v === 'boolean'))`
  /// for a plain-object `raw`; anything else (array, null, missing) yields no options.
  public init(filtering raw: JSONValue?) {
    var kept = JSObject()
    if case .object(let given)? = raw {
      for (key, value) in given.entries {
        switch value {
        case .string, .bool: kept[key] = value
        default: break
        }
      }
    }
    object = kept
  }

  public subscript(id: JSString) -> RunOptionValue? {
    switch object[id] {
    case .string(let s): .string(s)
    case .bool(let b): .bool(b)
    default: nil
    }
  }
}

/// A non-empty string field of a Run (`typeof v === 'string' && v`).
public struct NonEmpty: Hashable, Sendable {
  public let value: JSString

  public init?(_ raw: JSONValue?) {
    guard let s = raw?.stringValue, !s.isEmpty else { return nil }
    value = s
  }
}

/// An agent run started from a task (T3 Code thread).
public struct Run: Hashable, Sendable {
  public let at: Timestamp
  public let threadId, projectId, providerId, modelId: NonEmpty
  public let options: RunOptions
  /// Kept only if it starts with "t3code://", else "".
  public let url: JSString

  /// `parseRun(raw)`: nil when `raw` is not an object or any required field is missing/invalid.
  /// `at` (not `startedAt`) is the v0.2.0 field; the legacy `startedAt` is mapped by the timeline.
  public init?(parsing raw: JSONValue, in zone: any JSTimeZone) {
    guard case .object = raw else { return nil }
    guard let threadId = NonEmpty(raw[WireKey.threadId]), let projectId = NonEmpty(raw[WireKey.projectId]),
      let providerId = NonEmpty(raw[WireKey.providerId]), let modelId = NonEmpty(raw[WireKey.modelId]),
      let atText = raw[WireKey.at]?.stringValue, let at = Timestamp(validating: atText, in: zone)
    else { return nil }
    self.at = at
    self.threadId = threadId
    self.projectId = projectId
    self.providerId = providerId
    self.modelId = modelId
    options = RunOptions(filtering: raw[WireKey.options])
    if let url = raw[WireKey.url]?.stringValue, url.startsWith(WireKey.t3codeScheme) {
      self.url = url
    } else {
      self.url = ""
    }
  }
}

/// One entry of a task's timeline. Closed on purpose: a new kind is a new case here and a new
/// branch in `Timeline`'s parser, reviewed once (the reference drops unknown kinds on read).
public enum TimelineItem: Hashable, Sendable {
  case run(Run)
  /// `report` is trimmed text, possibly empty (a task moved to Done in the app has no report yet).
  case completed(at: Timestamp, report: JSString)
  case reopened(at: Timestamp)
  /// `body` is trimmed and non-empty.
  case comment(at: Timestamp, body: JSString)

  public var at: Timestamp {
    switch self {
    case .run(let run): run.at
    case .completed(let at, _), .reopened(let at), .comment(let at, _): at
    }
  }

  /// `isStatusItem`: completed or reopened.
  public var isStatusItem: Bool {
    switch self {
    case .completed, .reopened: true
    case .run, .comment: false
    }
  }
}

/// A task's history. Invariants: stably sorted by `Date.parse(at)` (items that share a time keep
/// the order they were recorded in; zone-less spellings sort by LOCAL time, hence the zone
/// parameters), and at most one run per threadId (first wins).
public struct Timeline: Hashable, Sendable, RandomAccessCollection {
  private var items: [TimelineItem]

  public static let empty = Timeline(items: [])

  private init(items: [TimelineItem]) { self.items = items }

  public var startIndex: Int { 0 }
  public var endIndex: Int { items.count }
  public subscript(i: Int) -> TimelineItem { items[i] }

  /// `parseTimeline(rawItems, legacyRuns)`: items = `timeline` array entries followed by legacy
  /// `runs` entries mapped `{...r, kind: 'run', at: r.startedAt}`; each object is parsed by its kind
  /// (`run` / `completed` / `reopened` / `comment`; anything else, and any invalid item, is
  /// dropped); a run whose threadId is already present is dropped; the result is stably sorted.
  public init(parsing rawItems: JSONValue?, legacyRuns: JSONValue?, in zone: any JSTimeZone) {
    var candidates: [JSONValue] = rawItems?.arrayValue ?? []
    for legacy in legacyRuns?.arrayValue ?? [] {
      // `legacyRunItems`: `{...r, kind: 'run', at: r.startedAt}` for an object; anything else becomes null.
      guard case .object(var run) = legacy else { continue }
      run[WireKey.kind] = .string("run")
      run[WireKey.at] = run[WireKey.startedAt]
      candidates.append(.object(run))
    }
    var parsed: [TimelineItem] = []
    var times: [Double] = []  // `Date.parse(at)` of each parsed item, read while validating it
    // Capped: a hostile timeline of mostly invalid entries must not reserve an item's storage for each one.
    parsed.reserveCapacity(Swift.min(candidates.count, 256))
    times.reserveCapacity(Swift.min(candidates.count, 256))
    var runThreads = Set<JSString>()
    for candidate in candidates {
      guard case .object = candidate, let kind = candidate[WireKey.kind]?.stringValue else { continue }
      let item: TimelineItem
      var time = Double.nan
      switch kind {
      case WireKey.run:
        guard let run = Run(parsing: candidate, in: zone) else { continue }
        guard runThreads.insert(run.threadId.value).inserted else { continue }
        item = .run(run)
        time = run.at.epochMilliseconds(in: zone)
      case WireKey.completed:
        guard let (at, milliseconds) = Timeline.timestamp(candidate[WireKey.at], in: zone) else { continue }
        item = .completed(at: at, report: candidate[WireKey.report]?.stringValue?.trim() ?? "")
        time = milliseconds
      case WireKey.reopened:
        guard let (at, milliseconds) = Timeline.timestamp(candidate[WireKey.at], in: zone) else { continue }
        item = .reopened(at: at)
        time = milliseconds
      case WireKey.comment:
        let body = candidate[WireKey.body]?.stringValue?.trim() ?? ""
        guard !body.isEmpty, let (at, milliseconds) = Timeline.timestamp(candidate[WireKey.at], in: zone) else {
          continue
        }
        item = .comment(at: at, body: body)
        time = milliseconds
      default:
        continue
      }
      parsed.append(item)
      times.append(time)
    }
    self.init(items: Timeline.stablySorted(parsed, times: times))
  }

  /// `isoOrNull(at)`: a string that `Date.parse` accepts, kept verbatim, with the time value it parsed to.
  private static func timestamp(_ value: JSONValue?, in zone: any JSTimeZone) -> (Timestamp, Double)? {
    guard let text = value?.stringValue, let milliseconds = JSDate.parse(text, in: zone) else { return nil }
    return (Timestamp(validated: text), milliseconds)
  }

  /// `sortedTimeline`: `[...items].sort((a, b) => Date.parse(a.at) - Date.parse(b.at))`. `Array#sort` is stable, so
  /// items that share an instant keep the order they were recorded in. The time values are read once per item.
  private static func stablySorted(_ items: [TimelineItem], in zone: any JSTimeZone) -> [TimelineItem] {
    stablySorted(items, times: items.map { $0.at.epochMilliseconds(in: zone) })
  }

  private static func stablySorted(_ items: [TimelineItem], times: [Double]) -> [TimelineItem] {
    guard items.count > 1 else { return items }
    // Already in order (the normal case, the app only appends later times): a stable sort would change nothing.
    // NaN compares false, so a NaN time still takes the full sort below.
    if (1..<times.count).allSatisfy({ times[$0 - 1] <= times[$0] }) { return items }
    let keyed = items.indices.map { (index: $0, time: times[$0], item: items[$0]) }
    return keyed.sorted { l, r in
      if l.time < r.time { return true }
      if l.time > r.time { return false }
      return l.index < r.index
    }.map(\.item)
  }

  /// `appendItem`: appends then re-sorts stably. A `.run` whose threadId is present is NOT added
  /// (callers that must know use `hasRun(threadId:)` first).
  public func appending(_ item: TimelineItem, in zone: any JSTimeZone) -> Timeline {
    if case .run(let run) = item, hasRun(threadId: run.threadId.value) { return self }
    return Timeline(items: Timeline.stablySorted(items + [item], in: zone))
  }

  public func hasRun(threadId: JSString) -> Bool {
    items.contains { if case .run(let run) = $0 { run.threadId.value == threadId } else { false } }
  }

  /// `findLastIndex(isStatusItem)`
  public var lastStatusItemIndex: Int? { items.lastIndex(where: \.isStatusItem) }

  /// Replace the report of the `.completed` item at `index` (same `at`, same position).
  public func replacingReport(at index: Int, with report: JSString) -> Timeline {
    var copy = items
    if case .completed(let at, _) = copy[index] { copy[index] = .completed(at: at, report: report) }
    return Timeline(items: copy)
  }
}

// MARK: - BoardTask and Board

/// Tags: trimmed, non-empty, unique by `toLowerCase()` key, FIRST spelling and order kept.
public struct TagList: Hashable, Sendable, RandomAccessCollection {
  /// lowercased key -> display spelling
  private var byKey: OrderedDictionary<JSString, JSString>

  /// `normalizeTags`: for each raw: `String(raw).trim()`, dedupe by `toLowerCase()`.
  public init(normalizing raws: [JSString]) {
    byKey = [:]
    for raw in raws {
      let tag = raw.trim()
      guard !tag.isEmpty else { continue }
      let key = TagList.key(tag)
      if byKey[key] == nil { byKey[key] = tag }
    }
  }

  private init(byKey: OrderedDictionary<JSString, JSString>) { self.byKey = byKey }

  public var startIndex: Int { 0 }
  public var endIndex: Int { byKey.count }
  public subscript(i: Int) -> JSString { byKey.values[i] }

  public func appending(_ raws: [JSString]) -> TagList { TagList(normalizing: Array(self) + raws) }

  /// `removeTags`: drop by `String(t).trim().toLowerCase()`.
  public func removing(_ raws: [JSString]) -> TagList {
    let drop = Set(raws.map { TagList.key($0.trim()) })
    return TagList(byKey: byKey.filter { !drop.contains($0.key) })
  }

  /// Case-insensitive identity, as used by filter/counts/colour.
  public static func key(_ tag: JSString) -> JSString { tag.toLowerCase() }
}

public struct BoardTask: Hashable, Sendable, Identifiable {
  public let id: TaskID
  public var title: Title
  /// Verbatim (NOT trimmed), may contain "\n" and Markdown checklist lines.
  public var description: JSString
  public var status: Status
  /// nil = no priority (D20). Written to disk and to the wire only when set, right after `status`.
  public var priority: Priority?
  public var tags: TagList
  public var links: LinkList
  public var timeline: Timeline
  public var due: DueDate?
  public var source: TaskSource?
  /// A task that exists on the board and is not on or leading into a parent loop (`Board` keeps
  /// this true: decode repairs it, `deleteTask` detaches children, `addTask` validates it).
  public var parent: TaskID?
  public let createdAt: Timestamp
  public var updatedAt: Timestamp

  /// `isOverdue(task, now)`: not closed, has a due, and the due's end is before `now`.
  public func isOverdue(now: LocalStamp) -> Bool {
    guard let due else { return false }
    return due.isOverdue(status: status, now: now)
  }

  /// `moveToStatus(task, status, now, report)`: THE rule for what a status change records:
  /// same status = no change; entering done appends `.completed(at: now, report:)`; leaving done
  /// appends `.reopened(at: now)`; every other move is silent (so Canceled and Duplicate record nothing of their own,
  /// and a move from Done to Canceled is a `reopened` like any other move out of Done).
  public func moving(to status: Status, now: Timestamp, report: JSString = "", in zone: any JSTimeZone) -> BoardTask {
    if status == self.status { return self }
    var moved = self
    moved.status = status
    if status == .done {
      moved.timeline = timeline.appending(.completed(at: now, report: report), in: zone)
    } else if self.status == .done {
      moved.timeline = timeline.appending(.reopened(at: now), in: zone)
    }
    return moved
  }
}

/// board.json. `version` is not stored: it is always written as 1 (input ignored).
///
/// Invariants (all hold for every value reachable through the public API):
/// ids are unique; `nextNumber` exceeds every id number; every `parent` names a task of this board
/// and no parent chain loops.
public struct Board: Hashable, Sendable {
  /// Next id number. Double, like JS: may exceed 2^53 and lose precision exactly as the reference does.
  public internal(set) var nextNumber: Double
  /// File order (= creation order); unique ids by construction; O(1) lookup by raw id.
  internal var byID: OrderedDictionary<JSString, BoardTask>

  public static let empty = Board(nextNumber: 1, byID: [:])

  public var tasks: [BoardTask] { byID.values.elements }
  public func task(id raw: JSString) -> BoardTask? { byID[raw] }

  init(nextNumber: Double, byID: OrderedDictionary<JSString, BoardTask>) {
    self.nextNumber = nextNumber
    self.byID = byID
  }

  init(nextNumber: Double, tasks: [BoardTask]) {
    var byID: OrderedDictionary<JSString, BoardTask> = [:]
    for task in tasks { byID[task.id.raw] = task }
    self.init(nextNumber: nextNumber, byID: byID)
  }

  /// `replaceTask(board, next)`: the task with this id, replaced in place.
  func replacing(_ task: BoardTask) -> Board {
    var copy = self
    copy.byID[task.id.raw] = task
    return copy
  }

  /// `subIssues(tasks, id)`: tasks whose `parent` is `id`, in board order.
  public func subIssues(of id: TaskID) -> [BoardTask] { tasks.filter { $0.parent == id } }
}
