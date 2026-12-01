// The closed command algebra: every way the board can change, as data.
// MCP tools, app intents and a future CLI all build a BoardCommand; TaskboardStore.apply is the
// single interpreter entry point (lock + fresh read + `applying` + atomic write).
// Why a closed enum instead of `mutate { board in ... }`: a closure lets any caller write any board
// under the lock, so app code could skip a rule the MCP path enforces. With a closed enum, a new
// kind of change is a new case here, reviewed once, tested once, and identical for every caller.
// The agent-facing subset is fixed by repo-checks rule `mcp-commands`: TaskboardMCP may reference
// only `addTask`, `updateTask` and `completeTask` (the reference exposes no delete, comment or run
// over MCP, and an agent copying the nearest example must not be able to add one by accident).
//
// MARK: Usage
//
//   // MCP update_task (args already type-checked in TaskboardMCP, in key order)
//   try await store.apply(.updateTask(id, TaskPatch(title: title, status: status, due: due, addTags: addTags)))
//   // MCP complete_task
//   try await store.apply(.completeTask(id, report: report))
//   // App: drag a card to Done (silent about reports: the timeline gets `completed` with an empty one)
//   try await store.apply(.updateTask(task.id.raw, .status(.done)))
//   // App: run started in T3 Code (also moves backlog/todo to in_progress, in the same write)
//   try await store.apply(.recordRun(task.id.raw, started.runRecord(selection: sel, at: now)))
//   // App: a description checkbox (guarded by the text the user saw: a stale click throws instead of overwriting)
//   try await store.apply(.toggleChecklistItem(task.id.raw, line: 3, expectedText: "write tests"))
//   // App: link resolver finished (does NOT bump updatedAt: cards must not reorder)
//   try await store.apply(.setLinkMeta(task.id.raw, url: link.url.href, LinkMeta(title: t, state: .ok)))

public import JSCompat
internal import OrderedCollections

public enum BoardCommand: Sendable, Hashable {
  /// MCP add_task / app "Create issue". Appended at the END of `tasks`; nextNumber += 1.
  case addTask(NewTask)
  /// MCP update_task / app edits. `updatedAt` ALWAYS bumps (even for an empty patch).
  case updateTask(JSString, TaskPatch)
  /// MCP complete_task. Idempotent: the same report again changes nothing (the file is still rewritten).
  case completeTask(JSString, report: JSString?)
  /// App only ("add a comment"): appends a comment to the timeline.
  case addComment(JSString, body: JSString)
  /// App only. Detaches the task's sub-issues (their `parent` becomes nil) instead of deleting them.
  case deleteTask(JSString)
  /// App only: add run to the timeline (dedupe by threadId) AND move backlog/todo to in_progress,
  /// in one write (the reference app does it as one `updateTask` with `addRun` + `status`).
  case recordRun(JSString, RunRecord)
  /// App only (a description checkbox): flips ONE checklist item of the FRESH description, read under the lock.
  /// `expectedText` is the item's text as the user saw it (`DescriptionLine.task.text`): if the line is no
  /// longer a checklist item with exactly that text (an agent edited the description meanwhile), the command
  /// throws `.checklistItemChanged` and nothing is written, so a stale click can never overwrite a concurrent
  /// edit (the reference toggled the stale text: a lost update). Bumps `updatedAt` when a box was flipped. Never
  /// referenced from TaskboardMCP (repo-checks `mcp-commands`).
  case toggleChecklistItem(JSString, line: Int, expectedText: JSString)
  /// App only: derived cache data; never bumps updatedAt; the file is still rewritten.
  case setLinkMeta(JSString, url: JSString, LinkMeta)
  /// App only ("リンク情報を再取得"): every link back to pending, title nil, error dropped.
  case resetLinkMeta
}

/// Raw, unvalidated inputs. Domain validation happens inside `applying` (under the lock), in the
/// reference's order: title, status, links, due, source, parent; `priority` (D20) is checked right after status.
public struct NewTask: Sendable, Hashable {
  public var title: JSString
  /// nil becomes "".
  public var description: JSString?
  /// nil becomes "todo"; "" is an error.
  public var status: JSString?
  /// nil means no priority. `Priority.parse`: an id sets it, `none` leaves it unset, anything else (including "")
  /// is `.invalidPriority`. Checked right after status.
  public var priority: JSString?
  public var tags: [JSString]?
  public var links: [JSString]?
  /// `dueInput`: nil or "" means no due; anything else must be a valid `DueDate` (`.invalidDue`).
  public var due: JSString?
  /// `parseSource`: nil, "" and whitespace-only mean no source; > 200 units is `.sourceTooLong`.
  public var source: JSString?
  /// App only (sub-issues; the MCP add_task has no `parent`). nil or "" means none; an unknown id
  /// is `.taskNotFound`.
  public var parent: JSString?

  public init(
    title: JSString, description: JSString? = nil, status: JSString? = nil, priority: JSString? = nil,
    tags: [JSString]? = nil, links: [JSString]? = nil, due: JSString? = nil, source: JSString? = nil,
    parent: JSString? = nil
  ) {
    self.title = title
    self.description = description
    self.status = status
    self.priority = priority
    self.tags = tags
    self.links = links
    self.due = due
    self.source = source
    self.parent = parent
  }
}

/// A nullable patch field with three states, so "absent", "null" and "a value" can never be
/// confused (a double optional would).
public enum FieldPatch<Value: Hashable & Sendable>: Hashable, Sendable {
  /// The key is absent: leave the field as it is.
  case keep
  /// JSON `null`: clear the field.
  case clear
  /// A value. For `due`, `source` and `priority` the empty string ALSO clears (`dueInput` / `parseSource` /
  /// `Priority.parse`, which also takes `none`).
  case set(Value)
}

/// Field application order is part of the contract (fixtures 09 and 46):
/// title, description, status, priority (D20), due, source, tags (replace), addTags, removeTags, removeLinks, addLinks.
/// The task must exist: `.taskNotFound` is checked BEFORE any field.
public struct TaskPatch: Sendable, Hashable {
  public var title, description, status: JSString?
  /// `.clear` (null), `.set("")` and `.set("none")` all remove the priority; `.set(id)` sets it (`Priority.parse`).
  public var priority: FieldPatch<JSString> = .keep
  public var due: FieldPatch<JSString> = .keep
  public var source: FieldPatch<JSString> = .keep
  public var tags, addTags, removeTags, addLinks, removeLinks: [JSString]?

  public init(
    title: JSString? = nil, description: JSString? = nil, status: JSString? = nil,
    priority: FieldPatch<JSString> = .keep, due: FieldPatch<JSString> = .keep, source: FieldPatch<JSString> = .keep,
    tags: [JSString]? = nil, addTags: [JSString]? = nil, removeTags: [JSString]? = nil,
    addLinks: [JSString]? = nil, removeLinks: [JSString]? = nil
  ) {
    self.title = title
    self.description = description
    self.status = status
    self.priority = priority
    self.due = due
    self.source = source
    self.tags = tags
    self.addTags = addTags
    self.removeTags = removeTags
    self.addLinks = addLinks
    self.removeLinks = removeLinks
  }

  public static func status(_ s: Status) -> TaskPatch { TaskPatch(status: s.id) }

  /// Sets the priority, or removes it for nil.
  public static func priority(_ p: Priority?) -> TaskPatch { TaskPatch(priority: p.map { .set($0.id) } ?? .clear) }
}

/// What the T3 bridge returned, shaped as the reference's `run` object before `parseRun`
/// (`{threadId, projectId, providerId, modelId, options, url, at}`).
public struct RunRecord: Sendable, Hashable {
  public let raw: JSONValue
  public init(raw: JSONValue) { self.raw = raw }
}

public struct LinkMeta: Sendable, Hashable {
  public var title: JSString?
  public var state: LinkState
  public init(title: JSString?, state: LinkState) {
    self.title = title
    self.state = state
  }
}

public struct CommandResult: Sendable {
  public let board: Board
  /// The task the command was about, after the change (for `.deleteTask`: the deleted task).
  /// nil only for `.resetLinkMeta`.
  public let task: BoardTask?

  /// For callers that built a command known to produce a task (every MCP command does).
  public func requireTask() -> BoardTask {
    guard let task else { fatalError("unreachable: only .resetLinkMeta yields no task, and callers never build it") }
    return task
  }
}

extension Board {
  /// Pure interpreter. Throws leave nothing written (the store writes only on success).
  /// `now` is the single timestamp of this mutation (`new Date().toISOString()`); `zone` is the
  /// process time zone (timeline sorting by `Date.parse` depends on it for zone-less spellings).
  public func applying(
    _ command: BoardCommand, now: Timestamp, zone: any JSTimeZone
  ) throws(TaskboardError) -> CommandResult {
    switch command {
    case .addTask(let input):
      return try adding(input, now: now)
    case .updateTask(let id, let patch):
      var task = try requireTask(id)
      if let raw = patch.title {
        guard let title = Title(trimming: raw) else { throw .titleEmpty }
        task.title = title
      }
      if let description = patch.description { task.description = description }
      if let raw = patch.status {
        guard let status = Status(id: raw) else { throw .invalidStatus(raw) }
        task = task.moving(to: status, now: now, in: zone)
      }
      switch patch.priority {
      case .keep: break
      case .clear: task.priority = nil
      case .set(let raw): task.priority = try Priority.parse(raw.isEmpty ? Priority.noneID : raw)
      }
      switch patch.due {
      case .keep: break
      case .clear: task.due = nil
      case .set(let raw): task.due = try Board.dueInput(raw)
      }
      switch patch.source {
      case .keep: break
      case .clear: task.source = nil
      case .set(let raw): task.source = try TaskSource.parse(raw)
      }
      if let tags = patch.tags { task.tags = TagList(normalizing: tags) }
      if let tags = patch.addTags { task.tags = task.tags.appending(tags) }
      if let tags = patch.removeTags { task.tags = task.tags.removing(tags) }
      if let raws = patch.removeLinks {
        task.links = task.links.removing(urls: Set(raws.compactMap { HTTPURL(normalizing: $0) }))
      }
      if let raws = patch.addLinks {
        for url in try Board.strictURLs(raws) { task.links = task.links.inserting(.new(url)) }
      }
      task.updatedAt = now
      return CommandResult(board: replacing(task), task: task)
    case .completeTask(let id, let report):
      let task = try requireTask(id)
      let text = (report ?? "").trim()
      if task.status != .done {
        var completed = task.moving(to: .done, now: now, report: text, in: zone)
        completed.updatedAt = now
        return CommandResult(board: replacing(completed), task: completed)
      }
      let unchanged = CommandResult(board: self, task: task)
      if let at = task.timeline.lastStatusItemIndex, case .completed(_, let last) = task.timeline[at] {
        if text.isEmpty || text == last { return unchanged }
        if !last.isEmpty { throw .alreadyCompleted(id) }
        var attached = task
        attached.timeline = task.timeline.replacingReport(at: at, with: text)
        attached.updatedAt = now
        return CommandResult(board: replacing(attached), task: attached)
      }
      if text.isEmpty { return unchanged }
      var recorded = task
      recorded.timeline = task.timeline.appending(.completed(at: now, report: text), in: zone)
      recorded.updatedAt = now
      return CommandResult(board: replacing(recorded), task: recorded)
    case .addComment(let id, let body):
      var task = try requireTask(id)
      let text = body.trim()
      if text.isEmpty { throw .commentEmpty }
      task.timeline = task.timeline.appending(.comment(at: now, body: text), in: zone)
      task.updatedAt = now
      return CommandResult(board: replacing(task), task: task)
    case .deleteTask(let id):
      let task = try requireTask(id)
      let remaining = tasks.filter { $0.id != task.id }.map { other -> BoardTask in
        guard other.parent == task.id else { return other }
        var detached = other
        detached.parent = nil
        return detached
      }
      return CommandResult(board: Board(nextNumber: nextNumber, tasks: remaining), task: task)
    case .toggleChecklistItem(let id, let line, let expectedText):
      var task = try requireTask(id)
      let lines = descriptionLines(task.description)
      guard lines.indices.contains(line), case .task(_, _, _, let text) = lines[line], text == expectedText else {
        throw .checklistItemChanged(task: id, line: line)
      }
      task.description = toggleChecklistItem(task.description, line: line)
      task.updatedAt = now
      return CommandResult(board: replacing(task), task: task)
    case .recordRun(let id, let record):
      var task = try requireTask(id)
      if task.status.isUnstarted { task.status = .inProgress }
      guard let run = Run(parsing: record.raw, in: zone) else { throw .invalidRun }
      task.timeline = task.timeline.appending(.run(run), in: zone)
      task.updatedAt = now
      return CommandResult(board: replacing(task), task: task)
    case .setLinkMeta(let id, let url, let meta):
      var task = try requireTask(id)
      guard let existing = task.links.first(where: { $0.url.href == url }) else {
        throw .linkNotFound(task: id, url: url)
      }
      var updated = existing
      updated.title = meta.title.flatMap { $0.isEmpty ? nil : $0 }
      switch meta.state {
      case .error(let code): updated.state = .error(code: code.flatMap { $0.isEmpty ? nil : $0 })
      case .pending, .ok: updated.state = meta.state
      }
      task.links = task.links.replacing(updated)
      return CommandResult(board: replacing(task), task: task)
    case .resetLinkMeta:
      let reset = tasks.map { task -> BoardTask in
        var copy = task
        copy.links = LinkList(task.links.map { .new($0.url) })
        return copy
      }
      return CommandResult(board: Board(nextNumber: nextNumber, tasks: reset), task: nil)
    }
  }

  /// `addTask`: validation order is the contract (fixtures 05, 46): title, status, [priority: D20], tags, links, due,
  /// source, parent.
  private func adding(_ input: NewTask, now: Timestamp) throws(TaskboardError) -> CommandResult {
    guard let title = Title(trimming: input.title) else { throw .titleEmpty }
    let statusText = input.status ?? Status.default.id
    guard let status = Status(id: statusText) else { throw .invalidStatus(statusText) }
    var priority: Priority?
    if let raw = input.priority { priority = try Priority.parse(raw) }
    let tags = TagList(normalizing: input.tags ?? [])
    let links = try Board.strictURLs(input.links ?? []).map { Link.new($0) }
    var due: DueDate?
    if let raw = input.due { due = try Board.dueInput(raw) }
    var source: TaskSource?
    if let raw = input.source { source = try TaskSource.parse(raw) }
    var parent: TaskID?
    if let raw = input.parent, !raw.isEmpty { parent = try requireTask(raw).id }
    let id = TaskID(minting: nextNumber)
    // Only a hand-edited board can get here (`Number + 1` stalls at 2^53); never overwrite the existing task.
    if byID[id.raw] != nil { throw .taskIdInUse(id.raw) }
    let task = BoardTask(
      id: id, title: title, description: input.description ?? "", status: status, priority: priority,
      tags: tags, links: LinkList(links), timeline: .empty, due: due, source: source, parent: parent,
      createdAt: now, updatedAt: now)
    var next = self
    next.nextNumber = nextNumber + 1
    next.byID[task.id.raw] = task
    return CommandResult(board: next, task: task)
  }

  /// `findTask(board, id)`
  private func requireTask(_ id: JSString) throws(TaskboardError) -> BoardTask {
    guard let task = byID[id] else { throw .taskNotFound(id) }
    return task
  }

  /// `dueInput(raw)`: "" is no due, anything else must parse (a blank string is NOT empty and throws).
  private static func dueInput(_ raw: JSString) throws(TaskboardError) -> DueDate? {
    raw.isEmpty ? nil : try DueDate.parse(raw)
  }

  /// `strictUrls(raws)`: the first invalid URL throws `.invalidLink(raw.slice(0, 80))`; duplicates collapse,
  /// first wins.
  private static func strictURLs(_ raws: [JSString]) throws(TaskboardError) -> [HTTPURL] {
    var out: [HTTPURL] = []
    for raw in raws {
      guard let url = HTTPURL(normalizing: raw) else { throw .invalidLink(raw.slice(0, 80)) }
      if !out.contains(url) { out.append(url) }
    }
    return out
  }

  /// `addedTasks(prev, next)`: tasks of `self` whose id is not in `previous`, in `self` order.
  public func added(since previous: Board) -> [BoardTask] { tasks.filter { previous.byID[$0.id.raw] == nil } }
}
