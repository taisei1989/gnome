// GnomeInstall — put gnome-mcp at a stable path and point the agents at it. Idempotent, reversible.
// Used by `gnome-mcp install|register|unregister|doctor|rollback` and by the app (auto-install on
// launch in Release builds; read-only status in Settings > MCP).
//
// Layout (outside the data contract; the old artifact app never touches ~/.taskboard/bin):
//   ~/.taskboard/bin/gnome-mcp                     symlink → versions/<sha12>/gnome-mcp   (what agents run)
//   ~/.taskboard/bin/versions/<sha12>/gnome-mcp    content-addressed copies (last 5 kept)
//   ~/.taskboard/bin/install-state.json            {current, previous, version, registrations: {agent: previousEntry}, pin}
//   ~/.taskboard/bin/install.lock/                 mkdir lock: one verb at a time reads-modifies-writes the state
//   ~/.taskboard/bin/backups/<ISO>/…               byte copies of agent configs before each edit (0600)
//
// Files: this file = layout, version, `Installer`. AgentRegistry.swift = targets, status, register / restore
// (Claude through its CLI, Codex by an in-place table edit). Doctor.swift = `doctor`; Shadow.swift = `doctor --shadow`.
// HookRegistry.swift / HookDocument.swift = `hooks install|uninstall|status`: the session hooks in each agent's own hook
// file (ADR 0005, rule N15).
// InstallState.swift = install-state.json. TOMLLite.swift = the Codex config reader and table editor.
// ChildProcess.swift / MCPSession.swift = argv spawning and the stdio MCP probe. InstallSupport.swift = errors, file
// helpers, the install lock, SHA-256.
//
// MARK: Usage
//
//   // make install  ->  .build/release/gnome-mcp install && gnome-mcp register --agent all && gnome-mcp doctor
//   let installer = Installer(layout: .standard(home: home))
//   let outcome = try installer.install(binaryPath: CommandLine.arguments[0], version: MCPVersion.current)   // .unchanged / .installed / ...
//   let registry = AgentRegistry.discover(home: home)                                   // every agent config found (`gnome-mcp agents` lists their keys)
//   for target in registry.targets { try registry.register(target, command: installer.layout.stableBinary) }
//
// HARD RULE for tests and agents developing here: never touch the live ~/.taskboard or the agents'
// real configs. Every entry point takes `home:` / a layout, tests pass a temp directory and a fake
// agent CLI.
//   // App (Release): keep the agents' server in lockstep with the app that writes the same files
//   try Installer(layout: .standard(home: home)).install(binaryPath: helperPath, version: .current, policy: .onlyIfNewer)

internal import Foundation
internal import JSCompat

public struct InstallLayout: Sendable {
  public let binDirectory: String
  public let stableBinary: String  // the path written into every agent config
  public let versionsDirectory: String
  public let stateFile: String
  public let backupsDirectory: String

  public static func standard(home: String) -> InstallLayout {
    var root = home
    while root.count > 1 && root.hasSuffix("/") { root.removeLast() }
    let bin = root + "/.taskboard/bin"
    return InstallLayout(
      binDirectory: bin, stableBinary: bin + "/gnome-mcp", versionsDirectory: bin + "/versions",
      stateFile: bin + "/install-state.json", backupsDirectory: bin + "/backups")
  }

  /// `~/.taskboard`: the board's own directory, one level above `bin` (it holds `board.json`,
  /// `notifications.json`, `config.json`, the locks and the legacy `mcp-server.mjs`).
  public var dataDirectory: String { Files.parent(binDirectory) }

  func versionDirectory(_ sha12: String) -> String { Files.join(versionsDirectory, sha12) }
  func versionBinary(_ sha12: String) -> String { Files.join(versionDirectory(sha12), "gnome-mcp") }
}

/// The product version of the app + gnome-mcp pair (NOT the wire `serverInfo.version`, which is the
/// frozen reference's `0.2.0`, see TaskboardMCP.ServerText.wireVersion).
public struct MCPVersion: Sendable, Comparable, CustomStringConvertible {
  public let semver: (Int, Int, Int)
  /// Bumped per release; repo-checks `version-sync` asserts it equals the app's MARKETING_VERSION once apps/macos exists.
  public static let current = MCPVersion(semver: (1, 5, 0))
  public static func < (l: Self, r: Self) -> Bool { l.semver < r.semver }
  public static func == (l: Self, r: Self) -> Bool { l.semver == r.semver }

  public init(semver: (Int, Int, Int)) { self.semver = semver }

  /// `1.0.0`; nil for anything else.
  public init?(_ text: String) {
    let parts = text.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 3, let major = Int(parts[0]), let minor = Int(parts[1]), let patch = Int(parts[2]),
      major >= 0, minor >= 0, patch >= 0
    else { return nil }
    self.init(semver: (major, minor, patch))
  }

  public var description: String { "\(semver.0).\(semver.1).\(semver.2)" }
}

public enum InstallPolicy: Sendable { case always, onlyIfNewer }
public enum InstallOutcome: Sendable, Equatable {
  case unchanged, installed(sha12: String), refusedDowngrade(installed: String)
  /// `.onlyIfNewer` and the offered version is the installed one (another build of it): the verified copy stays.
  case notNewer(installed: String)
  /// `.onlyIfNewer` and the installed version is a rollback pin: only an explicit install leaves it.
  case pinnedByRollback(installed: String)
}

/// How long a verb waits for the install lock, and when it calls a lock abandoned.
public struct InstallLockPolicy: Sendable {
  public var staleAfter: Double
  public var waitFor: Double
  public init(staleAfter: Double, waitFor: Double) {
    self.staleAfter = staleAfter
    self.waitFor = waitFor
  }
  public static let standard = InstallLockPolicy(staleAfter: 300, waitFor: 30)
}

public struct Installer: Sendable {
  public let layout: InstallLayout
  /// A version installed less than this many seconds ago is never pruned (another process may be about to run it).
  public let pruneGrace: Double
  public let lock: InstallLockPolicy
  public init(layout: InstallLayout, pruneGrace: Double = 60, lock: InstallLockPolicy = .standard) {
    self.layout = layout
    self.pruneGrace = pruneGrace
    self.lock = lock
  }

  /// Versions kept under `versions/` besides `current` and `previous`' own slots: the five most recent.
  static let keptVersions = 5
  static let dataFiles = ["board.json", "notifications.json", "config.json"]

  /// copy → versions/<sha12>/ (skip if present) → verify by spawning it (`--version` + initialize
  /// handshake) → symlink(tmp) + rename over `stableBinary` (atomic flip; running sessions keep their
  /// inode) → record previous in install-state.json. Re-running is a no-op. The whole verb runs under the install lock.
  ///
  /// `.onlyIfNewer` (the app's launch-time install) replaces what is installed only with a STRICTLY newer version, and
  /// never while `rollback` has pinned the installed build: the same version with different bytes (a rebuild) leaves the
  /// verified copy alone (`.notNewer`), an older one is `.refusedDowngrade`, a pin is `.pinnedByRollback`. An explicit
  /// install (`.always`) installs what it is given and, when that is the version rolled back from or a newer one,
  /// clears the pin.
  /// Before anything changes, `board.json`, `notifications.json` and `config.json` of the data directory are
  /// byte-copied to `backups/<ISO>/` (0600). The board itself is never modified.
  @discardableResult
  public func install(binaryPath: String, version: MCPVersion, policy: InstallPolicy = .always) throws -> InstallOutcome
  {
    let sha12 = try Digest.sha12(ofFile: binaryPath)
    return try InstallLock.withLock(layout, policy: lock) {
      try installLocked(binaryPath: binaryPath, sha12: sha12, version: version, policy: policy)
    }
  }

  private func installLocked(binaryPath: String, sha12: String, version: MCPVersion, policy: InstallPolicy) throws
    -> InstallOutcome
  {
    var state = try InstallState.load(layout.stateFile)

    if policy == .onlyIfNewer {
      if state.pin != nil { return .pinnedByRollback(installed: state.version ?? "unknown") }
      if let recorded = MCPVersion(state.version ?? "") {
        if version < recorded { return .refusedDowngrade(installed: recorded.description) }
        // the same version is not newer; only the very binary that is recorded may pass (to repair a damaged copy)
        if version == recorded, state.current != sha12 { return .notNewer(installed: recorded.description) }
      }
    }
    if Files.exists(layout.stableBinary) && !Files.isSymlink(layout.stableBinary) {
      throw InstallError.foreignFileAtStablePath(layout.stableBinary)
    }
    if isCurrentAndIntact(sha12, state: state) { return .unchanged }

    // 1. byte backups of the data files (nothing is written when none exists yet)
    try backUpDataFiles()

    // 2. the content-addressed copy
    let target = layout.versionBinary(sha12)
    var created = false
    if Digest.sha12OrNil(ofFile: target) != sha12 {
      guard let bytes = Files.read(binaryPath) else { throw InstallError.binaryNotFound(binaryPath) }
      try Files.makeDirectory(layout.versionDirectory(sha12))
      try Files.writeAtomically(bytes, to: target, mode: 0o755)
      created = true
    }

    // 3. verify the copy by running it
    do {
      try Self.verify(binary: target)
    } catch {
      if created { try? FileManager.default.removeItem(atPath: layout.versionDirectory(sha12)) }
      throw error
    }

    // 4. atomic flip
    try Files.makeDirectory(layout.binDirectory)
    try Files.flipSymlink(layout.stableBinary, to: "versions/\(sha12)/gnome-mcp")

    // 5. record
    if let current = state.current, current != sha12 { state.previous = current }
    state.current = sha12
    state.version = version.description
    state.versions[sha12] = version.description
    state.history.removeAll { $0 == sha12 }
    state.history.append(sha12)
    if policy == .always, let pin = state.pin, !Self.isOlder(version, than: pin.fromVersion) {
      state.pin = nil  // an explicit install of the version rolled back from, or a newer one, ends the rollback
    }

    // 6. keep the last few versions (the state forgets the ones that are gone)
    prune(&state)
    try state.save(to: layout.stateFile)
    return .installed(sha12: sha12)
  }

  private static func isOlder(_ version: MCPVersion, than text: String?) -> Bool {
    guard let other = text.flatMap({ MCPVersion($0) }) else { return false }
    return version < other
  }

  /// Flip the symlink back to `previous` (or a given sha). No agent config is touched. Returns the sha12 that is
  /// current afterwards (the same one when it already was). A rollback PINS the installed build: the app's launch-time
  /// install (`.onlyIfNewer`) leaves it alone until an explicit `install` of a version that is not older than the
  /// one rolled back from. Under the install lock.
  @discardableResult
  public func rollback(to sha12: String? = nil) throws -> String {
    try InstallLock.withLock(layout, policy: lock) { try rollbackLocked(to: sha12) }
  }

  /// `^[0-9a-f]{12}$`: the only shape of a version directory name (the first 12 hex digits of a SHA-256). Anything else
  /// (`..`, `a/b`) would make the symlink point somewhere it must not.
  static func isVersionName(_ name: String) -> Bool {
    name.utf8.count == 12 && name.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
  }

  private func rollbackLocked(to sha12: String?) throws -> String {
    var state = try InstallState.load(layout.stateFile)
    let target: String
    if let sha12 {
      guard Self.isVersionName(sha12), Files.exists(layout.versionBinary(sha12)) else {
        throw InstallError.unknownVersion(sha12)
      }
      target = sha12
    } else {
      guard let previous = state.previous else { throw InstallError.nothingToRollBackTo }
      guard Self.isVersionName(previous), Files.exists(layout.versionBinary(previous)) else {
        throw InstallError.unknownVersion(previous)
      }
      target = previous
    }
    if Files.exists(layout.stableBinary) && !Files.isSymlink(layout.stableBinary) {
      throw InstallError.foreignFileAtStablePath(layout.stableBinary)
    }
    if state.current == target && symlinkTarget() == "versions/\(target)/gnome-mcp" {
      if state.pin == nil {  // "roll back" onto the installed build: keep it, and keep the app from replacing it
        state.pin = RollbackPin(fromVersion: state.version, fromSha: state.current)
        try state.save(to: layout.stateFile)
      }
      return target
    }
    try Files.flipSymlink(layout.stableBinary, to: "versions/\(target)/gnome-mcp")
    state.pin = RollbackPin(fromVersion: state.version, fromSha: state.current)
    if let current = state.current, current != target { state.previous = current }
    state.current = target
    state.version = state.versions[target]
    state.history.removeAll { $0 == target }
    state.history.append(target)
    try state.save(to: layout.stateFile)
    return target
  }

  // MARK: pieces

  private func symlinkTarget() -> String? {
    try? FileManager.default.destinationOfSymbolicLink(atPath: layout.stableBinary)
  }

  /// The recorded current version is this one, the symlink points at it, and the copy still has its bytes.
  private func isCurrentAndIntact(_ sha12: String, state: InstallState) -> Bool {
    state.current == sha12 && symlinkTarget() == "versions/\(sha12)/gnome-mcp"
      && Digest.sha12OrNil(ofFile: layout.versionBinary(sha12)) == sha12
  }

  private func backUpDataFiles() throws {
    let present = Self.dataFiles.filter { Files.exists(Files.join(layout.dataDirectory, $0)) }
    guard !present.isEmpty else { return }
    let directory = try Backups.newDirectory(in: layout.backupsDirectory)
    for name in present { try Backups.copy(Files.join(layout.dataDirectory, name), into: directory, as: name) }
  }

  /// `--version` prints a product version and exits 0; then a stdio handshake against a scratch directory (never
  /// the live board): `initialize` names the `taskboard` server and `tools/list` lists tools.
  static func verify(binary: String) throws(InstallError) {
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("gnome-install-\(UUID().uuidString)")
      .path
    try Files.makeDirectory(scratch, mode: 0o700)
    defer { try? FileManager.default.removeItem(atPath: scratch) }
    let environment = Spawner.environment(
      overrides: ["HOME": scratch, "TASKBOARD_FILE": Files.join(scratch, "board.json")],
      removing: ["CLAUDE_CONFIG_DIR", "CODEX_HOME"])
    func fail(_ reason: String) -> InstallError { .installVerificationFailed(binary: binary, reason: reason) }

    let versionRun: SpawnResult
    do throws(InstallError) {
      versionRun = try Spawner.run(binary, ["--version"], environment: environment, directory: scratch, timeout: 15)
    } catch { throw fail(error.message) }
    let printed = versionRun.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !versionRun.timedOut, versionRun.status == 0, MCPVersion(printed) != nil else {
      throw fail("`--version` exited \(versionRun.status) and printed `\(printed)`")
    }

    var session: MCPSession
    do throws(InstallError) {
      session = try MCPSession.start(executable: binary, arguments: [], environment: environment, directory: scratch)
    } catch { throw fail(error.message) }
    defer { session.close() }
    do throws(InstallError) {
      let hello = try session.initialize()
      guard hello.result?.member("serverInfo")?.member("name")?.text == "taskboard" else {
        throw fail("initialize did not answer as the `taskboard` server: \(hello.line.prefix(200))")
      }
      let tools = try session.toolsList()
      guard let list = tools.result?.member("tools")?.arrayValue, !list.isEmpty else {
        throw fail("tools/list returned no tools: \(tools.line.prefix(200))")
      }
    } catch {
      if case .installVerificationFailed = error { throw error }
      throw fail(error.message)
    }
  }

  /// Keep `current`, `previous`, the most recent `keptVersions` installs, the version the symlink points at (whatever
  /// the state says) and anything installed within `pruneGrace` seconds; delete the rest.
  func prune(_ state: inout InstallState) {
    var keep = Set(state.history.suffix(Self.keptVersions)).union([state.current, state.previous].compactMap { $0 })
    if let linked = symlinkTarget() {
      let parts = linked.split(separator: "/").map(String.init)
      if parts.count == 3, parts[0] == "versions", parts[2] == "gnome-mcp" { keep.insert(parts[1]) }
    }
    let now = Date()
    let entries = (try? FileManager.default.contentsOfDirectory(atPath: layout.versionsDirectory)) ?? []
    for name in entries where !keep.contains(name) && Files.isDirectory(layout.versionDirectory(name)) {
      if pruneGrace > 0, let modified = Self.modified(layout.versionDirectory(name)),
        now.timeIntervalSince(modified) < pruneGrace
      {
        continue
      }
      try? FileManager.default.removeItem(atPath: layout.versionDirectory(name))
    }
    state.history = state.history.filter { Files.isDirectory(layout.versionDirectory($0)) }
    state.versions = state.versions.filter { Files.isDirectory(layout.versionDirectory($0.key)) }
  }

  private static func modified(_ path: String) -> Date? {
    (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
  }
}
