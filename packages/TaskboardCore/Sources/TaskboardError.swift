// Every user/agent-visible error string of the taskboard contract, in ONE place.
// Wire tests assert these bytes; the app shows them verbatim in toasts.
//
// MARK: Usage
//
//   do { try await store.apply(cmd) } catch { toast(error.message.string) }    // app
//   catch let e { return .toolError(e.message) }                                // MCP isError text

public import JSCompat

public enum TaskboardError: Error, Sendable, Hashable {
  // Tool argument shape (checked in key order by TaskboardMCP before the store is touched)
  /// "<key> is required"
  case argumentRequired(JSString)
  /// "<key> must be a string"
  case argumentNotString(JSString)
  /// "<key> must be a string or null" (update_task due, source)
  case argumentNotStringOrNull(JSString)
  /// "<key> must be a boolean" (list_tasks overdue)
  case argumentNotBoolean(JSString)
  /// "<key> must be an array of strings"
  case argumentNotStringArray(JSString)
  // Domain
  case titleEmpty
  case invalidStatus(JSString)
  /// A `priority` that is none of the ids and not `none` (D20).
  case invalidPriority(JSString)
  /// Already sliced to 80 UTF-16 units.
  case invalidLink(JSString)
  /// Already sliced to 80 UTF-16 units.
  case invalidDue(JSString)
  case sourceTooLong
  case taskNotFound(JSString)
  case linkNotFound(task: JSString, url: JSString)
  case invalidRun
  case commentEmpty
  /// add_task on a board whose next id number cannot advance (`Number + 1` stalls at 2^53): the minted id is already
  /// taken. The reference appends a duplicate that the next read drops (divergence D12); the Swift core refuses
  /// instead of overwriting the existing task.
  case taskIdInUse(JSString)
  /// complete_task on a task already completed with a different, non-empty report.
  case alreadyCompleted(JSString)
  /// App only: a description checkbox was clicked, but line `line` (zero-based) of the fresh description is no
  /// longer the checklist item the user saw (an agent edited the description meanwhile).
  case checklistItemChanged(task: JSString, line: Int)
  case noticeNotString, noticeEmpty, noticeTooLong
  // User context (context.json)
  /// A key that is empty, longer than `ContextKey.maxLength` or holds a line break.
  case contextKeyInvalid
  case contextValueTooLong
  /// More than `UserContext.maxEntries` keys after a change.
  case contextFull
  /// More than `UserContext.maxTotalValueLength` characters of values after a change.
  case contextTooLarge
  /// context.json exists but is not a valid context: no write touches it until the owner fixes or deletes it.
  case contextCorrupt
  /// context.json cannot be used: its path is the board file's, or it is not a regular file.
  case contextUnavailable
  // Protocol
  case boardLocked(lockPath: JSString)
  case mcpDisabled
  /// Node-formatted OS error text, e.g. `EISDIR: illegal operation on a directory, read '<path>'`.
  case fileSystem(JSString)

  // The `parseSource` branch "source must be a string" is unreachable through the typed API
  // (the tool layer reports `argumentNotString` first), so it has no case.
  public var message: JSString {
    switch self {
    case .argumentRequired(let k): k + " is required"
    case .argumentNotString(let k): k + " must be a string"
    case .argumentNotStringOrNull(let k): k + " must be a string or null"
    case .argumentNotBoolean(let k): k + " must be a boolean"
    case .argumentNotStringArray(let k): k + " must be an array of strings"
    case .titleEmpty: "title must not be empty"
    case .invalidStatus(let v):
      "Invalid status \"" + v + "\". Use one of: " + Status.allCases.map(\.id).joined(separator: ", ")
    case .invalidPriority(let v):
      "Invalid priority \"" + v + "\". Use one of: "
        + (Priority.allCases.map(\.id) + [Priority.noneID]).joined(separator: ", ")
    case .invalidLink(let raw80): "Invalid link (only http/https URLs): " + raw80
    case .invalidDue(let raw80): "due must be YYYY-MM-DD or YYYY-MM-DDTHH:MM (local time): " + raw80
    case .sourceTooLong: "source must be at most " + JSNumber.toString(Double(TaskSource.maxLength)) + " characters"
    case .taskNotFound(let id): "Task " + id + " not found"
    case .linkNotFound(let id, let url): "Link not found on " + id + ": " + url
    case .invalidRun: "Invalid run"
    case .commentEmpty: "comment must not be empty"
    case .taskIdInUse(let id): "Task id " + id + " is already in use: the next id number of this board cannot advance"
    case .alreadyCompleted(let id): id + " is already done with a different completion report"
    case .checklistItemChanged(let id, let line):
      "The checklist of " + id + " changed (line " + JSNumber.toString(Double(line + 1))
        + "): the description was edited elsewhere"
    case .noticeNotString: "message must be a string"
    case .noticeEmpty: "message must not be empty"
    case .noticeTooLong: "message must be at most " + JSNumber.toString(Double(NoticeList.max)) + " characters"
    case .contextKeyInvalid:
      "Context key must be 1-" + JSNumber.toString(Double(ContextKey.maxLength)) + " characters with no line breaks"
    case .contextValueTooLong:
      "Context value must be at most " + JSNumber.toString(Double(UserContext.maxValueLength)) + " characters"
    case .contextFull: "Context is full: at most " + JSNumber.toString(Double(UserContext.maxEntries)) + " keys"
    case .contextTooLarge:
      "Context is too large: values total at most " + JSNumber.toString(Double(UserContext.maxTotalValueLength))
        + " characters"
    case .contextCorrupt: "context.json is not valid; fix or delete it"
    case .contextUnavailable: "context.json is unavailable here: it is the board file or not a regular file"
    case .boardLocked(let p): "Board is locked by another process (" + p + ")"
    case .mcpDisabled: "Gnome の設定で MCP がオフになっています"
    case .fileSystem(let text): text
    }
  }
}
