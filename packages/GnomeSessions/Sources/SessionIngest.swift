// `session-hook --ingest <spool file>`: the detached half of the front (ADR 0005 section 1). It does what the front used
// to do inside the agent's turn: normalize the payload, resolve the identity, merge the event into the thread's record
// under the record's own lock (never the board lock), start the worker when there is work and the sweep when its stamp is
// old, and only then delete the spool file.
//
//   a spool file that cannot be a hook event (garbage, disabled, not a T3 session, a tool call without a pull request)
//   is deleted; one whose record is busy or cannot be saved is KEPT: the sweep ingests it once it is older than an hour
//   (and drops it after a day).

internal import Foundation

enum SessionIngest {
  /// What merging an event into a record decided.
  struct Merge: Equatable {
    var changed = false
    var spawnWorker = false
  }

  /// Pure: the event into the record. `changed` says whether the record must be saved.
  static func merge(_ event: SessionEvent, into record: inout SessionRecord, now: Date) -> Merge {
    var result = Merge()
    if record.ignored { return result }
    if let sessionId = event.sessionId, record.sessionId != sessionId {
      record.sessionId = sessionId
      result.changed = true
    }
    if let cwd = event.cwd, record.cwd != cwd {
      record.cwd = cwd
      result.changed = true
    }
    switch event.kind {
    case .sessionStart:
      if record.endedAt != nil {
        record.endedAt = nil
        result.changed = true
      }
    case .prompt:
      guard let prompt = event.prompt, !prompt.isEmpty else { break }
      let text = String(prompt.prefix(SessionLimits.promptCharacters))
      // Antigravity's PreInvocation fires per model call with the same last user input: the same text is no new prompt.
      if event.agent == .antigravity, record.lastPrompt == text { break }
      record.lastPrompt = text
      record.promptSeq &+= 1
      result.changed = true
      if record.link == nil, record.attempts < SessionLimits.maxClassifierAttempts {
        record.pendingPrompt = text
        record.pendingSeq = record.promptSeq
        record.request(.classify)
        result.spawnWorker = true
      }
    case .tool:
      guard event.mentionsPullRequest else { break }
      // By branch always; by URL too when the call named the pull request. Asked every time (the sequence number moves),
      // so a worker that is about to answer an older request does not wipe this one.
      record.request(.probeBranch)
      if !event.pullRequestURLs.isEmpty {
        record.addCandidates(event.pullRequestURLs)
        record.request(.recheckByURL)
      }
      result.changed = true
      result.spawnWorker = record.link != nil
    case .stop:
      if record.link != nil {
        let due = record.lastPRCheck.map { now.timeIntervalSince($0) >= SessionLimits.prCheckInterval } ?? true
        if due && !record.prCheckRequested {
          record.request(.probeBranch)
          result.changed = true
        }
        result.spawnWorker = record.prCheckRequested
      } else if record.pendingPrompt != nil, record.attempts < SessionLimits.maxClassifierAttempts {
        result.spawnWorker = true  // the worker that should have classified it is gone
      }
    case .sessionEnd:
      record.endedAt = now
      result.changed = true
    }
    if result.changed { record.updatedAt = now }
    return result
  }

  enum Outcome: Equatable {
    /// Merged (or nothing to merge) and the spool file is gone.
    case ingested
    /// The spool file is not an event that matters; it is gone.
    case discarded
    /// The record is busy or could not be saved: the file stays for the sweep.
    case kept
  }

  /// Ingests one spool file. `launch` starts `session-hook --worker <key>` / `--sweep` detached.
  @discardableResult
  static func run(
    path: String, environment: [String: String], home: String,
    launch: @Sendable ([String]) -> Result<Void, SessionError>,
    now: @escaping @Sendable () -> Date, lockTimeout: TimeInterval = SessionLimits.ingestLockTimeout
  ) -> Outcome {
    let layout = SessionLayout(environment: environment)
    guard SessionSpool.isSpoolPath(path, layout: layout) else { return .discarded }
    guard let bytes = SessionFiles.read(path, limit: SessionLimits.stdinBytes + (64 << 10)) else { return .discarded }
    let log = HookLog(layout: layout, now: now)
    func discard(_ reason: String? = nil, key: String? = nil) -> Outcome {
      if let reason { log.write(reason, key: key) }
      SessionFiles.remove(path)
      return .discarded
    }
    guard let spooled = SessionSpool.decode(bytes) else {
      return discard("spool file \(path) is not an event; dropped")
    }
    if environment[SessionFront.environmentOff] == "off" { return discard() }
    let (config, problems) = SessionConfig.load(path: layout.configPath)
    for problem in problems { log.write("config: \(problem)") }
    guard config.enabled else { return discard() }

    let kind = spooled.kind
    let agent = spooled.agent
    guard let event = PayloadNormalizer.normalize(agent: agent, kind: kind, payload: spooled.payload) else {
      return discard("\(agent.rawValue) \(kind.rawValue): the payload is not a JSON object")
    }
    guard
      let identity = SessionIdentity.resolve(
        agent: agent, sessionId: event.sessionId, cwd: event.cwd ?? spooled.cwd, threadId: spooled.threadId,
        home: home, t3Profile: spooled.t3Profile)
    else {
      return discard(
        kind == .sessionStart
          ? "not tracked: \(agent.rawValue) is not in a T3 Code session (cwd \(event.cwd ?? "?"))" : nil)
    }
    if kind == .tool && !event.mentionsPullRequest { return discard() }

    let store = SessionStore(layout: layout)
    var merged = Merge()
    let eventTime = spooled.receivedAt
    let outcome = store.update(
      key: identity.key,
      create: {
        var record = SessionRecord(key: identity.key, agent: agent.rawValue, now: eventTime)
        record.threadId = identity.threadId
        return record
      },
      lockTimeout: lockTimeout, note: { log.write($0, key: identity.key) }
    ) { record in
      if record.threadId == nil { record.threadId = identity.threadId }
      merged = merge(event, into: &record, now: eventTime)
      return merged.changed
    }
    switch outcome {
    case .busy:
      log.write("\(kind.rawValue): record busy, the event stays in the spool for the sweep", key: identity.key)
      return .kept
    case .failed(let message):
      log.write("\(kind.rawValue): \(message); the event stays in the spool for the sweep", key: identity.key)
      return .kept
    case .saved, .unchanged: break
    }
    SessionFiles.remove(path)
    if merged.spawnWorker {
      start(["session-hook", "--worker", identity.key], launch: launch, log: log, key: identity.key)
    }
    if kind == .sessionStart || kind == .stop, sweepIsDue(layout: layout, now: now()) {
      start(["session-hook", "--sweep"], launch: launch, log: log, key: nil)
    }
    return .ingested
  }

  /// The sweep runs at most every 10 minutes across all sessions: its stamp's mtime is the last run.
  static func sweepIsDue(layout: SessionLayout, now: Date) -> Bool {
    guard let last = SessionFiles.modificationDate(layout.sweepStampPath) else { return true }
    return now.timeIntervalSince(last) >= SessionLimits.sweepInterval
  }

  private static func start(
    _ arguments: [String], launch: @Sendable ([String]) -> Result<Void, SessionError>, log: HookLog, key: String?
  ) {
    if case .failure(let error) = launch(arguments) {
      log.write("could not start `\(arguments.joined(separator: " "))`: \(error.message)", key: key)
    }
  }

  /// The sweep's part: a spool file an hour old was not ingested by the process started for it (it died, the machine
  /// slept through it, the record was busy): ingest it now, or drop it once it is a day old. Writers' temporary files
  /// of the same age go. Returns how many files were ingested and dropped.
  @discardableResult
  static func sweepStale(
    layout: SessionLayout, environment: [String: String], home: String,
    launch: @Sendable ([String]) -> Result<Void, SessionError>, now: @escaping @Sendable () -> Date
  ) -> (ingested: Int, dropped: Int) {
    var ingested = 0
    var dropped = 0
    let log = HookLog(layout: layout, now: now)
    let current = now()
    func age(_ path: String) -> TimeInterval? {
      SessionFiles.modificationDate(path).map { current.timeIntervalSince($0) }
    }
    for path in SessionSpool.temporaryFiles(layout: layout) {
      if let seconds = age(path), seconds > SessionLimits.spoolStaleAfter { SessionFiles.remove(path) }
    }
    for path in SessionSpool.files(layout: layout) {
      guard let seconds = age(path), seconds > SessionLimits.spoolStaleAfter else { continue }
      if seconds > SessionLimits.spoolDropAfter {
        SessionFiles.remove(path)
        dropped += 1
        continue
      }
      switch run(path: path, environment: environment, home: home, launch: launch, now: now) {
      case .ingested: ingested += 1
      case .discarded: dropped += 1
      case .kept: break
      }
    }
    if ingested + dropped > 0 { log.write("sweep: ingested \(ingested) and dropped \(dropped) old spooled event(s)") }
    return (ingested, dropped)
  }
}
