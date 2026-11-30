// install-state.json: what is installed, and what each agent had registered before `register` touched it.
//
//   {
//     "current": "<sha12>", "previous": "<sha12>" | null, "version": "1.0.0",
//     "versions": { "<sha12>": "1.0.0" },          // the product version each installed copy declared
//     "history": ["<sha12>", ...],                  // install order, oldest first (drives the keep-5 pruning)
//     "registrations": {                            // agent key -> the entry that was there before, or null
//       "codex": { "command": "<home>/.local/bin/node", "args": ["<home>/.taskboard/mcp-server.mjs"], "env": {} },
//       "claude:<dir>": { "type": "stdio", "command": ..., "args": [...], "env": {} },
//       "claude": null                              // there was none: `unregister --restore` removes ours
//     },
//     "tomlRecords": {                              // Codex only: what `register` replaced, byte for byte
//       "codex": { "pieces": [{ "anchor": 1, "text": "[mcp_servers.taskboard]\n..." }], "separator": "", "createdFile": false }
//     },
//     "pin": { "fromVersion": "1.1.0", "fromSha": "<sha12>" } | null   // set by `rollback`: the app's launch-time install
//   }                                                                    // leaves the installed build alone while it is set
//
// Written atomically with mode 0600. A key that is present is "recorded": `register` never overwrites it, so
// `unregister --restore` always goes back to the ORIGINAL entry, however many times `register` ran.

internal import Foundation
internal import JSCompat

/// What an in-place Codex registration replaced, so `unregister --restore` can put the same bytes back: the original
/// taskboard table(s) with the number of other tables that preceded each (`anchor`), the blank-line separator that was
/// added when the file had no such table, and whether the file was created by the registration.
struct TOMLRecord: Equatable {
  var pieces: [TOMLLite.Piece]
  var separator: String
  var createdFile: Bool

  var jsonValue: JSONValue {
    var items: [JSONValue] = []
    for piece in pieces {
      var object = JSObject()
      object["anchor"] = .number(Double(piece.anchor))
      object["text"] = .text(piece.text)
      items.append(.object(object))
    }
    var object = JSObject()
    object["pieces"] = .array(items)
    object["separator"] = .text(separator)
    object["createdFile"] = .bool(createdFile)
    return .object(object)
  }

  init(pieces: [TOMLLite.Piece], separator: String, createdFile: Bool) {
    self.pieces = pieces
    self.separator = separator
    self.createdFile = createdFile
  }

  init?(_ value: JSONValue) {
    guard value.objectValue != nil, let items = value.member("pieces")?.arrayValue else { return nil }
    var pieces: [TOMLLite.Piece] = []
    for item in items {
      guard let text = item.member("text")?.text, case .number(let anchor)? = item.member("anchor") else { return nil }
      pieces.append(TOMLLite.Piece(anchor: Int(anchor), text: text))
    }
    self.init(
      pieces: pieces, separator: value.member("separator")?.text ?? "",
      createdFile: value.member("createdFile")?.jsValueIsTrue ?? false)
  }
}

extension JSONValue {
  fileprivate var jsValueIsTrue: Bool { self == .bool(true) }
}

/// Set by `rollback`: the version that was rolled back FROM. While it is set the app's launch-time install leaves the
/// installed build alone; an explicit `install` of that version or a newer one clears it.
struct RollbackPin: Equatable {
  var fromVersion: String?
  var fromSha: String?
}

struct InstallState {
  var current: String?
  var previous: String?
  var version: String?
  var versions: [String: String] = [:]
  var history: [String] = []
  var registrations = JSObject()
  var tomlRecords: [String: TOMLRecord] = [:]
  var pin: RollbackPin?

  static func load(_ path: String) throws(InstallError) -> InstallState {
    guard let data = Files.read(path) else { return InstallState() }
    guard let value = JSONText.parse(data), value.objectValue != nil else {
      throw .corruptState(path: path, reason: "not a JSON object")
    }
    var state = InstallState()
    state.current = value.member("current")?.text
    state.previous = value.member("previous")?.text
    state.version = value.member("version")?.text
    state.versions = value.member("versions")?.textMap ?? [:]
    state.history = value.member("history")?.textArray ?? []
    if let recorded = value.member("registrations")?.objectValue { state.registrations = recorded }
    if let records = value.member("tomlRecords")?.objectValue {
      for (key, record) in records.entries { state.tomlRecords[key.string] = TOMLRecord(record) }
    }
    if let pin = value.member("pin"), pin.objectValue != nil {
      state.pin = RollbackPin(fromVersion: pin.member("fromVersion")?.text, fromSha: pin.member("fromSha")?.text)
    }
    return state
  }

  var jsonValue: JSONValue {
    func optional(_ text: String?) -> JSONValue { text.map { .text($0) } ?? .null }
    var versionsObject = JSObject()
    for key in versions.keys.sorted() { versionsObject[JSString(key)] = .text(versions[key] ?? "") }
    var object = JSObject()
    object["current"] = optional(current)
    object["previous"] = optional(previous)
    object["version"] = optional(version)
    object["versions"] = .object(versionsObject)
    object["history"] = .array(history.map { .text($0) })
    object["registrations"] = .object(registrations)
    if !tomlRecords.isEmpty {
      var records = JSObject()
      for key in tomlRecords.keys.sorted() { records[JSString(key)] = tomlRecords[key]?.jsonValue }
      object["tomlRecords"] = .object(records)
    }
    if let pin {
      var pinned = JSObject()
      pinned["fromVersion"] = optional(pin.fromVersion)
      pinned["fromSha"] = optional(pin.fromSha)
      object["pin"] = .object(pinned)
    } else {
      object["pin"] = .null
    }
    return .object(object)
  }

  func save(to path: String) throws(InstallError) {
    try Files.makeDirectory(Files.parent(path))
    try Files.writeAtomically(Data((JSONText.pretty(jsonValue) + "\n").utf8), to: path, mode: 0o600)
  }

  /// The recorded previous entry of an agent: `nil` when nothing is recorded, `.some(.null)` when the agent had
  /// no entry, `.some(.object)` otherwise.
  func recorded(_ agentKey: String) -> JSONValue? { registrations[JSString(agentKey)] }

  mutating func record(_ agentKey: String, previous entry: JSONValue?) {
    registrations[JSString(agentKey)] = entry ?? .null
  }

  mutating func clearRecord(_ agentKey: String) {
    registrations[JSString(agentKey)] = nil
    tomlRecords[agentKey] = nil
  }
}
