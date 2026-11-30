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

extension Board {
  /// `parseBoard(text)`: never throws. Bad JSON / non-object / `tasks` not an array -> `.empty`.
  /// Each entry goes through the task parser (invalid ones are dropped, duplicate ids: first wins):
  ///   id `^TB-\d+$`; title trimmed and non-empty; description a string else ""; status valid else "todo";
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
      case .array(let rawTasks)? = root["tasks"]
    else { return .empty }
    var tasks: [BoardTask] = []
    var seen = Set<JSString>()
    for raw in rawTasks {
      guard let task = BoardTask(parsing: raw, now: now, zone: zone), seen.insert(task.id.raw).inserted else {
        continue
      }
      tasks.append(task)
    }
    let floor = tasks.reduce(1.0) { Swift.max($0, $1.id.number + 1) }
    var declared = 1.0
    if case .number(let n)? = root["nextNumber"], JSNumber.isInteger(n), n >= 1 { declared = n }
    return Board(nextNumber: Swift.max(declared, floor), tasks: resolveParents(tasks))
  }

  /// `resolveParents(tasks)`, the repair `decode` ends with: a `parent` naming no task of `tasks`
  /// becomes nil, and every task that is on a parent loop or leads into one is detached (nil), because
  /// a loop can only come from a hand-edited file and there is no principled place to cut it.
  static func resolveParents(_ tasks: [BoardTask]) -> [BoardTask] {
    // The effective parent of every task, from the ORIGINAL parent map (so a chain that leads into a loop is
    // detected from every task on it).
    var parentOf: [JSString: JSString] = [:]
    var ids = Set<JSString>()
    for task in tasks { ids.insert(task.id.raw) }
    for task in tasks { if let parent = task.parent, ids.contains(parent.raw) { parentOf[task.id.raw] = parent.raw } }
    // `endsAtRoot`: walking from the task must reach a task without a parent before revisiting one.
    func endsAtRoot(_ id: JSString) -> Bool {
      var seen = Set<JSString>()
      var current: JSString? = id
      while let at = current {
        if !seen.insert(at).inserted { return false }
        current = parentOf[at]
      }
      return true
    }
    return tasks.map { task in
      var copy = task
      let effective = parentOf[task.id.raw]
      copy.parent = endsAtRoot(task.id.raw) ? effective.flatMap { TaskID(validating: $0) } : nil
      return copy
    }
  }

  /// `JSON.stringify({version: 1, nextNumber, tasks}, null, 2) + "\n"`; key order fixed.
  public func encodedForDisk() -> JSString { JSON.stringify(jsonValue, indent: 2) + "\n" }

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
    guard case .object = raw, let id = raw["id"]?.stringValue.flatMap({ TaskID(validating: $0) }),
      let title = raw["title"]?.stringValue.flatMap({ Title(trimming: $0) })
    else { return nil }
    func validDate(_ value: JSONValue?) -> Timestamp? {
      value?.stringValue.flatMap { Timestamp(validating: $0, in: zone) }
    }
    let fallback = now()
    let createdAt = validDate(raw["createdAt"]) ?? fallback
    var links: [Link] = []
    for rawLink in raw["links"]?.arrayValue ?? [] {
      if let link = Link(parsing: rawLink), !links.contains(where: { $0.url == link.url }) { links.append(link) }
    }
    self.init(
      id: id, title: title, description: raw["description"]?.stringValue ?? "",
      status: raw["status"]?.stringValue.flatMap { Status(id: $0) } ?? .todo,
      tags: TagList(normalizing: (raw["tags"]?.arrayValue ?? []).compactMap(\.stringValue)),
      links: LinkList(links), timeline: Timeline(parsing: raw["timeline"], legacyRuns: raw["runs"], in: zone),
      due: raw["due"]?.stringValue.flatMap { DueDate(canonicalizing: $0) },
      source: TaskSource(stored: raw["source"]),
      parent: raw["parent"]?.stringValue.flatMap { TaskID(validating: $0) }, createdAt: createdAt,
      updatedAt: validDate(raw["updatedAt"]) ?? createdAt)
  }

  /// The full task. Key order:
  /// `id, title, description, status, tags, links, timeline, due, source, parent, createdAt, updatedAt`
  /// (`due`, `source`, `parent` are `null` when absent). Link key order `url, title, kind, state[, error]`.
  public var jsonValue: JSONValue {
    var object = JSObject()
    object["id"] = .string(id.raw)
    object["title"] = .string(title.value)
    object["description"] = .string(description)
    object["status"] = .string(status.id)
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
    guard case .object = raw, let url = raw["url"]?.stringValue.flatMap({ HTTPURL(normalizing: $0) }) else {
      return nil
    }
    let title = raw["title"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
    let state: LinkState
    switch raw["state"]?.stringValue {
    case "ok": state = .ok
    case "error": state = .error(code: raw["error"]?.stringValue)
    default: state = .pending
    }
    self.init(url: url, title: title, state: state)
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
