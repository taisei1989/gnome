// The six v0.2.0 tools plus Gnome's own `set_context`: spec (what tools/list says) and handler (what tools/call
// does) side by side, keyed by one enum. Adding a tool = adding a case; the compiler then demands its spec and
// handler, and the golden replay demands its bytes. Tool order = `allCases` order. Verbatim strings
// live in ToolSpecs.swift (ToolText), not here.
//
// The handlers may build ONLY the agent-facing commands (`addTask`, `updateTask`, `completeTask`).
// repo-checks rule `mcp-commands` fails the build if this module references any other BoardCommand case.
// The user context is not a board command: `set_context` goes through `store.applyContext`.
//
// MARK: Usage
//
//   // tools/list
//   ["tools": .array(ToolName.allCases.map(\.listing))]
//   // tools/call
//   let output = try await tool.run(Args(object: object), store: store, env: environment, client: clientName)

internal import JSCompat
internal import TaskboardCore
internal import TaskboardStore

enum ToolName: String, CaseIterable {
  case listTasks = "list_tasks"
  case getTask = "get_task"
  case addTask = "add_task"
  case updateTask = "update_task"
  case completeTask = "complete_task"
  case notify
  case setContext = "set_context"
}

enum ToolOutput: Sendable {
  /// `{"content":[{"type":"text","text": JSON.stringify(v,null,2)}],"structuredContent": v}`
  case value(JSONValue)
  /// `{"content":[{"type":"text","text": s}]}` (notify only)
  case text(JSString)
}

extension ToolName {
  /// `{"name","description","inputSchema","annotations"?}`: key order matters; only list/get carry
  /// `annotations: {"readOnlyHint": true}`. Schemas are ADVISORY: nothing validates against them.
  var listing: JSONValue {
    var entries: [(JSString, JSONValue)] = [
      ("name", .string(JSString(rawValue))), ("description", .string(description)), ("inputSchema", inputSchema),
    ]
    if isReadOnly { entries.append(("annotations", ["readOnlyHint": true])) }
    var object = JSObject()
    for (key, value) in entries { object[key] = value }
    return .object(object)
  }

  var isReadOnly: Bool {
    switch self {
    case .listTasks, .getTask: true
    case .addTask, .updateTask, .completeTask, .notify, .setContext: false
    }
  }

  var description: JSString {
    switch self {
    case .listTasks: ToolText.listTasks
    case .getTask: ToolText.getTask
    case .addTask: ToolText.addTask
    case .updateTask: ToolText.updateTask
    case .completeTask: ToolText.completeTask
    case .notify: ToolText.notify
    case .setContext: ToolText.setContext
    }
  }

  /// `inputSchema`: `type, properties, [required,] additionalProperties` and, per property,
  /// `type, [enum | items | minLength, maxLength,] description` in the reference's key order.
  var inputSchema: JSONValue {
    switch self {
    case .listTasks:
      return Schema.object(properties: ToolName.listFilters, required: nil)
    case .getTask:
      return Schema.object(properties: [("id", Schema.string(ToolText.taskIdProperty))], required: ["id"])
    case .addTask:
      return Schema.object(
        properties: [
          ("title", Schema.string(nil)),
          ("description", Schema.string(ToolText.checklistHint)),
          ("status", Schema.status),
          ("priority", Schema.priority(ToolText.addPriority)),
          ("tags", Schema.stringArray(ToolText.addTags)),
          ("links", Schema.stringArray(ToolText.addLinks)),
          ("due", Schema.string(ToolText.addDue)),
          ("source", Schema.string(ToolText.addSource)),
        ], required: ["title"])
    case .updateTask:
      return Schema.object(
        properties: [
          ("id", Schema.string(ToolText.taskIdProperty)),
          ("title", Schema.string(nil)),
          ("description", Schema.string(ToolText.checklistHint)),
          ("status", Schema.status),
          ("priority", Schema.nullableString(ToolText.updatePriority)),
          ("due", Schema.nullableString(ToolText.updateDue)),
          ("source", Schema.nullableString(ToolText.updateSource)),
          ("tags", Schema.stringArray(ToolText.updateTags)),
          ("add_tags", Schema.stringArray(ToolText.updateAddTags)),
          ("remove_tags", Schema.stringArray(ToolText.updateRemoveTags)),
          ("add_links", Schema.stringArray(ToolText.updateAddLinks)),
          ("remove_links", Schema.stringArray(ToolText.updateRemoveLinks)),
        ], required: ["id"])
    case .completeTask:
      return Schema.object(
        properties: [
          ("id", Schema.string(ToolText.taskIdProperty)),
          ("report", Schema.string(ToolText.completeReport)),
        ], required: ["id"])
    case .notify:
      return Schema.object(
        properties: [
          (
            "message",
            [
              "type": "string", "minLength": 1, "maxLength": .number(Double(NoticeList.max)),
              "description": .string(ToolText.notifyMessage),
            ]
          )
        ], required: ["message"])
    case .setContext:
      return Schema.object(
        properties: [
          (
            "key",
            [
              "type": "string", "minLength": 1, "maxLength": .number(Double(ContextKey.maxLength)),
              "description": .string(ToolText.contextKey),
            ]
          ),
          (
            "value",
            [
              "type": "string", "maxLength": .number(Double(UserContext.maxValueLength)),
              "description": .string(ToolText.contextValue),
            ]
          ),
        ], required: ["key", "value"])
    }
  }

  /// `list_tasks` takes nothing but filters, so its schema properties ARE its filter arguments: the list that decides
  /// whether a call is "unfiltered" (and so carries the user context) cannot drift from what the tool accepts.
  private static let listFilters: [(JSString, JSONValue)] = [
    ("status", Schema.status),
    ("priority", Schema.priority(ToolText.listPriority, includingNone: true)),
    ("tag", Schema.string(ToolText.listTag)),
    ("query", Schema.string(ToolText.listQuery)),
    ("source", Schema.string(ToolText.listSource)),
    ("source_prefix", Schema.string(ToolText.listSourcePrefix)),
    ("overdue", Schema.boolean(ToolText.listOverdue)),
    ("due_by", Schema.string(ToolText.listDueBy)),
  ]

  /// `client` is the `clientInfo.name` of `initialize`, already bounded (`ClientName`); only `set_context` uses it.
  func run(_ args: Args, store: TaskboardStore, env: MCPEnvironment, client: JSString) async throws(TaskboardError)
    -> ToolOutput
  {
    switch self {
    case .listTasks:
      // Order is observable (fixture 46): status type, status membership, [priority type, priority membership: D20],
      // due_by type, tag, query, source, source_prefix, overdue type, due_by parse, THEN read the board.
      let status = try args.optString("status")
      if let status, Status(id: status) == nil { throw .invalidStatus(status) }
      var priority: PriorityMatch?
      if let raw = try args.optString("priority") { priority = try PriorityMatch.parse(raw) }
      let dueByRaw = try args.optString("due_by")
      let tag = try args.optString("tag")
      let query = try args.optString("query")
      let source = try args.optString("source")
      let sourcePrefix = try args.optString("source_prefix")
      let overdue = try args.optBool("overdue")
      var dueBy: DueDate?
      if let dueByRaw, !dueByRaw.isEmpty { dueBy = try DueDate.parse(dueByRaw) }
      let filter = TaskFilter(
        status: status.flatMap { Status(id: $0) }, priority: priority, tag: tag, query: query, source: source,
        sourcePrefix: sourcePrefix, overdue: overdue, dueBy: dueBy)
      let board = try await store.readBoard()
      let tasks = board.tasks(matching: filter, now: store.localNow())
      // The reference's four statuses always; the other three only when a listed task holds one (D19).
      var counts = JSObject()
      for (status, count) in tasks.statusCounts() { counts[status.id] = .number(Double(count)) }
      var result = JSObject()
      // A context file that cannot be read (not just a corrupt one) must not take the board with it.
      if !ToolName.listFilters.contains(where: { args.object[$0.0] != nil }),
        case .ok(let context)? = try? await store.context(), let updatedAt = context.updatedAt
      {
        result["context"] = ToolName.contextSummary(context, updatedAt: updatedAt)
      }
      result["total"] = .number(Double(tasks.count))
      result["counts"] = .object(counts)
      result["tasks"] = .array(tasks.sortedByUpdatedDescending().map(ToolName.summary))
      return .value(.object(result))
    case .getTask:
      let id = try args.requireString("id")
      guard let task = try await store.readBoard().task(id: id) else { throw .taskNotFound(id) }
      return .value(task.jsonValue)
    case .addTask:
      // All type checks first, in key order; domain checks happen in the store, under the lock.
      let input = NewTask(
        title: try args.requireString("title"), description: try args.optString("description"),
        status: try args.optString("status"), priority: try args.optString("priority"),
        tags: try args.optStrings("tags"), links: try args.optStrings("links"),
        due: try args.optString("due"), source: try args.optString("source"))
      return .value(try await store.apply(.addTask(input)).requireTask().jsonValue)
    case .updateTask:
      let id = try args.requireString("id")
      let patch = TaskPatch(
        title: try args.optString("title"), description: try args.optString("description"),
        status: try args.optString("status"), priority: try args.nullableString("priority"),
        due: try args.nullableString("due"),
        source: try args.nullableString("source"), tags: try args.optStrings("tags"),
        addTags: try args.optStrings("add_tags"), removeTags: try args.optStrings("remove_tags"),
        addLinks: try args.optStrings("add_links"), removeLinks: try args.optStrings("remove_links"))
      return .value(try await store.apply(.updateTask(id, patch)).requireTask().jsonValue)
    case .completeTask:
      let id = try args.requireString("id")
      let report = try args.optString("report")
      return .value(try await store.apply(.completeTask(id, report: report)).requireTask().jsonValue)
    case .notify:
      // "message is required" / "message must be a string", then the notice rules
      let message = try NoticeList.validate(try args.requireString("message"))
      switch try await store.postNotice(message, waitUpTo: env.notifyWait) {
      case .delivered: return .text("通知しました")
      case .queued: return .text("Gnome アプリが開いていないため、次に開いたときに表示します")
      }
    case .setContext:
      let rawKey = try args.requireString("key")
      let value = try args.requireString("value")
      let key = try ContextKey(parsing: rawKey)
      let context = try await store.applyContext(.set(key: key.value, value: value, by: .agent(name: client)))
      var result = JSObject()
      if let entry = context[key] {
        result["entry"] = ToolName.contextEntry(entry)
      } else {
        result["removed"] = .string(key.value)
      }
      result["count"] = .number(Double(context.entries.count))
      return .value(.object(result))
    }
  }
}

extension ToolName {
  /// The `list_tasks` context: `{updatedAt, entries: [{key, value, updatedAt, by}, ...]}`. An array, not an object keyed
  /// by `key`: a JS object enumerates integer-like keys first (`JSObject`), which would reorder the owner's list.
  static func contextSummary(_ context: UserContext, updatedAt: JSString) -> JSONValue {
    var object = JSObject()
    object["updatedAt"] = .string(updatedAt)
    object["entries"] = .array(context.entries.map(contextEntry))
    return .object(object)
  }

  /// The `set_context` entry: `{key, value, updatedAt, by}` with `by` as the file spells it (`you`, `agent:<name>`).
  static func contextEntry(_ entry: ContextEntry) -> JSONValue {
    var object = JSObject()
    object["key"] = .string(entry.key.value)
    object["value"] = .string(entry.value)
    object["updatedAt"] = .string(entry.updatedAt)
    object["by"] = .string(entry.by.persisted)
    return .object(object)
  }
}

extension ToolName {
  /// The `list_tasks` summary: `id, title, status[, priority], tags, links [{url, title}], due, source, description,
  /// updatedAt` (no link kind/state/error, no timeline, no parent, no createdAt; `priority` only when set: D20).
  static func summary(_ task: BoardTask) -> JSONValue {
    var object = JSObject()
    object["id"] = .string(task.id.raw)
    object["title"] = .string(task.title.value)
    object["status"] = .string(task.status.id)
    if let priority = task.priority { object["priority"] = .string(priority.id) }
    object["tags"] = .array(task.tags.map { .string($0) })
    object["links"] = .array(
      task.links.map { link in
        var entry = JSObject()
        entry["url"] = .string(link.url.href)
        entry["title"] = link.title.map { .string($0) } ?? .null
        return .object(entry)
      })
    object["due"] = task.due.map { .string($0.raw) } ?? .null
    object["source"] = task.source.map { .string($0.value) } ?? .null
    object["description"] = .string(task.description)
    object["updatedAt"] = .string(task.updatedAt.raw)
    return .object(object)
  }
}

/// Schema builders; they only arrange the verbatim strings of `ToolText`.
private enum Schema {
  static func object(properties: [(JSString, JSONValue)], required: [JSString]?) -> JSONValue {
    var props = JSObject()
    for (key, value) in properties { props[key] = value }
    var object = JSObject()
    object["type"] = "object"
    object["properties"] = .object(props)
    if let required { object["required"] = .array(required.map { .string($0) }) }
    object["additionalProperties"] = false
    return .object(object)
  }

  static func string(_ description: JSString?) -> JSONValue {
    guard let description else { return ["type": "string"] }
    return ["type": "string", "description": .string(description)]
  }

  static func nullableString(_ description: JSString) -> JSONValue {
    ["type": ["string", "null"], "description": .string(description)]
  }

  static func boolean(_ description: JSString) -> JSONValue {
    ["type": "boolean", "description": .string(description)]
  }

  static func stringArray(_ description: JSString) -> JSONValue {
    ["type": "array", "items": ["type": "string"], "description": .string(description)]
  }

  /// `priority` of `add_task` (the four ids) and `list_tasks` (the four ids and `none`), derived from
  /// `Priority.allCases` (D20). `update_task` takes a nullable string instead (null, "" and "none" clear it).
  static func priority(_ description: JSString, includingNone: Bool = false) -> JSONValue {
    let ids = Priority.allCases.map(\.id) + (includingNone ? [Priority.noneID] : [])
    return ["type": "string", "enum": .array(ids.map { .string($0) }), "description": .string(description)]
  }

  /// Derived from Status.allCases, never a hand-written list.
  static var status: JSONValue {
    [
      "type": "string", "enum": .array(Status.allCases.map { .string($0.id) }),
      "description": .string(ToolText.statusProperty),
    ]
  }
}

/// `params.arguments` after the -32602 checks. Unknown keys are ignored (additionalProperties is advisory).
struct Args {
  let object: JSObject

  func optString(_ key: JSString) throws(TaskboardError) -> JSString? {
    guard let v = object[key] else { return nil }
    guard case .string(let s) = v else { throw .argumentNotString(key) }  // null counts as the wrong type
    return s
  }

  func requireString(_ key: JSString) throws(TaskboardError) -> JSString {
    guard let v = object[key] else { throw .argumentRequired(key) }
    guard case .string(let s) = v else { throw .argumentNotString(key) }
    return s
  }

  /// `optNullableString`: absent = keep, null = clear, string = set (update_task due, source).
  func nullableString(_ key: JSString) throws(TaskboardError) -> FieldPatch<JSString> {
    guard let v = object[key] else { return .keep }
    switch v {
    case .null: return .clear
    case .string(let s): return .set(s)
    default: throw .argumentNotStringOrNull(key)
    }
  }

  func optBool(_ key: JSString) throws(TaskboardError) -> Bool? {
    guard let v = object[key] else { return nil }
    guard case .bool(let b) = v else { throw .argumentNotBoolean(key) }
    return b
  }

  func optStrings(_ key: JSString) throws(TaskboardError) -> [JSString]? {
    guard let v = object[key] else { return nil }
    guard case .array(let items) = v else { throw .argumentNotStringArray(key) }
    var out: [JSString] = []
    for item in items {
      guard case .string(let s) = item else { throw .argumentNotStringArray(key) }
      out.append(s)
    }
    return out
  }
}

/// `callTool` after the argument checks: the per-call config gate (`mcpDisabled` beats the tool's own
/// validation), then `run`; any `TaskboardError` becomes `{"content":[{"type":"text","text": message}],"isError":true}`.
/// Returns the JSON-RPC `result` object.
func execute(
  _ tool: ToolName, _ arguments: JSObject, store: TaskboardStore, env: MCPEnvironment, client: JSString
) async -> JSONValue {
  do {
    guard try await store.config().mcpEnabled else { return errorResult(TaskboardError.mcpDisabled.message) }
    switch try await tool.run(Args(object: arguments), store: store, env: env, client: client) {
    case .value(let value):
      var result = JSObject()
      result["content"] = .array([textBlock(JSON.stringify(value, indent: 2))])
      result["structuredContent"] = value
      return .object(result)
    case .text(let text):
      var result = JSObject()
      result["content"] = .array([textBlock(text)])
      return .object(result)
    }
  } catch {
    return errorResult(error.message)
  }
}

private func textBlock(_ text: JSString) -> JSONValue {
  var block = JSObject()
  block["type"] = "text"
  block["text"] = .string(text)
  return .object(block)
}

/// `textResult(message, true)`
private func errorResult(_ message: JSString) -> JSONValue {
  var result = JSObject()
  result["content"] = .array([textBlock(message)])
  result["isError"] = true
  return .object(result)
}
