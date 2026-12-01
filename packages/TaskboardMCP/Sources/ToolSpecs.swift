// ToolSpecs: THE one place for every verbatim string of the MCP contract (reference v0.2.0) and for Gnome's own
// additions: the `set_context` tool (D18), the three extra statuses (D19) and the `priority` field (D20).
// The strings D19 and D20 touch are DERIVED from `Status.allCases` / `Priority.allCases` here, and the conformance
// registry rewrites the goldens the same way (`conformance/divergences.json`, `rewrite`), so a reference sentence is
// never copied twice.
// Tool names and order, descriptions (mixed English / Japanese), schema property descriptions,
// `serverInfo`, and `instructions` live here and nowhere else. Conformance goldens
// (01-initialize-and-protocol, tools/list in every transcript) verify them BYTE-FOR-BYTE against
// the oracle, so editing a string here without a refreshed oracle fails `make conformance` and the
// in-process golden replay. Do not "improve" the wording.
//
// MARK: Usage
//
//   // tools/list
//   ["tools": .array(ToolName.allCases.map(\.listing))]
//   // initialize
//   "serverInfo": ServerText.serverInfo, "instructions": .string(ServerText.instructions(boardFile: file))

internal import JSCompat
internal import TaskboardCore

enum ServerText {
  /// The reference's `VERSION`. repo-checks rule `version-sync` compares this literal with the
  /// `const VERSION` of conformance/reference/mcp-server.mjs, so a refreshed oracle forces an update.
  static let wireVersion: JSString = "0.2.0"
  static let serverName: JSString = "taskboard"
  static let supportedProtocols: [JSString] = ["2025-06-18", "2025-03-26", "2024-11-05"]

  static var serverInfo: JSONValue { ["name": .string(serverName), "version": .string(wireVersion)] }

  /// `instructions` of the initialize result. `boardFile` is `$TASKBOARD_FILE` verbatim if
  /// non-empty, else `$HOME/.taskboard/board.json` (MCPEnvironment.boardFileForInstructions).
  static func instructions(boardFile: JSString) -> JSString {
    let statuses = Status.allCases.map(\.id).joined(separator: ", ")
    return "Kanban board stored at " + boardFile + ". Statuses: " + statuses + ". " + instructionsTail
  }

  private static let instructionsTail: JSString =
    "Use update_task to move a task between columns. "
    + "To finish a task, call complete_task with a Markdown report of what was done: it moves the task to done and leaves the report on the task's timeline, which get_task returns. "
    + "Tasks may have a due (local time, YYYY-MM-DD or YYYY-MM-DDTHH:MM) and a source (a provenance key such as gcal:<event_id>, shared by tasks from the same origin): before adding tasks from a known origin, call list_tasks with source or source_prefix so the same task is not registered twice. "
    + "A description may hold Markdown checklist lines (- [ ] item), which the app shows as checkboxes."
}

/// Verbatim descriptions. Composed ones mirror the reference's template literals.
enum ToolText {
  static let dueFormat: JSString = "YYYY-MM-DD (whole day) or YYYY-MM-DDTHH:MM, local time without a timezone"
  static let checklistHint: JSString = #"Markdown. Lines such as "- [ ] item" are shown as checkboxes in the app."#
  /// "Backlog / Todo / In Progress / In Review / Done / Canceled / Duplicate" (D19: the reference's four, then the rest).
  static let statusProperty: JSString = Status.allCases.map(\.label).joined(separator: " / ")
  static let taskIdProperty: JSString = "Task id such as TB-12"

  // list_tasks
  static let listTasks: JSString =
    "List tasks on the kanban board, optionally filtered. Filters combine with AND. Use source or source_prefix to find tasks already registered from an origin. ボードのタスク一覧(status/tag/query/source/期限で絞り込み)。"
  static let listTag: JSString = "Tag name (case-insensitive)"
  static let listQuery: JSString = "Substring match on id, title, description and tags"
  static let listSource: JSString = "Exact match on the task source key, e.g. gcal:<event_id>"
  static let listSourcePrefix: JSString = #"Case-sensitive prefix match on the task source key, e.g. "gcal:""#
  /// The reference says "status is not done"; a Canceled or Duplicate task is closed too and never overdue (D19).
  static let listOverdue: JSString =
    "true: only overdue tasks (due has passed and status is not " + closedStatuses
    + "). false: leave overdue tasks out"
  /// "done, canceled or duplicate": the closed statuses (`Status.isClosed`), in `allCases` order.
  private static var closedStatuses: JSString {
    let ids = Status.allCases.filter(\.isClosed).map(\.id)
    guard let last = ids.last, ids.count > 1 else { return ids.first ?? "" }
    return ids.dropLast().joined(separator: ", ") + " or " + last
  }
  static let listDueBy: JSString =
    "Only tasks due at or before this moment, inclusive: " + dueFormat
    + ". A bare date means the end of that day. Tasks without due never match."

  // priority (D20). The ids are derived from `Priority.allCases`; `none` is `Priority.noneID`.
  static let priorityIDs: JSString = Priority.allCases.map(\.id).joined(separator: " / ")
  static let addPriority: JSString = "Priority: " + priorityIDs + ". Leave it out for no priority."
  static let updatePriority: JSString = "Priority: " + priorityIDs + #". null, "" or "none" clears it."#
  static let listPriority: JSString =
    "Only tasks with this priority: " + priorityIDs + #", or "none" for tasks without one"#

  // get_task
  static let getTask: JSString = "Get one task with all fields including link metadata. タスク1件の詳細。"

  // add_task
  static let addTask: JSString =
    "Add a task to the board (default status: todo). Set source to a stable key of where the task came from (for example gcal:<event_id>), and call list_tasks with source or source_prefix first to avoid registering the same task twice. Set due when the task has a deadline. タスクを追加する。sourceには由来を表す安定したキー(例 gcal:<event_id>)を入れ、二重登録を避けるため追加前にlist_tasksのsource/source_prefixで確認する。"
  static let addTags: JSString = "Tags"
  static let addLinks: JSString = "http(s) URLs. GitHub, Notion and Slack links get titles resolved by the desktop app."
  static let addDue: JSString = "Deadline: " + dueFormat + ". Seconds are dropped."
  static let addSource: JSString =
    "Provenance key, 1-200 characters, e.g. gcal:<event_id>. Not unique: tasks from the same origin share it."

  // update_task
  static let updateTask: JSString =
    "Update a task. Changing status moves it between columns; to finish a task with a completion report, use complete_task instead. Set due or source to null (or an empty string) to clear it; leave them out to keep them. タスクを更新する(主な用途はstatus変更、due/sourceはnullか空文字で解除。完了報告つきで終えるときはcomplete_task)。"
  static let updateDue: JSString = "Deadline: " + dueFormat + #". null or "" clears it."#
  static let updateSource: JSString =
    #"Provenance key, 1-200 characters, e.g. gcal:<event_id>. null or "" clears it."#
  static let updateTags: JSString = "Replace all tags"
  static let updateAddTags: JSString = "Tags to add"
  static let updateRemoveTags: JSString = "Tags to remove"
  static let updateAddLinks: JSString = "http(s) URLs to add"
  static let updateRemoveLinks: JSString = "URLs to remove"

  // complete_task
  static let completeTask: JSString =
    "Mark a task done and record the completion report (Markdown) on its timeline. Calling it again with the same report changes nothing. A task finished without a report (for example moved to Done in the app) gets the report attached. A task already completed with a different report is an error. タスクを完了にし、完了報告をタイムラインに残す。"
  static let completeReport: JSString = "Completion report: what was done and the outcome. " + checklistHint

  // notify
  static let notify: JSString =
    #"Show a short notice to the user in the Gnome app (system notification when the app is in the background). Use it once per batch of work, for example after adding or updating several tasks ("3件追加しました"), not once per task. Reports whether the app showed it. ユーザーへ短い通知を出す(まとめて1回)。"#
  static let notifyMessage: JSString = "Short notice text, 1-300 characters"

  // set_context (Gnome only, not in the reference). The numbers come from the limits the core enforces.
  static let setContext: JSString =
    "Save one lasting fact about the user (role, current focus, projects, status, preferences) to their context. The same key again replaces its value; an empty value deletes the key. Reuse an existing key instead of creating a near-duplicate: call list_tasks first to see them (list_tasks without filters returns the context). Key 1-"
    + JSNumber.toString(Double(ContextKey.maxLength)) + " characters, value at most "
    + JSNumber.toString(Double(UserContext.maxValueLength))
    + " characters. ユーザーのコンテキスト(Key-Value)を1件保存・削除。"
  static let contextKey: JSString =
    "Context key, e.g. role, focus, status. Reuse an existing key. 1-" + JSNumber.toString(Double(ContextKey.maxLength))
    + " characters"
  static let contextValue: JSString =
    "What to remember about the user, at most " + JSNumber.toString(Double(UserContext.maxValueLength))
    + " characters. An empty string deletes the key."
}
