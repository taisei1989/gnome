// On-disk shapes (board.json) live HERE, next to the types they encode, so the format and its
// repair rules are one module's knowledge (no temporal split between a "loader" and a "saver").
// notifications.json and config.json are in Notices.swift.
//
// MARK: Usage
//
//   // TaskboardStore.readBoard(): ENOENT -> .empty; other errors propagate; text -> repaired view
//   let board = Board.decode(JSString(utf8Decoding: bytes), now: { clock.now }, zone: zone)
//   // TaskboardStore.apply(): always rewrite in normalized form (version 1, unknown fields dropped)
//   try atomicWrite(location.boardFile, board.encodedForDisk())
//   // MCP get_task returns the full task; list_tasks builds its own summary from these fields
//   .object(["structuredContent": task.jsonValue])

public import JSCompat
internal import OrderedCollections

/// The property names and tags the decoder reads, converted once. A string literal used as a `JSString` is a fresh
/// heap array on every use, which a board with thousands of timeline items pays for tens of thousands of times.
enum WireKey {
  static let tasks: JSString = "tasks"
  static let nextNumber: JSString = "nextNumber"
  static let id: JSString = "id"
  static let title: JSString = "title"
  static let description: JSString = "description"
  static let status: JSString = "status"
  static let priority: JSString = "priority"
  static let tags: JSString = "tags"
  static let links: JSString = "links"
  static let timeline: JSString = "timeline"
  static let runs: JSString = "runs"
  static let due: JSString = "due"
  static let source: JSString = "source"
  static let parent: JSString = "parent"
  static let createdAt: JSString = "createdAt"
  static let updatedAt: JSString = "updatedAt"
  static let url: JSString = "url"
  static let state: JSString = "state"
  static let error: JSString = "error"
  static let kind: JSString = "kind"
  static let at: JSString = "at"
  static let report: JSString = "report"
  static let body: JSString = "body"
  static let threadId: JSString = "threadId"
  static let projectId: JSString = "projectId"
  static let providerId: JSString = "providerId"
  static let modelId: JSString = "modelId"
  static let options: JSString = "options"
  static let startedAt: JSString = "startedAt"

  static let ok: JSString = "ok"
  static let pending: JSString = "pending"
  static let run: JSString = "run"
  static let completed: JSString = "completed"
  static let reopened: JSString = "reopened"
  static let comment: JSString = "comment"
  static let t3codeScheme: JSString = "t3code://"
}

extension Board {
  /// `parseBoard(text)`: never throws. Bad JSON / non-object / `tasks` not an array -> `.empty`.
  /// Each entry goes through the task parser (invalid ones are dropped, duplicate ids: first wins):
  ///   id `^TB-\d+$`; title trimmed and non-empty; description a string else ""; status valid else "todo";
  ///   priority a valid id else nil (D20: missing, null, unknown or not a string all mean "no priority");
  ///   tags strings only, normalized; links parsed (invalid dropped, deduped by href, kind recomputed,
  ///   error kept only for state "error" and a string); timeline = `Timeline(parsing:legacyRuns:)`
  ///   (so legacy `runs` migrate); due = canonicalDue (invalid -> nil); source = storedSource
  ///   (invalid or too long -> nil); parent = a string else nil (repaired below);
  ///   createdAt valid date else now; updatedAt valid date else createdAt.
  /// Then `resolveParents`: a parent that is not a task of the board becomes nil, and every task on
  /// or leading into a parent loop is detached (the loop can only come from a hand-edited file).
  /// `nextNumber = max(declared, floor)`: `declared` counts only if `Number.isInteger(x) && x >= 1`,
  /// `floor = max(number(id) + 1)` over the kept tasks, both Doubles.
  ///
  /// `now` is the fallback for an invalid date. Like the reference's `parseTask` it is read exactly once for every
  /// entry whose id and title are valid (needed or not) and that one value is the task's createdAt (and
  /// updatedAt when that is invalid too). With the real clock the count is invisible; with the conformance
  /// testhost's frozen clock it keeps every persisted timestamp byte-identical to the oracle's, including a seed
  /// whose own timestamp equals an early tick of the frozen clock.
  public static func decode(_ text: JSString, now: () -> Timestamp, zone: any JSTimeZone) -> Board {
    guard let parsed = try? JSON.parse(text), case .object(let root) = parsed,
      case .array(let rawTasks)? = root[WireKey.tasks]
    else { return .empty }
    // One dictionary does the work of the duplicate check, the id lookup and the final board: an id is hashed once.
    var byID = OrderedDictionary<JSString, BoardTask>()
    // Capped: a hostile file of mostly invalid entries must not reserve a task's worth of storage for each one.
    byID.reserveCapacity(Swift.min(rawTasks.count, 4096))
    var floor = 1.0
    for raw in rawTasks {
      guard let task = BoardTask(parsing: raw, now: now, zone: zone) else { continue }
      if let first = byID.updateValue(task, forKey: task.id.raw) {
        byID[task.id.raw] = first  // a duplicate id: the first one wins, and does not count towards `floor`
        continue
      }
      floor = Swift.max(floor, task.id.number + 1)
    }
    var declared = 1.0
    if case .number(let n)? = root[WireKey.nextNumber], JSNumber.isInteger(n), n >= 1 { declared = n }
    resolveParents(&byID)
    return Board(nextNumber: Swift.max(declared, floor), byID: byID)
  }

  /// `resolveParents(tasks)`, the repair `decode` ends with: a `parent` naming no task of the board
  /// becomes nil, and every task that is on a parent loop or leads into one is detached (nil), because
  /// a loop can only come from a hand-edited file and there is no principled place to cut it.
  /// Tasks without a parent are never touched, so a board with no sub-issues costs one scan.
  static func resolveParents(_ byID: inout OrderedDictionary<JSString, BoardTask>) {
    let count = byID.count
    guard byID.values.contains(where: { $0.parent != nil }) else { return }
    // The board position of every task's parent, from the ORIGINAL parent map (so a chain that leads into a loop
    // is detected from every task on it); -1 for no parent or a parent that is not a task of the board.
    var parentIndex = [Int](repeating: -1, count: count)
    for offset in 0..<count {
      if let parent = byID.values[offset].parent, let index = byID.index(forKey: parent.raw) {
        parentIndex[offset] = index
      }
    }
    // Whether the walk from each task reaches a task without a parent, decided once per task: every walk stops at the
    // first task already decided (or already on its own path: a loop), so the whole repair is one pass over the
    // board even for a hostile file of many short loops.
    let unknown: UInt8 = 0
    let onPath: UInt8 = 1
    let reachesRoot: UInt8 = 2
    let looped: UInt8 = 3
    var state = [UInt8](repeating: unknown, count: count)
    var path: [Int] = []
    for start in 0..<count where state[start] == unknown {
      var current = start
      while current >= 0 && state[current] == unknown {
        state[current] = onPath
        path.append(current)
        current = parentIndex[current]
      }
      let outcome = current < 0 ? reachesRoot : (state[current] == onPath ? looped : state[current])
      for node in path { state[node] = outcome }
      path.removeAll(keepingCapacity: true)
    }
    for offset in 0..<count where byID.values[offset].parent != nil {
      if parentIndex[offset] < 0 || state[offset] == looped { byID.values[offset].parent = nil }
    }
  }

  /// `JSON.stringify({version: 1, nextNumber, tasks}, null, 2) + "\n"`; key order fixed.
  /// Streams the typed board through `JSONTextWriter` (the same layout code `JSON.stringify` runs) instead of
  /// building the `jsonValue` tree first; `CodecTests` pins `encodedForDisk() == stringify(jsonValue) + "\n"`.
  /// Every task shape written here must stay in step with `jsonValue`.
  public func encodedForDisk() -> JSString {
    var writer = JSONTextWriter(indent: 2, reservingCapacity: estimatedEncodedLength)
    writer.beginObject()
    writer.key("version")
    writer.number(1)
    writer.key("nextNumber")
    writer.number(nextNumber)
    writer.key("tasks")
    writer.beginArray()
    for task in byID.values { task.encode(into: &writer) }
    writer.endArray()
    writer.endObject()
    writer.appendNewline()
    return JSString(units: writer.units)
  }

  /// A cheap upper-ish guess of the encoded size in code units, so the output buffer is not regrown while it is
  /// filled: 600 for the fixed keys and indentation of a task, plus its long strings and ~160 per timeline item.
  private var estimatedEncodedLength: Int {
    var total = 64
    for task in byID.values {
      total += 600 + task.title.value.length + task.description.length + 160 * task.timeline.count
      total += 200 * task.links.count + 24 * task.tags.count
    }
    return total
  }

  public var jsonValue: JSONValue {
    var object = JSObject()
    object["version"] = .number(1)
    object["nextNumber"] = .number(nextNumber)
    object["tasks"] = .array(tasks.map(\.jsonValue))
    return .object(object)
  }
}

extension BoardTask {
  /// `parseTask(raw)`: nil when the entry is not an object, its id does not match `^TB-\d+$` or its title is blank.
  /// `now` is called exactly once for a valid entry (the reference's `const now = nowIso()`).
  init?(parsing raw: JSONValue, now: () -> Timestamp, zone: any JSTimeZone) {
    guard case .object = raw, let id = raw[WireKey.id]?.stringValue.flatMap({ TaskID(validating: $0) }),
      let title = raw[WireKey.title]?.stringValue.flatMap({ Title(trimming: $0) })
    else { return nil }
    func validDate(_ value: JSONValue?) -> Timestamp? {
      value?.stringValue.flatMap { Timestamp(validating: $0, in: zone) }
    }
    let fallback = now()
    let createdAt = validDate(raw[WireKey.createdAt]) ?? fallback
    var links: [Link] = []
    for rawLink in raw[WireKey.links]?.arrayValue ?? [] {
      if let link = Link(parsing: rawLink), !links.contains(where: { $0.url == link.url }) { links.append(link) }
    }
    self.init(
      id: id, title: title, description: raw[WireKey.description]?.stringValue ?? "",
      status: raw[WireKey.status]?.stringValue.flatMap { Status(id: $0) } ?? .todo,
      priority: raw[WireKey.priority]?.stringValue.flatMap { Priority(id: $0) },
      tags: TagList(normalizing: (raw[WireKey.tags]?.arrayValue ?? []).compactMap(\.stringValue)),
      links: LinkList(links),
      timeline: Timeline(parsing: raw[WireKey.timeline], legacyRuns: raw[WireKey.runs], in: zone),
      due: raw[WireKey.due]?.stringValue.flatMap { DueDate(canonicalizing: $0) },
      source: TaskSource(stored: raw[WireKey.source]),
      parent: raw[WireKey.parent]?.stringValue.flatMap { TaskID(validating: $0) }, createdAt: createdAt,
      updatedAt: validDate(raw[WireKey.updatedAt]) ?? createdAt)
  }

  /// `jsonValue`, streamed: the same members in the same order.
  func encode(into writer: inout JSONTextWriter) {
    writer.beginObject()
    writer.key("id")
    writer.string(id.raw)
    writer.key("title")
    writer.string(title.value)
    writer.key("description")
    writer.string(description)
    writer.key("status")
    writer.string(status.id)
    if let priority {
      writer.key("priority")
      writer.string(priority.id)
    }
    writer.key("tags")
    writer.beginArray()
    for tag in tags { writer.string(tag) }
    writer.endArray()
    writer.key("links")
    writer.beginArray()
    for link in links { link.encode(into: &writer) }
    writer.endArray()
    writer.key("timeline")
    writer.beginArray()
    for item in timeline { item.encode(into: &writer) }
    writer.endArray()
    writer.key("due")
    if let due { writer.string(due.raw) } else { writer.null() }
    writer.key("source")
    if let source { writer.string(source.value) } else { writer.null() }
    writer.key("parent")
    if let parent { writer.string(parent.raw) } else { writer.null() }
    writer.key("createdAt")
    writer.string(createdAt.raw)
    writer.key("updatedAt")
    writer.string(updatedAt.raw)
    writer.endObject()
  }

  /// The full task. Key order:
  /// `id, title, description, status[, priority], tags, links, timeline, due, source, parent, createdAt, updatedAt`
  /// (`due`, `source`, `parent` are `null` when absent; `priority` is absent, not `null`, when there is none: D20).
  /// Link key order `url, title, kind, state[, error]`.
  public var jsonValue: JSONValue {
    var object = JSObject()
    object["id"] = .string(id.raw)
    object["title"] = .string(title.value)
    object["description"] = .string(description)
    object["status"] = .string(status.id)
    if let priority { object["priority"] = .string(priority.id) }
    object["tags"] = .array(tags.map { .string($0) })
    object["links"] = .array(links.map(\.jsonValue))
    object["timeline"] = .array(timeline.map(\.jsonValue))
    object["due"] = due.map { .string($0.raw) } ?? .null
    object["source"] = source.map { .string($0.value) } ?? .null
    object["parent"] = parent.map { .string($0.raw) } ?? .null
    object["createdAt"] = .string(createdAt.raw)
    object["updatedAt"] = .string(updatedAt.raw)
    return .object(object)
  }
}

extension Link {
  /// `parseLink(raw)`: an object with a usable `url`; `kind` is recomputed, `state` falls back to pending, `error`
  /// is kept only for state "error" and a string.
  init?(parsing raw: JSONValue) {
    guard case .object = raw, let url = raw[WireKey.url]?.stringValue.flatMap({ HTTPURL(normalizing: $0) }) else {
      return nil
    }
    let title = raw[WireKey.title]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
    let state: LinkState
    switch raw[WireKey.state]?.stringValue {
    case "ok": state = .ok
    case "error": state = .error(code: raw[WireKey.error]?.stringValue)
    default: state = .pending
    }
    self.init(url: url, title: title, state: state)
  }

  /// `jsonValue`, streamed.
  func encode(into writer: inout JSONTextWriter) {
    writer.beginObject()
    writer.key("url")
    writer.string(url.href)
    writer.key("title")
    if let title { writer.string(title) } else { writer.null() }
    writer.key("kind")
    writer.string(kind.id)
    writer.key("state")
    switch state {
    case .pending: writer.string(WireKey.pending)
    case .ok: writer.string(WireKey.ok)
    case .error(let code):
      writer.string(WireKey.error)
      if let code {
        writer.key("error")
        writer.string(code)
      }
    }
    writer.endObject()
  }

  /// `url, title, kind, state[, error]`
  var jsonValue: JSONValue {
    var object = JSObject()
    object["url"] = .string(url.href)
    object["title"] = title.map { .string($0) } ?? .null
    object["kind"] = .string(kind.id)
    switch state {
    case .pending: object["state"] = "pending"
    case .ok: object["state"] = "ok"
    case .error(let code):
      object["state"] = "error"
      if let code { object["error"] = .string(code) }
    }
    return .object(object)
  }
}

extension TimelineItem {
  /// `jsonValue`, streamed.
  func encode(into writer: inout JSONTextWriter) {
    writer.beginObject()
    switch self {
    case .run(let run):
      writer.key("kind")
      writer.string(WireKey.run)
      writer.key("at")
      writer.string(run.at.raw)
      writer.key("threadId")
      writer.string(run.threadId.value)
      writer.key("projectId")
      writer.string(run.projectId.value)
      writer.key("providerId")
      writer.string(run.providerId.value)
      writer.key("modelId")
      writer.string(run.modelId.value)
      writer.key("options")
      writer.write(.object(run.options.object))
      writer.key("url")
      writer.string(run.url)
    case .completed(let at, let report):
      writer.key("kind")
      writer.string(WireKey.completed)
      writer.key("at")
      writer.string(at.raw)
      writer.key("report")
      writer.string(report)
    case .reopened(let at):
      writer.key("kind")
      writer.string(WireKey.reopened)
      writer.key("at")
      writer.string(at.raw)
    case .comment(let at, let body):
      writer.key("kind")
      writer.string(WireKey.comment)
      writer.key("at")
      writer.string(at.raw)
      writer.key("body")
      writer.string(body)
    }
    writer.endObject()
  }

  /// Key order per kind:
  /// run `kind, at, threadId, projectId, providerId, modelId, options, url`;
  /// completed `kind, at, report`; reopened `kind, at`; comment `kind, at, body`.
  public var jsonValue: JSONValue {
    var object = JSObject()
    switch self {
    case .run(let run):
      object["kind"] = "run"
      object["at"] = .string(run.at.raw)
      object["threadId"] = .string(run.threadId.value)
      object["projectId"] = .string(run.projectId.value)
      object["providerId"] = .string(run.providerId.value)
      object["modelId"] = .string(run.modelId.value)
      object["options"] = .object(run.options.object)
      object["url"] = .string(run.url)
    case .completed(let at, let report):
      object["kind"] = "completed"
      object["at"] = .string(at.raw)
      object["report"] = .string(report)
    case .reopened(let at):
      object["kind"] = "reopened"
      object["at"] = .string(at.raw)
    case .comment(let at, let body):
      object["kind"] = "comment"
      object["at"] = .string(at.raw)
      object["body"] = .string(body)
    }
    return .object(object)
  }
}
