// context.json: facts about the owner (role, current focus, status, preferences) that agents read with the task list
// and may update. Unlike config.json it has two writers (the app and `gnome-mcp`), so the store changes it only under
// a lock, through `ContextChange`, the way the board changes only through `BoardCommand`.
//
// MARK: Usage
//
//   // Store: fresh read under the lock, pure apply, atomic write. A corrupt file is never overwritten.
//   let next = try ContextFile.decode(text).applying(.set(key: "status", value: "shipping", by: .you), now: now)
//   let bytes = next.encodedForDisk()
//   // App import: upsert every pair, keep the keys the paste does not mention
//   .merge(pairs, by: .you)
//   // MCP set_context: an empty value removes the key; the same value again changes nothing, not even the author
//   .set(key: key, value: value, by: .agent(name: clientName))
//   // Reading: the list in insertion order, and when anything last changed
//   context.entries.map(\.key.value); context.updatedAt

public import JSCompat
internal import OrderedCollections

private enum ContextWire {
  static let version: JSString = "version"
  static let entries: JSString = "entries"
  static let key: JSString = "key"
  static let value: JSString = "value"
  static let updatedAt: JSString = "updatedAt"
  static let by: JSString = "by"
  static let you: JSString = "you"
  static let agent: JSString = "agent"
  static let agentPrefix: JSString = "agent:"
}

/// A context key: trimmed, 1...`maxLength` UTF-16 units, no line terminator. The only way to get one is the parser.
public struct ContextKey: Hashable, Sendable {
  public static let maxLength = 40

  public let value: JSString

  public init(parsing raw: JSString) throws(TaskboardError) {
    let key = raw.trim()
    guard !key.isEmpty, key.length <= ContextKey.maxLength, !key.units.contains(where: ContextKey.isLineTerminator)
    else { throw .contextKeyInvalid }
    value = key
  }

  /// ECMA-262 LineTerminator: LF, CR, U+2028, U+2029.
  private static func isLineTerminator(_ unit: UInt16) -> Bool {
    unit == 0x0A || unit == 0x0D || unit == 0x2028 || unit == 0x2029
  }
}

/// Who wrote an entry. Persisted as `"you"`, `"agent:<name>"` or, for an agent that gave no name, `"agent"`.
public enum ContextAuthor: Hashable, Sendable {
  case you
  case agent(name: JSString)

  public var persisted: JSString {
    switch self {
    case .you: ContextWire.you
    case .agent(let name): name.isEmpty ? ContextWire.agent : ContextWire.agentPrefix + name
    }
  }

  /// Total on purpose: a hand-edited or future spelling must not make the file unreadable, so anything that is not
  /// `"you"` is an agent, named after the whole text when it has no `agent:` prefix.
  public init(persisted text: JSString) {
    if text == ContextWire.you {
      self = .you
    } else if text == ContextWire.agent {
      self = .agent(name: "")
    } else if text.startsWith(ContextWire.agentPrefix) {
      self = .agent(name: text.slice(ContextWire.agentPrefix.length))
    } else {
      self = .agent(name: text)
    }
  }
}

public struct ContextEntry: Hashable, Sendable {
  public let key: ContextKey
  public let value: JSString
  /// `toISOString()` of the injected clock at the write that last changed this entry.
  public let updatedAt: JSString
  public let by: ContextAuthor
}

/// The closed set of ways the context changes. Raw inputs: keys and values are validated inside `applying`.
public enum ContextChange: Sendable {
  /// Insert or replace one entry. A value that is empty after trimming removes the key instead. A value equal to the
  /// current one (after trimming) changes nothing and keeps `updatedAt` and `by`, so an agent that repeats the owner's
  /// text does not take authorship of it.
  case set(key: JSString, value: JSString, by: ContextAuthor)
  /// Remove one entry; a missing key is not an error.
  case remove(key: JSString)
  /// Import: `.set` for each pair in order, so pasting the same text twice changes nothing. Keys the pairs do not
  /// mention are kept.
  case merge([(key: JSString, value: JSString)], by: ContextAuthor)
}

public struct UserContext: Hashable, Sendable {
  public static let maxValueLength = 2000
  public static let maxEntries = 40
  public static let maxTotalValueLength = 8000

  public static let empty = UserContext(byKey: [:])

  /// Insertion order; updating a key keeps its place. The ordered dictionary stays private: callers get an array, so
  /// OrderedCollections is not part of this module's API.
  private var byKey: OrderedDictionary<ContextKey, ContextEntry>

  fileprivate init(byKey: OrderedDictionary<ContextKey, ContextEntry>) { self.byKey = byKey }

  public var entries: [ContextEntry] { Array(byKey.values) }

  public subscript(key: ContextKey) -> ContextEntry? { byKey[key] }

  /// The latest `updatedAt` of any entry, nil when empty. Compared as code units: every value is a fixed-width UTC
  /// `toISOString()` written by this code, for which that order is the chronological one, and it needs no time zone.
  public var updatedAt: JSString? { byKey.values.map(\.updatedAt).max() }

  /// Pure. The limits are checked on the RESULT, so a merge that removes as much as it adds fits when the end state
  /// does. `now` is the injected clock's ISO string.
  public func applying(_ change: ContextChange, now: JSString) throws(TaskboardError) -> UserContext {
    var next = self
    switch change {
    case .set(let key, let value, let author):
      try next.upsert(key: key, value: value, by: author, now: now)
    case .remove(let key):
      next.byKey.removeValue(forKey: try ContextKey(parsing: key))
    case .merge(let pairs, let author):
      for pair in pairs {
        try next.upsert(key: pair.key, value: pair.value, by: author, now: now)
      }
    }
    if let violation = next.limitViolation { throw violation }
    return next
  }

  private mutating func upsert(key rawKey: JSString, value rawValue: JSString, by author: ContextAuthor, now: JSString)
    throws(TaskboardError)
  {
    let key = try ContextKey(parsing: rawKey)
    let value = rawValue.trim()
    if value.isEmpty {
      byKey.removeValue(forKey: key)
      return
    }
    guard value.length <= UserContext.maxValueLength else { throw .contextValueTooLong }
    if byKey[key]?.value == value { return }
    byKey[key] = ContextEntry(key: key, value: value, updatedAt: now, by: author)
  }

  /// The count and total limits; the per-value limit is checked where a value enters.
  fileprivate var limitViolation: TaskboardError? {
    if byKey.count > UserContext.maxEntries { return .contextFull }
    if byKey.values.reduce(0, { $0 + $1.value.length }) > UserContext.maxTotalValueLength { return .contextTooLarge }
    return nil
  }
}

/// What reading context.json gives. The three cases are different facts, and only `.corrupt` must stop a write.
public enum ContextFile: Hashable, Sendable {
  /// No file yet.
  case missing
  /// A valid version 1 file, or an empty one.
  case ok(UserContext)
  /// Present but not a valid version 1 context. Never repaired: the owner decides whether to fix or delete it.
  case corrupt

  /// `nil` is ENOENT. Corrupt means: not JSON, not an object, `version` other than 1, `entries` not an array, an entry
  /// of the wrong shape, an invalid or duplicate key (after trimming), a value that is empty or over the per-value
  /// limit, or more entries / more total text than a write would ever leave. A file the limits would reject is
  /// corrupt, not clamped: otherwise a hand-edited file over the limits could not be shrunk one removal at a time.
  public static func decode(_ text: JSString?) -> ContextFile {
    guard let text else { return .missing }
    if text.trim().isEmpty { return .ok(.empty) }
    guard let root = try? JSON.parse(text), case .object = root,
      case .number(let version)? = root[ContextWire.version], version == 1,
      case .array(let items)? = root[ContextWire.entries]
    else { return .corrupt }
    var byKey = OrderedDictionary<ContextKey, ContextEntry>()
    for item in items {
      guard let entry = ContextEntry(parsing: item), byKey.updateValue(entry, forKey: entry.key) == nil else {
        return .corrupt
      }
    }
    let context = UserContext(byKey: byKey)
    return context.limitViolation == nil ? .ok(context) : .corrupt
  }

  /// The context a change starts from: empty for a missing file, an error for a corrupt one.
  public func applying(_ change: ContextChange, now: JSString) throws(TaskboardError) -> UserContext {
    switch self {
    case .missing: try UserContext.empty.applying(change, now: now)
    case .ok(let context): try context.applying(change, now: now)
    case .corrupt: throw .contextCorrupt
    }
  }
}

extension ContextEntry {
  init?(parsing item: JSONValue) {
    guard case .object = item, let rawKey = item[ContextWire.key]?.stringValue,
      let key = try? ContextKey(parsing: rawKey),
      let value = item[ContextWire.value]?.stringValue,
      !value.trim().isEmpty, value.length <= UserContext.maxValueLength,
      let updatedAt = item[ContextWire.updatedAt]?.stringValue, let by = item[ContextWire.by]?.stringValue
    else { return nil }
    self.init(key: key, value: value, updatedAt: updatedAt, by: ContextAuthor(persisted: by))
  }

  fileprivate var jsonValue: JSONValue {
    var object = JSObject()
    object[ContextWire.key] = .string(key.value)
    object[ContextWire.value] = .string(value)
    object[ContextWire.updatedAt] = .string(updatedAt)
    object[ContextWire.by] = .string(by.persisted)
    return .object(object)
  }
}

extension UserContext {
  /// `{"version": 1, "entries": [{key, value, updatedAt, by}, ...]}` pretty (2) + "\n", in entry order.
  public func encodedForDisk() -> JSString {
    var root = JSObject()
    root[ContextWire.version] = .number(1)
    root[ContextWire.entries] = .array(byKey.values.map(\.jsonValue))
    return JSON.stringify(.object(root), indent: 2) + "\n"
  }
}
