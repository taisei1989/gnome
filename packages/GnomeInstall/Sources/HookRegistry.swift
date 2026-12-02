// HookRegistry — installs, removes and reports the session hooks of ADR 0005 in each agent's hook file: Claude Code's
// `<config dir>/settings.json`, Codex's `<CODEX_HOME>/hooks.json`, Antigravity's `<profile>/config/hooks.json` (rule N15).
// What goes into the files is HookDocument.swift, where T3 Code's own profiles are is T3Profiles.swift; this file finds
// the targets and runs the transaction around one edit: byte backup -> atomic write (re-checked just before the rename)
// -> re-read and verify (rule N1), idempotent (N2), under the install lock (N10).
//
// MARK: Usage
//
//   let registry = HookRegistry.discover(home: home)                       // every agent profile that can host hooks
//   for target in try registry.resolve(agent: "all") {
//     switch try registry.install(target) {                                // .unchanged, or .changed(backup:, changes:)
//     ...
//   let plan = try registry.plan(.install, .codex(home: nil))              // read-only: what a run would change (--dry-run)
//   let status = registry.status(.antigravity(profile: nil))               // read-only: installed / partial / not installed / unreadable
//
// The command written is `<stable binary> session-hook <event> --agent <agent>` (plus `--t3` for a Codex home or
// Antigravity profile only T3 Code uses). Hand-edited files stay: the file is parsed with JSCompat's JSON and re-written
// with two-space indentation, every entry that is not ours (and every other key) comes back deep-equal; a file that is
// not JSON, or whose `hooks` is not an object, is refused untouched. Like `register`, this is for the human (rule R6):
// tests use a temp home.

internal import Foundation
internal import JSCompat

public enum HookAction: Sendable { case install, uninstall }

/// What `install` / `uninstall` did.
public enum HookOutcome: Sendable, Equatable {
  /// Nothing to do: no backup, nothing written.
  case unchanged
  /// The file was rewritten; `backup` is the byte copy taken first (nil when the file did not exist yet) and `changes`
  /// the entries of ours that went in (`+ …`) and out (`- …`).
  case changed(backup: String?, changes: [String])
}

/// What a run would do, for `--dry-run`: read-only.
public struct HookPlan: Sendable, Equatable {
  public let target: HookTarget
  /// The hook file (a symlink is not resolved here).
  public let path: String
  public let fileExists: Bool
  public let isUnchanged: Bool
  /// `+ <entry>` for each of our entries that would be written, `- <entry>` for each that would go.
  public let changes: [String]
}

public enum HookStatus: Sendable, Equatable {
  /// Every entry is there, as `install` would write it.
  case installed
  /// Some of ours are there. `missing`: entries `install` would add; `outdated`: ours that `install` would replace
  /// or remove (an old binary path, a changed matcher, an event no longer installed).
  case partial(missing: [String], outdated: [String])
  case notInstalled
  /// The file cannot be parsed, or has a shape `install` refuses to edit.
  case unreadable(String)
}

public struct HookRegistry: Sendable {
  public let targets: [HookTarget]
  public let home: String
  public let tools: AgentTools
  public let lock: InstallLockPolicy
  /// Test seam: runs after the new bytes are staged and before the final check and rename of every write (the window in
  /// which another process could still write the file). Never set outside tests.
  var beforeRename: (@Sendable () -> Void)?

  public init(home: String, targets: [HookTarget], tools: AgentTools? = nil, lock: InstallLockPolicy = .standard) {
    self.home = home
    self.targets = targets
    self.tools = tools ?? AgentTools.lookup(home: home)
    self.lock = lock
  }

  public var layout: InstallLayout { .standard(home: home) }

  // MARK: targets

  /// Every agent profile whose hooks can be installed: what T3 Code itself runs (the enabled provider instances of its
  /// settings with their `homePath`, and its private Antigravity profiles: `T3Profiles`), plus what exists on disk the
  /// way an agent's own CLI would find it: the shared Codex home (`~/.codex`), every Claude Code profile `register`
  /// knows (`~/.claude_*` with a `.claude.json`) and the default one (`~/.claude.json` or `~/.claude`), Antigravity's
  /// `~/.gemini` (or `agy` on the PATH). Two entries that name the same directory are one. A T3 profile whose directory
  /// does not exist yet (the agent never ran there) is left out: there is nothing to put a hook file into.
  public static func discover(home: String, tools: AgentTools? = nil) -> HookRegistry {
    let base = AgentRegistry.discover(home: home, tools: tools)
    var targets: [HookTarget] = []
    if Files.isDirectory(Files.join(home, ".codex")) { targets.append(.codex(home: nil)) }
    for target in base.targets {
      if case .claudeCode(let dir?) = target { targets.append(.claudeCode(configDir: dir)) }
    }
    let defaultClaude = base.targets.contains(.claudeCode(configDir: nil))
    if defaultClaude || Files.isDirectory(Files.join(home, ".claude")) { targets.append(.claudeCode(configDir: nil)) }
    if Files.isDirectory(Files.join(home, ".gemini")) || base.tools.agy != nil {
      targets.append(.antigravity(profile: nil))
    }

    let probe = HookRegistry(home: home, targets: [], tools: base.tools)
    let t3 = T3Profiles.read(home: home)
    var extra: [HookTarget] = t3.claudeConfigDirs.filter { Files.isDirectory($0) }.map { .claudeCode(configDir: $0) }
    extra += t3.codexHomes.filter { Files.isDirectory($0) }.map { probe.normalized(.codex(home: $0)) }
    extra += t3.antigravityProfiles.map { probe.normalized(.antigravity(profile: $0)) }
    var seen = Set(targets.map { probe.identity($0) })
    for target in extra where seen.insert(probe.identity(target)).inserted { targets.append(target) }
    return HookRegistry(home: home, targets: targets, tools: base.tools)
  }

  /// `--agent <spec>`: `all` (every discovered target), `claude`, `claude:<dir>`, `codex`, `codex:<home>`, `antigravity`,
  /// `antigravity:<dir>` (`~/` expands in a directory). The shared defaults have no directory in their spelling; a
  /// `codex:` / `antigravity:` directory that is the shared default is the shared default (no `--t3`).
  public func resolve(agent spec: String) throws -> [HookTarget] {
    switch spec {
    case "all": return targets
    case "claude": return [.claudeCode(configDir: nil)]
    case "codex": return [.codex(home: nil)]
    case "antigravity": return [.antigravity(profile: nil)]
    default:
      if let directory = try Self.directory(of: spec, prefix: "claude:", home: home) {
        return [.claudeCode(configDir: directory)]
      }
      if let directory = try Self.directory(of: spec, prefix: "codex:", home: home, absolute: true) {
        return [normalized(.codex(home: directory))]
      }
      if let directory = try Self.directory(of: spec, prefix: "antigravity:", home: home, absolute: true) {
        return [normalized(.antigravity(profile: directory))]
      }
      throw InstallError.unknownHookAgent(spec)
    }
  }

  /// The directory after `prefix` (`~` expanded), nil when `spec` does not start with it. `absolute`: a relative
  /// directory is no directory (`codex:x` would name a path relative to wherever the command ran).
  private static func directory(of spec: String, prefix: String, home: String, absolute: Bool = false) throws -> String?
  {
    guard spec.hasPrefix(prefix) else { return nil }
    guard spec.count > prefix.count else { throw InstallError.unknownHookAgent(spec) }
    var directory = String(spec.dropFirst(prefix.count))
    if directory == "~" {
      directory = home
    } else if directory.hasPrefix("~/") {
      directory = Files.join(home, String(directory.dropFirst(2)))
    }
    if absolute {
      guard directory.hasPrefix("/") else { throw InstallError.unknownHookAgent(spec) }
      directory = T3Profiles.normalized(directory)
    }
    return directory
  }

  /// A Codex home or Antigravity profile that is the shared default directory is the shared default.
  func normalized(_ target: HookTarget) -> HookTarget {
    switch target {
    case .codex(let directory?) where Self.sameDirectory(directory, Files.join(home, ".codex")):
      return .codex(home: nil)
    case .antigravity(let directory?) where Self.sameDirectory(directory, Files.join(home, ".gemini")):
      return .antigravity(profile: nil)
    default:
      return target
    }
  }

  /// Which directory a target's hook file lives in, by real path where there is one: the key two targets are the same
  /// profile by (a symlink, a trailing slash or `..` does not make a second one).
  func identity(_ target: HookTarget) -> String {
    let directory = profileDirectory(target)
    return target.agentName + "|" + (Files.resolved(directory) ?? T3Profiles.normalized(directory))
  }

  private static func sameDirectory(_ a: String, _ b: String) -> Bool {
    (Files.resolved(a) ?? T3Profiles.normalized(a)) == (Files.resolved(b) ?? T3Profiles.normalized(b))
  }

  /// The directory a target's agent keeps its configuration in (`CLAUDE_CONFIG_DIR`, `CODEX_HOME`, `~/.gemini`).
  public func profileDirectory(_ target: HookTarget) -> String {
    switch target {
    case .claudeCode(let dir): dir ?? Files.join(home, ".claude")
    case .codex(let directory): directory ?? Files.join(home, ".codex")
    case .antigravity(let directory): directory ?? Files.join(home, ".gemini")
    }
  }

  /// The file the hooks of `target` live in.
  public func hookFile(_ target: HookTarget) -> String {
    let directory = profileDirectory(target)
    switch target {
    case .claudeCode: return Files.join(directory, "settings.json")
    case .codex: return Files.join(directory, "hooks.json")
    case .antigravity: return Files.join(Files.join(directory, "config"), "hooks.json")
    }
  }

  // MARK: read-only

  /// What `action` would change, without touching anything (no lock, no backup).
  public func plan(_ action: HookAction, _ target: HookTarget, binary: String? = nil) throws -> HookPlan {
    let edit = try edit(action, target, binary: binary ?? layout.stableBinary)
    return HookPlan(
      target: target, path: edit.file.path, fileExists: edit.file.bytes != nil, isUnchanged: edit.isUnchanged,
      changes: edit.changes)
  }

  /// Read-only: whether `install` would have nothing to do (installed), something to add or replace (partial), or
  /// everything to add (not installed).
  public func status(_ target: HookTarget, binary: String? = nil) -> HookStatus {
    let binary = binary ?? layout.stableBinary
    do {
      let edit = try edit(.install, target, binary: binary)
      let ours = HookDocument.entries(in: edit.file.root, target: target)
      if edit.isUnchanged { return .installed }
      if ours.isEmpty { return .notInstalled }
      let wanted = HookCatalog.entries(binary: binary, target: target)
      var missing = wanted.filter { !ours.contains($0) }.map(\.summary)
      let outdated = ours.filter { !wanted.contains($0) }.map(\.summary)
      if missing.isEmpty && outdated.isEmpty { missing = ["(duplicate or shared groups of ours would be tidied)"] }
      return .partial(missing: missing, outdated: outdated)
    } catch {
      return .unreadable(Self.reason(error))
    }
  }

  private static func reason(_ error: any Error) -> String {
    if case InstallError.unparseableConfig(let path, let reason) = error { return "\(path): \(reason)" }
    return "\(error)"
  }

  // MARK: install / uninstall

  /// Back up the file, write the hook entries, re-read and verify (our entries are as intended, everything else in the
  /// file is deep-equal to before). Under the install lock. Idempotent: a second run is `.unchanged`, nothing written.
  /// `binary` is the path written into the hook commands (default: the stable binary).
  @discardableResult
  public func install(_ target: HookTarget, binary: String? = nil) throws -> HookOutcome {
    let binary = binary ?? layout.stableBinary
    if try edit(.install, target, binary: binary).isUnchanged { return .unchanged }
    try checkInstallable(target, binary: binary)
    return try InstallLock.withLock(layout, policy: lock) { try commit(.install, target, binary: binary) }
  }

  /// Removes only our entries (and the groups and events that removing them emptied); for Antigravity deletes the
  /// `gnome-session-tracking` definition (and the first release's `gnome` one while it is entirely ours). Same
  /// transaction as `install`.
  @discardableResult
  public func uninstall(_ target: HookTarget) throws -> HookOutcome {
    let binary = layout.stableBinary
    if try edit(.uninstall, target, binary: binary).isUnchanged { return .unchanged }
    return try InstallLock.withLock(layout, policy: lock) { try commit(.uninstall, target, binary: binary) }
  }

  /// The hook commands must run something, and the agent must exist: a typo in `claude:<dir>` must not conjure a
  /// config directory out of nothing (the default `~/.claude` is created on demand).
  private func checkInstallable(_ target: HookTarget, binary: String) throws(InstallError) {
    guard FileManager.default.isExecutableFile(atPath: binary) else { throw .notInstalled(binary) }
    let directory = profileDirectory(target)
    switch target {
    case .claudeCode(let dir?):
      guard Files.isDirectory(dir) else {
        throw .io("\(dir) does not exist: that Claude Code profile has never run for this home. Nothing was changed")
      }
    case .codex:
      guard Files.isDirectory(directory) else {
        throw .io(
          "\(directory) does not exist: Codex is not installed, or has never run, for this home. Nothing was changed")
      }
    case .antigravity(nil):
      guard Files.isDirectory(directory) || tools.agy != nil else {
        throw .io(
          "Antigravity is not installed for this home (no \(directory) and no `agy` command). Nothing was changed")
      }
    case .antigravity(.some):
      guard Files.isDirectory(directory) else {
        throw .io(
          "\(directory) does not exist: that Antigravity profile has never run for this home. Nothing was changed")
      }
    case .claudeCode(nil): break
    }
  }

  // MARK: the transaction

  /// A hook file as found on disk.
  struct HookFile {
    let path: String
    /// nil when the file does not exist.
    let bytes: [UInt8]?
    /// The parsed top-level object (`{}` for a missing or blank file).
    let root: JSONValue
  }

  /// One planned edit: the file as it is, the document it should become, and our entries before and after.
  struct Edit {
    let file: HookFile
    let planned: JSONValue
    let before: [HookEntry]
    let after: [HookEntry]
    let target: HookTarget

    /// Same document (key order and formatting are free).
    var isUnchanged: Bool { planned.isEquivalent(to: file.root) }

    /// `- ` lines for our entries that go, `+ ` lines for those that come; a tidy-up with no entry change says so.
    var changes: [String] {
      if isUnchanged { return [] }
      let lines =
        before.filter { !after.contains($0) }.map { "- " + $0.summary }
        + after.filter { !before.contains($0) }.map { "+ " + $0.summary }
      return lines.isEmpty ? ["~ tidy our entries (duplicates or groups shared with other hooks)"] : lines
    }
  }

  func readFile(_ target: HookTarget) throws(InstallError) -> HookFile {
    let path = hookFile(target)
    if Files.isDirectory(path) { throw .unparseableConfig(path: path, reason: "is a directory") }
    guard let data = Files.read(path) else {
      // absent is fine; a file that is there but cannot be read must not be mistaken for an empty one and replaced
      if Files.exists(path) {
        throw .unparseableConfig(path: path, reason: "cannot be read; gnome-mcp will not edit it")
      }
      return HookFile(path: path, bytes: nil, root: .object(JSObject()))
    }
    let bytes = [UInt8](data)
    if bytes.allSatisfy({ [0x20, 0x09, 0x0A, 0x0D].contains($0) }) {
      return HookFile(path: path, bytes: bytes, root: .object(JSObject()))
    }
    guard let root = JSONText.parse(bytes) else {
      throw .unparseableConfig(path: path, reason: "not valid JSON; gnome-mcp will not edit it")
    }
    guard root.objectValue != nil else {
      throw .unparseableConfig(path: path, reason: "the top level is not a JSON object; gnome-mcp will not edit it")
    }
    return HookFile(path: path, bytes: bytes, root: root)
  }

  func edit(_ action: HookAction, _ target: HookTarget, binary: String) throws(InstallError) -> Edit {
    let file = try readFile(target)
    let wanted = HookCatalog.entries(binary: binary, target: target)
    let planned: JSONValue
    switch action {
    case .install:
      planned = try HookDocument.installed(into: file.root, target: target, wanted: wanted, path: file.path)
    case .uninstall:
      planned = try HookDocument.uninstalled(from: file.root, target: target, path: file.path)
    }
    return Edit(
      file: file, planned: planned, before: HookDocument.entries(in: file.root, target: target),
      after: HookDocument.entries(in: planned, target: target), target: target)
  }

  /// Under the lock: plan again (nobody else was writing), back up, write, re-read, verify; put the original back when
  /// the verification fails.
  private func commit(_ action: HookAction, _ target: HookTarget, binary: String) throws -> HookOutcome {
    let edit = try edit(action, target, binary: binary)
    if edit.isUnchanged { return .unchanged }
    let file = edit.file
    // a hand-edited file keeps its habit of ending in a newline (a new or blank file gets one)
    let endsWithNewline = file.bytes.map { $0.last == 0x0A || $0.allSatisfy { $0 <= 0x20 } } ?? true
    let data = Data((JSONText.pretty(edit.planned) + (endsWithNewline ? "\n" : "")).utf8)

    let backup = try backUp(target, file: file)
    try Files.replaceContents(
      of: file.path, expecting: file.bytes.map { Data($0) }, with: data, defaultMode: 0o644,
      beforeRename: beforeRename)

    let differences: [String]
    do throws(InstallError) {
      let after = try readFile(target)
      differences = verify(after, against: edit, action: action, binary: binary)
    } catch {
      differences = ["the file cannot be read back: \(error.message)"]
    }
    guard differences.isEmpty else {
      let undone = undo(path: file.path, wrote: data, original: file.bytes.map { Data($0) })
      throw InstallError.registrationVerificationFailed(
        agent: target.key,
        differences: differences + [
          undone ? "the original file was put back" : "the original file could NOT be put back"
        ],
        backup: backup)
    }
    return .changed(backup: backup, changes: edit.changes)
  }

  /// Our entries are what was intended, and nothing else in the file moved (deep equality; key order is free).
  func verify(_ after: HookFile, against edit: Edit, action: HookAction, binary: String) -> [String] {
    var differences: [String] = []
    let ours = HookDocument.entries(in: after.root, target: edit.target)
    switch action {
    case .install:
      let wanted = HookCatalog.entries(binary: binary, target: edit.target)
      if ours.count != wanted.count || Set(ours) != Set(wanted) {
        differences.append("our hook entries are not what was written: found \(ours.map(\.summary))")
      }
    case .uninstall:
      if !ours.isEmpty { differences.append("our hook entries are still there: \(ours.map(\.summary))") }
    }
    let was = HookDocument.others(of: edit.file.root, target: edit.target)
    let now = HookDocument.others(of: after.root, target: edit.target)
    if !was.isEquivalent(to: now) { differences.append("entries other than ours changed") }
    return differences
  }

  /// After a failed verification: the original bytes go back (or a file we created is removed), if nobody else wrote
  /// in between.
  func undo(path: String, wrote: Data, original: Data?) -> Bool {
    if let original {
      return (try? Files.replaceContents(of: path, expecting: wrote, with: original)) != nil
    }
    guard Files.read(path) == wrote else { return false }
    return (try? FileManager.default.removeItem(atPath: path)) != nil
  }

  private func backUp(_ target: HookTarget, file: HookFile) throws(InstallError) -> String? {
    guard let bytes = file.bytes else { return nil }
    let directory = try Backups.newDirectory(in: layout.backupsDirectory)
    let backup = Files.join(directory, target.backupName)
    try Files.writeAtomically(Data(bytes), to: backup, mode: 0o600)
    return backup
  }
}
