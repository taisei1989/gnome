// AgentRegistry — which agent configurations can host the `taskboard` server, what each one has registered now
// (READ-ONLY, parsed from the config file), and how to change it, after a byte backup and verified by a re-read that
// also proves every other server entry is unchanged (rule N1).
//
// Claude Code rewrites `~/.claude.json` continuously; its CLI (`claude mcp`) is the only safe writer. Codex is the
// opposite: the real `codex mcp add|remove` re-serializes the WHOLE `config.toml` (comments, inline tables, numbers,
// unknown keys), so gnome-mcp edits only the byte range of `[mcp_servers.taskboard]` itself (`TOMLLite`) and proves
// that every other byte is identical. The Claude CLI is injected (`AgentTools`) so tests run against a fake
// executable in a temp home (rule R6).

internal import Foundation
internal import JSCompat

/// One agent configuration that can host the `taskboard` MCP server.
public enum AgentTarget: Sendable, Hashable {
  /// Claude Code user scope. configDir nil = default (~/.claude.json); else CLAUDE_CONFIG_DIR (e.g. ~/.claude_personal).
  case claudeCode(configDir: String?)
  /// Codex CLI (~/.codex/config.toml, [mcp_servers.taskboard]).
  case codex(home: String)

  /// The `--agent` spelling and the key in install-state.json: `claude`, `claude:<dir>`, `codex`.
  public var key: String {
    switch self {
    case .claudeCode(let dir): dir.map { "claude:\($0)" } ?? "claude"
    case .codex: "codex"
    }
  }

  /// The file name of this target's config backup inside `backups/<ISO>/`.
  var backupName: String {
    switch self {
    case .claudeCode(nil): return "claude.json"
    case .claudeCode(let dir?):
      var base = Files.lastComponent(dir)
      while base.hasPrefix(".") { base.removeFirst() }
      return (base.hasPrefix("claude") ? base : "claude-" + base) + ".json"
    case .codex: return "codex-config.toml"
    }
  }
}

public struct ServerEntry: Sendable, Hashable {
  public var command: String
  public var args: [String]
  public var env: [String: String]

  public init(command: String, args: [String] = [], env: [String: String] = [:]) {
    self.command = command
    self.args = args
    self.env = env
  }

  init(raw: JSONValue) {
    command = raw.member("command")?.text ?? ""
    args = raw.member("args")?.textArray ?? []
    env = raw.member("env")?.textMap ?? [:]
  }

  /// `command arg arg` for messages and check details.
  public var commandLine: String { ([command] + args).joined(separator: " ") }
}

public enum RegistrationStatus: Sendable, Hashable {
  case notRegistered
  case legacyNode(ServerEntry)  // node …/mcp-server.mjs (pre-migration)
  case native(ServerEntry)  // points at layout.stableBinary
  case other(ServerEntry)  // something else — never overwritten without --force
}

/// What `register` / `restorePrevious` did.
public enum RegistrationOutcome: Sendable, Equatable {
  /// Nothing to do (already registered / already restored): no backup, no CLI call, nothing written.
  case unchanged
  /// The entry was rewritten through the agent's CLI; `backup` is the byte copy of the config taken first (nil
  /// when the config file did not exist yet).
  case changed(backup: String?)
}

/// The agents' command line tools. Absolute paths; nil means "not installed" (a registration then fails with a
/// clear error, and a dry run still prints the commands). `agy` (Antigravity) is never run: its presence only tells
/// `hooks` discovery that the agent exists (HookRegistry.swift).
public struct AgentTools: Sendable {
  public var claude: String?
  public var codex: String?
  public var agy: String?

  public init(claude: String? = nil, codex: String? = nil, agy: String? = nil) {
    self.claude = claude
    self.codex = codex
    self.agy = agy
  }

  /// Looks the tools up through PATH, `<home>/.local/bin`, `/opt/homebrew/bin` and `/usr/local/bin`.
  public static func lookup(home: String) -> AgentTools {
    AgentTools(
      claude: ToolLookup.find("claude", home: home), codex: ToolLookup.find("codex", home: home),
      agy: ToolLookup.find("agy", home: home))
  }
}

public enum ToolLookup {
  /// The first executable named `name` in PATH, then `<home>/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`.
  public static func find(_ name: String, home: String, environment: [String: String]? = nil) -> String? {
    let path = (environment ?? ProcessInfo.processInfo.environment)["PATH"] ?? ""
    var directories = path.split(separator: ":").map(String.init)
    directories += [Files.join(home, ".local/bin"), "/opt/homebrew/bin", "/usr/local/bin"]
    for directory in directories where !directory.isEmpty {
      let candidate = Files.join(directory, name)
      if FileManager.default.isExecutableFile(atPath: candidate) && !Files.isDirectory(candidate) { return candidate }
    }
    return nil
  }
}

/// What a registration will do, for `--dry-run` (display only: the real spawn is argv, no shell).
public struct CommandPlan: Sendable, Equatable {
  public let target: AgentTarget
  /// Environment variables the commands run with on top of the inherited ones (`CLAUDE_CONFIG_DIR`).
  public let environment: [String: String]
  /// Each command as argv, with `claude` as the program name. Empty for Codex, which is edited in place.
  public let argvs: [[String]]
  /// What happens without a command (Codex): shown as `# ` comment lines ahead of the commands.
  public let notes: [String]

  init(target: AgentTarget, environment: [String: String], argvs: [[String]], notes: [String] = []) {
    self.target = target
    self.environment = environment
    self.argvs = argvs
    self.notes = notes
  }

  /// The plan as shell lines exactly as docs/MIGRATION.md Phase 3 shows them: commands quoted, notes as comments.
  public var lines: [String] {
    let prefix = environment.keys.sorted().map { "\($0)=\(Self.quote(environment[$0] ?? ""))" }
    return notes.map { "# \($0)" } + argvs.map { (prefix + $0.map(Self.quote)).joined(separator: " ") }
  }

  static func quote(_ word: String) -> String {
    let safe = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-./:=@%+,")
    if !word.isEmpty && word.allSatisfy({ safe.contains($0) }) { return word }
    return "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }
}

public struct AgentRegistry: Sendable {
  public let targets: [AgentTarget]
  /// The home directory every path derives from (`~`).
  public let home: String
  public let tools: AgentTools
  /// How a `register` / `restorePrevious` waits for the install lock (`install-state.json` has one writer at a time).
  public let lock: InstallLockPolicy

  public init(home: String, targets: [AgentTarget], tools: AgentTools? = nil, lock: InstallLockPolicy = .standard) {
    self.home = home
    self.targets = targets
    self.tools = tools ?? AgentTools.lookup(home: home)
    self.lock = lock
  }

  public var layout: InstallLayout { .standard(home: home) }

  /// Finds every config that exists among the known locations (default Claude, $HOME/.claude_*/
  /// profiles with a .claude.json, ~/.codex), in cut-over order: Codex, every Claude profile (sorted by name), then
  /// the default Claude profile (docs/MIGRATION.md Phase 3). However many there are, `gnome-mcp agents` prints their keys.
  public static func discover(home: String, tools: AgentTools? = nil) -> AgentRegistry {
    var targets: [AgentTarget] = []
    if Files.isDirectory(Files.join(home, ".codex")) { targets.append(.codex(home: home)) }
    let names = ((try? FileManager.default.contentsOfDirectory(atPath: home)) ?? []).sorted()
    for name in names where name.hasPrefix(".claude_") {
      let directory = Files.join(home, name)
      if Files.isDirectory(directory) && Files.exists(Files.join(directory, ".claude.json")) {
        targets.append(.claudeCode(configDir: directory))
      }
    }
    if Files.exists(Files.join(home, ".claude.json")) { targets.append(.claudeCode(configDir: nil)) }
    return AgentRegistry(home: home, targets: targets, tools: tools)
  }

  /// The same registry narrowed to `targets` (`--agent`).
  public func restricting(to targets: [AgentTarget]) -> AgentRegistry {
    AgentRegistry(home: home, targets: targets, tools: tools, lock: lock)
  }

  /// `--agent <spec>`: `all` (every discovered target), `claude`, `claude:<dir>` (`~/` expands), `codex`.
  public func resolve(agent spec: String) throws -> [AgentTarget] {
    switch spec {
    case "all": return targets
    case "claude": return [.claudeCode(configDir: nil)]
    case "codex": return [.codex(home: home)]
    default:
      guard spec.hasPrefix("claude:"), spec.count > "claude:".count else { throw InstallError.unknownAgent(spec) }
      var directory = String(spec.dropFirst("claude:".count))
      if directory == "~" {
        directory = home
      } else if directory.hasPrefix("~/") {
        directory = Files.join(home, String(directory.dropFirst(2)))
      }
      return [.claudeCode(configDir: directory)]
    }
  }

  // MARK: status (read-only)

  /// Read-only: parses the config file (JSON via JSCompat; TOML table read for Codex).
  public func status(_ target: AgentTarget) throws -> RegistrationStatus {
    classify(try readConfig(target).entry)
  }

  func classify(_ raw: JSONValue?) -> RegistrationStatus {
    guard let raw else { return .notRegistered }
    guard raw.objectValue != nil else { return .other(ServerEntry(command: "")) }
    let entry = ServerEntry(raw: raw)
    if let type = raw.member("type")?.text, type != "stdio" { return .other(entry) }
    if entry.command == layout.stableBinary { return .native(entry) }
    if entry.command.hasSuffix("node") || entry.args.contains(where: { $0.contains("mcp-server.mjs") }) {
      return .legacyNode(entry)
    }
    return .other(entry)
  }

  /// A config as found on disk: the taskboard entry, and what everything else looks like (for the unchanged check).
  struct ConfigSnapshot {
    let path: String
    let bytes: [UInt8]?
    let entry: JSONValue?
    /// Claude: every `mcpServers` entry except `taskboard`.
    let otherServers: JSObject
    /// Codex: every table except `[mcp_servers.taskboard]` (and sub-tables).
    let otherTables: [TOMLSegment]
  }

  func configPath(_ target: AgentTarget) -> String {
    switch target {
    case .claudeCode(let dir): Files.join(dir ?? home, ".claude.json")
    case .codex(let codexHome): Files.join(Files.join(codexHome, ".codex"), "config.toml")
    }
  }

  func readConfig(_ target: AgentTarget) throws(InstallError) -> ConfigSnapshot {
    let path = configPath(target)
    guard let data = Files.read(path) else {
      return ConfigSnapshot(path: path, bytes: nil, entry: nil, otherServers: JSObject(), otherTables: [])
    }
    let bytes = [UInt8](data)
    switch target {
    case .claudeCode:
      if bytes.allSatisfy({ [0x20, 0x09, 0x0A, 0x0D].contains($0) }) {
        return ConfigSnapshot(path: path, bytes: bytes, entry: nil, otherServers: JSObject(), otherTables: [])
      }
      guard let root = JSONText.parse(bytes), root.objectValue != nil else {
        throw .unparseableConfig(path: path, reason: "not a JSON object")
      }
      var others = root.member("mcpServers")?.objectValue ?? JSObject()
      let entry = others["taskboard"]
      others["taskboard"] = nil
      return ConfigSnapshot(path: path, bytes: bytes, entry: entry, otherServers: others, otherTables: [])
    case .codex:
      let segments = TOMLLite.segments(of: bytes)
      do throws(TOMLError) {
        let entry = try TOMLLite.entry(of: segments)
        return ConfigSnapshot(
          path: path, bytes: bytes, entry: entry, otherServers: JSObject(),
          otherTables: TOMLLite.otherSegments(segments))
      } catch {
        throw .unparseableConfig(path: path, reason: "[mcp_servers.taskboard]: \(error.message)")
      }
    }
  }

  // MARK: plans

  static func registrationJSON(_ command: String) -> String {
    var object = JSObject()
    object["type"] = "stdio"
    object["command"] = .text(command)
    object["args"] = .array([])
    object["env"] = .object(JSObject())
    return JSONText.compact(.object(object))
  }

  private func claudeEnvironment(_ dir: String?) -> [String: String] {
    dir.map { ["CLAUDE_CONFIG_DIR": $0] } ?? [:]
  }

  /// Display lines for a TOML text: no trailing blank lines.
  private static func noteLines(_ text: String) -> [String] {
    var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    while lines.last?.allSatisfy({ $0 == " " || $0 == "\t" || $0 == "\r" }) == true { lines.removeLast() }
    return lines
  }

  /// What registering `command` does (MIGRATION.md Phase 3). Claude Code: `remove` + `add-json` through its CLI. Codex:
  /// an in-place edit of one table, because the real `codex mcp` rewrites the whole file.
  public func registrationPlan(for target: AgentTarget, command: String) -> CommandPlan {
    switch target {
    case .claudeCode(let dir):
      return CommandPlan(
        target: target, environment: claudeEnvironment(dir),
        argvs: [
          ["claude", "mcp", "remove", "taskboard", "-s", "user"],
          ["claude", "mcp", "add-json", "-s", "user", "taskboard", Self.registrationJSON(command)],
        ])
    case .codex:
      let table = TOMLLite.render(ServerEntry(command: command))
      return CommandPlan(
        target: target, environment: [:], argvs: [],
        notes: [
          "codex: no `codex mcp` call (it rewrites the whole file); gnome-mcp replaces only the [mcp_servers.taskboard] table of \(configPath(target)) in place with:"
        ] + Self.noteLines(table))
    }
  }

  /// What `restorePrevious` will do (the recorded entry goes back, or ours is removed when there was none).
  public func restorePlan(for target: AgentTarget) throws -> CommandPlan {
    let state = try InstallState.load(layout.stateFile)
    guard let recorded = state.recorded(target.key) else { throw InstallError.nothingRecorded(agent: target.key) }
    return restorePlan(for: target, recorded: recorded, record: state.tomlRecords[target.key])
  }

  func restorePlan(for target: AgentTarget, recorded: JSONValue, record: TOMLRecord? = nil) -> CommandPlan {
    switch target {
    case .claudeCode(let dir):
      var argvs = [["claude", "mcp", "remove", "taskboard", "-s", "user"]]
      if recorded.objectValue != nil {
        argvs.append(["claude", "mcp", "add-json", "-s", "user", "taskboard", JSONText.compact(recorded)])
      }
      return CommandPlan(target: target, environment: claudeEnvironment(dir), argvs: argvs)
    case .codex:
      let texts =
        record?.pieces.map(\.text) ?? (recorded.objectValue != nil ? [TOMLLite.render(ServerEntry(raw: recorded))] : [])
      let note =
        texts.isEmpty
        ? "codex: no `codex mcp` call; gnome-mcp removes the [mcp_servers.taskboard] table it added to \(configPath(target))"
        : "codex: no `codex mcp` call; gnome-mcp puts the original [mcp_servers.taskboard] table of \(configPath(target)) back byte for byte:"
      return CommandPlan(
        target: target, environment: [:], argvs: [], notes: [note] + texts.flatMap(Self.noteLines))
    }
  }

  // MARK: register

  /// Backup config bytes → record the previous entry in install-state.json → write → re-read and verify (the taskboard
  /// entry is exactly the new command, every OTHER server entry is unchanged). Under the install lock.
  ///   claude:  [CLAUDE_CONFIG_DIR=…] claude mcp remove taskboard -s user
  ///            [CLAUDE_CONFIG_DIR=…] claude mcp add-json -s user taskboard '{"type":"stdio","command":"<stable>","args":[],"env":{}}'
  ///            (Claude Code rewrites its config continuously; its CLI is the only safe writer, and `add-json` refuses
  ///            to overwrite, so `remove` comes first and a failed `add-json` puts the previous entry straight back)
  ///   codex:   the byte range of `[mcp_servers.taskboard]` is replaced in `config.toml` (tmp file + rename, mode kept,
  ///            a symlink followed); every other byte stays. `codex mcp add|remove` would re-serialize the whole file.
  /// Idempotent: `.native` with the same command → `.unchanged`, nothing touched. An entry that is neither the node
  /// server nor gnome-mcp (`.other`) is never replaced without `force`.
  @discardableResult
  public func register(_ target: AgentTarget, command: String, force: Bool = false) throws -> RegistrationOutcome {
    let first = try readConfig(target)
    if case .native(let entry) = classify(first.entry), entry.command == command { return .unchanged }
    try checkRegistrable(first, command: command, target: target, force: force)

    return try InstallLock.withLock(layout, policy: lock) {
      let before = try readConfig(target)  // again, now that nobody else is writing install-state.json
      let status = classify(before.entry)
      if case .native(let entry) = status, entry.command == command { return .unchanged }
      try checkRegistrable(before, command: command, target: target, force: force)
      switch target {
      case .claudeCode(let dir):
        return try registerClaude(target, dir: dir, command: command, before: before, status: status)
      case .codex: return try registerCodex(target, command: command, before: before, status: status)
      }
    }
  }

  private func checkRegistrable(_ config: ConfigSnapshot, command: String, target: AgentTarget, force: Bool) throws {
    if case .other(let entry) = classify(config.entry), !force {
      throw InstallError.refusesToOverwrite(agent: target.key, entry: entry.commandLine)
    }
    guard FileManager.default.isExecutableFile(atPath: command) else { throw InstallError.notInstalled(command) }
  }

  private func registerClaude(
    _ target: AgentTarget, dir: String?, command: String, before: ConfigSnapshot, status: RegistrationStatus
  ) throws -> RegistrationOutcome {
    let cli = try claudeCLI()
    let backup = try backUpConfig(target, snapshot: before)
    var state = try InstallState.load(layout.stateFile)
    if state.recorded(target.key) == nil, !isNative(status) {
      state.record(target.key, previous: before.entry)
      try state.save(to: layout.stateFile)
    }

    let plan = registrationPlan(for: target, command: command)
    let removed = try run(plan.argvs[0], cli: cli, claudeDirectory: dir)
    if before.entry != nil, removed.status != 0 || removed.timedOut {
      // the entry is still there: stop before `add-json` (which would only say "already exists")
      throw InstallError.commandFailed(
        command: plan.lines[0],
        detail: Self.describe(removed) + ". Nothing was changed (config backup: \(backup ?? "none"))")
    }
    let added = try run(plan.argvs[1], cli: cli, claudeDirectory: dir)
    guard added.status == 0, !added.timedOut else {
      // `remove` worked and `add-json` did not: the agent has NO server. Put the previous entry back at once.
      throw InstallError.commandFailed(
        command: plan.lines[1],
        detail: Self.describe(added)
          + undoNote(target, dir: dir, previous: before.entry, cli: cli, backup: backup))
    }

    let after = try readConfig(target)
    var differences = verifyEntry(after.entry, equals: ServerEntry(command: command), type: "stdio")
    differences += otherDifferences(before: before, after: after, target: target)
    guard differences.isEmpty else {
      throw InstallError.registrationVerificationFailed(agent: target.key, differences: differences, backup: backup)
    }
    return .changed(backup: backup)
  }

  private func registerCodex(
    _ target: AgentTarget, command: String, before: ConfigSnapshot, status: RegistrationStatus
  ) throws -> RegistrationOutcome {
    let original = before.bytes
    // `codex mcp add` used to fail without Codex; an in-place edit must not conjure a Codex home out of nothing
    guard Files.isDirectory(Files.parent(before.path)) else {
      throw InstallError.io(
        "\(Files.parent(before.path)) does not exist: Codex is not installed, or has never run, for this home. Nothing was changed"
      )
    }
    try Self.requireEditableTOML(original ?? [], path: before.path)
    let plan = TOMLLite.planRegistration(of: original ?? [], entry: ServerEntry(command: command))
    let backup = try backUpConfig(target, snapshot: before)
    var state = try InstallState.load(layout.stateFile)
    if state.recorded(target.key) == nil, !isNative(status) {
      state.record(target.key, previous: before.entry)
      state.tomlRecords[target.key] = TOMLRecord(
        pieces: plan.original, separator: plan.separator, createdFile: original == nil)
      try state.save(to: layout.stateFile)
    }

    try Files.replaceContents(
      of: before.path, expecting: original.map { Data($0) }, with: Data(plan.bytes))

    let after = try readConfig(target)
    var differences = verifyEntry(after.entry, equals: ServerEntry(command: command), type: nil)
    differences += otherDifferences(before: before, after: after, target: target)
    if after.bytes != plan.bytes {
      differences.append("config.toml is not what gnome-mcp wrote (another process changed it)")
    }
    guard differences.isEmpty else {
      let undone = undoEdit(path: before.path, wrote: plan.bytes, original: original)
      throw InstallError.registrationVerificationFailed(
        agent: target.key,
        differences: differences + [
          undone ? "the original file was put back" : "the original file could NOT be put back"
        ],
        backup: backup)
    }
    return .changed(backup: backup)
  }

  /// Restores the recorded previous entry (e.g. node + ~/.taskboard/mcp-server.mjs), verifies, and clears the record.
  /// Claude goes through its CLI as `register` does. Codex gets the recorded table text back: the exact bytes it had
  /// before `register` replaced them. With no record: a clear error. Idempotent: when the entry already is the recorded
  /// one, the record is dropped and nothing else happens.
  @discardableResult
  public func restorePrevious(_ target: AgentTarget) throws -> RegistrationOutcome {
    guard try InstallState.load(layout.stateFile).recorded(target.key) != nil else {
      throw InstallError.nothingRecorded(agent: target.key)
    }
    return try InstallLock.withLock(layout, policy: lock) {
      var state = try InstallState.load(layout.stateFile)
      guard let recorded = state.recorded(target.key) else { throw InstallError.nothingRecorded(agent: target.key) }
      let before = try readConfig(target)
      if Self.sameEntry(before.entry, recorded) {
        state.clearRecord(target.key)
        try state.save(to: layout.stateFile)
        return .unchanged
      }
      let backup: String?
      switch target {
      case .claudeCode(let dir):
        backup = try restoreClaude(target, dir: dir, recorded: recorded, before: before)
      case .codex:
        backup = try restoreCodex(target, recorded: recorded, record: state.tomlRecords[target.key], before: before)
      }
      state.clearRecord(target.key)
      try state.save(to: layout.stateFile)
      return .changed(backup: backup)
    }
  }

  private func restoreClaude(_ target: AgentTarget, dir: String?, recorded: JSONValue, before: ConfigSnapshot) throws
    -> String?
  {
    let cli = try claudeCLI()
    let backup = try backUpConfig(target, snapshot: before)
    let plan = restorePlan(for: target, recorded: recorded)
    let removed = try run(plan.argvs[0], cli: cli, claudeDirectory: dir)
    if before.entry != nil, removed.status != 0 || removed.timedOut {
      throw InstallError.commandFailed(
        command: plan.lines[0],
        detail: Self.describe(removed) + ". Nothing was changed (config backup: \(backup ?? "none"))")
    }
    if plan.argvs.count > 1 {
      let added = try run(plan.argvs[1], cli: cli, claudeDirectory: dir)
      guard added.status == 0, !added.timedOut else {
        // the registration that was there is gone: put it back, and name the command for the recorded entry
        throw InstallError.commandFailed(
          command: plan.lines[1],
          detail: Self.describe(added) + undoNote(target, dir: dir, previous: before.entry, cli: cli, backup: backup)
            + "; the recorded entry goes back with: \(plan.lines[1])")
      }
    }
    let after = try readConfig(target)
    var differences: [String] = []
    if recorded.objectValue == nil {
      if after.entry != nil { differences.append("the taskboard entry is still there after `remove`") }
    } else {
      differences += verifyEntry(after.entry, equals: ServerEntry(raw: recorded), type: recorded.member("type")?.text)
    }
    differences += otherDifferences(before: before, after: after, target: target)
    guard differences.isEmpty else {
      throw InstallError.registrationVerificationFailed(agent: target.key, differences: differences, backup: backup)
    }
    return backup
  }

  private func restoreCodex(_ target: AgentTarget, recorded: JSONValue, record: TOMLRecord?, before: ConfigSnapshot)
    throws
    -> String?
  {
    let current = before.bytes ?? []
    try Self.requireEditableTOML(current, path: before.path)
    let backup = try backUpConfig(target, snapshot: before)
    let restored: [UInt8]
    if let record {
      restored = TOMLLite.planRestore(of: current, pieces: record.pieces, separator: record.separator)
    } else if recorded.objectValue != nil {
      // a record written before the table text was kept: rebuild the table from the recorded entry
      restored = TOMLLite.planRegistration(of: current, entry: ServerEntry(raw: recorded)).bytes
    } else {
      restored = TOMLLite.planRestore(of: current, pieces: [], separator: "")
    }
    let removeFile = record?.createdFile == true && restored.isEmpty
    if removeFile {
      guard Files.read(before.path) == before.bytes.map({ Data($0) }) else {
        throw InstallError.io(
          "\(before.path) changed while gnome-mcp was editing it; nothing was written (run the command again)")
      }
      try? FileManager.default.removeItem(atPath: before.path)
    } else {
      try Files.replaceContents(of: before.path, expecting: before.bytes.map { Data($0) }, with: Data(restored))
    }

    let after = try readConfig(target)
    var differences: [String] = []
    if recorded.objectValue == nil {
      if after.entry != nil { differences.append("the taskboard table is still there after the edit") }
    } else {
      differences += verifyEntry(after.entry, equals: ServerEntry(raw: recorded), type: nil)
    }
    differences += otherDifferences(before: before, after: after, target: target)
    if !removeFile, after.bytes != restored {
      differences.append("config.toml is not what gnome-mcp wrote (another process changed it)")
    }
    guard differences.isEmpty else {
      let undone = undoEdit(path: before.path, wrote: removeFile ? nil : restored, original: before.bytes)
      throw InstallError.registrationVerificationFailed(
        agent: target.key,
        differences: differences + [undone ? "the file was put back as it was" : "the file could NOT be put back"],
        backup: backup)
    }
    return backup
  }

  // MARK: pieces

  private func isNative(_ status: RegistrationStatus) -> Bool {
    if case .native = status { return true }
    return false
  }

  static func sameEntry(_ entry: JSONValue?, _ recorded: JSONValue) -> Bool {
    switch (entry, recorded.objectValue) {
    case (nil, nil): return true
    case (let entry?, _?): return entry.objectValue != nil && ServerEntry(raw: entry) == ServerEntry(raw: recorded)
    default: return false
    }
  }

  /// A config that is not UTF-8 is not TOML (and Codex would refuse it): leave it to its owner. A taskboard server
  /// written as dotted keys or an inline table cannot be swapped table-wise: say so rather than break the file.
  private static func requireEditableTOML(_ bytes: [UInt8], path: String) throws(InstallError) {
    guard String(bytes: bytes, encoding: .utf8) != nil else {
      throw .unparseableConfig(path: path, reason: "not valid UTF-8, so gnome-mcp will not edit it")
    }
    if let why = TOMLLite.unsupportedTaskboardDefinition(in: TOMLLite.segments(of: bytes)) {
      throw .unparseableConfig(
        path: path,
        reason:
          "the `taskboard` server cannot be edited in place because \(why); change it by hand into a [mcp_servers.taskboard] table (or remove it) and run the command again"
      )
    }
  }

  /// After a failed verification: write the original bytes back (or remove a file we created), if nobody else wrote
  /// in between.
  private func undoEdit(path: String, wrote: [UInt8]?, original: [UInt8]?) -> Bool {
    let written = wrote.map { Data($0) }
    if let original {
      return (try? Files.replaceContents(of: path, expecting: written, with: Data(original))) != nil
    }
    guard Files.read(path) == written else { return false }
    return (try? FileManager.default.removeItem(atPath: path)) != nil
  }

  /// `remove` succeeded and `add-json` failed: re-add `previous` at once (best effort) and say what happened, with the
  /// exact command to run by hand when it did not work.
  private func undoNote(_ target: AgentTarget, dir: String?, previous: JSONValue?, cli: String, backup: String?)
    -> String
  {
    guard let previous, previous.objectValue != nil else { return "" }
    let plan = restorePlan(for: target, recorded: previous)
    if plan.argvs.count > 1, let again = try? run(plan.argvs[1], cli: cli, claudeDirectory: dir),
      again.status == 0, !again.timedOut
    {
      return ". The previous entry was put back"
    }
    return
      ". The previous entry could NOT be put back; restore it by hand with: \(plan.lines.last ?? "")  (config backup: \(backup ?? "none"))"
  }

  private func claudeCLI() throws(InstallError) -> String {
    guard let path = tools.claude else { throw .agentCLINotFound("claude") }
    return path
  }

  /// Runs the Claude CLI with our environment, `HOME` pinned to this registry's home, and the profile selector set (or
  /// cleared) so a stray `CLAUDE_CONFIG_DIR` in the caller's shell cannot redirect the edit.
  private func run(_ argv: [String], cli: String, claudeDirectory: String?) throws(InstallError) -> SpawnResult {
    let environment =
      claudeDirectory.map { Spawner.environment(overrides: ["HOME": home, "CLAUDE_CONFIG_DIR": $0]) }
      ?? Spawner.environment(overrides: ["HOME": home], removing: ["CLAUDE_CONFIG_DIR"])
    return try Spawner.run(cli, Array(argv.dropFirst()), environment: environment, directory: home, timeout: 60)
  }

  private static func describe(_ result: SpawnResult) -> String {
    if result.timedOut { return "timed out after 60 s" }
    let output = (result.stderr.isEmpty ? result.stdout : result.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
    return "exit \(result.status)" + (output.isEmpty ? "" : ": \(output.prefix(300))")
  }

  private func backUpConfig(_ target: AgentTarget, snapshot: ConfigSnapshot) throws(InstallError) -> String? {
    guard let bytes = snapshot.bytes else { return nil }
    let directory = try Backups.newDirectory(in: layout.backupsDirectory)
    let file = Files.join(directory, target.backupName)
    try Files.writeAtomically(Data(bytes), to: file, mode: 0o600)
    return file
  }

  private func verifyEntry(_ entry: JSONValue?, equals expected: ServerEntry, type: String?) -> [String] {
    guard let entry, entry.objectValue != nil else { return ["the taskboard entry is missing after the edit"] }
    let found = ServerEntry(raw: entry)
    var out: [String] = []
    if found.command != expected.command {
      out.append("taskboard command is `\(found.command)`, expected `\(expected.command)`")
    }
    if found.args != expected.args { out.append("taskboard args are \(found.args), expected \(expected.args)") }
    if found.env != expected.env { out.append("taskboard env is \(found.env), expected \(expected.env)") }
    if let type, let actual = entry.member("type")?.text, actual != type {
      out.append("taskboard type is `\(actual)`, expected `\(type)`")
    }
    return out
  }

  /// Every server entry other than `taskboard` must be what it was: Claude by deep equality of `mcpServers` entries
  /// (the rest of `.claude.json` changes constantly and is not compared), Codex by byte-identical tables.
  private func otherDifferences(before: ConfigSnapshot, after: ConfigSnapshot, target: AgentTarget) -> [String] {
    switch target {
    case .claudeCode:
      var out: [String] = []
      let was = Set(before.otherServers.keys), now = Set(after.otherServers.keys)
      for name in was.subtracting(now).sorted() { out.append("MCP server `\(name)` disappeared") }
      for name in now.subtracting(was).sorted() { out.append("MCP server `\(name)` appeared") }
      for name in was.intersection(now).sorted() {
        // deep equality, not byte equality: a rewrite may reorder an entry's keys
        guard let was = before.otherServers[name], let now = after.otherServers[name], was.isEquivalent(to: now) else {
          out.append("MCP server `\(name)` changed")
          continue
        }
      }
      return out
    case .codex:
      return TOMLLite.differences(before: before.otherTables, after: after.otherTables).map { "config.toml: \($0)" }
    }
  }
}
