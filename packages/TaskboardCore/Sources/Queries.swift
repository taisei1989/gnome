// Queries shared by MCP list_tasks and the app's board / search / sidebar: one filter, one set of
// derived values, so the two can never disagree about what "matches" means.
//
// MARK: Usage
//
//   // MCP list_tasks (filter built from validated args; `now` comes from the store's clock + zone)
//   let tasks = board.tasks(matching: filter, now: await store.localNow()).sortedByUpdatedDescending()
//   // App: overdue badge on a card
//   if task.isOverdue(now: localNow) { ... }
//   // App: sub-issues of the open panel's task
//   let children = board.subIssues(of: task.id)

public import JSCompat

public struct TaskFilter: Sendable, Hashable {
  public var status: Status?
  /// nil = no filter (D20). `.only(p)` keeps tasks of that priority, `.unset` keeps tasks without one.
  public var priority: PriorityMatch?
  /// nil or empty = no filter. Compared by `toLowerCase()` equality, NOT trimmed (" bug" matches nothing).
  public var tag: JSString?
  /// `query.trim().toLowerCase()`; empty = no filter; haystack = [id, title, description, ...tags]
  /// joined by "\n" then lowercased (so "Gamma\nline1" matches across fields; URLs and dates are excluded).
  public var query: JSString?
  /// Exact match on `task.source`. nil or empty = no filter.
  public var source: JSString?
  /// Case-sensitive prefix of `task.source`. nil or empty = no filter. A task without source never matches.
  public var sourcePrefix: JSString?
  /// `typeof overdue === 'boolean'`: true keeps only overdue tasks, false drops them, nil = no filter.
  public var overdue: Bool?
  /// Tasks due at or before this moment, inclusive (`dueEnd(task.due) <= dueEnd(dueBy)`); a task
  /// without due never matches.
  public var dueBy: DueDate?

  public init(
    status: Status? = nil, priority: PriorityMatch? = nil, tag: JSString? = nil, query: JSString? = nil,
    source: JSString? = nil, sourcePrefix: JSString? = nil, overdue: Bool? = nil, dueBy: DueDate? = nil
  ) {
    self.status = status
    self.priority = priority
    self.tag = tag
    self.query = query
    self.source = source
    self.sourcePrefix = sourcePrefix
    self.overdue = overdue
    self.dueBy = dueBy
  }

  /// The app's subset of `matches` (status, priority, tag and query only; the UI never sets source/overdue/dueBy) against
  /// a haystack the caller computed ONCE per board snapshot (`BoardTask.searchHaystack`), so a keystroke costs one
  /// `includes` per task. Equal to `matches` whenever source, sourcePrefix, overdue and dueBy are nil.
  public func matches(_ task: BoardTask, haystack: JSString) -> Bool {
    prepared().matches(task, haystack: haystack)
  }

  public func with(status: Status?) -> TaskFilter {
    var f = self
    f.status = status
    return f
  }

  /// `filterTasks` predicate. `now` is injected (the reference reads the local clock itself).
  public func matches(_ task: BoardTask, now: LocalStamp) -> Bool { prepared().matches(task, now: now) }

  /// The per-filter values the reference computes once per `filterTasks` call (`q`, `t`, `dueLimit`).
  func prepared() -> PreparedFilter {
    let q = query?.trim().toLowerCase()
    return PreparedFilter(
      filter: self, query: q.flatMap { $0.isEmpty ? nil : $0 },
      tag: tag.flatMap { $0.isEmpty ? nil : $0.toLowerCase() },
      dueLimit: dueBy?.endStamp)
  }
}

struct PreparedFilter {
  let filter: TaskFilter
  /// `query.trim().toLowerCase()`, nil when empty.
  let query: JSString?
  /// `tag.toLowerCase()`, nil when empty.
  let tag: JSString?
  /// `dueEnd(dueBy)`.
  let dueLimit: LocalStamp?

  /// status, priority, tag and query: the part of `filterTasks` the app's search shares.
  private func matchesBasics(_ task: BoardTask, haystack: () -> JSString) -> Bool {
    if let status = filter.status, task.status != status { return false }
    if let priority = filter.priority, !priority.matches(task.priority) { return false }
    if let tag, !task.tags.contains(where: { $0.toLowerCase() == tag }) { return false }
    if let query, !haystack().includes(query) { return false }
    return true
  }

  func matches(_ task: BoardTask, haystack: JSString) -> Bool { matchesBasics(task, haystack: { haystack }) }

  func matches(_ task: BoardTask, now: LocalStamp) -> Bool {
    guard matchesBasics(task, haystack: { task.searchHaystack }) else { return false }
    if let source = filter.source, !source.isEmpty, task.source?.value != source { return false }
    if let prefix = filter.sourcePrefix, !prefix.isEmpty {
      guard let value = task.source?.value, value.startsWith(prefix) else { return false }
    }
    if let overdue = filter.overdue, task.isOverdue(now: now) != overdue { return false }
    if let dueLimit {
      guard let due = task.due, due.endStamp <= dueLimit else { return false }
    }
    return true
  }
}

extension BoardTask {
  /// `[id, title, description, ...tags].join("\n").toLowerCase()`: what `TaskFilter.query` searches.
  public var searchHaystack: JSString {
    ([id.raw, title.value, description] + Array(tags)).joined(separator: "\n").toLowerCase()
  }
}

extension Array where Element == BoardTask {
  /// The `counts` of `list_tasks` for these (already filtered) tasks, in `Status.allCases` order. The reference's four
  /// statuses are always there, so a board that uses only them answers byte for byte like the reference; In Review,
  /// Canceled and Duplicate are there only when at least one of the tasks holds them (D19).
  public func statusCounts() -> [(status: Status, count: Int)] {
    var counts: [Status: Int] = [:]
    for task in self { counts[task.status, default: 0] += 1 }
    return Status.allCases.compactMap { status in
      let count = counts[status] ?? 0
      return status.isReference || count > 0 ? (status, count) : nil
    }
  }
}

public struct TagCount: Hashable, Sendable {
  /// First spelling seen scanning tasks in board order.
  public let tag: JSString
  public let count: Int
}

extension Board {
  public func tasks(matching filter: TaskFilter, now: LocalStamp) -> [BoardTask] {
    let prepared = filter.prepared()
    return tasks.filter { prepared.matches($0, now: now) }
  }

  /// Sidebar: distinct tags (case-insensitive) with counts over ALL tasks. Ordering by count desc,
  /// then a locale-aware compare, is presentation and lives in the app.
  public func tagCounts() -> [TagCount] {
    var order: [JSString] = []
    var spelling: [JSString: JSString] = [:]
    var counts: [JSString: Int] = [:]
    for task in tasks {
      for tag in task.tags {
        let key = TagList.key(tag)
        if spelling[key] == nil {
          spelling[key] = tag
          order.append(key)
        }
        counts[key, default: 0] += 1
      }
    }
    return order.map { TagCount(tag: spelling[$0] ?? $0, count: counts[$0] ?? 0) }
  }
}

extension Array where Element == BoardTask {
  /// `b.updatedAt.localeCompare(a.updatedAt)`, stable (ties keep board order). Code-unit order
  /// stands in for ICU `localeCompare` (divergence D4: identical for ISO timestamps).
  public func sortedByUpdatedDescending() -> [BoardTask] {
    enumerated().sorted { l, r in
      if l.element.updatedAt.raw != r.element.updatedAt.raw { return r.element.updatedAt.raw < l.element.updatedAt.raw }
      return l.offset < r.offset
    }.map(\.element)
  }
}

/// Tag colour identity: `h = h*31 + codePoint` (uint32 wrap) over `tag.toLowerCase()` code points,
/// index = h % 8. The palette itself belongs to the design system; the identity rule is the domain's.
public func tagPaletteIndex(_ tag: JSString) -> Int {
  var h: UInt32 = 0
  for codePoint in tag.toLowerCase().codePoints { h = h &* 31 &+ codePoint }
  return Int(h % 8)
}

/// `hostPathLabel(url)`: `hostname` without a leading `www.` plus `pathname + search` without a
/// trailing "/", cut to 27 units plus "…" when longer than 28; an unparsable url is returned as is.
public func hostPathLabel(_ url: JSString) -> JSString {
  guard let parsed = JSURL(url) else { return url }
  var path = parsed.pathname + parsed.search
  if path.endsWith("/") { path = path.slice(0, path.length - 1) }
  var host = parsed.hostname
  if host.startsWith("www.") { host = host.slice(4) }
  return host + (path.length > 28 ? path.slice(0, 27) + "…" : path)
}

/// `linkLabel(link)`: the title if any, else `hostPathLabel(url)`.
public func linkLabel(_ link: Link) -> JSString { link.title ?? hostPathLabel(link.url.href) }

/// `ticketPrompt(task)`: default message of the run dialog.
/// `# <id> <title>`, then the trimmed description, `Tags: a, b`, and a `Links:` list, joined by blank lines.
public func ticketPrompt(_ task: BoardTask) -> JSString {
  var parts: [JSString] = ["# " + task.id.raw + " " + task.title.value]
  let description = task.description.trim()
  if !description.isEmpty { parts.append(description) }
  if !task.tags.isEmpty { parts.append("Tags: " + task.tags.joined(separator: ", ")) }
  if !task.links.isEmpty {
    let lines = task.links.map { link -> JSString in
      if let title = link.title { return "- " + title + ": " + link.url.href }
      return "- " + link.url.href
    }
    parts.append((["Links:"] + lines).joined(separator: "\n"))
  }
  return parts.joined(separator: "\n\n")
}
