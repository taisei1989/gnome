// HookDocument — what `gnome-mcp hooks install` puts into each agent's hook file, and the pure edits of one parsed
// document (ADR 0005): the catalog of hook entries per agent, how our entries are recognized, and the install /
// uninstall / "everything but ours" transformations of a `JSONValue`. No file system here (HookRegistry.swift does
// the reading, backing up, writing and verifying), so every edit is a function from a tree to a tree.
//
// The three dialects (checked 2026-12-02: Claude Code 2.1.334, Codex CLI 0.173.0, `agy` 1.5.21):
//
//   Claude Code  <config dir>/settings.json   {"hooks":{"<Event>":[{"matcher"?:"…","hooks":[{"type":"command",
//   Codex        <CODEX_HOME>/hooks.json                       "command":"…","timeout":5,"async":true}]}]}}
//   Antigravity  <profile>/config/hooks.json  {"<definition>":{"<Event>":[handler | {"matcher":"…","hooks":[handler]}]}}
//
// Claude Code and Codex share a file shape: ours are handlers inside the groups of an event, mixed freely with the
// owner's own groups; every handler of ours is `async` (the agent never waits for it). Antigravity names whole
// definitions and has no `async`: `gnome-session-tracking` is OURS ENTIRELY (replaced as a unit, deleted by
// `uninstall`, and a definition of that name that holds anything that is not ours is refused untouched); the first
// release's `gnome` definition is migrated away only when it is entirely ours; every other definition is never read
// past its name.

internal import Foundation
internal import JSCompat

/// An agent profile whose hook file `gnome-mcp hooks` manages.
public enum HookTarget: Sendable, Hashable {
  /// Claude Code. configDir nil = the default profile, `~/.claude`; else a profile directory
  /// (`CLAUDE_CONFIG_DIR`, e.g. `~/.claude_personal`). The hooks are in `<dir>/settings.json`, NOT in `~/.claude.json`.
  case claudeCode(configDir: String?)
  /// Codex CLI. home nil = the shared default, `~/.codex` (`~/.codex/hooks.json`); else a `CODEX_HOME` only T3 Code
  /// uses (a `homePath` of T3's settings, e.g. `~/.codex-t3/personal-standalone`): `<home>/hooks.json`, and its hooks
  /// carry `--t3`.
  case codex(home: String?)
  /// Antigravity (`agy`). profile nil = the shared default, `~/.gemini` (`~/.gemini/config/hooks.json`); else a profile
  /// directory only T3 Code uses (`~/.t3/userdata/providers/antigravity/<hash>`): `<profile>/config/hooks.json`, and
  /// its hooks carry `--t3`. The definition is `gnome-session-tracking`.
  case antigravity(profile: String?)

  /// The `--agent` spelling: `claude`, `claude:<dir>`, `codex`, `codex:<home>`, `antigravity`, `antigravity:<dir>`.
  public var key: String {
    switch self {
    case .claudeCode(let dir): dir.map { "claude:\($0)" } ?? "claude"
    case .codex(let home): home.map { "codex:\($0)" } ?? "codex"
    case .antigravity(let profile): profile.map { "antigravity:\($0)" } ?? "antigravity"
    }
  }

  /// The `--agent` value of the hook command (`session-hook <event> --agent <name>`): the agent, not the profile.
  public var agentName: String {
    switch self {
    case .claudeCode: "claude"
    case .codex: "codex"
    case .antigravity: "antigravity"
    }
  }

  /// A Codex home or Antigravity profile that only T3 Code uses: every session in it is a T3 session, so its hooks
  /// carry `--t3` (such a session has neither the thread environment of a Claude Code session nor a worktree cwd).
  public var isT3Exclusive: Bool {
    switch self {
    case .claudeCode: false
    case .codex(let home): home != nil
    case .antigravity(let profile): profile != nil
    }
  }

  /// What the human still has to do after an install (printed by the verb), if anything.
  public var installNotice: String? {
    switch self {
    case .codex(let home):
      let start = home.map { "start Codex with `CODEX_HOME=\($0) codex`" } ?? "start Codex"
      return
        "codex runs hooks that its own configuration does not manage only after you trust them once: \(start) and run /hooks (the trust is pinned to each hook's hash, so repeat it after the entries change)"
    case .claudeCode, .antigravity: return nil
    }
  }

  /// The file name of this target's backup inside `backups/<ISO>/`.
  var backupName: String {
    switch self {
    case .claudeCode(nil): return "claude-settings.json"
    case .claudeCode(let dir?):
      let base = Self.stem(dir)
      return (base.hasPrefix("claude") ? base : "claude-" + base) + "-settings.json"
    case .codex(nil): return "codex-hooks.json"
    case .codex(let home?): return "codex-" + Self.stem(home) + "-hooks.json"
    case .antigravity(nil): return "antigravity-hooks.json"
    case .antigravity(let profile?): return "antigravity-" + Self.stem(profile) + "-hooks.json"
    }
  }

  private static func stem(_ directory: String) -> String {
    var base = Files.lastComponent(directory)
    while base.hasPrefix(".") { base.removeFirst() }
    return base.isEmpty ? "profile" : base
  }
}

/// One hook we install: the agent's event name, its optional matcher, the `session-hook` verb it runs, and how the
/// agent runs it.
struct HookSpec: Sendable, Equatable {
  let event: String
  let matcher: String?
  /// `session-start`, `prompt`, `tool`, `stop`, `session-end`.
  let verb: String
  /// Seconds.
  let timeout: Int
  /// Claude Code and Codex: the agent does not wait for the hook (`"async": true`). Antigravity has no such field.
  let async: Bool
}

/// One of OUR entries as found in a file (or as wanted), for status and `--dry-run` output.
struct HookEntry: Sendable, Hashable {
  let event: String
  let matcher: String?
  let command: String
  /// The handler's `timeout` (seconds); nil when it has none (or it is not a whole number).
  let timeout: Int?
  let async: Bool

  var summary: String {
    let limit = timeout.map { "\($0) s" } ?? "no timeout"
    return event + (matcher.map { " [\($0)]" } ?? "") + ": " + command + " (" + limit + (async ? ", async" : "") + ")"
  }
}

enum HookCatalog {
  /// Seconds. A hook of ours returns in milliseconds: five is a ceiling, not a budget.
  static let timeoutSeconds = 5

  /// The hooks of one agent (ADR 0005 §1). Codex gets no `SessionEnd`: it runs that hook synchronously even with
  /// `async: true`, so the agent would wait for it; an entry of ours left by an earlier install is taken out like any other
  /// entry of ours in an event we no longer install.
  static func specs(for target: HookTarget) -> [HookSpec] {
    func spec(
      _ event: String, _ matcher: String?, _ verb: String, timeout: Int = timeoutSeconds, async: Bool = true
    ) -> HookSpec {
      HookSpec(event: event, matcher: matcher, verb: verb, timeout: timeout, async: async)
    }
    switch target {
    case .claudeCode:
      return [
        spec("SessionStart", nil, "session-start"),
        spec("UserPromptSubmit", nil, "prompt"),
        spec("PostToolUse", "Bash|mcp__.*", "tool"),
        spec("Stop", nil, "stop"),
        spec("SessionEnd", nil, "session-end"),
      ]
    case .codex:
      return [
        spec("SessionStart", "startup|resume", "session-start"),
        spec("UserPromptSubmit", nil, "prompt"),
        spec("PostToolUse", "^Bash$|^mcp__", "tool"),
        spec("Stop", nil, "stop"),
      ]
    case .antigravity:
      return [
        spec("SessionStart", nil, "session-start", async: false),
        spec("PreInvocation", nil, "prompt", async: false),
        spec("PostToolUse", "run_command|call_mcp_tool|mcp_.*", "tool", async: false),
        spec("Stop", nil, "stop", async: false),
      ]
    }
  }

  /// `<binary> session-hook <verb> --agent <agent>`, plus ` --t3` for a profile only T3 Code uses; the binary path is
  /// quoted for a shell only when it needs it.
  static func command(binary: String, spec: HookSpec, target: HookTarget) -> String {
    "\(CommandPlan.quote(binary)) session-hook \(spec.verb) --agent \(target.agentName)"
      + (target.isT3Exclusive ? " --t3" : "")
  }

  static func entries(binary: String, target: HookTarget) -> [HookEntry] {
    specs(for: target).map {
      HookEntry(
        event: $0.event, matcher: $0.matcher, command: command(binary: binary, spec: $0, target: target),
        timeout: $0.timeout, async: $0.async)
    }
  }
}

enum HookDocument {
  /// The Antigravity definition that is ours.
  static let definition = "gnome-session-tracking"
  /// The first release's name for it: migrated away only while it is entirely ours.
  static let legacyDefinition = "gnome"

  // MARK: recognizing ours

  private static let verbs: Set<String> = ["session-start", "prompt", "tool", "stop", "session-end"]
  private static let agents: Set<String> = ["claude", "codex", "antigravity"]

  /// A command is ours only in the exact shape `install` writes: `<binary> session-hook <event> --agent <agent>` with an
  /// optional trailing `--t3`, where `<binary>` is `gnome-mcp` or a path ending in `/gnome-mcp` (single-quoted,
  /// double-quoted or bare), `<event>` one of our five verbs and `<agent>` one of our three agents, and nothing else (no
  /// further words, no shell syntax). A moved binary is still ours (and so replaced); a hand-written command that merely
  /// mentions `gnome-mcp session-hook` somewhere (`gnome-mcp doctor && …`, `env X=1 gnome-mcp session-hook …`) is not.
  static func isOurs(_ command: String) -> Bool {
    guard let words = shellWords(command), words.count == 5 || words.count == 6 else { return false }
    guard words[0] == "gnome-mcp" || words[0].hasSuffix("/gnome-mcp") else { return false }
    guard words[1] == "session-hook", verbs.contains(words[2]), words[3] == "--agent", agents.contains(words[4]) else {
      return false
    }
    return words.count == 5 || words[5] == "--t3"
  }

  /// The words of a command the way a POSIX shell would split it, for the few shapes `CommandPlan.quote` and a person
  /// writes: bare words of plain path characters, single quotes (with the `'\''` idiom for a quote inside), double
  /// quotes without anything that expands. nil for anything else (an unbalanced quote, `;`, `&`, `|`, `$`, a newline, ...).
  private static func shellWords(_ command: String) -> [String]? {
    let plain = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-./:=@%+,~")
    var words: [String] = []
    var current = ""
    var inWord = false
    let characters = Array(command)
    var index = 0
    while index < characters.count {
      let character = characters[index]
      switch character {
      case " ", "\t":
        if inWord { words.append(current) }
        current = ""
        inWord = false
        index += 1
      case "'", "\"":
        guard let close = characters[(index + 1)...].firstIndex(of: character) else { return nil }
        let inside = characters[(index + 1)..<close]
        if character == "\"", inside.contains(where: { "\\$`".contains($0) }) { return nil }
        current += String(inside)
        inWord = true
        index = close + 1
      case "\\":
        // only the `'\''` idiom: an escaped single quote between two quoted runs
        guard index + 1 < characters.count, characters[index + 1] == "'" else { return nil }
        current.append("'")
        inWord = true
        index += 2
      default:
        guard plain.contains(character) else { return nil }
        current.append(character)
        inWord = true
        index += 1
      }
    }
    if inWord { words.append(current) }
    return words
  }

  private static func isOurHandler(_ value: JSONValue) -> Bool {
    value.member("command")?.text.map(isOurs) ?? false
  }

  /// A definition that holds nothing but handlers (bare or in groups) of ours, at least one: every member is an array
  /// whose items are handlers with a command of ours, or groups (`{"matcher"?,"hooks":[…]}`) of such handlers.
  /// Only an empty array may stand without one, so a hand-edited definition with a hook of the owner's is not ours.
  static func isEntirelyOurs(_ value: JSONValue) -> Bool {
    guard let object = value.objectValue, object.count > 0 else { return false }
    var any = false
    for (_, events) in object.entries {
      guard let items = events.arrayValue else { return false }
      for item in items {
        if let handlers = item.member("hooks")?.arrayValue {
          guard !handlers.isEmpty, handlers.allSatisfy(isOurHandler) else { return false }
        } else if !isOurHandler(item) {
          return false
        }
        any = true
      }
    }
    return any
  }

  /// The legacy `gnome` definition, when it is ours to migrate (entirely ours).
  private static func migratableLegacy(_ top: JSObject) -> Bool {
    top[JSString(legacyDefinition)].map(isEntirelyOurs) ?? false
  }

  // MARK: reading ours

  /// Our entries in `root`, in file order. Claude Code and Codex: handlers inside the groups of `hooks.<Event>`.
  /// Antigravity: handlers (bare or in a group) of the `gnome-session-tracking` definition, and of the legacy `gnome`
  /// one while that is entirely ours.
  static func entries(in root: JSONValue, target: HookTarget) -> [HookEntry] {
    var out: [HookEntry] = []
    func entry(_ handler: JSONValue, event: String, matcher: String?) -> HookEntry? {
      guard let command = handler.member("command")?.text, isOurs(command) else { return nil }
      let timeout = handler.member("timeout")?.numberValue.flatMap { Int(exactly: $0) }
      return HookEntry(
        event: event, matcher: matcher, command: command, timeout: timeout,
        async: handler.member("async") == .bool(true))
    }
    func collect(_ item: JSONValue, event: String, allowBare: Bool) {
      if allowBare, let found = entry(item, event: event, matcher: nil) { out.append(found) }
      guard let handlers = item.member("hooks")?.arrayValue else { return }
      let matcher = item.member("matcher")?.text
      for handler in handlers {
        if let found = entry(handler, event: event, matcher: matcher) { out.append(found) }
      }
    }
    func collect(events: JSObject?, allowBare: Bool) {
      for (key, value) in events?.entries ?? [] {
        for item in value.arrayValue ?? [] { collect(item, event: key.string, allowBare: allowBare) }
      }
    }
    switch target {
    case .antigravity:
      collect(events: root.member(definition)?.objectValue, allowBare: true)
      if let top = root.objectValue, migratableLegacy(top) {
        collect(events: top[JSString(legacyDefinition)]?.objectValue, allowBare: true)
      }
    case .claudeCode, .codex:
      collect(events: root.member("hooks")?.objectValue, allowBare: false)
    }
    return out
  }

  // MARK: building ours

  private static func object(_ pairs: [(String, JSONValue)]) -> JSONValue {
    var object = JSObject()
    for (key, value) in pairs { object[JSString(key)] = value }
    return .object(object)
  }

  private static func handler(_ entry: HookEntry) -> JSONValue {
    var pairs: [(String, JSONValue)] = [("type", .text("command")), ("command", .text(entry.command))]
    if let timeout = entry.timeout { pairs.append(("timeout", .number(Double(timeout)))) }
    if entry.async { pairs.append(("async", .bool(true))) }
    return object(pairs)
  }

  /// `{"matcher"?:…,"hooks":[handler]}`
  private static func group(_ entry: HookEntry) -> JSONValue {
    var pairs: [(String, JSONValue)] = []
    if let matcher = entry.matcher { pairs.append(("matcher", .text(matcher))) }
    pairs.append(("hooks", .array([handler(entry)])))
    return object(pairs)
  }

  /// The whole `gnome-session-tracking` definition: a handler per event, or a group when the event has a matcher.
  private static func antigravityDefinition(_ wanted: [HookEntry]) -> JSONValue {
    object(
      wanted.map { entry in
        (entry.event, .array([entry.matcher == nil ? handler(entry) : group(entry)]))
      })
  }

  // MARK: install

  /// `root` with our entries as `wanted`: every other entry, key and event untouched. Existing entries of ours are
  /// replaced where they stand (a second run is a no-op, a moved binary path is updated); missing ones are appended;
  /// ours in an event we no longer install are removed. Throws `unparseableConfig` for a shape it will not edit.
  static func installed(into root: JSONValue, target: HookTarget, wanted: [HookEntry], path: String)
    throws(InstallError) -> JSONValue
  {
    guard var top = root.objectValue else { throw refusal(path, "the top level is not a JSON object") }
    if case .antigravity = target {
      if let existing = top[JSString(definition)], !isEmptyObject(existing), !isEntirelyOurs(existing) {
        throw refusal(
          path,
          "the definition `\(definition)` holds something gnome-mcp did not write (every handler in it must be a `gnome-mcp session-hook` command of ours); rename or remove it and run the command again"
        )
      }
      if migratableLegacy(top) { top[JSString(legacyDefinition)] = nil }
      top[JSString(definition)] = antigravityDefinition(wanted)
      return .object(top)
    }

    var hooks = try hooksObject(top, path: path) ?? JSObject()
    let wantedByEvent = Dictionary(uniqueKeysWithValues: wanted.map { ($0.event, $0) })
    for key in hooks.keys {
      guard let value = hooks[key] else { continue }
      if let entry = wantedByEvent[key.string] {
        guard let groups = value.arrayValue else {
          throw refusal(path, "`hooks.\(key.string)` is not an array; refusing to edit it")
        }
        hooks[key] = .array(placing(group(entry), into: groups))
      } else if let groups = value.arrayValue {
        let (kept, removed) = removingOurs(from: groups)
        if removed { hooks[key] = kept.isEmpty ? nil : .array(kept) }
      }
    }
    for entry in wanted where hooks[JSString(entry.event)] == nil {
      hooks[JSString(entry.event)] = .array([group(entry)])
    }
    top["hooks"] = .object(hooks)
    return .object(top)
  }

  /// `groups` with `wanted` in place of our first group-of-only-ours; ours inside the owner's mixed groups are taken
  /// out of them (the owner's handlers stay, the group stays), further groups of only ours are dropped, and `wanted`
  /// is appended when none was there.
  private static func placing(_ wanted: JSONValue, into groups: [JSONValue]) -> [JSONValue] {
    var out: [JSONValue] = []
    var placed = false
    for item in groups {
      guard let handlers = item.member("hooks")?.arrayValue else {
        out.append(item)
        continue
      }
      let others = handlers.filter { !isOurHandler($0) }
      if others.count == handlers.count {
        out.append(item)
      } else if others.isEmpty {
        if !placed { out.append(wanted) }
        placed = true
      } else if var kept = item.objectValue {
        kept["hooks"] = .array(others)
        out.append(.object(kept))
      }
    }
    if !placed { out.append(wanted) }
    return out
  }

  // MARK: uninstall

  /// `root` without our entries: the owner's handlers stay, and the groups, event arrays and `hooks` object that
  /// removing ours emptied go with them (an empty one that was already there is left alone). Antigravity: the
  /// `gnome-session-tracking` definition (and a legacy `gnome` one) is deleted, only when it is entirely ours.
  static func uninstalled(from root: JSONValue, target: HookTarget, path: String) throws(InstallError) -> JSONValue {
    guard var top = root.objectValue else { throw refusal(path, "the top level is not a JSON object") }
    if case .antigravity = target {
      for name in [definition, legacyDefinition] {
        if let existing = top[JSString(name)], isEntirelyOurs(existing) { top[JSString(name)] = nil }
      }
      return .object(top)
    }
    guard var hooks = try hooksObject(top, path: path) else { return root }
    var removedAny = false
    for key in hooks.keys {
      guard let groups = hooks[key]?.arrayValue else { continue }
      let (kept, removed) = removingOurs(from: groups)
      if removed {
        removedAny = true
        hooks[key] = kept.isEmpty ? nil : .array(kept)
      }
    }
    guard removedAny else { return root }
    top["hooks"] = hooks.count == 0 ? nil : .object(hooks)
    return .object(top)
  }

  private static func removingOurs(from groups: [JSONValue]) -> (kept: [JSONValue], removed: Bool) {
    var kept: [JSONValue] = []
    var removed = false
    for item in groups {
      guard let handlers = item.member("hooks")?.arrayValue else {
        kept.append(item)
        continue
      }
      let others = handlers.filter { !isOurHandler($0) }
      if others.count == handlers.count {
        kept.append(item)
        continue
      }
      removed = true
      if !others.isEmpty, var group = item.objectValue {
        group["hooks"] = .array(others)
        kept.append(.object(group))
      }
    }
    return (kept, removed)
  }

  // MARK: everything but ours

  /// `root` reduced to what is not ours, with every empty group, event array and `hooks` object pruned on BOTH
  /// sides of a comparison, so "the owner's entries are unchanged" ignores empties that only our edit made or removed.
  static func others(of root: JSONValue, target: HookTarget) -> JSONValue {
    guard var top = root.objectValue else { return root }
    if case .antigravity = target {
      top[JSString(definition)] = nil
      if migratableLegacy(top) { top[JSString(legacyDefinition)] = nil }
      return .object(top)
    }
    guard var hooks = top["hooks"]?.objectValue else { return root }
    for key in hooks.keys {
      guard let groups = hooks[key]?.arrayValue else { continue }
      var kept: [JSONValue] = []
      for item in groups {
        guard let handlers = item.member("hooks")?.arrayValue else {
          kept.append(item)
          continue
        }
        let others = handlers.filter { !isOurHandler($0) }
        if !others.isEmpty, var group = item.objectValue {
          group["hooks"] = .array(others)
          kept.append(.object(group))
        }
      }
      hooks[key] = kept.isEmpty ? nil : .array(kept)
    }
    top["hooks"] = hooks.count == 0 ? nil : .object(hooks)
    return .object(top)
  }

  // MARK: shapes

  /// `hooks` of a Claude Code / Codex file: nil when absent, an error when it is anything but an object.
  private static func hooksObject(_ top: JSObject, path: String) throws(InstallError) -> JSObject? {
    guard let value = top["hooks"] else { return nil }
    guard let object = value.objectValue else { throw refusal(path, "`hooks` is not an object; refusing to edit it") }
    return object
  }

  private static func isEmptyObject(_ value: JSONValue) -> Bool { value.objectValue?.count == 0 }

  private static func refusal(_ path: String, _ reason: String) -> InstallError {
    .unparseableConfig(path: path, reason: reason)
  }
}
