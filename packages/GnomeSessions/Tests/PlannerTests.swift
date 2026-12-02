import Foundation
import JSCompat
import TaskboardCore
import Testing

@testable import GnomeSessions

// ADR 0005 sections 2 and 3 as tables: the planner is pure, so every row is a record, a board and an observation.

private func makeBoard(_ specs: [(String, Status)]) throws -> Board {
  var builder = BoardBuilder()
  for (title, status) in specs { try builder.add(title, status: status) }
  return builder.board
}

private func comments(_ plan: Plan) -> [String] {
  plan.commands.compactMap { if case .addComment(_, let body) = $0 { body.string } else { nil } }
}

private func statusChanges(_ plan: Plan) -> [String] {
  plan.commands.compactMap {
    if case .updateTask(_, let patch) = $0, let status = patch.status { status.string } else { nil }
  }
}

@Suite("Planner: deciding the ticket (ADR 0005 section 2)")
struct PlannerTicketTests {
  @Test(arguments: ["codex", "antigravity"])
  func runWithProviderSessionIDLinksTheLaunchingTicket(agent: String) throws {
    let record = makeRecord(key: agent + ":session", agent: agent, thread: nil)
      .withPrompt("[Gnome TB-1]\nCompare against TB-2")
    let plan = record.plan(try makeBoard([("current", .todo), ("reference", .todo)]))
    #expect(plan.steps.first?.update.link?.taskId == "TB-1")
    #expect(!plan.needsClassifier)
  }

  @Test func aLateAnswerCannotConsumeANewerPrompt() throws {
    let record = makeRecord().withPrompt("new work")
    let plan = record.plan(try makeBoard([]), Observation(classifierSeq: 0, classifier: .skip(reason: "old prompt")))
    #expect(plan.needsClassifier)
    #expect(plan.steps.isEmpty)
  }

  @Test func anIgnoredRecordPlansNothing() throws {
    var record = makeRecord().withPrompt("do it")
    record.ignored = true
    #expect(record.plan(try makeBoard([("a", .todo)])) == Plan())
  }

  @Test func aLinkNotYetAppliedMovesATodoTaskToInProgressAndLeavesOneComment() throws {
    var record = makeRecord().withPrompt("検索を速くして").linked(to: "TB-1", applied: false, via: .manual)
    record.branch = "feat/fast-search"
    record.repository = "taisei1989/gnome"
    let plan = record.plan(try makeBoard([("検索", .todo)]))
    #expect(statusChanges(plan) == ["in_progress"])
    let text = try #require(comments(plan).first)
    #expect(comments(plan).count == 1)
    #expect(text.contains("Claude Code"))
    #expect(text.contains("feat/fast-search"))
    #expect(text.contains("検索を速くして"))
    #expect(plan.steps.count == 1)
    #expect(plan.steps[0].update.markLinkApplied)
    #expect(plan.steps[0].update.clearPending == 1)
    // the status move comes before the comment: a retry after a failure never comments twice
    #expect(plan.commands.first.map { if case .updateTask = $0 { true } else { false } } == true)
  }

  @Test func backlogMovesToInProgressToo() throws {
    let plan = makeRecord().linked(to: "TB-1", applied: false).plan(try makeBoard([("a", .backlog)]))
    #expect(statusChanges(plan) == ["in_progress"])
  }

  @Test(arguments: [Status.inProgress, .inReview])
  func anotherOpenStatusGetsTheCommentOnly(status: Status) throws {
    let plan = makeRecord().linked(to: "TB-1", applied: false).plan(try makeBoard([("a", status)]))
    #expect(statusChanges(plan).isEmpty)
    #expect(comments(plan).count == 1)
  }

  @Test(arguments: [Status.done, .canceled, .duplicate])
  func aClosedTaskIsNeverMovedAndGetsNothing(status: Status) throws {
    let plan = makeRecord().linked(to: "TB-1", applied: false).plan(try makeBoard([("a", status)]))
    #expect(plan.commands.isEmpty)
    #expect(plan.steps.count == 1)  // the link is still recorded as applied
    #expect(plan.steps[0].update.markLinkApplied)
  }

  @Test func aLinkedTaskThatIsGoneFromTheBoardIsLeftAlone() throws {
    #expect(makeRecord().linked(to: "TB-9", applied: false).plan(try makeBoard([("a", .todo)])) == Plan())
    #expect(makeRecord().linked(to: "TB-9").plan(try makeBoard([("a", .todo)]), check: true) == Plan())
  }

  @Test func aTaskCarryingThisSessionsSourceIsLinkedWithoutAnyChange() throws {
    var builder = BoardBuilder()
    try builder.add("other", status: .todo)
    try builder.add("made by a worker that died", status: .inProgress, source: "t3-session:thr-1")
    let plan = makeRecord().withPrompt("again").plan(builder.board)
    #expect(plan.commands.isEmpty)
    #expect(plan.needsClassifier == false)
    #expect(plan.steps[0].update.link == SessionLink(taskId: "TB-2", via: .source, applied: true))
    #expect(plan.steps[0].update.clearPending == 1)
  }

  @Test func aRunOfThisThreadLinksTheTaskBeforeAnythingElse() throws {
    var builder = BoardBuilder()
    try builder.add("mentioned", status: .todo)
    try builder.add("started from the Run dialog", status: .inProgress)
    try builder.addRun(to: "TB-2", thread: "thr-1")
    let record = makeRecord().withPrompt("TB-1 please")
    let plan = record.plan(builder.board)
    #expect(plan.steps[0].update.link == SessionLink(taskId: "TB-2", via: .run, applied: true))
    #expect(plan.needsClassifier == false)
  }

  @Test func anOpenRunBeatsAClosedOne() throws {
    var builder = BoardBuilder()
    try builder.add("finished", status: .done)
    try builder.add("open", status: .inProgress)
    try builder.addRun(to: "TB-1", thread: "thr-1")
    try builder.addRun(to: "TB-2", thread: "thr-1")
    #expect(Planner.taskWithRun(builder.board, threadID: "thr-1")?.id.raw == "TB-2")
    #expect(Planner.taskWithRun(builder.board, threadID: "another") == nil)
  }

  @Test func exactlyOneOpenTaskNamedInThePromptLinksIt() throws {
    let plan = makeRecord().withPrompt("TB-2 の続きをやって").plan(try makeBoard([("a", .todo), ("b", .inProgress)]))
    #expect(plan.steps[0].update.link == SessionLink(taskId: "TB-2", via: .mention, applied: true))
    #expect(plan.needsClassifier == false)
    #expect(statusChanges(plan).isEmpty)  // already in progress: the comment only
  }

  @Test func theBranchNameCountsAndIsCaseInsensitive() throws {
    var record = makeRecord()
    record.branch = "feat/tb-1-search"
    let plan = record.plan(try makeBoard([("a", .todo)]))
    #expect(plan.steps[0].update.link == SessionLink(taskId: "TB-1", via: .mention, applied: true))
    #expect(statusChanges(plan) == ["in_progress"])
  }

  @Test func theSameTaskInThePromptAndTheBranchIsStillOne() throws {
    var record = makeRecord().withPrompt("TB-1 を直す")
    record.branch = "fix/TB-1"
    #expect(record.plan(try makeBoard([("a", .todo)])).steps[0].update.link?.taskId == "TB-1")
  }

  @Test func twoOpenTasksNamedMeansTheClassifierDecides() throws {
    let plan = makeRecord().withPrompt("TB-1 と TB-2 をまとめて").plan(try makeBoard([("a", .todo), ("b", .todo)]))
    #expect(plan.needsClassifier)
    #expect(plan.steps.isEmpty)
  }

  @Test func aClosedOrUnknownTaskNamedDoesNotCount() throws {
    let board = try makeBoard([("a", .done), ("b", .todo)])
    #expect(makeRecord().withPrompt("TB-1 は終わった。TB-7 もない").plan(board).needsClassifier)
    // one open and one closed: exactly one OPEN task is named
    #expect(makeRecord().withPrompt("TB-1 の続きで TB-2 を").plan(board).steps[0].update.link?.taskId == "TB-2")
  }

  @Test(arguments: ["XTB-1", "TB-1x", "TB-", "TB-abc", "tab-1", "notTB-1"])
  func lookalikesAreNotReferences(text: String) {
    #expect(Planner.taskReferences(in: text).isEmpty)
  }

  @Test func referencesAreFoundWhereverTheyAre() {
    #expect(Planner.taskReferences(in: "feat/TB-12-foo, tb-3. (TB-12) TB-007_x") == ["TB-12", "TB-3", "TB-007"])
  }

  // MARK: the classifier

  @Test func theClassifierIsAskedForAPendingPromptWhileAttemptsRemain() throws {
    let board = try makeBoard([("a", .todo)])
    #expect(makeRecord().withPrompt("何か").plan(board).needsClassifier)
    var spent = makeRecord().withPrompt("何か")
    spent.attempts = SessionLimits.maxClassifierAttempts
    #expect(spent.plan(board) == Plan())
    #expect(makeRecord().plan(board) == Plan())  // no prompt, nothing to classify
  }

  @Test func aClassifierLinkToAnOpenTaskIsTheLinkEdge() throws {
    let plan = makeRecord().withPrompt("検索").plan(
      try makeBoard([("検索", .todo)]), Observation(classifierSeq: 1, classifier: .link("TB-1")))
    #expect(plan.steps[0].update.link == SessionLink(taskId: "TB-1", via: .classifier, applied: true))
    #expect(statusChanges(plan) == ["in_progress"])
    #expect(comments(plan).count == 1)
  }

  @Test(arguments: ["TB-9", "TB-1", "not an id"])
  func aClassifierLinkToAnUnknownOrClosedTaskIsAFailureThatConsumesTheAttempt(id: String) throws {
    let plan = makeRecord().withPrompt("検索").plan(
      try makeBoard([("終わった", .done)]), Observation(classifierSeq: 1, classifier: .link(id)))
    #expect(plan.commands.isEmpty)
    #expect(plan.steps.count == 1)
    #expect(plan.steps[0].update.link == nil)
    #expect(plan.steps[0].update.attemptsDelta == 1)
    #expect(plan.steps[0].update.clearPending == 1)
  }

  @Test func aClassifierCreateAddsAnInProgressTaskWithTheSourceAndAQuotedPrompt() throws {
    var record = makeRecord().withPrompt("検索を速くしたい\n二行目")
    record.repository = "taisei1989/gnome"
    record.branch = "feat/search"
    let plan = record.plan(
      try makeBoard([]), Observation(classifierSeq: 1, classifier: .create(title: "検索を速くする", description: "インデックスを見直す"))
    )
    let command = try #require(plan.steps.first?.commands.first)
    guard case .addTask(let new) = command.command else { Issue.record("not an addTask"); return }
    #expect(command.action == .added)
    #expect(command.taskID == nil)
    #expect(new.title == "検索を速くする")
    #expect(new.status == Status.inProgress.id)
    #expect(new.source == "t3-session:thr-1")
    let description = try #require(new.description?.string)
    #expect(description.hasPrefix("インデックスを見直す"))
    #expect(description.contains("taisei1989/gnome"))
    #expect(description.contains("feat/search"))
    #expect(description.contains("> 検索を速くしたい\n> 二行目"))
    #expect(plan.steps[0].update.linkCreatedTask)
    #expect(plan.steps[0].update.link?.via == .created)
    // a create that cannot be carried out still consumes the attempt
    #expect(plan.steps[0].onFailure?.attemptsDelta == 1)
  }

  @Test func aSkipAndAFailureEachConsumeOneAttemptAndNothingIsCreated() throws {
    let board = try makeBoard([("a", .todo)])
    for outcome in [ClassifierOutcome.skip(reason: "質問"), .failure("timed out")] {
      let plan = makeRecord().withPrompt("これは何？").plan(board, Observation(classifierSeq: 1, classifier: outcome))
      #expect(plan.commands.isEmpty)
      #expect(plan.steps[0].update.attemptsDelta == 1)
      #expect(plan.steps[0].update.clearPending == 1)
      #expect(plan.steps[0].update.link == nil)
    }
  }

  @Test func theNoSessionIsNeverCreatedTwice() throws {
    // the worker dies after the write and before saving the record: the next pass finds the task by its source
    var builder = BoardBuilder()
    try builder.add("検索を速くする", status: .inProgress, source: "t3-session:thr-1")
    let plan = makeRecord().withPrompt("検索を速くしたい").plan(
      builder.board, Observation(classifierSeq: 1, classifier: .create(title: "検索を速くする", description: "")))
    #expect(plan.commands.isEmpty)
    #expect(plan.steps[0].update.link?.taskId == "TB-1")
  }

  @Test func theFallbackSourceUsesTheRecordKeyWhenThereIsNoThread() {
    #expect(makeRecord(key: "t3:abc").taskSource == "t3-session:abc")
    #expect(makeRecord(key: "codex:sess-1", thread: nil).taskSource == "t3-session:codex:sess-1")
  }
}

@Suite("Planner: status follows observed edges (ADR 0005 section 3)")
struct PlannerEdgeTests {
  private let url = "https://github.com/o/r/pull/5"
  private let now = Date(timeIntervalSince1970: 1_800_100_000)

  private func linked(_ prs: [PullRequestObservation] = []) -> SessionRecord {
    var record = makeRecord().linked(to: "TB-1")
    record.prs = prs.map(\.tracked)
    record.request(.probeBranch)
    return record
  }

  private func observe(
    _ record: SessionRecord, _ status: Status, _ prs: [PullRequestObservation], others: [String: Set<String>] = [:]
  ) throws -> Plan {
    record.plan(
      try makeBoard([("task", status)]), Observation(pullRequests: prs), now: now, others: openOthers(others),
      check: true)
  }

  @Test func theCheckIsRequestedUntilItHasAnObservation() throws {
    let plan = linked().plan(try makeBoard([("a", .inProgress)]), check: true)
    #expect(plan.needsPullRequestCheck)
    #expect(plan.steps.isEmpty)
    #expect(linked().plan(try makeBoard([("a", .inProgress)]), check: false) == Plan())
  }

  // PR appears

  @Test(arguments: [Status.backlog, .todo, .inProgress])
  func aNonDraftPullRequestAppearingLinksItAndMovesTheTaskToReview(status: Status) throws {
    let plan = try observe(linked(), status, [pull(5, .open)])
    #expect(plan.commands == [.updateTask("TB-1", TaskPatch(status: Status.inReview.id, addLinks: [JSString(url)]))])
    #expect(plan.steps[0].update.upsertPullRequests == [pull(5, .open).tracked])
  }

  @Test func aTaskAlreadyInReviewOnlyGetsTheLink() throws {
    let plan = try observe(linked(), .inReview, [pull(5, .open)])
    #expect(plan.commands == [.updateTask("TB-1", TaskPatch(addLinks: [JSString(url)]))])
  }

  @Test func aDraftPullRequestOnlyGetsTheLink() throws {
    let plan = try observe(linked(), .inProgress, [pull(5, .draft)])
    #expect(plan.commands == [.updateTask("TB-1", TaskPatch(addLinks: [JSString(url)]))])
  }

  @Test(arguments: [Status.done, .canceled, .duplicate])
  func aClosedTaskGetsNoCommandAtAllButTheStateIsStillRemembered(status: Status) throws {
    for state in [PullRequestState.open, .draft, .merged] {
      let plan = try observe(linked(), status, [pull(5, state)])
      #expect(plan.commands.isEmpty, "\(status) \(state)")
      #expect(plan.steps[0].update.upsertPullRequests == [pull(5, state).tracked])
    }
  }

  // draft -> ready

  @Test(arguments: [Status.backlog, .todo, .inProgress])
  func aPullRequestBecomingReadyMovesTheTaskToReview(status: Status) throws {
    let plan = try observe(linked([pull(5, .draft)]), status, [pull(5, .open)])
    #expect(plan.commands == [.updateTask("TB-1", .status(.inReview))])
  }

  @Test func readyDoesNotFightATaskThatIsAlreadyInReviewOrClosed() throws {
    #expect(try observe(linked([pull(5, .draft)]), .inReview, [pull(5, .open)]).commands.isEmpty)
    #expect(try observe(linked([pull(5, .draft)]), .done, [pull(5, .open)]).commands.isEmpty)
  }

  @Test func aReopenedPullRequestMovesTheTaskBackToReview() throws {
    let plan = try observe(linked([pull(5, .closed)]), .inProgress, [pull(5, .open)])
    #expect(plan.commands == [.updateTask("TB-1", .status(.inReview))])
    #expect(try observe(linked([pull(5, .closed)]), .inProgress, [pull(5, .draft)]).commands.isEmpty)
  }

  // merged

  @Test func aMergeCompletesTheTaskWithAReport() throws {
    let plan = try observe(linked([pull(5, .open)]), .inReview, [pull(5, .merged, title: "検索を速くする")])
    #expect(plan.commands == [.completeTask("TB-1", report: JSString("PR #5 がマージされました: \(url)\n\n検索を速くする"))])
    #expect(plan.commands.count == 1)
    #expect(plan.steps[0].commands[0].action == .completed)
  }

  @Test func aMergeCompletesFromAnyOpenStatus() throws {
    for status in [Status.backlog, .todo, .inProgress, .inReview] {
      let plan = try observe(linked([pull(5, .open)]), status, [pull(5, .merged)])
      #expect(plan.commands.count == 1, "\(status)")
    }
  }

  @Test func aMergeIsNotACompletionWhileAnotherTrackedPullRequestIsOpen() throws {
    let record = linked([pull(5, .open), pull(6, .open)])
    #expect(try observe(record, .inReview, [pull(5, .merged)]).commands.isEmpty)
    // ... a draft counts as open too
    #expect(try observe(linked([pull(5, .open), pull(6, .draft)]), .inReview, [pull(5, .merged)]).commands.isEmpty)
    // ... and the second merge completes it
    var afterFirst = record
    afterFirst.prs = [pull(5, .merged).tracked, pull(6, .open).tracked]
    #expect(try observe(afterFirst, .inReview, [pull(6, .merged)]).commands.count == 1)
  }

  @Test func bothPullRequestsMergingInOnePassCompleteOnce() throws {
    let plan = try observe(linked([pull(5, .open), pull(6, .open)]), .inReview, [pull(5, .merged), pull(6, .merged)])
    let completions = plan.commands.filter { if case .completeTask = $0 { true } else { false } }
    #expect(completions.count == 1)
  }

  @Test func anotherRecordsOpenPullRequestOfTheSameTaskBlocksTheCompletion() throws {
    let others = ["TB-1": Set(["https://github.com/o/r/pull/9"])]
    #expect(try observe(linked([pull(5, .open)]), .inReview, [pull(5, .merged)], others: others).commands.isEmpty)
    // another record's open pull request of ANOTHER task does not
    #expect(
      try observe(linked([pull(5, .open)]), .inReview, [pull(5, .merged)], others: ["TB-2": ["https://x/9"]])
        .commands.count == 1)
    // and a record that tracks THIS pull request as open (it has not looked yet) does not block its own merge
    #expect(
      try observe(linked([pull(5, .open)]), .inReview, [pull(5, .merged)], others: ["TB-1": [url]]).commands.count == 1)
  }

  @Test func aPullRequestFirstSeenAlreadyMergedIsLinkedAndCompletes() throws {
    let plan = try observe(linked(), .inProgress, [pull(5, .merged)])
    #expect(plan.commands.count == 2)
    #expect(plan.commands[0] == .updateTask("TB-1", TaskPatch(addLinks: [JSString(url)])))
    guard case .completeTask("TB-1", _) = plan.commands[1] else { Issue.record("no completion"); return }
  }

  @Test func aMergedTaskThatIsAlreadyDoneIsNotCompletedAgain() throws {
    #expect(try observe(linked([pull(5, .open)]), .done, [pull(5, .merged)]).commands.isEmpty)
  }

  @Test func aMergedPullRequestIsTerminal() throws {
    #expect(try observe(linked([pull(5, .merged)]), .inReview, [pull(5, .open)]).commands.isEmpty)
  }

  // closed unmerged

  @Test func aPullRequestClosedUnmergedSendsAnInReviewTaskBackToInProgress() throws {
    for before in [PullRequestState.open, .draft] {
      let plan = try observe(linked([pull(5, before)]), .inReview, [pull(5, .closed)])
      #expect(plan.commands == [.updateTask("TB-1", .status(.inProgress))])
    }
  }

  @Test func closedUnmergedLeavesATaskThatIsNotInReviewAlone() throws {
    for status in [Status.todo, .inProgress, .done] {
      #expect(try observe(linked([pull(5, .open)]), status, [pull(5, .closed)]).commands.isEmpty, "\(status)")
    }
  }

  @Test func closedUnmergedDoesNothingWhileAnotherPullRequestIsOpen() throws {
    #expect(try observe(linked([pull(5, .open), pull(6, .open)]), .inReview, [pull(5, .closed)]).commands.isEmpty)
    #expect(
      try observe(linked([pull(5, .open)]), .inReview, [pull(5, .closed)], others: ["TB-1": ["https://x/9"]]).commands
        .isEmpty)
  }

  // edge, not level

  @Test func anUnchangedPullRequestIsNoEdgeEvenWhenTheOwnerMovedTheTask() throws {
    // the record holds #5 as open; the owner has since dragged the task back to Todo: it is not fought
    let plan = try observe(linked([pull(5, .open)]), .todo, [pull(5, .open)])
    #expect(plan.commands.isEmpty)
    #expect(plan.steps.count == 1)  // only the bookkeeping
  }

  @Test func openToDraftIsRememberedWithoutACommand() throws {
    let plan = try observe(linked([pull(5, .open)]), .inReview, [pull(5, .draft)])
    #expect(plan.commands.isEmpty)
    #expect(plan.steps[0].update.upsertPullRequests == [pull(5, .draft).tracked])
  }

  @Test func theCheckIsAlwaysAnsweredAndTheThrottleRestarts() throws {
    let plan = try observe(linked(), .inProgress, [])
    #expect(plan.commands.isEmpty)
    let last = try #require(plan.steps.last)
    #expect(last.update.clearRequests == [.probeBranch, .recheckByURL])
    #expect(last.update.clearRequestsAtSeq == linked().requestSeq)
    #expect(last.update.lastPRCheck == now)
  }

  @Test func theLinkEdgeComesBeforeAnyPullRequestEdge() throws {
    var record = makeRecord().linked(to: "TB-1", applied: false)
    record.request(.probeBranch)
    let plan = record.plan(try makeBoard([("a", .todo)]), Observation(pullRequests: [pull(5, .open)]), check: true)
    #expect(plan.steps.count == 1)
    #expect(plan.steps[0].update.markLinkApplied)
    #expect(plan.needsPullRequestCheck == false)
  }
}

@Suite("RecordUpdate")
struct RecordUpdateTests {
  @Test func aCreatedTasksIdIsFilledInAndTheLinkIsMadeAppliedAndTheQueueCleared() {
    var record = makeRecord().withPrompt("x")
    RecordUpdate(link: SessionLink(taskId: "", via: .created, applied: true), linkCreatedTask: true, clearPending: 1)
      .apply(to: &record, createdTaskID: "TB-9")
    #expect(record.link == SessionLink(taskId: "TB-9", via: .created, applied: true))
    #expect(record.pendingPrompt == nil)
  }

  @Test func aNewerPromptIsNotClearedByAnOlderUpdate() {
    var record = makeRecord().withPrompt("first")
    record.pendingPrompt = "second"
    record.pendingSeq = 2
    RecordUpdate(attemptsDelta: 1, clearPending: 1, lastOutcome: "skip").apply(to: &record)
    #expect(record.pendingPrompt == "second")
    #expect(record.attempts == 1)
    #expect(record.lastOutcome == "skip")
  }

  @Test func pullRequestsAreUpsertedByURL() {
    var record = makeRecord()
    RecordUpdate(upsertPullRequests: [pull(5, .open).tracked]).apply(to: &record)
    RecordUpdate(upsertPullRequests: [pull(5, .merged).tracked, pull(6, .draft).tracked]).apply(to: &record)
    #expect(record.prs.map(\.number) == [5, 6])
    #expect(record.prs[0].state == .merged)
  }

  @Test func theEmptyUpdateChangesNothing() {
    var record = makeRecord().withPrompt("x")
    let before = record
    #expect(RecordUpdate().isEmpty)
    RecordUpdate().apply(to: &record)
    #expect(record == before)
  }
}
