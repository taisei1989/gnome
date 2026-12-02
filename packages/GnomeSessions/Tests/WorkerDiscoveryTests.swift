import Foundation
import JSCompat
import Synchronization
import TaskboardCore
import TaskboardStore
import Testing

@testable import GnomeSessions

// ADR 0005 "Review (2026-12-02)": pull requests are found without waiting for the next turn (a URL a tool call named,
// the repository and branch from any directory, the sweep's discovery), two merges of one task end with the task done,
// and the worker waits once for Gnome's Run dialog before it spends a model call.

extension TempBoard {
  /// A fake `gh` that answers by what it was asked: the first route whose pattern is part of the argument line wins; a
  /// call that matches none fails. Every call is logged like `fakeGH` does (`ghCalls()`).
  func fakeGHRoutes(_ routes: [(match: String, response: String)]) {
    func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    var body = "echo \"$PWD: $*\" >> '\(tools)/gh.log'\ncase \"$*\" in\n"
    for route in routes {
      body += "  *\(quoted(route.match))*) printf '%s\\n' \(quoted(route.response)); exit 0 ;;\n"
    }
    body += "esac\necho 'no route' >&2\nexit 1"
    script("gh", body)
  }
}

private let repoURL9 = "https://github.com/o/r/pull/9"

/// `gh ... --json` for one pull request of the repository `o/r`.
private func ghJSONPull(
  _ number: Int, state: String = "OPEN", merged: Bool = false, head: String? = "feat/search",
  created: String? = "2027-02-01T00:00:00Z"
) -> String {
  let mergedAt = merged ? "\"2027-02-01T00:00:00Z\"" : "null"
  let headRef = head.map { ",\"headRefName\":\"\($0)\"" } ?? ""
  let createdAt = created.map { ",\"createdAt\":\"\($0)\"" } ?? ""
  return
    "{\"number\":\(number),\"url\":\"https://github.com/o/r/pull/\(number)\",\"state\":\"\(state)\",\"isDraft\":false,\"title\":\"検索を速くする\",\"headRepositoryOwner\":{\"login\":\"o\"},\"headRepository\":{\"name\":\"r\"},\"mergedAt\":\(mergedAt)\(headRef)\(createdAt)}"
}

extension WorkerRig {
  /// A linked, applied record whose worktree is gone: only the facts it has kept (repository, branch) are left.
  fileprivate func seedLinkedWithoutWorktree(
    _ key: String? = nil, task: String = "TB-1", prs: [TrackedPullRequest] = [],
    requests: [WorkRequest] = [.probeBranch],
    candidates: [String] = []
  ) {
    seed(key) { record in
      record.cwd = "/nonexistent/worktree"
      record.repository = "o/r"
      record.branch = "feat/search"
      record.link = SessionLink(taskId: task, via: .classifier, applied: true)
      record.prs = prs
      record.candidateURLs = candidates
      for kind in requests { record.request(kind) }
    }
  }
}

@Suite("Worker: finding the pull request without the next turn")
struct WorkerDiscoveryTests {
  @Test func aPullRequestIsFoundByRepositoryAndBranchAfterTheWorktreeIsGone() async throws {
    let rig = WorkerRig()
    try await rig.board.addTask("検索を速くする", status: .inProgress)
    rig.seedLinkedWithoutWorktree()
    rig.board.fakeGHRoutes([("pr list", asList(ghJSONPull(5)))])

    await rig.run()

    let task = try #require(try await rig.board.task("TB-1"))
    #expect(task.status == .inReview)
    #expect(task.linkURLs == [pullURL])
    let calls = rig.board.ghCalls()
    #expect(calls.count == 1)
    #expect(calls[0].contains(": pr list --repo o/r --head feat/search --state all"))
    #expect(try rig.record().requests.isEmpty)
  }

  @Test func theRepositoryIsLearnedFromGhWhenTheRemoteSaysNothing() async throws {
    let rig = WorkerRig()
    rig.board.fakeGit(branch: "feat/search", remote: "")
    rig.board.fakeGHRoutes([("repo view", #"{"nameWithOwner":"o/r"}"#)])
    try await rig.board.addTask("検索を速くする", status: .inProgress)
    rig.seed { record in
      record.link = SessionLink(taskId: "TB-1", via: .classifier, applied: true)
    }
    await rig.run()
    #expect(try rig.record().repository == "o/r")
    #expect(try rig.record().branch == "feat/search")
    #expect(rig.board.ghCalls().count == 1)
    #expect(rig.board.ghCalls()[0].hasSuffix(": repo view --json nameWithOwner"))
  }

  @Test func theGitRemoteIsEnoughAndGhIsNotAsked() async throws {
    let rig = WorkerRig()
    rig.board.fakeGH(response: "[]")
    try await rig.board.addTask("検索を速くする", status: .inProgress)
    rig.seed { record in record.link = SessionLink(taskId: "TB-1", via: .classifier, applied: true) }
    await rig.run()
    #expect(try rig.record().repository == "o/r")
    #expect(rig.board.ghCalls().isEmpty)
  }

  // MARK: candidates: a URL a tool call named

  @Test func aUrlTheToolCallNamedIsProbedByUrlAndAdopted() async throws {
    let rig = WorkerRig()
    try await rig.board.addTask("検索を速くする", status: .inProgress)
    rig.seedLinkedWithoutWorktree(requests: [.probeBranch, .recheckByURL], candidates: [repoURL9])
    rig.board.fakeGHRoutes([("pr list", "[]"), ("pr view \(repoURL9)", ghJSONPull(9))])

    await rig.run()

    let task = try #require(try await rig.board.task("TB-1"))
    #expect(task.status == .inReview)
    #expect(task.linkURLs == [repoURL9])
    let record = try rig.record()
    #expect(record.prs.map(\.number) == [9])
    #expect(record.candidateURLs.isEmpty)
    #expect(record.requests.isEmpty)
    #expect(rig.board.ghCalls().count == 2)
  }

  @Test(arguments: [
    // another branch's pull request
    (ghJSONPull(9, head: "someone/else"), "feat/search"),
    // another repository's
    (
      "{\"number\":9,\"url\":\"https://github.com/other/repo/pull/9\",\"state\":\"OPEN\",\"isDraft\":false,\"title\":\"x\",\"mergedAt\":null,\"headRefName\":\"feat/search\"}",
      "feat/search"
    ),
    // a settled one that is older than the session
    (ghJSONPull(9, state: "CLOSED", created: "2026-01-01T00:00:00Z"), "feat/search"),
  ])
  func aUrlThatIsNotThisSessionsPullRequestIsForgottenAndNeverTracked(answer: String, branch: String) async throws {
    let rig = WorkerRig()
    try await rig.board.addTask("検索を速くする", status: .inProgress)
    let url = PullRequestProbe.parse(answer)?.url ?? repoURL9
    rig.seedLinkedWithoutWorktree(requests: [.recheckByURL], candidates: [url])
    rig.board.fakeGHRoutes([("pr view", answer)])
    await rig.run()
    let record = try rig.record()
    #expect(record.prs.isEmpty)
    #expect(record.candidateURLs.isEmpty)  // asked about, not ours: not asked again
    #expect(try await rig.board.task("TB-1")?.status == .inProgress)
    #expect(rig.log.contains("not this session's pull request"))
  }

  @Test func aUrlGhCannotAnswerForStaysForTheNextTry() async throws {
    let rig = WorkerRig()
    try await rig.board.addTask("検索を速くする", status: .inProgress)
    rig.seedLinkedWithoutWorktree(requests: [.recheckByURL], candidates: [repoURL9])
    rig.board.fakeGH(stderr: "HTTP 502", status: 1)
    await rig.run()
    let record = try rig.record()
    #expect(record.candidateURLs == [repoURL9])
    #expect(record.requests.isEmpty)  // answered (the throttle restarts), the URL waits for the next check
    #expect(record.lastPRCheck != nil)
    #expect(rig.log.contains("gh exited 1"))
  }

  @Test func aCandidateOnTheDefaultBranchCannotCompleteTheTask() async throws {
    // Reading a merged PR on main is not evidence of work on its head.
    let rig = WorkerRig()
    rig.board.fakeGit(branch: "main")
    try await rig.board.addTask("検索を速くする", status: .inProgress)
    rig.seed { record in
      record.link = SessionLink(taskId: "TB-1", via: .classifier, applied: true)
      record.candidateURLs = [repoURL9]
      record.request(.recheckByURL)
    }
    rig.board.fakeGHRoutes([("pr view", ghJSONPull(9, state: "MERGED", merged: true, head: "fix/other"))])
    await rig.run()
    #expect(try rig.record().prs.isEmpty)
    #expect(try await rig.board.task("TB-1")?.status == .inProgress)
  }

  // MARK: the branch's pull requests

  @Test func anOldMergedPullRequestOfAReusedBranchNameIsNotNewsButOneOpenedDuringTheSessionIs() async throws {
    let rig = WorkerRig()
    try await rig.board.addTask("検索を速くする", status: .inProgress)
    rig.seedLinkedWithoutWorktree()
    rig.board.fakeGHRoutes([
      ("pr list", asList(ghJSONPull(2, state: "MERGED", merged: true, created: "2026-01-01T00:00:00Z")))
    ])
    await rig.run()
    #expect(try rig.record().prs.isEmpty)
    #expect(try await rig.board.task("TB-1")?.status == .inProgress)

    rig.seed { $0.request(.probeBranch) }
    rig.board.fakeGHRoutes([
      (
        "pr list",
        asList(
          ghJSONPull(2, state: "MERGED", merged: true, created: "2026-01-01T00:00:00Z"),
          ghJSONPull(7, state: "MERGED", merged: true, created: "2027-02-01T00:00:00Z"))
      )
    ])
    await rig.run()
    #expect(try rig.record().prs.map(\.number) == [7])
    #expect(try await rig.board.task("TB-1")?.status == .done)
  }

  @Test func aPullRequestWeAlreadyFollowAndNowSeeSettledIsBelievedWhateverItsAge() async throws {
    let rig = WorkerRig()
    try await rig.board.addTask("検索を速くする", status: .inReview)
    let followed = TrackedPullRequest(url: pullURL, number: 5, state: .open, title: "検索を速くする")
    rig.seedLinkedWithoutWorktree(prs: [followed])
    rig.board.fakeGHRoutes([
      ("pr list", asList(ghJSONPull(5, state: "MERGED", merged: true, created: "2026-01-01T00:00:00Z")))
    ])
    await rig.run()
    #expect(try await rig.board.task("TB-1")?.status == .done)
  }

  @Test func ofSeveralOpenPullRequestsAllAreFollowedAndOfTheSettledOnesOnlyTheNewest() async throws {
    let rig = WorkerRig()
    try await rig.board.addTask("検索を速くする", status: .inProgress)
    rig.seedLinkedWithoutWorktree()
    rig.board.fakeGHRoutes([
      (
        "pr list",
        asList(
          ghJSONPull(3, state: "CLOSED", created: "2027-02-01T00:00:00Z"),
          ghJSONPull(4, state: "CLOSED", created: "2027-02-02T00:00:00Z"), ghJSONPull(6), ghJSONPull(8))
      )
    ])
    await rig.run()
    #expect(Set(try rig.record().prs.map(\.number)) == [4, 6, 8])
  }

  // MARK: the sweep looks for a pull request nobody has seen yet

  private func seedRecent(
    _ rig: WorkerRig, idleDays: Double = 1, branch: String? = "feat/search", repository: String? = "o/r"
  ) {
    let idle = Date().addingTimeInterval(-idleDays * 86400)
    rig.seedLinkedWithoutWorktree(requests: [])
    rig.seed { record in
      record.branch = branch
      record.repository = repository
      record.updatedAt = idle
      record.createdAt = idle.addingTimeInterval(-3600)
    }
  }

  @Test func theSweepFindsAPullRequestOpenedAfterTheLastStopOrFromTheT3Ui() async throws {
    let rig = WorkerRig()
    try await rig.board.addTask("検索を速くする", status: .inProgress)
    seedRecent(rig)
    rig.board.fakeGHRoutes([("pr list", asList(ghJSONPull(5)))])

    #expect(await SessionHooks.sweep(force: true, context: rig.board.hookContext()) == 0)

    #expect(try await rig.board.task("TB-1")?.status == .inReview)
    #expect(try rig.record().prs.map(\.number) == [5])
    #expect(rig.board.ghCalls().count == 1)
    #expect(rig.runRecords().first?["trigger"] as? String == "sweep")
  }

  @Test(arguments: [
    (15.0, "feat/search", "o/r"),  // idle for more than 14 days
    (1.0, "main", "o/r"),  // the default branch has no pull request of its own
    (1.0, "feat/search", ""),  // no repository to ask about
  ])
  func theSweepLooksOnlyWhereAPullRequestIsPlausible(idleDays: Double, branch: String, repository: String) async throws
  {
    let rig = WorkerRig()
    try await rig.board.addTask("検索を速くする", status: .inProgress)
    seedRecent(rig, idleDays: idleDays, branch: branch, repository: repository.isEmpty ? nil : repository)
    rig.board.fakeGHRoutes([("pr list", asList(ghJSONPull(5)))])
    #expect(await SessionHooks.sweep(force: true, context: rig.board.hookContext()) == 0)
    #expect(rig.board.ghCalls().isEmpty)
    #expect(try await rig.board.task("TB-1")?.status == .inProgress)
  }

  @Test func theSweepKeepsItsTenMinuteThrottleForTheDiscoveryToo() async throws {
    let rig = WorkerRig()
    try await rig.board.addTask("検索を速くする", status: .inProgress)
    seedRecent(rig)
    rig.board.fakeGHRoutes([("pr list", "[]")])
    #expect(await SessionHooks.sweep(force: false, context: rig.board.hookContext()) == 0)
    #expect(await SessionHooks.sweep(force: false, context: rig.board.hookContext()) == 0)
    #expect(rig.board.ghCalls().count == 1)
  }

  @Test func sweepUsesTheRecordedBranchAfterTheCheckoutIsReused() async throws {
    let rig = WorkerRig()
    try await rig.board.addTask("work", status: .inProgress)
    seedRecent(rig)
    rig.seed { $0.cwd = rig.board.root }
    rig.board.fakeGit(branch: "feat/unrelated")
    rig.board.fakeGHRoutes([("pr list", "[]")])
    #expect(await SessionHooks.sweep(force: true, context: rig.board.hookContext()) == 0)
    #expect(try rig.record().branch == "feat/search")
    #expect(rig.board.ghCalls().contains { $0.contains("--head feat/search") })
  }

  @Test func theSweepIsToldAboutACandidateEvenWhenNoPullRequestIsTrackedYet() async throws {
    let rig = WorkerRig()
    try await rig.board.addTask("検索を速くする", status: .inProgress)
    seedRecent(rig)
    rig.seed { $0.candidateURLs = [repoURL9] }
    rig.board.fakeGHRoutes([("pr view", ghJSONPull(9))])
    #expect(await SessionHooks.sweep(force: true, context: rig.board.hookContext()) == 0)
    #expect(try rig.record().prs.map(\.number) == [9])
  }
}

@Suite("Worker: two pull requests of one task")
struct WorkerConcurrentMergeTests {
  private func twoRecords(_ rig: WorkerRig, status: Status = .inReview) async throws {
    try await rig.board.addTask("検索を速くする", status: status)
    let five = TrackedPullRequest(url: pullURL, number: 5, state: .open, title: "a")
    let nine = TrackedPullRequest(url: repoURL9, number: 9, state: .open, title: "b")
    rig.seedLinkedWithoutWorktree("t3:one", prs: [five])
    rig.seedLinkedWithoutWorktree("t3:two", prs: [nine])
  }

  /// The merge of #5 is seen; the other record still has #9 as open, though it has been merged too.
  @Test func aMergeLooksAgainAtTheOtherOpenPullRequestsOfTheTaskBeforeItDecides() async throws {
    let rig = WorkerRig()
    try await twoRecords(rig)
    rig.board.fakeGHRoutes([
      ("pr list", asList(ghJSONPull(5, state: "MERGED", merged: true))),
      ("pr view \(repoURL9)", ghJSONPull(9, state: "MERGED", merged: true)),
    ])

    await rig.run("t3:one")

    let task = try #require(try await rig.board.task("TB-1"))
    #expect(task.status == .done)
    #expect(task.completionReports.count == 1)
    #expect(try rig.record("t3:one").prs.first?.state == .merged)
    // the other record is not rewritten by somebody else's worker: its own worker finds #9 in its time
    #expect(try rig.record("t3:two").prs.first?.state == .open)
    #expect(rig.board.ghCalls().contains { $0.contains("pr view \(repoURL9)") })

    // ... and when it does, the finished task is not completed a second time
    rig.seed("t3:two") { $0.request(.probeBranch) }
    rig.board.fakeGHRoutes([("pr list", asList(ghJSONPull(9, state: "MERGED", merged: true)))])
    await rig.run("t3:two")
    #expect(try await rig.board.task("TB-1")?.completionReports.count == 1)
    #expect(try rig.record("t3:two").prs.first?.state == .merged)
  }

  @Test func aMergeStillWaitsWhenTheOtherPullRequestIsReallyOpen() async throws {
    let rig = WorkerRig()
    try await twoRecords(rig)
    rig.board.fakeGHRoutes([
      ("pr list", asList(ghJSONPull(5, state: "MERGED", merged: true))), ("pr view \(repoURL9)", ghJSONPull(9)),
    ])
    await rig.run("t3:one")
    #expect(try await rig.board.task("TB-1")?.status == .inReview)
  }

  @Test func theOtherPullRequestOfTheSameRecordIsLookedAtAgainToo() async throws {
    let rig = WorkerRig()
    try await rig.board.addTask("検索を速くする", status: .inReview)
    rig.seedLinkedWithoutWorktree(
      prs: [
        TrackedPullRequest(url: pullURL, number: 5, state: .open, title: "a"),
        TrackedPullRequest(url: repoURL9, number: 9, state: .open, title: "b"),
      ])
    // by branch only #5 is listed (#9 has another head); #9 is merged as well
    rig.board.fakeGHRoutes([
      ("pr list", asList(ghJSONPull(5, state: "MERGED", merged: true))),
      ("pr view \(repoURL9)", ghJSONPull(9, state: "MERGED", merged: true, head: "other")),
    ])
    await rig.run()
    #expect(try await rig.board.task("TB-1")?.status == .done)
    #expect(Set(try rig.record().prs.map(\.state)) == [.merged])
  }

  /// Both merges are seen by two workers at the same moment, each before the other has saved anything. Whatever order
  /// the saves land in, the task ends done, once.
  @Test(.tags(.timing)) func twoPullRequestsMergingAtTheSameTimeEndWithTheTaskDone() async throws {
    let rig = WorkerRig()
    try await twoRecords(rig)
    rig.seed("t3:one") { $0.branch = "feat/one" }
    rig.seed("t3:two") { $0.branch = "feat/two" }
    let sync = rig.board.root + "/sync"
    try FileManager.default.createDirectory(atPath: sync, withIntermediateDirectories: true)
    let five = asList(ghJSONPull(5, state: "MERGED", merged: true, head: "feat/one"))
    let nine = asList(ghJSONPull(9, state: "MERGED", merged: true, head: "feat/two"))
    // each `gh pr list` answers only after the OTHER worker's has started: both are in the air together
    rig.board.script(
      "gh",
      """
      echo "$PWD: $*" >> '\(rig.board.tools)/gh.log'
      case "$*" in
        *"pr list"*)
          touch "\(sync)/$$.started"
          i=0
          while [ "$(ls '\(sync)' | wc -l | tr -d ' ')" -lt 2 ] && [ $i -lt 200 ]; do sleep 0.05; i=$((i+1)); done
          case "$*" in
            *"--head feat/one"*) printf '%s\\n' '\(five)' ;;
            *"--head feat/two"*) printf '%s\\n' '\(nine)' ;;
          esac ;;
        *"pr view \(repoURL9)"*) printf '%s\\n' '\(ghJSONPull(9, state: "MERGED", merged: true))' ;;
        *"pr view \(pullURL)"*) printf '%s\\n' '\(ghJSONPull(5, state: "MERGED", merged: true))' ;;
      esac
      """)

    async let first = rig.run("t3:one")
    async let second = rig.run("t3:two")
    _ = await (first, second)

    let task = try #require(try await rig.board.task("TB-1"))
    #expect(task.status == .done)
    #expect(task.completionReports.count == 1)
    #expect(!rig.log.contains("board change failed"), "\(rig.log)")
  }
}

@Suite("Worker: the Run dialog's thread")
struct WorkerRunDialogTests {
  private func classifierSkips(_ rig: WorkerRig) {
    rig.board.fakeClassifier(answer: #"{"action":"skip","reason":"q"}"#)
  }

  @Test(.tags(.timing)) func theWorkerWaitsOnceAndFindsTheRunTheDialogRecordedMeanwhile() async throws {
    let rig = WorkerRig()
    try await rig.board.addTask("検索", status: .todo)
    classifierSkips(rig)
    rig.prompt("検索を速くして")
    let board = rig.board

    let started = Date()
    async let outcome = rig.run(runDialogGrace: 0.8)
    // the worker is waiting (the log says so); only then does the dialog record the run
    for _ in 0..<500 where !rig.log.contains("waiting") { try await Task.sleep(for: .milliseconds(10)) }
    #expect(rig.log.contains("waiting"))
    try await board.addRun(to: "TB-1", thread: "thr-1")
    #expect(await outcome == .done)

    #expect(Date().timeIntervalSince(started) >= 0.7)
    #expect(try rig.record().link == SessionLink(taskId: "TB-1", via: .run, applied: true))
    #expect(board.classifierCalls() == 0)
  }

  @Test(.tags(.timing)) func withoutARunTheClassifierIsAskedAfterTheWait() async throws {
    let rig = WorkerRig()
    try await rig.board.addTask("別件", status: .todo)
    classifierSkips(rig)
    rig.prompt("検索を速くして")
    let started = Date()
    await rig.run(runDialogGrace: 0.4)
    #expect(Date().timeIntervalSince(started) >= 0.35)
    #expect(rig.board.classifierCalls() == 1)
    #expect(rig.log.contains("waiting 0.4 s for a run of this thread"))
  }

  @Test(.tags(.timing)) func theWaitIsOnlyForTheFirstPromptAndOnlyForAThreadThatHasAnId() async throws {
    // the second prompt of a thread (one attempt spent): no wait
    let rig = WorkerRig()
    classifierSkips(rig)
    rig.prompt("やって")
    await rig.run(runDialogGrace: 0.3)
    #expect(try rig.record().attempts == 1)
    rig.prompt("もう一度", seq: 2)
    let second = Date()
    await rig.run(runDialogGrace: 5)
    #expect(Date().timeIntervalSince(second) < 3)
    #expect(try rig.record().attempts == 2)

    // a session keyed by the agent's own session id (no T3 thread id to look up a run by): no wait
    let other = WorkerRig()
    classifierSkips(other)
    other.seed("codex:abc") { record in
      record.lastPrompt = "やって"
      record.promptSeq = 1
      record.pendingPrompt = "やって"
      record.pendingSeq = 1
    }
    let third = Date()
    await other.run("codex:abc", runDialogGrace: 5)
    #expect(Date().timeIntervalSince(third) < 3)
    #expect(other.board.classifierCalls() == 1)
  }

  @Test(.tags(.timing)) func aPersonsLinkNeverWaits() async throws {
    let rig = WorkerRig()
    classifierSkips(rig)
    rig.prompt("やって")
    let started = Date()
    await rig.run(mode: .manual, runDialogGrace: 5)
    #expect(Date().timeIntervalSince(started) < 3)
  }

  @Test(.tags(.timing)) func aTaskNamedInThePromptNeedsNoWait() async throws {
    let rig = WorkerRig()
    try await rig.board.addTask("検索", status: .todo)
    rig.prompt("TB-1 をやって")
    let started = Date()
    await rig.run(runDialogGrace: 5)
    #expect(Date().timeIntervalSince(started) < 3)
    #expect(try rig.record().link?.via == .mention)
  }
}

@Suite("Worker: requests and the flag")
struct WorkerRequestTests {
  @Test func aBusyWorkerLeavesTheKindOfWorkItWasAskedForAndTheRunningOneDoesIt() async throws {
    let rig = WorkerRig()
    try await rig.board.addTask("検索を速くする", status: .inReview)
    rig.seedLinkedWithoutWorktree(
      prs: [TrackedPullRequest(url: pullURL, number: 5, state: .open, title: "a")], requests: [])
    rig.board.fakeGHRoutes([("pr view", ghJSONPull(5, state: "MERGED", merged: true))])
    let held = try #require(FileLock.acquire(path: rig.board.layout.workerLockPath(forKey: rig.key), timeout: 0))

    // the sweep finds the record's worker busy: it is not forgotten as "something is dirty"
    #expect(await rig.run(mode: .sweep) == .busy)
    var record = try rig.record()
    #expect(record.dirty)
    #expect(record.requests == [.recheckByURL])
    #expect(rig.board.ghCalls().isEmpty)
    held.release()

    // the next worker (an ordinary hook's) does what the sweep wanted
    await rig.run(mode: .hook)
    #expect(try await rig.board.task("TB-1")?.status == .done)
    record = try rig.record()
    #expect(record.requests.isEmpty)
    #expect(!record.dirty)
    #expect(rig.board.ghCalls().contains { $0.contains("pr view \(pullURL)") })
  }

  @Test func theFlagASecondWorkerSetsAfterTheLastLookIsCaughtByTheLookAfterTheRelease() async throws {
    let rig = WorkerRig()
    try await rig.board.addTask("検索を速くする", status: .inProgress)
    rig.seedLinkedWithoutWorktree()
    rig.board.fakeGHRoutes([("pr list", "[]")])
    let layout = rig.board.layout
    let store = rig.board.records
    let fired = Mutex(false)

    await rig.run(afterLastLook: {
      // a contender: the flag goes in after the holder's last look, and the holder still has the lock (the contender
      // fails to take it)
      guard
        fired.withLock({
          let was = $0; $0 = true; return !was
        })
      else { return }
      _ = store.update(key: "t3:thr-1", create: nil) { record in
        record.request(.probeBranch)
        record.dirty = true
        return true
      }
      #expect(FileLock.acquire(path: layout.workerLockPath(forKey: "t3:thr-1"), timeout: 0) == nil)
    })

    #expect(rig.board.ghCalls().count == 2)  // the second pass is the proof
    let record = try rig.record()
    #expect(!record.dirty)
    #expect(record.requests.isEmpty)
  }

  /// A request that arrives while a `gh` call is in the air is not wiped by the answer to the older one.
  @Test func aRequestMadeDuringAProbeSurvivesTheAnswerToTheOlderOne() async throws {
    let rig = WorkerRig()
    try await rig.board.addTask("検索を速くする", status: .inProgress)
    rig.seedLinkedWithoutWorktree()
    let record = rig.board.layout.recordPath(forKey: rig.key)
    let marker = rig.board.tools + "/first-call-done"
    rig.board.script(
      "gh",
      """
      echo "$PWD: $*" >> '\(rig.board.tools)/gh.log'
      if [ ! -f '\(marker)' ]; then
        touch '\(marker)'
        /usr/bin/plutil -replace requestSeq -integer 99 '\(record)'
        /usr/bin/plutil -replace dirty -bool YES '\(record)'
      fi
      echo '[]'
      """)
    await rig.run()
    // the dirty flag made a second pass, and the request was still there for it
    #expect(rig.board.ghCalls().count == 2)
    let after = try rig.record()
    #expect(after.requests.isEmpty)
    #expect(after.requestSeq == 99)
  }
}

@Suite("Pull request index")
struct PullRequestIndexTests {
  private func record(_ key: String, task: String?, _ prs: [TrackedPullRequest]) -> SessionRecord {
    var record = makeRecord(key: key)
    if let task { record.link = SessionLink(taskId: task, via: .classifier, applied: true) }
    record.prs = prs
    return record
  }

  @Test func theRecordsAreReadOnceHoweverOftenTheIndexIsAsked() {
    let reads = Mutex(0)
    let pulls = [TrackedPullRequest(url: "https://github.com/o/r/pull/1", number: 1, state: .open, title: "a")]
    let index = PullRequestIndex(load: {
      reads.withLock { $0 += 1 }
      return [
        record("t3:a", task: "TB-1", pulls), record("t3:b", task: "TB-1", pulls), record("t3:c", task: nil, pulls),
      ]
    })
    #expect(reads.withLock { $0 } == 0)  // lazily
    for _ in 0..<5 { _ = index.others(excluding: "t3:a") }
    #expect(reads.withLock { $0 } == 1)
    #expect(index.others(excluding: "t3:a")["TB-1"]?.count == 1)  // t3:b only; t3:c is linked to nothing
    #expect(index.others(excluding: "t3:x")["TB-1"]?.count == 2)
  }

  @Test func aRefreshReplacesOneRecordsEntry() {
    let open = TrackedPullRequest(url: "https://github.com/o/r/pull/1", number: 1, state: .open, title: "a")
    let index = PullRequestIndex(records: [record("t3:a", task: "TB-1", [open])])
    #expect(index.others(excluding: "t3:z")["TB-1"] == [open])
    var merged = open
    merged.state = .merged
    index.refresh(record("t3:a", task: "TB-1", [merged]))
    #expect(index.others(excluding: "t3:z")["TB-1"] == [merged])
    index.refresh(record("t3:a", task: "TB-1", []))
    #expect(index.others(excluding: "t3:z").isEmpty)
  }
}
