import Foundation
import JSCompat
import TaskboardCore
import TaskboardStore
import Testing

@testable import GnomeSessions

// The worker end to end: a temp board (never the live one), a fake `gh`, `git` and classifier (scripts found through the
// tool directories), and a real `TaskboardStore` underneath. What the pure planner decides is in PlannerTests; these
// prove the worker applies it: the board changes, the record updates, the run records, and what it never does.

let pullURL = "https://github.com/o/r/pull/5"

func ghPull(
  number: Int = 5, state: String = "OPEN", draft: Bool = false, merged: Bool = false, title: String = "検索を速くする"
) -> String {
  let mergedAt = merged ? "\"2026-12-01T10:00:00Z\"" : "null"
  return
    #"{"number":\#(number),"url":"https://github.com/o/r/pull/\#(number)","state":"\#(state)","isDraft":\#(draft),"title":"\#(title)","headRepositoryOwner":{"login":"o"},"headRepository":{"name":"r"},"headRefName":"feat/search","createdAt":"2027-02-01T00:00:00Z","mergedAt":\#(mergedAt)}"#
}

/// What `gh pr list --json` answers: an array.
func asList(_ items: String...) -> String { "[" + items.joined(separator: ",") + "]" }

final class WorkerRig: Sendable {
  let board = TempBoard()
  let key = "t3:thr-1"

  init() { board.fakeGit() }

  /// A record in the state a hook leaves it in: in the session's directory, with the session id.
  @discardableResult
  func seed(_ key: String? = nil, _ configure: (inout SessionRecord) -> Void = { _ in }) -> SessionRecord? {
    let root = board.root
    let name = key ?? self.key
    let outcome = board.records.update(
      key: name,
      create: {
        var record = makeRecord(key: name, thread: name.hasPrefix("t3:") ? String(name.dropFirst(3)) : nil)
        record.cwd = root
        record.sessionId = "s1"
        return record
      }
    ) { record in
      configure(&record)
      return true
    }
    if case .saved(let record) = outcome { return record }
    return nil
  }

  func prompt(_ text: String, seq: Int = 1) {
    seed { record in
      record.lastPrompt = text
      record.promptSeq = seq
      record.pendingPrompt = text
      record.pendingSeq = seq
    }
  }

  @discardableResult
  func run(
    _ key: String? = nil, mode: WorkerMode = .hook, config: SessionConfig = SessionConfig(),
    runDialogGrace: TimeInterval = 0, afterLastLook: (@Sendable () -> Void)? = nil
  ) async -> WorkerOutcome {
    var services = board.services(config: config, runDialogGrace: runDialogGrace)
    services.afterLastLook = afterLastLook
    return await SessionWorker.run(key: key ?? self.key, mode: mode, services: services)
  }

  func record(_ key: String? = nil) throws -> SessionRecord {
    guard case .record(let record) = board.records.load(key: key ?? self.key) else {
      throw SessionError("no record \(key ?? self.key)")
    }
    return record
  }

  var log: String { board.read(board.layout.logPath) ?? "" }

  /// The run records, one JSON object per line.
  func runRecords() -> [[String: Any]] {
    (board.read(board.layout.runsPath) ?? "").split(separator: "\n").compactMap {
      (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
    }
  }

  func touchedTasks(_ record: [String: Any]) -> [[String: Any]] { record["tasks"] as? [[String: Any]] ?? [] }
}

@Suite("Worker: deciding the ticket")
struct WorkerTicketTests {
  @Test func theClassifierCreatesATicketForAPromptNoOpenTaskCovers() async throws {
    let rig = WorkerRig()
    try await rig.board.addTask("別件の仕事", status: .todo)
    rig.board.fakeClassifier(answer: #"{"action":"create","title":"検索を速くする","description":"索引を見直す。"}"#)
    rig.prompt("検索を速くして")

    #expect(await rig.run() == .done)

    let created = try #require(try await rig.board.task("TB-2"))
    #expect(created.titleText == "検索を速くする")
    #expect(created.status == .inProgress)
    #expect(created.sourceText == "t3-session:thr-1")
    #expect(created.description.string.hasPrefix("索引を見直す。"))
    #expect(created.description.string.contains("> 検索を速くして"))
    #expect(created.description.string.contains("o/r"))
    #expect(created.description.string.contains("feat/search"))
    #expect(try await rig.board.task("TB-1")?.status == .todo)  // the other task is not touched

    let record = try rig.record()
    #expect(record.link == SessionLink(taskId: "TB-2", via: .created, applied: true))
    #expect(record.pendingPrompt == nil)
    #expect(record.attempts == 0)
    #expect(record.branch == "feat/search")
    #expect(record.repository == "o/r")
    #expect(!record.dirty)

    // the classifier saw the prompt and the open tasks, with the recursion guard in its environment
    #expect(rig.board.classifierCalls() == 1)
    let stdin = try #require(rig.board.read(rig.board.tools + "/claude.stdin"))
    #expect(stdin.contains("検索を速くして"))
    #expect(stdin.contains("TB-1 [todo] 別件の仕事"))
    #expect(rig.board.read(rig.board.tools + "/claude.env") == "off=off thread=unset\n")

    // one run record, the manifest next to the board's other schedulers, and a log line
    let runs = rig.runRecords()
    #expect(runs.count == 1)
    #expect(runs[0]["trigger"] as? String == "hook")
    #expect(runs[0]["status"] as? String == "ok")
    let touched = try #require(rig.touchedTasks(runs[0]).first)
    #expect(touched["id"] as? String == "TB-2")
    #expect(touched["action"] as? String == "added")
    #expect(touched["source"] as? String == "T3 セッション (Claude Code)")
    #expect(rig.board.read(rig.board.layout.manifestPath) == AutomationReport.manifestText())
    #expect(rig.log.contains("created a ticket"))
    // nothing asked `gh`
    #expect(rig.board.ghCalls().isEmpty)
  }

  @Test func theClassifierLinksAnExistingTaskWhichMovesToInProgressWithOneComment() async throws {
    let rig = WorkerRig()
    try await rig.board.addTask("検索", status: .todo)
    try await rig.board.addTask("別件", status: .todo)
    rig.board.fakeClassifier(answer: #"{"action":"link","id":"TB-1"}"#)
    rig.prompt("検索を速くして")
    await rig.run()

    let task = try #require(try await rig.board.task("TB-1"))
    #expect(task.status == .inProgress)
    #expect(task.comments.count == 1)
    #expect(task.comments[0].contains("Claude Code"))
    #expect(task.comments[0].contains("feat/search"))
    #expect(task.comments[0].contains("検索を速くして"))
    #expect(try await rig.board.task("TB-2")?.status == .todo)
    #expect(try rig.record().link == SessionLink(taskId: "TB-1", via: .classifier, applied: true))
    #expect(try await rig.board.board().tasks.count == 2)  // nothing was created
    let run = try #require(rig.runRecords().first)
    let touched = try #require(rig.touchedTasks(run).first)
    #expect(touched["action"] as? String == "updated")
  }

  @Test func aTaskNamedInThePromptIsLinkedWithoutAskingAnyModel() async throws {
    let rig = WorkerRig()  // no classifier installed at all
    try await rig.board.addTask("検索", status: .backlog)
    rig.prompt("TB-1 の続きをやって")
    await rig.run()
    #expect(try await rig.board.task("TB-1")?.status == .inProgress)
    #expect(try rig.record().link?.via == .mention)
    #expect(rig.board.classifierCalls() == 0)
  }

  @Test func aThreadStartedFromTheRunDialogIsLinkedToThatTask() async throws {
    let rig = WorkerRig()
    try await rig.board.addTask("参照されるだけ", status: .todo)
    try await rig.board.addTask("Run ダイアログから開始", status: .todo)
    try await rig.board.addRun(to: "TB-2", thread: "thr-1")
    rig.prompt("TB-1 とは関係ない依頼")
    await rig.run()
    #expect(try rig.record().link == SessionLink(taskId: "TB-2", via: .run, applied: true))
    #expect(try await rig.board.task("TB-1")?.status == .todo)
    #expect(rig.board.classifierCalls() == 0)
    // the Run dialog already moved it to In Progress: one comment, no second status change
    #expect(try await rig.board.task("TB-2")?.comments.count == 1)
  }

  @Test func aTicketAWorkerCreatedBeforeItDiedIsFoundBySourceNotCreatedAgain() async throws {
    let rig = WorkerRig()
    try await rig.board.addTask("途中まで作られた", status: .inProgress, source: "t3-session:thr-1")
    rig.board.fakeClassifier(answer: #"{"action":"create","title":"二重","description":""}"#)
    rig.prompt("検索を速くして")
    await rig.run()
    #expect(try await rig.board.board().tasks.count == 1)
    #expect(try rig.record().link == SessionLink(taskId: "TB-1", via: .source, applied: true))
    #expect(rig.board.classifierCalls() == 0)
    #expect(try await rig.board.task("TB-1")?.comments.isEmpty == true)
  }

  @Test func aSkipConsumesOneAttemptAndCreatesNothing() async throws {
    let rig = WorkerRig()
    rig.board.fakeClassifier(answer: #"{"action":"skip","reason":"ただの質問"}"#)
    rig.prompt("これは何ですか？")
    await rig.run()
    #expect(try await rig.board.board().tasks.isEmpty)
    let record = try rig.record()
    #expect(record.link == nil)
    #expect(record.attempts == 1)
    #expect(record.pendingPrompt == nil)
    #expect(record.lastOutcome == "skip: ただの質問")
    #expect(rig.runRecords().isEmpty)  // nothing on the board changed: no run record
  }

  @Test func threeFailedPromptsEndTheAskingForTheThread() async throws {
    let rig = WorkerRig()
    rig.board.script(
      "claude", "echo run >> '\(rig.board.tools)/claude.calls'\ncat >/dev/null\necho 'Not logged in' >&2\nexit 1")
    for index in 1...3 {
      rig.prompt("依頼 \(index)", seq: index)
      await rig.run()
      #expect(try rig.record().attempts == index)
    }
    #expect(rig.board.classifierCalls() == 3)
    #expect(try rig.record().lastOutcome?.contains("Not logged in") == true)
    #expect(rig.log.contains("classifier failure (attempt 3/3)"))

    // a fourth prompt is not classified, whatever the worker is asked
    rig.prompt("依頼 4", seq: 4)
    await rig.run()
    #expect(rig.board.classifierCalls() == 3)
    #expect(try await rig.board.board().tasks.isEmpty)
  }

  @Test func aClassifierThatNamesAClosedOrUnknownTaskIsAFailureAndNothingMoves() async throws {
    let rig = WorkerRig()
    try await rig.board.addTask("終わった仕事", status: .done)
    rig.board.fakeClassifier(answer: #"{"action":"link","id":"TB-1"}"#)
    rig.prompt("続き")
    await rig.run()
    #expect(try await rig.board.task("TB-1")?.status == .done)
    #expect(try await rig.board.task("TB-1")?.comments.isEmpty == true)
    let record = try rig.record()
    #expect(record.link == nil)
    #expect(record.attempts == 1)
    #expect(record.lastOutcome?.contains("not an open task") == true)
  }

  @Test func anIgnoredThreadIsLeftAloneEvenWithAPromptWaiting() async throws {
    let rig = WorkerRig()
    rig.board.fakeClassifier(answer: #"{"action":"create","title":"x","description":""}"#)
    rig.prompt("やって")
    rig.seed { $0.ignored = true }
    await rig.run()
    #expect(rig.board.classifierCalls() == 0)
    #expect(try await rig.board.board().tasks.isEmpty)
  }

  @Test func aBoardThatCannotBeReadEndsThePassAndKeepsThePromptForTheNextHook() async throws {
    let rig = WorkerRig()
    rig.board.fakeClassifier(answer: #"{"action":"create","title":"x","description":""}"#)
    try FileManager.default.createDirectory(atPath: rig.board.boardFile, withIntermediateDirectories: true)  // EISDIR
    rig.prompt("やって")
    await rig.run()
    #expect(rig.log.contains("cannot read the board"))
    #expect(rig.board.classifierCalls() == 0)
    #expect(try rig.record().pendingPrompt == "やって")
  }
}

@Suite("Worker: a manual link")
struct WorkerLinkedTests {
  @Test func aLinkNotYetAppliedIsAppliedOnce() async throws {
    let rig = WorkerRig()
    try await rig.board.addTask("検索", status: .todo)
    rig.seed { $0.link = SessionLink(taskId: "TB-1", via: .manual, applied: false) }
    await rig.run()
    await rig.run()  // a second pass finds nothing left to do
    let task = try #require(try await rig.board.task("TB-1"))
    #expect(task.status == .inProgress)
    #expect(task.comments.count == 1)
    #expect(try rig.record().link?.applied == true)
  }

  @Test func aClosedTaskIsNeverMovedOrCommentedOn() async throws {
    let rig = WorkerRig()
    try await rig.board.addTask("終わった", status: .done)
    rig.seed { $0.link = SessionLink(taskId: "TB-1", via: .manual, applied: false) }
    await rig.run()
    let task = try #require(try await rig.board.task("TB-1"))
    #expect(task.status == .done)
    #expect(task.comments.isEmpty)
    #expect(try rig.record().link?.applied == true)
    #expect(rig.runRecords().isEmpty)
  }

  @Test func aTaskDeletedFromTheBoardIsLeftAlone() async throws {
    let rig = WorkerRig()
    rig.seed { $0.link = SessionLink(taskId: "TB-9", via: .manual, applied: false) }
    await rig.run()
    #expect(try await rig.board.board().tasks.isEmpty)
    #expect(try rig.record().link?.applied == false)
  }
}

@Suite("Worker: pull requests")
struct WorkerPullRequestTests {
  private func linkedRig(status: Status = .inProgress, requested: Bool = true) async throws -> WorkerRig {
    let rig = WorkerRig()
    try await rig.board.addTask("検索を速くする", status: status)
    rig.seed { record in
      record.link = SessionLink(taskId: "TB-1", via: .classifier, applied: true)
      if requested { record.request(.probeBranch) }
    }
    return rig
  }

  @Test func anOpenPullRequestIsLinkedAndMovesTheTaskToReviewThenTheMergeCompletesIt() async throws {
    let rig = try await linkedRig()
    rig.board.fakeGH(response: asList(ghPull()))
    await rig.run()

    var task = try #require(try await rig.board.task("TB-1"))
    #expect(task.status == .inReview)
    #expect(task.linkURLs == [pullURL])
    var record = try rig.record()
    #expect(record.prs == [TrackedPullRequest(url: pullURL, number: 5, state: .open, title: "検索を速くする")])
    #expect(!record.prCheckRequested)
    #expect(record.lastPRCheck != nil)
    // `gh` listed the branch's pull requests of the repository, once, whatever directory it ran in
    let calls = rig.board.ghCalls()
    #expect(calls.count == 1)
    #expect(
      calls[0].hasSuffix(
        ": pr list --repo o/r --head feat/search --state all --json \(PullRequestProbe.fields) --limit 5"))

    // a later check with nothing new changes nothing and writes no run record
    rig.seed { $0.request(.probeBranch) }
    await rig.run()
    #expect(try await rig.board.task("TB-1")?.status == .inReview)
    #expect(rig.runRecords().count == 1)

    // the merge
    rig.board.fakeGH(response: asList(ghPull(state: "MERGED", merged: true)))
    rig.seed { $0.request(.probeBranch) }
    await rig.run()
    task = try #require(try await rig.board.task("TB-1"))
    #expect(task.status == .done)
    let report = try #require(task.completionReports.first)
    #expect(report.contains("PR #5"))
    #expect(report.contains(pullURL))
    record = try rig.record()
    #expect(record.prs.first?.state == .merged)

    let runs = rig.runRecords()
    #expect(runs.count == 2)
    #expect(rig.touchedTasks(runs[0]).first?["action"] as? String == "updated")
    #expect(rig.touchedTasks(runs[1]).first?["action"] as? String == "completed")
  }

  @Test func theOwnerMovingTheTaskByHandIsNotFoughtWhileThePullRequestIsUnchanged() async throws {
    let rig = try await linkedRig()
    rig.board.fakeGH(response: asList(ghPull()))
    await rig.run()
    #expect(try await rig.board.task("TB-1")?.status == .inReview)

    _ = try await rig.board.store().apply(.updateTask("TB-1", .status(.todo)))  // the owner drags it back
    rig.seed { $0.request(.probeBranch) }
    await rig.run()
    #expect(try await rig.board.task("TB-1")?.status == .todo)
  }

  @Test func aDraftIsOnlyLinkedAndReadyMovesItToReview() async throws {
    let rig = try await linkedRig()
    rig.board.fakeGH(response: asList(ghPull(draft: true)))
    await rig.run()
    var task = try #require(try await rig.board.task("TB-1"))
    #expect(task.status == .inProgress)
    #expect(task.linkURLs == [pullURL])

    rig.board.fakeGH(response: asList(ghPull()))
    rig.seed { $0.request(.probeBranch) }
    await rig.run()
    task = try #require(try await rig.board.task("TB-1"))
    #expect(task.status == .inReview)
  }

  @Test func closedWithoutMergingSendsAReviewTaskBack() async throws {
    let rig = try await linkedRig()
    rig.board.fakeGH(response: asList(ghPull()))
    await rig.run()
    rig.board.fakeGH(response: asList(ghPull(state: "CLOSED")))
    rig.seed { $0.request(.probeBranch) }
    await rig.run()
    #expect(try await rig.board.task("TB-1")?.status == .inProgress)
  }

  @Test func aClosedTaskIsNotMovedByItsPullRequestAndNeitherIsItCompletedTwice() async throws {
    let rig = try await linkedRig(status: .done)
    let before = try #require(try await rig.board.task("TB-1"))
    let reportsBefore = before.completionReports
    rig.board.fakeGH(response: asList(ghPull(state: "MERGED", merged: true)))
    await rig.run()
    let task = try #require(try await rig.board.task("TB-1"))
    #expect(task.status == .done)
    #expect(task.linkURLs.isEmpty)
    #expect(task.completionReports == reportsBefore)
    #expect(try rig.record().prs.first?.state == .merged)  // remembered all the same
    #expect(rig.runRecords().isEmpty)
  }

  @Test func noPullRequestForTheBranchAnswersTheRequestAndChangesNothing() async throws {
    let rig = try await linkedRig()
    rig.board.fakeGH(response: "[]")
    await rig.run()
    #expect(try await rig.board.task("TB-1")?.status == .inProgress)
    let record = try rig.record()
    #expect(!record.prCheckRequested)
    #expect(record.lastPRCheck != nil)
    #expect(record.prs.isEmpty)
  }

  @Test func aGhFailureIsLoggedAndIsNoInformation() async throws {
    let rig = try await linkedRig(status: .inReview)
    rig.board.fakeGH(stderr: "HTTP 502", status: 1)
    await rig.run()
    #expect(try await rig.board.task("TB-1")?.status == .inReview)
    #expect(rig.log.contains("gh exited 1"))
    #expect(try rig.record().prs.isEmpty)
  }

  @Test func theDefaultBranchIsNeverLookedUp() async throws {
    let rig = try await linkedRig()
    rig.board.fakeGit(branch: "main")
    rig.board.fakeGH(response: asList(ghPull()))
    await rig.run()
    #expect(rig.board.ghCalls().isEmpty)
    #expect(try await rig.board.task("TB-1")?.status == .inProgress)
    #expect(try rig.record().prCheckRequested == false)
  }

  @Test func withoutARequestNoPullRequestIsLookedUp() async throws {
    let rig = try await linkedRig(requested: false)
    rig.board.fakeGH(response: asList(ghPull()))
    await rig.run()
    #expect(rig.board.ghCalls().isEmpty)
  }

  @Test func aMergeDoesNotCompleteATaskWhileAnotherThreadsPullRequestOfItIsOpen() async throws {
    let rig = try await linkedRig(status: .inReview)
    rig.seed { $0.prs = [TrackedPullRequest(url: pullURL, number: 5, state: .open, title: "a")] }
    rig.seed("t3:thr-2") { record in
      record.link = SessionLink(taskId: "TB-1", via: .classifier, applied: true)
      record.prs = [
        TrackedPullRequest(url: "https://github.com/o/r/pull/9", number: 9, state: .open, title: "b")
      ]
      record.request(.probeBranch)
    }

    rig.board.fakeGH(response: asList(ghPull(state: "MERGED", merged: true)))  // #5 merges
    await rig.run()
    #expect(try await rig.board.task("TB-1")?.status == .inReview)
    #expect(try rig.record().prs.first?.state == .merged)

    rig.board.fakeGH(response: asList(ghPull(number: 9, state: "MERGED", merged: true)))  // then #9
    await rig.run("t3:thr-2")
    #expect(try await rig.board.task("TB-1")?.status == .done)
  }
}

@Suite("Worker: coordination")
struct WorkerCoordinationTests {
  @Test func aSecondWorkerLeavesDirtyForTheRunningOneAndExits() async throws {
    let rig = WorkerRig()
    rig.seed()
    try SessionFiles.ensureDirectory(rig.board.layout.sessionsDirectory)
    let held = try #require(FileLock.acquire(path: rig.board.layout.workerLockPath(forKey: rig.key), timeout: 0))
    defer { held.release() }
    #expect(await rig.run() == .busy)
    #expect(try rig.record().dirty)
    #expect(rig.log.contains("worker busy"))
  }

  @Test func aBusyWorkerForAMissingRecordCreatesNothing() async throws {
    let rig = WorkerRig()
    try SessionFiles.ensureDirectory(rig.board.layout.sessionsDirectory)
    let held = try #require(FileLock.acquire(path: rig.board.layout.workerLockPath(forKey: rig.key), timeout: 0))
    defer { held.release() }
    #expect(await rig.run() == .busy)
    #expect(rig.board.records.load(key: rig.key) == .missing)
  }

  @Test func theWorkerLooksAgainWhenItWasAskedToWhileItWasWorking() async throws {
    let rig = WorkerRig()
    rig.prompt("やって")
    // the classifier (which runs outside every lock) plays the second worker: it leaves the flag in the record
    let record = rig.board.layout.recordPath(forKey: rig.key)
    rig.board.script(
      "claude",
      """
      echo run >> '\(rig.board.tools)/claude.calls'
      cat >/dev/null
      /usr/bin/plutil -replace dirty -bool YES '\(record)'
      echo '{"action":"skip","reason":"x"}'
      """)
    #expect(await rig.run() == .done)
    #expect(rig.board.classifierCalls() == 1)
    // only a second trip round the loop clears the flag the script set during the first
    #expect(try rig.record().dirty == false)
    #expect(try rig.record().attempts == 1)
    // and the worker lock is free again
    let lock = FileLock.acquire(path: rig.board.layout.workerLockPath(forKey: rig.key), timeout: 0)
    #expect(lock != nil)
    lock?.release()
  }

  @Test func aRecordLeftDirtyIsCleanedByTheNextWorker() async throws {
    let rig = WorkerRig()
    rig.seed { $0.dirty = true }
    await rig.run()
    #expect(try rig.record().dirty == false)
  }

  @Test func aWorkerForAMissingRecordSaysSoAndMakesNone() async {
    let rig = WorkerRig()
    #expect(await rig.run("t3:nobody") == .done)
    #expect(rig.log.contains("no record to work on"))
    #expect(rig.board.records.load(key: "t3:nobody") == .missing)
  }

  @Test func disabledStopsTheHooksButNotAPersonsLink() async throws {
    let rig = WorkerRig()
    rig.prompt("やって")
    rig.board.fakeClassifier(answer: #"{"action":"create","title":"x","description":""}"#)
    #expect(await rig.run(config: SessionConfig(enabled: false)) == .disabled)
    #expect(rig.board.classifierCalls() == 0)
    #expect(await rig.run(mode: .manual, config: SessionConfig(enabled: false)) == .done)
    #expect(rig.board.classifierCalls() == 1)
  }

  @Test func aConfiguredClassifierReplacesTheDefault() async throws {
    let rig = WorkerRig()
    rig.board.script(
      "my-llm",
      "echo \"$*\" > '\(rig.board.tools)/my-llm.args'\ncat >/dev/null\necho '{\"action\":\"skip\",\"reason\":\"custom\"}'"
    )
    rig.prompt("やって")
    await rig.run(config: SessionConfig(enabled: true, classifier: ["my-llm", "--json"]))
    #expect(rig.board.read(rig.board.tools + "/my-llm.args") == "--json\n")
    #expect(try rig.record().lastOutcome == "skip: custom")
  }

  @Test func theBoardIsOnlyEverChangedThroughTheStoreSoTheOwnersEditsSurvive() async throws {
    let rig = WorkerRig()
    try await rig.board.addTask("検索", status: .todo, description: "オーナーが書いた説明", tags: ["perf"])
    rig.board.fakeClassifier(answer: #"{"action":"link","id":"TB-1"}"#)
    rig.prompt("検索を速くして")
    await rig.run()
    let task = try #require(try await rig.board.task("TB-1"))
    #expect(task.description.string == "オーナーが書いた説明")
    #expect(task.tags.map { $0.string } == ["perf"])
  }
}

@Suite("Worker: the sweep")
struct WorkerSweepTests {
  private func seedOpen(
    _ rig: WorkerRig, key: String, task: String, number: Int, applied: Bool = true, ignored: Bool = false
  ) {
    rig.seed(key) { record in
      record.cwd = nil
      record.link = SessionLink(taskId: task, via: .classifier, applied: applied)
      record.ignored = ignored
      record.prs = [
        TrackedPullRequest(
          url: "https://github.com/o/r/pull/\(number)", number: number, state: .open, title: "検索を速くする")
      ]
    }
  }

  @Test func theSweepViewsEachOpenPullRequestByUrlAndCompletesTheMergedOnes() async throws {
    let rig = WorkerRig()
    try await rig.board.addTask("検索", status: .inReview)
    try await rig.board.addTask("別の仕事", status: .inReview)
    try await rig.board.addTask("無視する仕事", status: .inReview)
    try await rig.board.addTask("未適用", status: .inReview)
    seedOpen(rig, key: "t3:a", task: "TB-1", number: 5)
    seedOpen(rig, key: "t3:ignored", task: "TB-3", number: 7, ignored: true)
    seedOpen(rig, key: "t3:unapplied", task: "TB-4", number: 8, applied: false)
    rig.seed("t3:finished") { record in  // nothing open: not asked about
      record.link = SessionLink(taskId: "TB-2", via: .classifier, applied: true)
      record.prs = [TrackedPullRequest(url: "https://github.com/o/r/pull/6", number: 6, state: .merged, title: "x")]
    }
    rig.board.fakeGH(response: ghPull(state: "MERGED", merged: true))

    #expect(await SessionHooks.sweep(force: true, context: rig.board.hookContext()) == 0)

    #expect(try await rig.board.task("TB-1")?.status == .done)
    #expect(try await rig.board.task("TB-2")?.status == .inReview)
    #expect(try await rig.board.task("TB-3")?.status == .inReview)
    #expect(try await rig.board.task("TB-4")?.status == .inReview)
    let calls = rig.board.ghCalls()
    #expect(calls.count == 1)
    #expect(calls[0].hasSuffix(": pr view \(pullURL) --json \(PullRequestProbe.fields)"))
    #expect(SessionFiles.exists(rig.board.layout.sweepStampPath))
    #expect(rig.runRecords().first?["trigger"] as? String == "sweep")
    #expect(rig.log.contains("sweep: checked 1 record(s)"))
  }

  @Test func theSweepRunsAtMostEveryTenMinutes() async throws {
    let rig = WorkerRig()
    try await rig.board.addTask("検索", status: .inReview)
    seedOpen(rig, key: "t3:a", task: "TB-1", number: 5)
    rig.board.fakeGH(response: ghPull())  // still open

    #expect(await SessionHooks.sweep(force: false, context: rig.board.hookContext()) == 0)
    #expect(rig.board.ghCalls().count == 1)
    #expect(await SessionHooks.sweep(force: false, context: rig.board.hookContext()) == 0)
    #expect(rig.board.ghCalls().count == 1)  // the stamp is fresh
    #expect(await SessionHooks.sweep(force: true, context: rig.board.hookContext()) == 0)
    #expect(rig.board.ghCalls().count == 2)
  }

  @Test func theSweepForgetsOldFinishedRecords() async throws {
    let rig = WorkerRig()
    _ = rig.board.records.update(
      key: "t3:old", create: { makeRecord(key: "t3:old", now: Date(timeIntervalSince1970: 1_000_000_000)) }
    ) { _ in true }
    rig.seed("t3:fresh")
    #expect(await SessionHooks.sweep(force: true, context: rig.board.hookContext()) == 0)
    #expect(rig.board.records.load(key: "t3:old") == .missing)
    #expect(try rig.record("t3:fresh").key == "t3:fresh")
  }

  @Test func offAndDisabledDoNothing() async throws {
    let rig = WorkerRig()
    try await rig.board.addTask("検索", status: .inReview)
    seedOpen(rig, key: "t3:a", task: "TB-1", number: 5)
    rig.board.fakeGH(response: ghPull(state: "MERGED", merged: true))
    var off = rig.board.hookContext()
    off.environment["GNOME_SESSION_HOOK"] = "off"
    #expect(await SessionHooks.sweep(force: true, context: off) == 0)
    #expect(await SessionHooks.worker(key: "t3:a", context: off) == 0)
    rig.board.write(rig.board.layout.configPath, #"{"enabled":false}"#)
    #expect(await SessionHooks.sweep(force: true, context: rig.board.hookContext()) == 0)
    #expect(rig.board.ghCalls().isEmpty)
    #expect(try await rig.board.task("TB-1")?.status == .inReview)
    #expect(!SessionFiles.exists(rig.board.layout.sweepStampPath))
  }
}

@Suite("Hooks: link, unlink, ignore, status")
struct SessionHooksCommandTests {
  @Test func linkTiesTheThreadToATicketAndAppliesItNow() async throws {
    let rig = WorkerRig()
    try await rig.board.addTask("検索", status: .todo)
    let result = await SessionHooks.link(taskID: "tb-1", key: nil, context: rig.board.hookContext())
    #expect(result == SessionCommandResult(status: 0, lines: ["linked t3:thr-1 to TB-1"], errors: []))
    let task = try #require(try await rig.board.task("TB-1"))
    #expect(task.status == .inProgress)
    #expect(task.comments.count == 1)
    let record = try rig.record()
    #expect(record.link == SessionLink(taskId: "TB-1", via: .manual, applied: true))
    #expect(record.threadId == "thr-1")
    #expect(rig.runRecords().first?["trigger"] as? String == "manual")
  }

  @Test func linkWithAnExplicitKeyNeedsNoThreadEnvironment() async throws {
    let rig = WorkerRig()
    try await rig.board.addTask("検索", status: .todo)
    let result = await SessionHooks.link(
      taskID: "TB-1", key: "t3:other", context: rig.board.hookContext(thread: nil))
    #expect(result.status == 0)
    #expect(try rig.record("t3:other").link?.taskId == "TB-1")
  }

  @Test func linkRefusesWhatItCannotDo() async throws {
    let rig = WorkerRig()
    try await rig.board.addTask("終わった", status: .done)
    let context = rig.board.hookContext()
    let notAThread = await SessionHooks.link(taskID: "TB-1", key: nil, context: rig.board.hookContext(thread: nil))
    #expect(notAThread.status == 1)
    #expect(notAThread.errors.first?.contains("T3CODE_THREAD_ID") == true)
    #expect(
      await SessionHooks.link(taskID: "nope", key: nil, context: context).errors.first?.contains("not a task id")
        == true)
    #expect(
      await SessionHooks.link(taskID: "TB-9", key: nil, context: context).errors.first?.contains("no task TB-9") == true
    )
    #expect(
      await SessionHooks.link(taskID: "TB-1", key: nil, context: context).errors.first?.contains("closed task") == true)
    #expect(rig.board.records.load(key: "t3:thr-1") == .missing)
  }

  @Test func linkingAnotherTaskForgetsThePullRequestsOfTheFirst() async throws {
    let rig = WorkerRig()
    try await rig.board.addTask("一つ目", status: .todo)
    try await rig.board.addTask("二つ目", status: .todo)
    rig.seed { record in
      record.link = SessionLink(taskId: "TB-1", via: .classifier, applied: true)
      record.prs = [TrackedPullRequest(url: pullURL, number: 5, state: .open, title: "x")]
      record.attempts = 3
    }
    _ = await SessionHooks.link(taskID: "TB-2", key: nil, context: rig.board.hookContext())
    let record = try rig.record()
    #expect(record.link?.taskId == "TB-2")
    #expect(record.prs.isEmpty)
    #expect(record.attempts == 0)
  }

  @Test func unlinkMakesTheNextPromptClassifiedAgain() async throws {
    let rig = WorkerRig()
    rig.seed { record in
      record.link = SessionLink(taskId: "TB-1", via: .classifier, applied: true)
      record.attempts = 3
      record.lastOutcome = "x"
      record.prs = [TrackedPullRequest(url: pullURL, number: 5, state: .open, title: "x")]
    }
    let result = SessionHooks.forgetLink(key: nil, context: rig.board.hookContext())
    #expect(result == SessionCommandResult(status: 0, lines: ["unlinked t3:thr-1"], errors: []))
    let record = try rig.record()
    #expect(record.link == nil)
    #expect(record.attempts == 0)
    #expect(record.prs.isEmpty)
    #expect(record.lastOutcome == nil)
    #expect(SessionHooks.forgetLink(key: nil, context: rig.board.hookContext(thread: nil)).status == 1)
  }

  @Test func ignoreStopsEverythingForTheThread() async throws {
    let rig = WorkerRig()
    rig.prompt("やって")
    let result = SessionHooks.ignore(key: nil, context: rig.board.hookContext())
    #expect(result.lines == ["ignored t3:thr-1"])
    let record = try rig.record()
    #expect(record.ignored)
    #expect(record.pendingPrompt == nil)
    #expect(rig.log.contains("ignored (session-hook)"))

    // a later prompt changes nothing and starts nothing
    let launches = LaunchLog()
    let descriptor = payloadPipe(#"{"session_id":"s1","prompt":"もう一回"}"#)
    defer { close(descriptor) }
    SessionHooks.front(
      event: "prompt", agent: "claude", stdin: descriptor, context: rig.board.hookContext(launcher: launches.launcher))
    #expect(launches.workerKeys.isEmpty)
    #expect(try rig.record().pendingPrompt == nil)
  }

  @Test func statusIsReadOnlyAndSaysWhatEachThreadIsDoing() async throws {
    let rig = WorkerRig()
    let empty = SessionHooks.status(json: false, context: rig.board.hookContext())
    #expect(empty.lines.first?.hasPrefix("no session records in ") == true)
    #expect(!SessionFiles.exists(rig.board.layout.sessionsDirectory))

    rig.seed { record in
      record.link = SessionLink(taskId: "TB-1", via: .mention, applied: true)
      record.branch = "feat/search"
      record.prs = [TrackedPullRequest(url: pullURL, number: 5, state: .draft, title: "x")]
    }
    rig.seed("t3:waiting") { $0.attempts = 1 }
    rig.seed("t3:gaveup") { $0.attempts = 3 }
    rig.seed("t3:ignored") { $0.ignored = true }
    rig.board.write(rig.board.layout.recordPath(forKey: "t3:broken"), "{ nope")

    let result = SessionHooks.status(json: false, context: rig.board.hookContext())
    #expect(result.status == 0)
    #expect(result.lines.count == 4)
    let text = result.lines.joined(separator: "\n")
    #expect(text.contains("t3:thr-1  claude  TB-1 (mention)  PR #5 draft  feat/search"))
    #expect(text.contains("unlinked (1/3 classified)"))
    #expect(text.contains("unlinked (gave up after 3 prompts)"))
    #expect(text.contains("ignored"))
    #expect(result.errors.count == 1)
    #expect(result.errors[0].hasSuffix("t3_broken.json"))

    let json = SessionHooks.status(json: true, context: rig.board.hookContext())
    let parsed = try #require(
      try JSONSerialization.jsonObject(with: Data(json.lines.joined(separator: "\n").utf8)) as? [[String: Any]])
    #expect(parsed.count == 4)
    #expect(parsed.contains { $0["key"] as? String == "t3:thr-1" })
  }
}
