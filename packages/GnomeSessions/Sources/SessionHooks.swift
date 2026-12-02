// The public face of GnomeSessions: what `gnome-mcp session-hook ...` (MCPCommand `SessionVerbs`) calls. Everything takes
// its environment, home directory and executable from a `SessionHookContext`, so tests run against a temp board with fake
// `gh` / classifier scripts and a recording launcher, never the live `~/.taskboard` (R6).

public import Foundation
internal import JSCompat
internal import TaskboardCore
internal import TaskboardStore

public struct SessionHookContext: Sendable {
  /// The process environment: `T3CODE_THREAD_ID`, `GNOME_SESSION_HOOK`, `TASKBOARD_FILE`, `HOME`, `PATH`.
  public var environment: [String: String]
  /// The home directory: where `~/.t3/worktrees` and `~/.local/bin` are.
  public var home: String
  /// The running `gnome-mcp`, which a worker is started with.
  public var executable: String
  /// Replaces `~/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH` as the place `gh`, `git` and the classifier are
  /// looked up (a developer's own `gh` would otherwise win over a test's fake).
  public var toolDirectories: [String]?
  /// Replaces the detached spawn: receives the arguments after the executable. Tests record them.
  public var launcher: (@Sendable ([String]) -> Void)?
  public var now: @Sendable () -> Date

  public init(
    environment: [String: String], home: String, executable: String, toolDirectories: [String]? = nil,
    launcher: (@Sendable ([String]) -> Void)? = nil, now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.environment = environment
    self.home = home
    self.executable = executable
    self.toolDirectories = toolDirectories
    self.launcher = launcher
    self.now = now
  }
}

/// What a `link` / `unlink` / `ignore` / `status` call wants printed.
public struct SessionCommandResult: Sendable, Equatable {
  public var status: Int32
  public var lines: [String]
  public var errors: [String]
}

public enum SessionHooks {
  // MARK: the front

  /// `session-hook <event> --agent <agent> [--t3]`. Returns normally in every case; prints nothing. `t3`: the hook was
  /// installed in a profile only T3 Code uses, so the session is T3's even without `T3CODE_THREAD_ID`.
  public static func front(
    event: String, agent: String, t3: Bool = false, stdin: Int32, context: SessionHookContext
  ) {
    guard let kind = SessionEventKind(rawValue: event), let agentValue = SessionAgent(rawValue: agent) else {
      if context.environment[SessionFront.environmentOff] != "off" {
        HookLog(layout: SessionLayout(environment: context.environment), now: context.now)
          .write("session-hook: unknown event `\(event)` or agent `\(agent)`")
      }
      return
    }
    SessionFront.handle(
      kind: kind, agent: agentValue, t3Profile: t3, payload: { SessionStdin.read(descriptor: stdin) },
      context: FrontContext(
        environment: context.environment, home: context.home, launch: launcher(context), now: context.now))
  }

  /// `session-hook --ingest <spool file>`: the detached half of the front (merge into the record, start the worker).
  @discardableResult
  public static func ingest(path: String, context: SessionHookContext) -> Int32 {
    SessionIngest.run(
      path: path, environment: context.environment, home: context.home, launch: launcher(context), now: context.now)
    return 0
  }

  private static func launcher(_ context: SessionHookContext) -> @Sendable ([String]) -> Result<Void, SessionError> {
    let injected = context.launcher
    let executable = context.executable
    let environment = context.environment
    return { arguments in
      if let injected {
        injected(arguments)
        return .success(())
      }
      return DetachedSpawn.spawn(executable: executable, arguments: arguments, environment: environment).map { _ in () }
    }
  }

  // MARK: the worker and the sweep

  /// `session-hook --worker <key>`.
  public static func worker(key: String, context: SessionHookContext) async -> Int32 {
    guard context.environment[SessionFront.environmentOff] != "off" else { return 0 }
    _ = await SessionWorker.run(key: key, mode: .hook, services: services(context))
    return 0
  }

  /// `session-hook --sweep [--force]`: every record with a pull request still open is checked by URL, every recent linked
  /// record that has none is looked for by repository and branch; old records are pruned. At most once per 10 minutes
  /// across all sessions (`--force` skips the stamp).
  public static func sweep(force: Bool, context: SessionHookContext) async -> Int32 {
    guard context.environment[SessionFront.environmentOff] != "off" else { return 0 }
    let services = services(context)
    guard services.config.enabled else { return 0 }
    let layout = services.layout
    do { try SessionFiles.ensureDirectory(layout.sessionsDirectory, mode: 0o700) } catch { return 0 }
    guard let lock = FileLock.acquire(path: layout.sweepLockPath, timeout: 0) else { return 0 }
    defer { lock.release() }
    let now = context.now()
    if !force, !SessionIngest.sweepIsDue(layout: layout, now: now) { return 0 }
    try? SessionFiles.touch(layout.sweepStampPath, date: now)
    // Events the front spooled that no ingest picked up (the process died, the record was busy).
    SessionIngest.sweepStale(
      layout: layout, environment: context.environment, home: context.home, launch: launcher(context), now: context.now)
    let pruned = services.store.prune(now: now)
    if !pruned.isEmpty { services.log.write("sweep: forgot \(pruned.count) finished record(s)") }
    // The records are read once; the index of their pull requests is kept up to date as each one is looked at.
    let records = services.store.loadAll()
    let index = PullRequestIndex(records: records)
    var checked = 0
    for record in records where !record.ignored && record.link?.applied == true {
      guard record.hasOpenPullRequest || !record.candidateURLs.isEmpty || SessionWorker.wantsDiscovery(record, now: now)
      else { continue }
      checked += 1
      _ = await SessionWorker.run(key: record.key, mode: .sweep, services: services, index: index)
      if case .record(let fresh) = services.store.load(key: record.key) { index.refresh(fresh) }
    }
    if checked > 0 { services.log.write("sweep: checked \(checked) record(s)") }
    return 0
  }

  private static func services(_ context: SessionHookContext) -> WorkerServices {
    let environment = context.environment
    let layout = SessionLayout(environment: environment)
    let (config, problems) = SessionConfig.load(path: layout.configPath)
    let services = WorkerServices(
      layout: layout, board: TaskboardStore(location: .fromEnvironment(environment)), config: config,
      locator: context.toolDirectories.map { ToolLocator(directories: $0) }
        ?? .standard(home: context.home, path: environment["PATH"]),
      environment: environment, now: context.now)
    for problem in problems { services.log.write("config: \(problem)") }
    return services
  }

  // MARK: link / unlink / ignore (run inside a thread, by the owner or by the agent when asked)

  /// `session-hook link TB-n [--key <key>]`: tie this thread to a ticket (the board change is made now, inline).
  public static func link(taskID: String, key: String?, context: SessionHookContext) async -> SessionCommandResult {
    guard let key = resolveKey(key, context) else { return notInAThread }
    guard let id = TaskID(validating: JSString(taskID.trimmingCharacters(in: .whitespaces).uppercased())) else {
      return failure("`\(taskID)` is not a task id (TB-<number>)")
    }
    let services = services(context)
    let board: Board
    do throws(TaskboardError) { board = try await services.board.readBoard() } catch {
      return failure("cannot read the board: \(error.message.string)")
    }
    guard let task = board.task(id: id.raw) else { return failure("no task \(id.raw.string)") }
    guard !task.status.isClosed else {
      return failure("\(id.raw.string) is \(task.status.id.string): a closed task is never moved")
    }
    let now = context.now()
    let threadId = key.hasPrefix("t3:") ? String(key.dropFirst(3)) : nil
    let outcome = services.store.update(
      key: key,
      create: {
        var record = SessionRecord(key: key, agent: "manual", now: now)
        record.threadId = threadId
        return record
      }
    ) { record in
      if record.link?.taskId != id.raw.string { record.prs = [] }
      record.link = SessionLink(taskId: id.raw.string, via: .manual, applied: false)
      record.ignored = false
      record.attempts = 0
      record.pendingPrompt = nil
      record.updatedAt = now
      return true
    }
    if case .busy = outcome { return failure("the session record is busy; try again") }
    if case .failed(let message) = outcome { return failure(message) }
    _ = await SessionWorker.run(key: key, mode: .manual, services: services)
    return SessionCommandResult(status: 0, lines: ["linked \(key) to \(id.raw.string)"], errors: [])
  }

  /// `session-hook unlink`: forget the decision; the next prompt is classified again.
  public static func forgetLink(key: String?, context: SessionHookContext) -> SessionCommandResult {
    reset(key: key, context: context, message: "unlinked") { record in
      record.link = nil
      record.ignored = false
      record.attempts = 0
      record.lastOutcome = nil
      record.prs = []
    }
  }

  /// `session-hook ignore`: nothing is ever done for this thread.
  public static func ignore(key: String?, context: SessionHookContext) -> SessionCommandResult {
    reset(key: key, context: context, message: "ignored") { record in
      record.link = nil
      record.ignored = true
      record.pendingPrompt = nil
    }
  }

  private static func reset(
    key: String?, context: SessionHookContext, message: String, _ change: (inout SessionRecord) -> Void
  ) -> SessionCommandResult {
    guard let key = resolveKey(key, context) else { return notInAThread }
    let layout = SessionLayout(environment: context.environment)
    let now = context.now()
    let threadId = key.hasPrefix("t3:") ? String(key.dropFirst(3)) : nil
    let outcome = SessionStore(layout: layout).update(
      key: key,
      create: {
        var record = SessionRecord(key: key, agent: "manual", now: now)
        record.threadId = threadId
        return record
      }
    ) { record in
      change(&record)
      record.updatedAt = now
      return true
    }
    switch outcome {
    case .busy: return failure("the session record is busy; try again")
    case .failed(let text): return failure(text)
    case .saved, .unchanged:
      HookLog(layout: layout, now: context.now).write(message + " (session-hook)", key: key)
      return SessionCommandResult(status: 0, lines: ["\(message) \(key)"], errors: [])
    }
  }

  private static let notInAThread = SessionCommandResult(
    status: 1, lines: [],
    errors: ["not inside a T3 Code thread (T3CODE_THREAD_ID is not set); pass --key <key> (see `session-hook status`)"])

  private static func failure(_ message: String) -> SessionCommandResult {
    SessionCommandResult(status: 1, lines: [], errors: [message])
  }

  private static func resolveKey(_ key: String?, _ context: SessionHookContext) -> String? {
    if let key, !key.isEmpty { return key }
    return SessionIdentity.threadId(environment: context.environment).map { "t3:" + $0 }
  }

  // MARK: status

  /// `session-hook status [--json]`: read-only, one line per record (or one JSON array).
  public static func status(json: Bool, context: SessionHookContext) -> SessionCommandResult {
    let layout = SessionLayout(environment: context.environment)
    let store = SessionStore(layout: layout)
    let records = store.loadAll()
    if json {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
      encoder.dateEncodingStrategy = .iso8601
      let text = (try? encoder.encode(records)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
      return SessionCommandResult(status: 0, lines: [text], errors: [])
    }
    var lines: [String] = []
    if records.isEmpty { lines.append("no session records in \(layout.sessionsDirectory)") }
    for record in records { lines.append(describe(record)) }
    var errors: [String] = []
    for name in store.corruptFiles() { errors.append("unreadable record: \(layout.sessionsDirectory)/\(name)") }
    return SessionCommandResult(status: 0, lines: lines, errors: errors)
  }

  static func describe(_ record: SessionRecord) -> String {
    var state: String
    if record.ignored {
      state = "ignored"
    } else if let link = record.link {
      state = "\(link.taskId) (\(link.via.rawValue)\(link.applied ? "" : ", pending"))"
    } else if record.attempts >= SessionLimits.maxClassifierAttempts {
      state = "unlinked (gave up after \(record.attempts) prompts)"
    } else {
      state = "unlinked (\(record.attempts)/\(SessionLimits.maxClassifierAttempts) classified)"
    }
    if let outcome = record.lastOutcome, record.link == nil { state += " [\(outcome)]" }
    let pulls = record.prs.map { "#\($0.number) \($0.state.rawValue)" }.joined(separator: ", ")
    var parts = [record.key, record.agent, state]
    if !pulls.isEmpty { parts.append("PR " + pulls) }
    if let branch = record.branch { parts.append(branch) }
    if record.endedAt != nil { parts.append("ended") }
    parts.append("updated " + SessionClock.localStamp(record.updatedAt))
    return parts.joined(separator: "  ")
  }
}
