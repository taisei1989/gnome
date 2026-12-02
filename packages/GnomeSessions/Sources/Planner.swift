// The planner: PURE. A session record, a board snapshot and what the worker observed (the classifier's answer, the pull
// requests `gh` reported) go in; the board commands to apply and the record updates to make come out, as steps.
// No clock, no file, no process: `now` and everything else is an input, so ADR 0005 sections 2 and 3 are a table of tests.
//
//   section 2  deciding the ticket: already linked -> the task carries this session's `source` -> a `run` of this thread
//              -> exactly one open `TB-n` in the prompt or branch -> the classifier (link / create / skip / failure)
//   section 3  status follows observed EDGES (a state that differs from the one the record holds), never a level:
//              an owner who moves a ticket by hand is not fought on every turn, and a closed task is never moved.
//
// The worker applies a step's commands in order and, only when all of them succeeded, its record update; it then plans
// again on the fresh board and record (a `create` is followed by the pull-request edges in the next round).

internal import Foundation
internal import JSCompat
internal import TaskboardCore

enum ChangeAction: String, Sendable {
  case added
  case updated
  case completed

  /// When one pass touches a task several ways, the report keeps the strongest.
  var rank: Int {
    switch self {
    case .added: 2
    case .completed: 1
    case .updated: 0
    }
  }
}

struct PlannedCommand: Equatable, Sendable {
  var command: BoardCommand
  /// The task the command changes; nil for `addTask` (the id exists only after the write).
  var taskID: String?
  var action: ChangeAction
}

struct PlanStep: Equatable, Sendable {
  var commands: [PlannedCommand] = []
  /// Applied to the record after every command succeeded.
  var update = RecordUpdate()
  /// Applied instead when a command failed and the step must not be retried forever (a classifier answer that cannot be
  /// carried out consumes its attempt).
  var onFailure: RecordUpdate?
  /// One line for the run record (Japanese); empty when the step changes nothing worth reporting.
  var summary = ""
  /// One line for hook.log.
  var log = ""
}

struct Plan: Equatable, Sendable {
  var steps: [PlanStep] = []
  /// Nothing more can be decided without the classifier's answer.
  var needsClassifier = false
  /// Nothing more can be decided without asking `gh` about the session's pull requests.
  var needsPullRequestCheck = false
}

/// What the worker learned since the record was read.
struct Observation: Equatable, Sendable {
  var classifierSeq: Int?
  var classifier: ClassifierOutcome?
  /// nil: not probed. A probe that failed or found nothing is an empty list (no information is no edge).
  var pullRequests: [PullRequestObservation]?
  /// The record's `requestSeq` when the probe began: the answer clears only the requests made before it.
  var requestSeq: Int?
  /// Candidate URLs the probe resolved (adopted into `pullRequests`, rejected, or gone).
  var resolvedCandidates: [String] = []
  /// Pull requests of OTHER records of this task that the worker looked at again by URL, because one of this task's
  /// pull requests just reached an end (merged or closed): they win over what the other records hold.
  var refreshedOthers: [TrackedPullRequest] = []
}

struct PlannerContext: Sendable {
  var now: Date
  /// Pull requests tracked by OTHER records, per task id (ADR 3: a merge completes the task only when no other tracked
  /// PR of that task is open, across records, and a closed one completes it when another is merged).
  var otherPullRequests: [String: [TrackedPullRequest]] = [:]
  /// This pass is meant to look at pull requests (a hook found it due, or it is the sweep).
  var checkPullRequests = false
}

enum Planner {
  static func plan(record: SessionRecord, board: Board, observation: Observation, context: PlannerContext) -> Plan {
    if record.ignored { return Plan() }
    guard let link = record.link else { return decideTicket(record, board, observation) }
    guard let task = board.task(id: JSString(link.taskId)) else { return Plan() }  // deleted: leave it alone
    if !link.applied { return Plan(steps: [linkedStep(task, record: record, link: link, adopting: false)]) }
    return pullRequestEdges(record, task, observation, context)
  }

  // MARK: - Section 2: deciding the ticket

  private static func decideTicket(_ record: SessionRecord, _ board: Board, _ observation: Observation) -> Plan {
    // A task that already carries this session's source: a worker that created it and died before saving the record.
    let source = JSString(record.taskSource)
    if let task = board.tasks.first(where: { $0.source?.value == source }) {
      var step = PlanStep()
      step.update = RecordUpdate(
        link: SessionLink(taskId: task.id.raw.string, via: .source, applied: true), clearPending: pendingToClear(record)
      )
      step.log = "linked \(task.id.raw.string) (source \(record.taskSource) already on the board)"
      return Plan(steps: [step])
    }
    // Started from Gnome's Run dialog: a `run` with this thread id.
    if let thread = record.threadId, let task = taskWithRun(board, threadID: thread) {
      return Plan(steps: [
        linkedStep(
          task, record: record, link: SessionLink(taskId: task.id.raw.string, via: .run, applied: true), adopting: true)
      ])
    }
    // Run attaches the ticket even when a provider exposes only its own session ID.
    if let line = record.pendingPrompt?.split(separator: "\n", maxSplits: 1).first, line.hasPrefix("[Gnome "),
      let id = taskReferences(in: String(line)).first, line == "[Gnome " + id + "]",
      let task = board.task(id: JSString(id))
    {
      return Plan(steps: [
        linkedStep(task, record: record, link: SessionLink(taskId: id, via: .mention, applied: true), adopting: true)
      ])
    }
    // Exactly one `TB-n` naming an open task in the prompt or the branch name.
    let named = openTasks(named: [record.pendingPrompt, record.branch], in: board)
    if named.count == 1, let task = named.first {
      return Plan(steps: [
        linkedStep(
          task, record: record, link: SessionLink(taskId: task.id.raw.string, via: .mention, applied: true),
          adopting: true)
      ])
    }
    // The classifier, for a prompt that is still waiting and while attempts remain.
    guard record.attempts < SessionLimits.maxClassifierAttempts, record.pendingPrompt != nil else { return Plan() }
    guard observation.classifierSeq == record.pendingSeq, let outcome = observation.classifier else {
      return Plan(needsClassifier: true)
    }
    return Plan(steps: [classifierStep(outcome, record, board)])
  }

  private static func classifierStep(_ outcome: ClassifierOutcome, _ record: SessionRecord, _ board: Board) -> PlanStep
  {
    func consumed(_ outcomeText: String) -> RecordUpdate {
      RecordUpdate(attemptsDelta: 1, clearPending: record.pendingSeq, lastOutcome: outcomeText)
    }
    switch outcome {
    case .link(let id):
      guard let task = board.task(id: JSString(id)), !task.status.isClosed else {
        var step = PlanStep()
        step.update = consumed("the classifier named \(id), which is not an open task")
        step.log = "classifier failure: \(id) is unknown or closed (attempt \(record.attempts + 1))"
        return step
      }
      var step = linkedStep(
        task, record: record, link: SessionLink(taskId: task.id.raw.string, via: .classifier, applied: true),
        adopting: true)
      step.log = "linked \(task.id.raw.string) (classifier)"
      return step
    case .create(let title, let description):
      var step = PlanStep()
      let prompt = String((record.pendingPrompt ?? "").prefix(SessionLimits.descriptionPromptCharacters))
      let text = SessionTexts.createdDescription(
        summary: description, agent: record.agent, repository: record.repository, branch: record.branch,
        threadId: record.threadId, prompt: prompt)
      let new = NewTask(
        title: JSString(title), description: JSString(text), status: Status.inProgress.id,
        source: JSString(record.taskSource))
      step.commands = [PlannedCommand(command: .addTask(new), taskID: nil, action: .added)]
      step.update = RecordUpdate(
        link: SessionLink(taskId: "", via: .created, applied: true), linkCreatedTask: true,
        clearPending: record.pendingSeq)
      step.onFailure = consumed("could not create the ticket")
      step.log = "created a ticket (classifier): \(title)"
      return step
    case .skip(let reason):
      var step = PlanStep()
      step.update = consumed("skip: \(reason)")
      step.log = "skipped (attempt \(record.attempts + 1)/\(SessionLimits.maxClassifierAttempts)): \(reason)"
      return step
    case .failure(let message):
      var step = PlanStep()
      step.update = consumed("failed: \(message)")
      step.log =
        "classifier failure (attempt \(record.attempts + 1)/\(SessionLimits.maxClassifierAttempts)): \(message)"
      return step
    }
  }

  /// Tying the session to an existing task (ADR 3, first two rows): backlog / todo moves to In Progress, and one comment
  /// names the agent, branch and prompt; another open status gets the comment only; a closed task gets nothing.
  private static func linkedStep(_ task: BoardTask, record: SessionRecord, link: SessionLink, adopting: Bool)
    -> PlanStep
  {
    var step = PlanStep()
    let id = task.id.raw
    var changed = false
    if task.status.isUnstarted {
      step.commands.append(
        PlannedCommand(command: .updateTask(id, .status(.inProgress)), taskID: id.string, action: .updated))
      changed = true
    }
    if !task.status.isClosed {
      let prompt = (record.pendingPrompt ?? record.lastPrompt).map {
        String(flatten($0).prefix(SessionLimits.quotedPromptCharacters))
      }
      let body = SessionTexts.startedComment(
        agent: record.agent, repository: record.repository, branch: record.branch, prompt: prompt)
      step.commands.append(
        PlannedCommand(command: .addComment(id, body: JSString(body)), taskID: id.string, action: .updated))
      changed = true
    }
    if adopting {
      step.update = RecordUpdate(link: link, clearPending: pendingToClear(record))
    } else {
      step.update = RecordUpdate(markLinkApplied: true, clearPending: pendingToClear(record))
    }
    if changed { step.summary = SessionTexts.linkedSummary(task: id.string, agent: record.agent) }
    step.log = "linked \(id.string) (\(link.via.rawValue))"
    return step
  }

  private static func pendingToClear(_ record: SessionRecord) -> Int? {
    record.pendingPrompt == nil ? nil : record.pendingSeq
  }

  /// A task whose timeline has a `run` of this T3 thread (the thread was started from Gnome's Run dialog). An open task
  /// wins over a closed one.
  static func taskWithRun(_ board: Board, threadID: String) -> BoardTask? {
    let thread = JSString(threadID)
    let matches = board.tasks.filter { $0.timeline.hasRun(threadId: thread) }
    return matches.first { !$0.status.isClosed } ?? matches.first
  }

  /// The open tasks named by a `TB-n` in `texts`. Several distinct names that all exist are several tasks: no match.
  static func openTasks(named texts: [String?], in board: Board) -> [BoardTask] {
    var seen: [String] = []
    var tasks: [BoardTask] = []
    for text in texts {
      for reference in taskReferences(in: text ?? "") where !seen.contains(reference) {
        seen.append(reference)
        if let task = board.task(id: JSString(reference)), !task.status.isClosed { tasks.append(task) }
      }
    }
    return tasks
  }

  /// `TB-<n>` (any case: branch names are lower case) as a word: not glued to a letter or digit before, not to a letter
  /// after. Distinct, in order of appearance, spelled `TB-n`.
  static func taskReferences(in text: String) -> [String] {
    let scalars = Array(text.unicodeScalars)
    func isWordCharacter(_ scalar: Unicode.Scalar) -> Bool { CharacterSet.alphanumerics.contains(scalar) }
    var found: [String] = []
    var index = 0
    while index + 3 < scalars.count {
      let first = scalars[index]
      guard first == "T" || first == "t", scalars[index + 1] == "B" || scalars[index + 1] == "b",
        scalars[index + 2] == "-", index == 0 || !isWordCharacter(scalars[index - 1])
      else {
        index += 1
        continue
      }
      var end = index + 3
      var digits = ""
      while end < scalars.count, scalars[end].isASCII, scalars[end].properties.numericType != nil {
        digits.unicodeScalars.append(scalars[end])
        end += 1
      }
      let followedByLetter = end < scalars.count && CharacterSet.letters.contains(scalars[end])
      if !digits.isEmpty, digits.count <= 9, !followedByLetter {
        let reference = "TB-" + digits
        if !found.contains(reference) { found.append(reference) }
      }
      index = max(end, index + 1)
    }
    return found
  }

  static func flatten(_ text: String) -> String {
    text.split(whereSeparator: { $0.isNewline }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
      .joined(separator: " ")
  }

  // MARK: - Section 3: pull request edges

  private enum Transition: Equatable {
    case appeared(PullRequestState)
    case ready
    case reopened(PullRequestState)
    case merged
    case closed
  }

  /// The edge between what the record held and what `gh` says now; nil when nothing the board cares about changed.
  private static func transition(from old: PullRequestState?, to new: PullRequestState) -> Transition? {
    guard let old else { return .appeared(new) }
    if old == new || old == .merged { return nil }
    switch (old, new) {
    case (_, .merged): return .merged
    case (.draft, .open): return .ready
    case (.closed, .open), (.closed, .draft): return .reopened(new)
    case (.draft, .closed), (.open, .closed): return .closed
    default: return nil  // open -> draft: remembered, not an edge
    }
  }

  private static func pullRequestEdges(
    _ record: SessionRecord, _ task: BoardTask, _ observation: Observation, _ context: PlannerContext
  ) -> Plan {
    guard let observed = observation.pullRequests else {
      return Plan(needsPullRequestCheck: context.checkPullRequests)
    }
    var steps: [PlanStep] = []
    var working = record.prs
    var status = task.status
    let id = task.id.raw
    // What the other records hold, with whatever the worker has looked at again by URL on top.
    var others = context.otherPullRequests[id.string] ?? []
    for fresh in observation.refreshedOthers {
      if let index = others.firstIndex(where: { $0.url == fresh.url }) {
        others[index] = fresh
      } else {
        others.append(fresh)
      }
    }
    let otherOpen = Set(others.filter { $0.state.isOpen }.map(\.url))

    for pull in observed {
      let old = working.first { $0.url == pull.url }
      let tracked = pull.tracked
      let edge = transition(from: old?.state, to: pull.state)
      if old == tracked { continue }
      working.removeAll { $0.url == pull.url }
      working.append(tracked)
      var step = PlanStep()
      step.update = RecordUpdate(upsertPullRequests: [tracked])
      step.log = "PR #\(pull.number) \(old.map { "\($0.state.rawValue) -> " } ?? "")\(pull.state.rawValue)"
      guard let edge else {
        steps.append(step)
        continue
      }
      func update(_ patch: TaskPatch, _ summary: String) {
        step.commands.append(PlannedCommand(command: .updateTask(id, patch), taskID: id.string, action: .updated))
        step.summary = summary
      }
      func pushesToReview() -> Bool { status.isUnstarted || status == .inProgress }
      /// ADR 3: completes only when no other tracked pull request of this task is open (this record's, then the others').
      func nothingElseOpen() -> Bool {
        let mine = working.filter { $0.url != pull.url && $0.state.isOpen }.map(\.url)
        return Set(mine).union(otherOpen).subtracting([pull.url]).isEmpty
      }
      /// Some other tracked pull request of this task (in this record, then the others') that is merged.
      func mergedElsewhere() -> TrackedPullRequest? {
        working.first { $0.url != pull.url && $0.state == .merged } ?? others.first { $0.state == .merged }
      }
      func complete(for merged: TrackedPullRequest) {
        guard !status.isClosed, nothingElseOpen() else { return }
        let report = SessionTexts.mergedReport(number: merged.number, url: merged.url, title: merged.title)
        step.commands.append(
          PlannedCommand(command: .completeTask(id, report: JSString(report)), taskID: id.string, action: .completed))
        step.summary = SessionTexts.mergedSummary(task: id.string, number: merged.number)
        status = .done
      }

      switch edge {
      case .appeared(let state):
        // addLinks; a non-draft pull request also moves backlog / todo / in_progress to in_review (one write).
        if !status.isClosed {
          var patch = TaskPatch(addLinks: [JSString(pull.url)])
          var summary = SessionTexts.pullRequestLinkedSummary(task: id.string, number: pull.number)
          if state == .open, pushesToReview() {
            patch.status = Status.inReview.id
            summary = SessionTexts.inReviewSummary(task: id.string, number: pull.number)
            status = .inReview
          }
          update(patch, summary)
        }
        if state == .merged { complete(for: tracked) }
      case .ready, .reopened(.open):
        if pushesToReview() {
          update(.status(.inReview), SessionTexts.readySummary(task: id.string, number: pull.number))
          status = .inReview
        }
      case .reopened:
        break
      case .merged:
        complete(for: tracked)
      case .closed:
        // Closed unmerged, with no other pull request open: when another one of the task was merged the work is done (a
        // closed one beside a merged one never un-does it); else an In Review task goes back to In Progress.
        if nothingElseOpen() {
          if let merged = mergedElsewhere() {
            complete(for: merged)
          } else if status == .inReview {
            update(.status(.inProgress), SessionTexts.closedSummary(task: id.string, number: pull.number))
            status = .inProgress
          }
        }
      }
      steps.append(step)
    }
    // The check itself is an observation: the requests made before it are answered, the candidates it resolved forgotten
    // and the throttle restarts, whatever was found.
    var answered = RecordUpdate()
    answered.clearRequests = [.probeBranch, .recheckByURL]
    answered.clearRequestsAtSeq = observation.requestSeq ?? record.requestSeq
    answered.resolveCandidates = observation.resolvedCandidates
    answered.lastPRCheck = context.now
    steps.append(PlanStep(update: answered, log: "pull request check: \(observed.count) found"))
    return Plan(steps: steps)
  }
}
