// The worker (`session-hook --worker <key>`): everything slow, run detached from the hook that asked for it.
//
//   one worker per record (a flock on `<key>.worker.lock`): a second one sets `dirty` FIRST and then tries the lock once
//   more, so the running one is guaranteed to see the flag: it looks while it still holds the lock and again right after
//   it let go (the narrow window between its last look and its release is closed by that second look)
//   a pass = refresh the git facts, then rounds of: plan (pure) -> classifier / `gh` when the planner asks -> apply the
//   steps through `TaskboardStore.apply` (R1) and the record updates -> plan again on the fresh board and record
//
// The worker never reads the board lock's mind: a board write that fails (locked, unreadable) is logged and the pass ends;
// the edge it was about to record stays unobserved, so the next hook retries it.

internal import Foundation
internal import JSCompat
internal import TaskboardCore
internal import TaskboardStore

struct WorkerServices: Sendable {
  var layout: SessionLayout
  var store: SessionStore
  var board: TaskboardStore
  var config: SessionConfig
  var locator: ToolLocator
  /// The environment children inherit (PATH is replaced by `locator`).
  var environment: [String: String]
  var log: HookLog
  var now: @Sendable () -> Date
  /// How long a hook's worker waits, once, for a `run` of its thread (Gnome's Run dialog records it just after it starts the
  /// thread) before it asks the classifier. Tests make it short.
  var runDialogGrace: TimeInterval
  /// Tests only: runs after the worker's last look at `dirty` and before it lets go of its lock, where a contender's flag
  /// would be missed by the look but caught by the one after the release.
  var afterLastLook: (@Sendable () -> Void)?

  init(
    layout: SessionLayout, board: TaskboardStore, config: SessionConfig, locator: ToolLocator,
    environment: [String: String], now: @escaping @Sendable () -> Date = { Date() },
    runDialogGrace: TimeInterval = SessionLimits.runDialogGrace
  ) {
    self.layout = layout
    store = SessionStore(layout: layout)
    self.board = board
    self.config = config
    self.locator = locator
    self.environment = environment
    log = HookLog(layout: layout, now: now)
    self.now = now
    self.runDialogGrace = runDialogGrace
  }
}

enum WorkerMode: Sendable {
  /// Started by a hook: the session's own branch is probed when a check is due.
  case hook
  /// The sweep: tracked pull requests are probed by URL.
  case sweep
  /// `session-hook link`: run inline by a person or an agent.
  case manual

  var trigger: String {
    switch self {
    case .hook: "hook"
    case .sweep: "sweep"
    case .manual: "manual"
    }
  }

  /// What the mode itself asks for, on top of what the record holds: the sweep looks at tracked open pull requests (and
  /// candidates) by URL, and looks for a pull request, by repository and branch, of a recent linked record that has none.
  func implicitRequests(for record: SessionRecord, now: Date) -> [WorkRequest] {
    guard self == .sweep else { return [] }
    var kinds: [WorkRequest] = []
    if record.hasOpenPullRequest || !record.candidateURLs.isEmpty { kinds.append(.recheckByURL) }
    if SessionWorker.wantsDiscovery(record, now: now) { kinds.append(.probeBranch) }
    return kinds
  }
}

enum WorkerOutcome: Equatable, Sendable {
  case done
  /// Another worker owns the record; it has been asked to look again.
  case busy
  case disabled
}

enum SessionWorker {
  /// At most this many extra passes for a record that keeps getting dirty (a runaway guard).
  static let maxPasses = 5
  static let maxRounds = 6

  /// `index`: the sweep passes the one it built for all its records; a worker builds its own (lazily).
  static func run(key: String, mode: WorkerMode, services: WorkerServices, index: PullRequestIndex? = nil) async
    -> WorkerOutcome
  {
    // `enabled: false` stops the hooks; a person who runs `session-hook link` still gets what they asked for.
    guard services.config.enabled || mode == .manual else { return .disabled }
    let lockPath = services.layout.workerLockPath(forKey: key)
    do { try SessionFiles.ensureDirectory(services.layout.sessionsDirectory, mode: 0o700) } catch {
      services.log.write("cannot create the sessions directory: \(error)", key: key)
      return .done
    }
    var held = FileLock.acquire(path: lockPath, timeout: 0)
    if held == nil {
      // Another worker has the record. The flag goes in FIRST and the lock is tried once more: the holder looks at the flag
      // while it holds the lock and again after it let go, so whichever side of its release we fall on, it sees it.
      markDirty(key: key, mode: mode, services: services)
      held = FileLock.acquire(path: lockPath, timeout: 0)
    }
    guard var lock = held else {
      services.log.write("worker busy: asked the running one to look again", key: key)
      return .busy
    }
    let index = index ?? PullRequestIndex(store: services.store)
    var passes = 0
    while true {
      clearDirty(key: key, services: services)
      await pass(key: key, mode: mode, services: services, index: index)
      passes += 1
      // Still holding the lock: a worker that failed to take it has already set the flag.
      if passes < maxPasses, isDirty(key: key, services: services) { continue }
      services.afterLastLook?()
      lock.release()
      // A contender that set the flag after the look above, and failed to lock before the release, is caught here.
      guard passes < maxPasses, isDirty(key: key, services: services),
        let again = FileLock.acquire(path: lockPath, timeout: 0)
      else { return .done }
      lock = again
    }
  }

  // MARK: - The dirty flag and the request kinds

  /// Sets `dirty` and leaves the kinds the caller's mode asks for (a busy sweep must not be forgotten as "something").
  private static func markDirty(key: String, mode: WorkerMode, services: WorkerServices) {
    let now = services.now()
    let outcome = services.store.update(key: key, create: nil, lockTimeout: 2) { record in
      var changed = !record.dirty
      record.dirty = true
      for kind in mode.implicitRequests(for: record, now: now) where !record.requests.contains(kind) {
        record.request(kind)
        changed = true
      }
      return changed
    }
    if case .busy = outcome { services.log.write("record busy: could not leave the dirty flag", key: key) }
  }

  private static func clearDirty(key: String, services: WorkerServices) {
    _ = services.store.update(key: key, create: nil) { record in
      guard record.dirty else { return false }
      record.dirty = false
      return true
    }
  }

  private static func isDirty(key: String, services: WorkerServices) -> Bool {
    if case .record(let record) = services.store.load(key: key) { return record.dirty }
    return false
  }

  /// A linked record with no pull request yet, with a branch and a repository to look it up by, active recently.
  static func wantsDiscovery(_ record: SessionRecord, now: Date) -> Bool {
    guard !record.ignored, record.link?.applied == true, record.prs.isEmpty, record.repository != nil,
      !GitProbe.isDefaultBranch(record.branch)
    else { return false }
    return now.timeIntervalSince(record.lastActivity) <= SessionLimits.discoveryWindow
  }

  // MARK: - One pass

  private static func pass(key: String, mode: WorkerMode, services: WorkerServices, index: PullRequestIndex) async {
    let log = services.log
    do { try AutomationReport.ensureManifest(layout: services.layout) } catch {
      log.write("cannot write the automation manifest: \(error)", key: key)
    }
    guard case .record(let first) = services.store.load(key: key) else {
      log.write("no record to work on", key: key)
      return
    }
    if first.ignored { return }
    if mode != .sweep { await refreshGitFacts(first, services: services) }

    var checkPullRequests = !pullRequestKinds(first, mode: mode, now: services.now()).isEmpty
    var waitedForRunDialog = false
    var observation = Observation()
    for _ in 0..<maxRounds {
      guard case .record(let record) = services.store.load(key: key), !record.ignored else { return }
      let board: Board
      do throws(TaskboardError) { board = try await services.board.readBoard() } catch {
        log.write("cannot read the board: \(error.message.string)", key: key)
        return
      }
      let context = PlannerContext(
        now: services.now(), otherPullRequests: index.others(excluding: key), checkPullRequests: checkPullRequests)
      let plan = Planner.plan(record: record, board: board, observation: observation, context: context)
      if plan.needsClassifier {
        // Gnome's Run dialog starts the thread first and records the `run` right after: give it a moment (this worker is
        // detached, the session does not wait), then look at the board again before a model call is spent.
        if !waitedForRunDialog, mode == .hook, record.threadId != nil, record.attempts == 0,
          services.runDialogGrace > 0
        {
          waitedForRunDialog = true
          log.write("waiting \(services.runDialogGrace) s for a run of this thread on the board", key: key)
          try? await Task.sleep(for: .seconds(services.runDialogGrace))
          continue
        }
        observation.classifierSeq = record.pendingSeq
        observation.classifier = await classify(record, board, services: services)
        continue
      }
      if plan.needsPullRequestCheck {
        let kinds = pullRequestKinds(record, mode: mode, now: services.now())
        let probed = await probePullRequests(record, kinds: kinds, index: index, services: services)
        observation.pullRequests = probed.observations
        observation.requestSeq = record.requestSeq
        observation.resolvedCandidates = probed.resolvedCandidates
        observation.refreshedOthers = probed.refreshedOthers
        continue
      }
      if plan.steps.isEmpty { return }
      let consumedPullRequests = observation.pullRequests != nil
      guard await execute(plan.steps, record: record, mode: mode, services: services) else { return }
      observation = Observation()
      if consumedPullRequests { checkPullRequests = false }
    }
  }

  /// The pull request checks this pass owes: what the record holds, plus what the mode asks for.
  private static func pullRequestKinds(_ record: SessionRecord, mode: WorkerMode, now: Date) -> Set<WorkRequest> {
    Set(record.requests + mode.implicitRequests(for: record, now: now)).filter(\.isPullRequestCheck)
  }

  /// The branch and repository, from git (and `gh` when the remote does not say), kept in the record (they are facts of
  /// the directory, not of any hook, so they survive a worktree that is deleted later).
  private static func refreshGitFacts(_ record: SessionRecord, services: WorkerServices) async {
    guard let cwd = record.cwd, SessionFiles.exists(cwd) else { return }
    var facts = await GitProbe.facts(cwd: cwd, locator: services.locator, base: services.environment)
    if facts.repository == nil, !GitProbe.isDefaultBranch(facts.branch) {
      facts.repository = await PullRequestProbe.repositoryName(
        cwd: cwd, locator: services.locator, base: services.environment)
    }
    guard facts.branch != record.branch || facts.repository != record.repository else {
      return
    }
    _ = services.store.update(key: record.key, create: nil) { current in
      guard current.cwd == cwd else { return false }
      var changed = false
      if current.branch != facts.branch {
        current.branch = facts.branch
        changed = true
      }
      if current.repository != facts.repository {
        current.repository = facts.repository
        changed = true
      }
      return changed
    }
  }

  private static func classify(_ record: SessionRecord, _ board: Board, services: WorkerServices) async
    -> ClassifierOutcome
  {
    let request = ClassifierRequest(
      prompt: record.pendingPrompt ?? "", agent: record.agent, repository: record.repository, branch: record.branch,
      taskLines: Classifier.taskLines(board: board))
    return await Classifier.run(
      request: request, argv: services.config.classifier, locator: services.locator, base: services.environment,
      directory: services.layout.sessionsDirectory)
  }

  // MARK: - Pull request probes

  struct Probed: Equatable, Sendable {
    var observations: [PullRequestObservation] = []
    var resolvedCandidates: [String] = []
    var refreshedOthers: [TrackedPullRequest] = []
  }

  /// What the session's pull requests look like now. A probe that fails is logged and answers nothing: no information is
  /// no edge. By URL: the tracked open ones and the candidates a tool call named. By repository and branch: `gh pr list`,
  /// from any directory. When a pull request has reached an end, the other open ones of the same task are looked at again
  /// by URL, so two merges that happen together are not each waiting for the other to be seen.
  private static func probePullRequests(
    _ record: SessionRecord, kinds: Set<WorkRequest>, index: PullRequestIndex, services: WorkerServices
  ) async -> Probed {
    var probed = Probed()
    let log = services.log
    func add(_ pull: PullRequestObservation) {
      if !probed.observations.contains(where: { $0.url == pull.url }) { probed.observations.append(pull) }
    }
    func view(_ url: String) async -> ProbeResult<PullRequestObservation> {
      let result = await PullRequestProbe.view(url: url, locator: services.locator, base: services.environment)
      if case .failed(let message) = result { log.write("gh pr view \(url): \(message)", key: record.key) }
      return result
    }

    if kinds.contains(.recheckByURL) {
      for pull in record.prs where pull.state.isOpen {
        if case .found(let observation) = await view(pull.url) { add(observation) }
      }
      for url in record.candidateURLs {
        switch await view(url) {
        case .found(let observation):
          probed.resolvedCandidates.append(url)
          if accepts(candidate: observation, for: record) {
            add(observation)
          } else {
            log.write("ignored \(url): not this session's pull request", key: record.key)
          }
        case .absent: probed.resolvedCandidates.append(url)
        case .failed: break
        }
      }
    }
    if kinds.contains(.probeBranch), let branch = record.branch, !GitProbe.isDefaultBranch(branch) {
      if let repository = record.repository {
        switch await PullRequestProbe.list(
          repository: repository, branch: branch, locator: services.locator, base: services.environment)
        {
        case .found(let list): for pull in sessionsPullRequests(in: list, record: record) { add(pull) }
        case .absent: break
        case .failed(let message): log.write("gh pr list (\(repository) \(branch)): \(message)", key: record.key)
        }
      }
    }
    await lookAgainAtSiblings(of: record, probed: &probed, index: index, view: view)
    return probed
  }

  /// Open pull requests of the branch, and the newest settled one when it is this session's (a branch name that is used
  /// again must not bring an old merged pull request back as news: an old one is a different session's, unless we have
  /// followed it already).
  static func sessionsPullRequests(in list: [PullRequestObservation], record: SessionRecord) -> [PullRequestObservation]
  {
    let list = list.filter { accepts(candidate: $0, for: record) }
    let open = list.filter { $0.state.isOpen }
    let settled = list.filter { !$0.state.isOpen }.max { $0.number < $1.number }
    var chosen = open
    if let settled, settledBelongsToSession(settled, record: record) { chosen.append(settled) }
    return chosen
  }

  private static func settledBelongsToSession(_ pull: PullRequestObservation, record: SessionRecord) -> Bool {
    if record.prs.contains(where: { $0.url == pull.url }) { return true }
    guard let created = pull.createdAt else { return false }
    return created >= record.createdAt.addingTimeInterval(-60)
  }

  /// A pull request a tool call named is the session's when it is in the session's repository, comes from the session's
  /// branch (when both are known) and, if it is already settled, was opened during the session.
  static func accepts(candidate pull: PullRequestObservation, for record: SessionRecord) -> Bool {
    guard let repository = record.repository, let branch = record.branch, !GitProbe.isDefaultBranch(branch),
      PullRequestURL.parse(pull.url) != nil, pull.head == branch,
      pull.headRepository?.lowercased() == repository.lowercased()
    else { return false }
    return pull.state.isOpen || settledBelongsToSession(pull, record: record)
  }

  /// A pull request of this task has just reached an end: the other open ones are looked at by URL before anything is
  /// decided (ADR 3). This record's own join the observation; those of other records only correct what the planner
  /// believes about them.
  private static func lookAgainAtSiblings(
    of record: SessionRecord, probed: inout Probed, index: PullRequestIndex,
    view: (String) async -> ProbeResult<PullRequestObservation>
  ) async {
    guard let link = record.link else { return }
    let ended = probed.observations.contains { observed in
      !observed.state.isOpen && record.prs.first(where: { $0.url == observed.url })?.state != observed.state
    }
    guard ended else { return }
    for pull in record.prs where pull.state.isOpen && !probed.observations.contains(where: { $0.url == pull.url }) {
      if case .found(let observation) = await view(pull.url) { probed.observations.append(observation) }
    }
    for other in index.others(excluding: record.key)[link.taskId] ?? [] where other.state.isOpen {
      if case .found(let observation) = await view(other.url) { probed.refreshedOthers.append(observation.tracked) }
    }
  }

  // MARK: - Applying a plan

  /// Applies the steps in order. A step's record update is made only after all of its commands succeeded; the first
  /// failure stops the pass (after the step's `onFailure`, when it has one). One run record per call that changed the board.
  private static func execute(
    _ steps: [PlanStep], record: SessionRecord, mode: WorkerMode, services: WorkerServices
  ) async -> Bool {
    let key = record.key
    var touches: [String: RunTouch] = [:]
    var order: [String] = []
    var summaries: [String] = []
    func finish() {
      guard !touches.isEmpty else { return }
      let tasks = order.compactMap { touches[$0] }
      let summary =
        summaries.isEmpty ? SessionTexts.updatedSummary(task: tasks[0].id) : summaries.joined(separator: " / ")
      do {
        try AutomationReport.append(
          RunRecord(at: services.now(), trigger: mode.trigger, summary: summary, tasks: tasks), layout: services.layout)
      } catch {
        services.log.write("cannot write the run record: \(error)", key: key)
      }
    }
    for step in steps {
      var createdID: String?
      var failure: String?
      for planned in step.commands {
        do throws(TaskboardError) {
          let result = try await services.board.apply(planned.command)
          var identifier = planned.taskID
          if case .addTask = planned.command {
            createdID = result.task?.id.raw.string
            identifier = createdID
          }
          if let identifier {
            let title = result.task?.title.value.string ?? ""
            let touch = RunTouch(
              id: identifier, title: title, action: planned.action, source: SessionTexts.runSource(agent: record.agent))
            if let existing = touches[identifier] {
              touches[identifier] = RunTouch(
                id: identifier, title: title,
                action: existing.action.rank >= touch.action.rank ? existing.action : touch.action,
                source: touch.source)
            } else {
              touches[identifier] = touch
              order.append(identifier)
            }
          }
        } catch {
          // Another worker completed the task between our read of the board and this write: the task is done, as intended.
          if case .completeTask = planned.command, case .alreadyCompleted = error {
            services.log.write("\(planned.taskID ?? "?") was completed by another worker", key: key)
            continue
          }
          failure = "\(planned.command.kindName): \(error.message.string)"
          break
        }
      }
      if let failure {
        services.log.write("board change failed (\(failure))", key: key)
        if let onFailure = step.onFailure { save(onFailure, key: key, createdID: nil, services: services) }
        finish()
        return false
      }
      if !step.update.isEmpty { save(step.update, key: key, createdID: createdID, services: services) }
      if !step.log.isEmpty { services.log.write(step.log, key: key) }
      if !step.summary.isEmpty {
        summaries.append(step.summary)
      } else if let createdID {
        summaries.append(SessionTexts.createdSummary(task: createdID))
      }
    }
    finish()
    return true
  }

  private static func save(_ update: RecordUpdate, key: String, createdID: String?, services: WorkerServices) {
    let outcome = services.store.update(key: key, create: nil, lockTimeout: 5) { record in
      let before = record
      update.apply(to: &record, createdTaskID: createdID)
      return record != before
    }
    switch outcome {
    case .busy: services.log.write("record busy: an update was not saved", key: key)
    case .failed(let message): services.log.write("record not saved: \(message)", key: key)
    case .saved, .unchanged: break
    }
  }
}

extension BoardCommand {
  /// For log lines.
  fileprivate var kindName: String {
    switch self {
    case .addTask: "addTask"
    case .updateTask: "updateTask"
    case .completeTask: "completeTask"
    case .addComment: "addComment"
    default: "command"
    }
  }
}
