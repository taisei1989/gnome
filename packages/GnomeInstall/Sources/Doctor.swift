// `gnome-mcp doctor`: diagnose, never repair. Read-only on everything it inspects: the install layout, the data
// directory (it only asks the servers `initialize`, `tools/list` and `list_tasks {}`), the agents' configs.
//
// For EACH agent target it spawns the exact command line the agent is configured with (command, args and env from
// `status()`, the way the agent would start it) and checks what a real session depends on. See `Shadow.swift` for
// `doctor --shadow`.

internal import Foundation
internal import JSCompat

public struct DoctorReport: Sendable {
  public struct Check: Sendable, Equatable {
    public let name: String
    public let ok: Bool
    public let detail: String

    public init(name: String, ok: Bool, detail: String) {
      self.name = name
      self.ok = ok
      self.detail = detail
    }
  }

  public let checks: [Check]

  public init(checks: [Check]) { self.checks = checks }

  /// Every check is ok.
  public var passed: Bool { checks.allSatisfy(\.ok) }

  public var failures: [Check] { checks.filter { !$0.ok } }

  /// One line per check (`ok`/`FAIL`, name, detail) and a summary line.
  public var text: String {
    var lines = checks.map { "\($0.ok ? "ok  " : "FAIL") \($0.name): \($0.detail)" }
    lines.append("doctor: \(checks.count) checks, \(failures.count) failed")
    return lines.joined(separator: "\n")
  }

  /// `{"passed":true,"checks":[{"name":...,"ok":true,"detail":...}]}`, indented.
  public var json: String {
    var items: [JSONValue] = []
    for check in checks {
      var object = JSObject()
      object["name"] = .text(check.name)
      object["ok"] = .bool(check.ok)
      object["detail"] = .text(check.detail)
      items.append(.object(object))
    }
    var root = JSObject()
    root["passed"] = .bool(passed)
    root["checks"] = .array(items)
    return JSONText.pretty(.object(root))
  }
}

public enum Doctor {
  /// What `initialize` must answer: the frozen reference `serverInfo` (NOT the product version, rule N4). The
  /// MCPCommand tests assert this equals the reference server's `VERSION`.
  public static let wireServerName = "taskboard"
  public static let wireServerVersion = "0.2.0"

  /// A lock directory older than this is stale (the reference rule).
  static let staleLockSeconds = 10.0
  /// `mcp-server.mjs` rewritten within this many seconds means the old artifact app launched just now.
  static let legacyRewriteWindowSeconds = 60.0

  /// For each target: spawn the EXACT configured command line (as the agent would), run
  /// initialize + tools/list + list_tasks{} against the live dir, compare the tools/list bytes with
  /// the embedded golden SHA-256; plus: stable symlink resolves, data dir writable, no lock dir
  /// older than 10s, legacy mcp-server.mjs recently rewritten (= old artifact app still running).
  /// The blocking work runs off the cooperative pool.
  ///
  /// `includeGlobalChecks: false` (what `doctor --agent X` passes) runs only the checks of the given targets: the
  /// install layout, data directory, locks and legacy-server checks are about the machine, not about one agent, and
  /// run once, without `--agent` (finding 5: a stale lock must not fail the check of an agent that is fine).
  public static func run(
    layout: InstallLayout, registry: AgentRegistry, goldenToolsSHA256: String, includeGlobalChecks: Bool = true
  ) async -> DoctorReport {
    await offload {
      runBlocking(
        layout: layout, registry: registry, golden: goldenToolsSHA256, includeGlobalChecks: includeGlobalChecks)
    }
  }

  static func offload<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
    }
  }

  // MARK: checks

  static func runBlocking(
    layout: InstallLayout, registry: AgentRegistry, golden: String, includeGlobalChecks: Bool = true
  )
    -> DoctorReport
  {
    var checks: [DoctorReport.Check] = []
    if includeGlobalChecks {
      checks = [stableBinaryCheck(layout), dataDirectoryCheck(layout)]
      for lock in ["board.lock", "notifications.lock"] { checks.append(lockCheck(layout, name: lock)) }
      checks.append(legacyCheck(layout))
    }
    for target in registry.targets {
      checks += targetChecks(target, layout: layout, registry: registry, golden: golden)
    }
    return DoctorReport(checks: checks)
  }

  static func stableBinaryCheck(_ layout: InstallLayout) -> DoctorReport.Check {
    let name = "stable binary"
    guard Files.exists(layout.stableBinary) || Files.isSymlink(layout.stableBinary) else {
      return .init(name: name, ok: false, detail: "\(layout.stableBinary) does not exist (run `gnome-mcp install`)")
    }
    guard let resolved = Files.resolved(layout.stableBinary) else {
      return .init(name: name, ok: false, detail: "\(layout.stableBinary) is a dangling symlink")
    }
    guard FileManager.default.isExecutableFile(atPath: resolved), !Files.isDirectory(resolved) else {
      return .init(
        name: name, ok: false, detail: "\(layout.stableBinary) resolves to \(resolved), which is not executable")
    }
    return .init(name: name, ok: true, detail: "\(layout.stableBinary) -> \(resolved)")
  }

  static func dataDirectoryCheck(_ layout: InstallLayout) -> DoctorReport.Check {
    let name = "data directory"
    let path = layout.dataDirectory
    guard Files.isDirectory(path) else { return .init(name: name, ok: false, detail: "\(path) does not exist") }
    // `isWritableFile` asks the OS (access(2)); nothing is written.
    let writable = FileManager.default.isWritableFile(atPath: path)
    return .init(name: name, ok: writable, detail: writable ? "\(path) is writable" : "\(path) is not writable")
  }

  static func lockCheck(_ layout: InstallLayout, name: String, now: Date = Date()) -> DoctorReport.Check {
    let path = Files.join(layout.dataDirectory, name)
    let label = "lock \(name)"
    guard Files.exists(path) else { return .init(name: label, ok: true, detail: "no lock") }
    let modified =
      (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? now
    let age = max(0, now.timeIntervalSince(modified))
    let seconds = String(format: "%.1f", age)
    if age > staleLockSeconds {
      return .init(
        name: label, ok: false,
        detail: "stale lock directory, \(seconds) s old (self-heals after 10 s of age; a writer crashed)")
    }
    return .init(name: label, ok: true, detail: "held for \(seconds) s")
  }

  static func legacyCheck(_ layout: InstallLayout, now: Date = Date()) -> DoctorReport.Check {
    let name = "legacy mcp-server.mjs"
    let path = Files.join(layout.dataDirectory, "mcp-server.mjs")
    guard Files.exists(path),
      let modified = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate]) as? Date
    else { return .init(name: name, ok: true, detail: "not present") }
    let age = max(0, now.timeIntervalSince(modified))
    if age <= legacyRewriteWindowSeconds {
      return .init(
        name: name, ok: false,
        detail:
          "rewritten \(Int(age)) s ago: the old artifact app is running again (quit it; two apps double-deliver notices)"
      )
    }
    return .init(name: name, ok: true, detail: "last rewritten \(Int(age / 60)) min ago")
  }

  static func targetChecks(_ target: AgentTarget, layout: InstallLayout, registry: AgentRegistry, golden: String)
    -> [DoctorReport.Check]
  {
    let key = target.key
    let status: RegistrationStatus
    do {
      status = try registry.status(target)
    } catch {
      return [.init(name: "\(key): registered", ok: false, detail: "\(error)")]
    }
    let kind: String
    let entry: ServerEntry
    switch status {
    case .notRegistered:
      return [
        .init(name: "\(key): registered", ok: false, detail: "no `taskboard` entry in \(registry.configPath(target))")
      ]
    case .native(let e): (kind, entry) = ("gnome-mcp", e)
    case .legacyNode(let e): (kind, entry) = ("legacy node server (not migrated yet)", e)
    case .other(let e): (kind, entry) = ("custom command", e)
    }
    var checks = [DoctorReport.Check(name: "\(key): registered", ok: true, detail: "\(kind): \(entry.commandLine)")]
    checks += serverChecks(key: key, entry: entry, target: target, registry: registry, golden: golden)
    if case .codex = target { checks.append(codexTablesCheck(target, layout: layout, registry: registry)) }
    return checks
  }

  /// The exact configured command line against the live data directory: `initialize`, `tools/list` (SHA-256 against
  /// the golden) and `list_tasks {}` (a read).
  static func serverChecks(
    key: String, entry: ServerEntry, target: AgentTarget, registry: AgentRegistry, golden: String
  )
    -> [DoctorReport.Check]
  {
    let initialize = "\(key): initialize"
    let tools = "\(key): tools/list sha256"
    let list = "\(key): list_tasks"
    func failed(_ detail: String) -> [DoctorReport.Check] {
      [
        .init(name: initialize, ok: false, detail: detail),
        .init(name: tools, ok: false, detail: "not run"),
        .init(name: list, ok: false, detail: "not run"),
      ]
    }

    var executable = entry.command
    if !executable.hasPrefix("/") {
      guard let found = ToolLookup.find(executable, home: registry.home) else {
        return failed("`\(executable)` was not found in PATH, ~/.local/bin, /opt/homebrew/bin or /usr/local/bin")
      }
      executable = found
    }
    let home: String
    if case .codex(let codexHome) = target { home = codexHome } else { home = registry.home }
    var overrides = entry.env
    overrides["HOME"] = overrides["HOME"] ?? home
    var session: MCPSession
    do throws(InstallError) {
      session = try MCPSession.start(
        executable: executable, arguments: entry.args,
        environment: Spawner.environment(overrides: overrides, removing: ["TASKBOARD_FILE"]), directory: home)
    } catch {
      return failed(error.message)
    }
    defer { session.close() }

    var checks: [DoctorReport.Check] = []
    do throws(InstallError) {
      let hello = try session.initialize()
      let info = hello.result?.member("serverInfo")
      let expected = "{\"name\":\"\(wireServerName)\",\"version\":\"\(wireServerVersion)\"}"
      let actual = info.map { JSONText.compact($0) } ?? "<none>"
      checks.append(
        .init(
          name: initialize, ok: actual == expected,
          detail: actual == expected ? "serverInfo \(actual)" : "serverInfo is \(actual), expected \(expected)"))
      let listing = try session.toolsList()
      if let result = listing.result {
        let digest = ToolsListDigest.sha256(ofResult: result)
        checks.append(
          .init(
            name: tools, ok: digest == golden,
            detail: digest == golden ? "\(digest.prefix(12))... matches the golden" : "got \(digest), golden \(golden)")
        )
      } else {
        checks.append(.init(name: tools, ok: false, detail: "no result: \(listing.line.prefix(200))"))
      }
      let tasks = try session.callTool("list_tasks", [:])
      if let result = tasks.result, result.member("isError")?.jsTruthy != true {
        let size = result.member("content")?.arrayValue?.first?.member("text")?.text?.utf8.count ?? 0
        checks.append(.init(name: list, ok: true, detail: "ok (\(size) bytes)"))
      } else {
        let message =
          tasks.result?.member("content")?.arrayValue?.first?.member("text")?.text ?? tasks.error.map {
            JSONText.compact($0)
          }
          ?? tasks.line
        checks.append(.init(name: list, ok: false, detail: String(message.prefix(300))))
      }
    } catch {
      // the first check that could not complete carries the reason, the rest were never reached
      let done = Set(checks.map(\.name))
      var carriesReason = true
      for name in [initialize, tools, list] where !done.contains(name) {
        checks.append(.init(name: name, ok: false, detail: carriesReason ? error.message : "not run"))
        carriesReason = false
      }
    }
    return checks
  }

  /// Codex only: how the other tables compare with the newest backup. gnome-mcp edits ONLY `[mcp_servers.taskboard]` (and
  /// proves the rest unchanged when it writes), so a difference here is an edit made since (Codex itself rewrites its
  /// config for trust levels, the model, ...): reported, never a failure.
  static func codexTablesCheck(_ target: AgentTarget, layout: InstallLayout, registry: AgentRegistry)
    -> DoctorReport.Check
  {
    let name = "\(target.key): other tables"
    guard let backup = newestBackup(named: target.backupName, in: layout.backupsDirectory),
      let backupBytes = Files.read(backup)
    else { return .init(name: name, ok: true, detail: "skipped: no backup under backups/ to compare with") }
    guard let current = Files.read(registry.configPath(target)) else {
      return .init(name: name, ok: false, detail: "\(registry.configPath(target)) is missing")
    }
    let differences = TOMLLite.differences(
      before: TOMLLite.otherSegments(TOMLLite.segments(of: [UInt8](backupBytes))),
      after: TOMLLite.otherSegments(TOMLLite.segments(of: [UInt8](current))))
    if differences.isEmpty { return .init(name: name, ok: true, detail: "byte-identical to \(backup)") }
    return .init(
      name: name, ok: true,
      detail:
        "\(differences.joined(separator: "; ")) since \(backup) (edited after the backup; gnome-mcp itself only changes [mcp_servers.taskboard])"
    )
  }

  /// `backups/<ISO>/<name>` with the greatest ISO directory name that has the file.
  static func newestBackup(named name: String, in backups: String) -> String? {
    let directories = ((try? FileManager.default.contentsOfDirectory(atPath: backups)) ?? []).sorted(by: >)
    for directory in directories {
      let candidate = Files.join(Files.join(backups, directory), name)
      if Files.exists(candidate) { return candidate }
    }
    return nil
  }
}
