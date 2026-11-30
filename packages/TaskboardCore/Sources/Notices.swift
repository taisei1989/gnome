// notifications.json (agent-initiated notices shown by the app) and config.json (the MCP switch).
//
// MARK: Usage
//
//   // MCP notify: validate, then the store appends under notifications.lock
//   let text = try NoticeList.validate(message)
//   // App: one combined body for everything undelivered, then mark delivered
//   let body = NoticeList.body(list.undelivered)
//   // MCP call gate: `raw?.mcp?.enabled !== false`
//   if !config.mcpEnabled { return .toolError(TaskboardError.mcpDisabled.message) }

public import JSCompat

/// One entry of notifications.json. The ORIGINAL object is kept so foreign fields survive verbatim
/// (createdAt/deliveredAt are not validated on parse).
public struct Notice: Hashable, Sendable {
  public let id: JSString
  public let message: JSString
  let raw: JSObject

  /// `n && typeof n.id === 'string' && typeof n.message === 'string'`
  init?(parsing value: JSONValue) {
    guard case .object(let raw) = value, let id = raw["id"]?.stringValue, let message = raw["message"]?.stringValue
    else { return nil }
    self.raw = raw
    self.id = id
    self.message = message
  }

  init(id: JSString, message: JSString, raw: JSObject) {
    self.id = id
    self.message = message
    self.raw = raw
  }

  /// `!n.deliveredAt` is false <=> delivered (JS truthiness: "x", 5, true count as delivered).
  public var isDelivered: Bool { raw["deliveredAt"]?.jsTruthy ?? false }
}

public struct NoticeList: Hashable, Sendable {
  public private(set) var entries: [Notice]

  /// `parseNotifications`: JSON failure / non-array -> []; keep objects with string id + message.
  public static func decode(_ text: JSString) -> NoticeList {
    guard let parsed = try? JSON.parse(text), case .array(let items)? = parsed["notifications"] else {
      return NoticeList(entries: [])
    }
    return NoticeList(entries: items.compactMap { Notice(parsing: $0) })
  }

  /// `{"notifications": [...]}` pretty (2) + "\n"; top-level extra keys dropped.
  public func encodedForDisk() -> JSString {
    var root = JSObject()
    root["notifications"] = .array(entries.map { .object($0.raw) })
    return JSON.stringify(.object(root), indent: 2) + "\n"
  }

  public init(entries: [Notice]) { self.entries = entries }

  /// The empty list.
  public static let empty = NoticeList(entries: [])

  /// `appendNotification`: append `{id, message, createdAt: now, deliveredAt: null}` then keep the
  /// LAST 50 (delivered or not). `message` must already be validated.
  public func appending(message: JSString, id: JSString, now: Timestamp) -> (list: NoticeList, entry: Notice) {
    var raw = JSObject()
    raw["id"] = .string(id)
    raw["message"] = .string(message)
    raw["createdAt"] = .string(now.raw)
    raw["deliveredAt"] = .null
    let entry = Notice(id: id, message: message, raw: raw)
    return (NoticeList(entries: Array((entries + [entry]).suffix(NoticeList.keep))), entry)
  }

  /// `markDelivered`: sets `deliveredAt` on listed, still undelivered entries.
  public func markingDelivered(_ ids: Set<JSString>, now: Timestamp) -> NoticeList {
    NoticeList(
      entries: entries.map { notice in
        guard ids.contains(notice.id), !notice.isDelivered else { return notice }
        var raw = notice.raw
        raw["deliveredAt"] = .string(now.raw)
        return Notice(id: notice.id, message: notice.message, raw: raw)
      })
  }

  public var undelivered: [Notice] { entries.filter { !$0.isDelivered } }

  public static let max = 300
  public static let keep = 50

  /// `validateNotice`: trim, non-empty, <= 300 UTF-16 units. Returns the trimmed text.
  public static func validate(_ message: JSString) throws(TaskboardError) -> JSString {
    let text = message.trim()
    if text.isEmpty { throw .noticeEmpty }
    if text.length > max { throw .noticeTooLong }
    return text
  }

  /// `noticeBody(entries)`: join "\n"; > 300 units -> slice(0, 299) + "…" (may split a pair).
  public static func body(_ entries: [Notice]) -> JSString {
    let text = entries.map(\.message).joined(separator: "\n")
    return text.length > max ? text.slice(0, max - 1) + "…" : text
  }
}

public struct BoardConfig: Hashable, Sendable {
  public var mcpEnabled: Bool

  public init(mcpEnabled: Bool) { self.mcpEnabled = mcpEnabled }

  /// `raw?.mcp?.enabled !== false`: ONLY literal JSON false disables; nil text (ENOENT) -> enabled.
  public static func decode(_ text: JSString?) -> BoardConfig {
    guard let text, let parsed = try? JSON.parse(text) else { return BoardConfig(mcpEnabled: true) }
    return BoardConfig(mcpEnabled: parsed["mcp"]?["enabled"]?.boolValue != false)
  }

  /// Compact: `{"mcp":{"enabled":false}}\n`
  public func encodedForDisk() -> JSString {
    var mcp = JSObject()
    mcp["enabled"] = .bool(mcpEnabled)
    var root = JSObject()
    root["mcp"] = .object(mcp)
    return JSON.stringify(.object(root)) + "\n"
  }
}
