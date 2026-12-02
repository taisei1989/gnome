import Foundation
import Synchronization
import Testing

@testable import GnomeSessions

private let epoch = Date(timeIntervalSince1970: 1_800_000_000)

private func event(
  _ kind: SessionEventKind, agent: SessionAgent = .claude, prompt: String? = nil, session: String? = "s1",
  cwd: String? = "/work", pullRequest: Bool = false, urls: [String] = []
) -> SessionEvent {
  var event = SessionEvent(agent: agent, kind: kind)
  event.sessionId = session
  event.cwd = cwd
  event.prompt = prompt
  event.mentionsPullRequest = pullRequest
  event.pullRequestURLs = urls
  return event
}

@Suite("Front: merging an event into the record")
struct FrontMergeTests {
  private func merge(_ event: SessionEvent, _ record: inout SessionRecord, at: Date = epoch) -> SessionIngest.Merge {
    SessionIngest.merge(event, into: &record, now: at)
  }

  @Test func theSessionAndTheDirectoryAreRemembered() {
    var record = makeRecord()
    let result = merge(event(.sessionStart), &record, at: epoch.addingTimeInterval(5))
    #expect(result == SessionIngest.Merge(changed: true, spawnWorker: false))
    #expect(record.sessionId == "s1")
    #expect(record.cwd == "/work")
    #expect(record.updatedAt == epoch.addingTimeInterval(5))
    // the same facts again: nothing to save
    #expect(merge(event(.sessionStart), &record) == SessionIngest.Merge())
  }

  @Test func anIgnoredRecordIsNeverTouched() {
    var record = makeRecord()
    record.ignored = true
    let before = record
    #expect(merge(event(.prompt, prompt: "x"), &record) == SessionIngest.Merge())
    #expect(record == before)
  }

  @Test func aPromptOfAnUnlinkedThreadWaitsForTheClassifier() {
    var record = makeRecord()
    let result = merge(event(.prompt, prompt: "検索を速くして"), &record)
    #expect(result == SessionIngest.Merge(changed: true, spawnWorker: true))
    #expect(record.lastPrompt == "検索を速くして")
    #expect(record.promptSeq == 1)
    #expect(record.pendingPrompt == "検索を速くして")
    #expect(record.pendingSeq == 1)
  }

  @Test func aNewerPromptReplacesThePendingOne() {
    var record = makeRecord()
    _ = merge(event(.prompt, prompt: "first"), &record)
    _ = merge(event(.prompt, prompt: "second"), &record)
    #expect(record.pendingPrompt == "second")
    #expect(record.pendingSeq == 2)
    #expect(record.promptSeq == 2)
  }

  // A counter that wrapped is a wrong number, never a crashed hook (the agent's turn must not be disturbed).
  @Test func theCountersNeverTrapAtTheirLimit() {
    var record = makeRecord()
    record.promptSeq = Int.max
    record.requestSeq = Int.max
    record.attempts = 0
    _ = merge(event(.prompt, prompt: "x"), &record)
    #expect(record.pendingPrompt == "x")
    #expect(record.requests == [.classify])
    record.link = SessionLink(taskId: "TB-1", via: .classifier, applied: true)
    #expect(merge(event(.tool, pullRequest: true, urls: ["https://github.com/o/r/pull/1"]), &record).spawnWorker)
    var update = RecordUpdate()
    update.attemptsDelta = 1
    record.attempts = Int.max
    update.apply(to: &record)
    #expect(record.attempts == Int.min)
  }

  @Test func theSamePromptTwiceIsTwoPromptsForClaudeAndCodex() {
    for agent in [SessionAgent.claude, .codex] {
      var record = makeRecord()
      _ = merge(event(.prompt, agent: agent, prompt: "again"), &record)
      _ = merge(event(.prompt, agent: agent, prompt: "again"), &record)
      #expect(record.promptSeq == 2, "\(agent)")
    }
  }

  @Test func antigravityRepeatsThePromptOnEveryModelCallSoItIsDeduplicated() {
    var record = makeRecord(agent: "antigravity")
    #expect(merge(event(.prompt, agent: .antigravity, prompt: "検索を速くして"), &record).spawnWorker)
    for _ in 0..<5 {
      #expect(merge(event(.prompt, agent: .antigravity, prompt: "検索を速くして"), &record) == SessionIngest.Merge())
    }
    #expect(record.promptSeq == 1)
    // a different input is a new prompt
    #expect(merge(event(.prompt, agent: .antigravity, prompt: "次の依頼"), &record).spawnWorker)
    #expect(record.promptSeq == 2)
    #expect(record.pendingPrompt == "次の依頼")
  }

  @Test func aLinkedThreadKeepsNoPendingPromptAndStartsNoWorker() {
    var record = makeRecord().linked(to: "TB-1")
    let result = merge(event(.prompt, prompt: "もう一つ"), &record)
    #expect(result == SessionIngest.Merge(changed: true, spawnWorker: false))
    #expect(record.pendingPrompt == nil)
    #expect(record.promptSeq == 1)
  }

  @Test func afterThreeAttemptsPromptsAreNotClassifiedAnyMore() {
    var record = makeRecord()
    record.attempts = SessionLimits.maxClassifierAttempts
    let result = merge(event(.prompt, prompt: "x"), &record)
    #expect(result == SessionIngest.Merge(changed: true, spawnWorker: false))
    #expect(record.pendingPrompt == nil)
  }

  @Test func aHugePromptIsCut() {
    var record = makeRecord()
    _ = merge(event(.prompt, prompt: String(repeating: "あ", count: 9000)), &record)
    #expect(record.pendingPrompt?.count == SessionLimits.promptCharacters)
  }

  @Test func anEmptyPromptIsNothing() {
    var record = makeRecord()
    #expect(merge(event(.prompt, prompt: ""), &record) == SessionIngest.Merge(changed: true, spawnWorker: false))
    #expect(record.promptSeq == 0)
  }

  // MARK: tool

  @Test func aToolCallThatMentionsAPullRequestAsksForACheckOfALinkedThread() {
    var record = makeRecord().linked(to: "TB-1")
    #expect(merge(event(.tool, pullRequest: true), &record) == SessionIngest.Merge(changed: true, spawnWorker: true))
    #expect(record.requests == [.probeBranch])
    let firstSeq = record.requestSeq
    // asked again: saved and spawned again (a worker that is about to answer the first request must not wipe this one)
    #expect(merge(event(.tool, pullRequest: true), &record) == SessionIngest.Merge(changed: true, spawnWorker: true))
    #expect(record.requests == [.probeBranch])
    #expect(record.requestSeq > firstSeq)
  }

  @Test func aPullRequestUrlInTheCallBecomesACandidateToProbeByUrl() {
    var record = makeRecord().linked(to: "TB-1")
    let urls = ["https://github.com/o/r/pull/3"]
    #expect(
      merge(event(.tool, pullRequest: true, urls: urls), &record)
        == SessionIngest.Merge(changed: true, spawnWorker: true))
    #expect(record.requests == [.probeBranch, .recheckByURL])
    #expect(record.candidateURLs == urls)
    _ = merge(event(.tool, pullRequest: true, urls: urls + ["https://github.com/o/r/pull/4"]), &record)
    #expect(record.candidateURLs == urls + ["https://github.com/o/r/pull/4"])
  }

  @Test func theCandidatesAreCappedAtTheNewestTen() {
    var record = makeRecord().linked(to: "TB-1")
    for number in 1...14 {
      _ = merge(event(.tool, pullRequest: true, urls: ["https://github.com/o/r/pull/\(number)"]), &record)
    }
    #expect(record.candidateURLs.count == SessionRecord.maxCandidateURLs)
    #expect(record.candidateURLs.first == "https://github.com/o/r/pull/5")
    #expect(record.candidateURLs.last == "https://github.com/o/r/pull/14")
  }

  @Test func theHintIsKeptForAnUnlinkedThreadButTheLinkComesFirst() {
    var record = makeRecord()
    #expect(merge(event(.tool, pullRequest: true), &record) == SessionIngest.Merge(changed: true, spawnWorker: false))
    #expect(record.prCheckRequested)
  }

  @Test func anOrdinaryToolCallChangesNothing() {
    var record = makeRecord().linked(to: "TB-1")
    let before = record
    #expect(merge(event(.tool, session: nil, cwd: nil), &record) == SessionIngest.Merge())
    #expect(record == before)
  }

  // MARK: stop and the ends

  @Test func stopChecksPullRequestsAtMostEveryTwoMinutes() {
    var record = makeRecord().linked(to: "TB-1")
    let first = merge(event(.stop), &record, at: epoch)
    #expect(first.spawnWorker)
    #expect(record.prCheckRequested)

    // the worker answered it
    record.requests = []
    record.lastPRCheck = epoch
    let soon = merge(event(.stop), &record, at: epoch.addingTimeInterval(60))
    #expect(soon == SessionIngest.Merge())
    let later = merge(event(.stop), &record, at: epoch.addingTimeInterval(SessionLimits.prCheckInterval))
    #expect(later == SessionIngest.Merge(changed: true, spawnWorker: true))
  }

  @Test func stopWithARequestAlreadyOutstandingStartsTheWorkerAgain() {
    var record = makeRecord().linked(to: "TB-1")
    record.request(.probeBranch)
    record.lastPRCheck = epoch
    #expect(
      merge(event(.stop, session: nil, cwd: nil), &record, at: epoch.addingTimeInterval(1))
        == SessionIngest.Merge(changed: false, spawnWorker: true))
  }

  @Test func stopRescuesAPromptWhoseWorkerIsGone() {
    var record = makeRecord().withPrompt("waiting")
    #expect(merge(event(.stop), &record).spawnWorker)
    var exhausted = makeRecord().withPrompt("waiting")
    exhausted.attempts = SessionLimits.maxClassifierAttempts
    #expect(merge(event(.stop), &exhausted).spawnWorker == false)
    var nothing = makeRecord()
    #expect(merge(event(.stop), &nothing).spawnWorker == false)
  }

  @Test func sessionEndMarksTheRecordAndSessionStartReopensIt() {
    var record = makeRecord()
    #expect(merge(event(.sessionEnd), &record, at: epoch.addingTimeInterval(9)).changed)
    #expect(record.endedAt == epoch.addingTimeInterval(9))
    #expect(merge(event(.sessionStart), &record).changed)
    #expect(record.endedAt == nil)
  }
}

/// The front, then the ingest the front started (what the detached process does), against a temp board. `launches` holds
/// what the INGEST started (the worker, the sweep); `spools` what the front started (`--ingest <file>`).
private final class FrontRig: Sendable {
  let board = TempBoard()
  let launches = LaunchLog()
  let spools = LaunchLog()
  let payloadReads = Atomic<Int>(0)
  let clock = Mutex<Date>(epoch)

  var now: Date {
    get { clock.withLock { $0 } }
    set { clock.withLock { $0 = newValue } }
  }

  /// `ingest: false` leaves the spool file where the front put it.
  func front(
    _ kind: SessionEventKind, _ agent: SessionAgent = .claude, _ json: String, thread: String? = "thr-1",
    extra: [String: String] = [:], failLaunch: Bool = false, failWorkerLaunch: Bool = false, t3: Bool = false,
    ingest: Bool = true
  ) {
    let spools = self.spools
    let environment = board.environment(thread: thread, extra: extra)
    SessionFront.handle(
      kind: kind, agent: agent, t3Profile: t3,
      payload: {
        self.payloadReads.add(1, ordering: .relaxed)
        return Array(json.utf8)
      },
      context: FrontContext(
        environment: environment, home: board.home,
        launch: { arguments in
          spools.launcher(arguments)
          return failLaunch ? .failure(SessionError("posix_spawn failed")) : .success(())
        }, now: { self.now }, workingDirectory: { "/hook/cwd" }))
    guard ingest else { return }
    for arguments in spools.all
    where arguments.count == 3 && arguments[1] == "--ingest" && !ingested.contains(arguments[2]) {
      ingested.append(arguments[2])
      let launcher = launches.launcher
      SessionIngest.run(
        path: arguments[2], environment: environment, home: board.home,
        launch: { arguments in
          launcher(arguments)
          return failWorkerLaunch ? .failure(SessionError("posix_spawn failed")) : .success(())
        }, now: { self.now })
    }
  }

  private let ingestedPaths = Mutex<[String]>([])
  private var ingested: [String] {
    get { ingestedPaths.withLock { $0 } }
    set { ingestedPaths.withLock { $0 = newValue } }
  }

  func record(_ key: String = "t3:thr-1") -> SessionRecord? {
    if case .record(let record) = board.records.load(key: key) { return record }
    return nil
  }

  var sessionsExist: Bool { SessionFiles.exists(board.layout.sessionsDirectory) }
  var log: String { board.read(board.layout.logPath) ?? "" }
  var spoolFiles: [String] { SessionSpool.files(layout: board.layout) }
}

private let promptJSON = #"{"session_id":"s1","cwd":"/work","hook_event_name":"UserPromptSubmit","prompt":"検索を速くして"}"#
private let startJSON = #"{"session_id":"s1","cwd":"/work","hook_event_name":"SessionStart"}"#

@Suite("Front: end to end on a temp board")
struct FrontHandleTests {
  @Test func aPromptCreatesTheRecordAndStartsTheWorker() throws {
    let rig = FrontRig()
    rig.front(.prompt, .claude, promptJSON)
    let record = try #require(rig.record())
    #expect(record.agent == "claude")
    #expect(record.threadId == "thr-1")
    #expect(record.sessionId == "s1")
    #expect(record.cwd == "/work")
    #expect(record.pendingPrompt == "検索を速くして")
    #expect(rig.launches.all == [["session-hook", "--worker", "t3:thr-1"]])
  }

  @Test func theTrackingHookNeverTouchesTheBoardOrAnyChildProcess() throws {
    let rig = FrontRig()
    rig.board.fakeGH(response: "{}")
    rig.board.fakeClassifier(answer: "{}")
    rig.front(.prompt, .claude, promptJSON)
    rig.front(.stop, .claude, #"{"session_id":"s1"}"#)
    #expect(!SessionFiles.exists(rig.board.boardFile))
    #expect(rig.board.ghCalls().isEmpty)
    #expect(rig.board.classifierCalls() == 0)
  }

  @Test func offDoesNothingAtAllAndDoesNotEvenReadStdin() {
    let rig = FrontRig()
    rig.front(.prompt, .claude, promptJSON, extra: ["GNOME_SESSION_HOOK": "off"])
    #expect(rig.payloadReads.load(ordering: .relaxed) == 0)
    #expect(!rig.sessionsExist)
    #expect(rig.launches.all.isEmpty)
  }

  @Test func disabledInTheConfigDoesNothingAtAll() {
    let rig = FrontRig()
    rig.board.write(rig.board.layout.configPath, #"{"enabled":false}"#)
    rig.front(.prompt, .claude, promptJSON)
    #expect(rig.payloadReads.load(ordering: .relaxed) == 0)
    #expect(rig.record() == nil)
    #expect(rig.launches.all.isEmpty)
  }

  @Test func aBadConfigIsLoggedAndTheRestStillApplies() throws {
    let rig = FrontRig()
    rig.board.write(rig.board.layout.configPath, #"{"classifier":"nope"}"#)
    rig.front(.prompt, .claude, promptJSON)
    #expect(rig.log.contains("config:"))
    #expect(rig.record() != nil)
  }

  @Test func aSessionOutsideT3CodeIsNotOurs() {
    let rig = FrontRig()
    rig.front(.prompt, .claude, promptJSON, thread: nil)
    #expect(!rig.sessionsExist)
    #expect(rig.launches.all.isEmpty)
  }

  @Test func aSessionStartOutsideT3CodeLeavesOneLogLineAndNoRecord() {
    let rig = FrontRig()
    rig.front(.sessionStart, .claude, startJSON, thread: nil)
    #expect(rig.log.contains("not tracked"))
    #expect(rig.board.records.loadAll().isEmpty)
    #expect(rig.launches.all.isEmpty)
  }

  @Test func aSessionUnderTheWorktreesFolderIsTrackedByItsSessionId() throws {
    let rig = FrontRig()
    let json = #"{"session_id":"019a","cwd":"\#(rig.board.home)/.t3/worktrees/gnome/t3-1","prompt":"やって"}"#
    rig.front(.prompt, .codex, json, thread: nil)
    let record = try #require(rig.record("codex:019a"))
    #expect(record.threadId == nil)
    #expect(record.agent == "codex")
    #expect(rig.launches.workerKeys == ["codex:019a"])
  }

  // `--t3`: the agent's home is one only T3 Code uses (a Codex home or an Antigravity profile of T3's settings)

  @Test func theT3FlagTracksACodexSessionWithoutTheThreadEnvironmentOrTheWorktreePath() throws {
    let rig = FrontRig()
    let json = #"{"session_id":"019a","cwd":"/Users/x/code/gnome","prompt":"やって"}"#
    rig.front(.prompt, .codex, json, thread: nil, t3: true)
    let record = try #require(rig.record("codex:019a"))
    #expect(record.threadId == nil)
    #expect(record.agent == "codex")
    #expect(record.pendingPrompt == "やって")
    #expect(rig.launches.workerKeys == ["codex:019a"])
  }

  @Test func theT3FlagKeysAnAntigravityConversationByItsConversationId() throws {
    let rig = FrontRig()
    let json = #"{"conversationId":"conv-7d2","cwd":"/elsewhere","invocationNum":1,"lastUserInput":"検索を速くして"}"#
    rig.front(.prompt, .antigravity, json, thread: nil, t3: true)
    #expect(try #require(rig.record("antigravity:conv-7d2")).pendingPrompt == "検索を速くして")
    #expect(rig.launches.workerKeys == ["antigravity:conv-7d2"])
  }

  @Test func withoutTheT3FlagTheSameCodexSessionIsStillNotOurs() {
    let rig = FrontRig()
    rig.front(.prompt, .codex, #"{"session_id":"019a","cwd":"/Users/x/code/gnome","prompt":"やって"}"#, thread: nil)
    #expect(!rig.sessionsExist)
    #expect(rig.launches.all.isEmpty)
  }

  @Test func theT3FlagWithoutASessionIdLeavesNoRecordAndNoSpoolFile() {
    let rig = FrontRig()
    rig.front(.prompt, .codex, #"{"cwd":"/x","prompt":"やって"}"#, thread: nil, t3: true)
    #expect(rig.board.records.loadAll().isEmpty)
    #expect(rig.spoolFiles.isEmpty)  // the ingest dropped it: nothing could ever key it
    #expect(rig.launches.all.isEmpty)
  }

  @Test func theThreadEnvironmentStillNamesTheRecordUnderTheT3Flag() throws {
    let rig = FrontRig()
    rig.front(.prompt, .codex, #"{"session_id":"019a","prompt":"やって"}"#, thread: "thr-5", t3: true)
    #expect(try #require(rig.record("t3:thr-5")).threadId == "thr-5")
    #expect(rig.record("codex:019a") == nil)
  }

  @Test func aT3ProfilePayloadThatIsNotJSONIsLoggedWithoutTheThreadEnvironment() {
    let rig = FrontRig()
    rig.front(.prompt, .codex, "not json", thread: nil, t3: true)
    #expect(rig.log.contains("not a JSON object"))
    #expect(!rig.sessionsExist || rig.board.records.loadAll().isEmpty)
  }

  @Test func aSessionStartOfAT3ProfileCreatesItsRecordAndSessionEndMarksIt() throws {
    let rig = FrontRig()
    rig.front(.sessionStart, .codex, #"{"session_id":"019a","cwd":"/x"}"#, thread: nil, t3: true)
    #expect(try #require(rig.record("codex:019a")).endedAt == nil)
    rig.now = epoch.addingTimeInterval(30)
    rig.front(.sessionEnd, .codex, #"{"session_id":"019a","cwd":"/x"}"#, thread: nil, t3: true)
    #expect(try #require(rig.record("codex:019a")).endedAt == epoch.addingTimeInterval(30))
  }

  @Test func aToolCallWithoutAPullRequestReturnsBeforeTouchingAnyFile() {
    let rig = FrontRig()
    rig.front(
      .tool, .claude, #"{"session_id":"s1","tool_name":"Bash","tool_input":{"command":"ls"},"tool_response":"ok"}"#)
    #expect(!rig.sessionsExist)
    #expect(rig.launches.all.isEmpty)
  }

  @Test func aToolCallThatOpensAPullRequestAsksTheWorkerToLook() throws {
    let rig = FrontRig()
    rig.front(.prompt, .claude, promptJSON)
    // the thread gets linked meanwhile (the worker's business)
    _ = rig.board.records.update(key: "t3:thr-1", create: nil) { record in
      record.link = SessionLink(taskId: "TB-1", via: .classifier, applied: true)
      record.pendingPrompt = nil
      return true
    }
    let before = rig.launches.all.count
    rig.front(
      .tool, .claude,
      #"{"session_id":"s1","tool_name":"Bash","tool_input":{"command":"gh pr create --fill"},"tool_response":"https://github.com/o/r/pull/3"}"#
    )
    #expect(try #require(rig.record()).prCheckRequested)
    #expect(rig.launches.workerKeys.count == before + 1)
  }

  @Test func theSessionStartStartsTheSweepWhenItsStampIsOld() throws {
    let rig = FrontRig()
    rig.front(.sessionStart, .claude, startJSON)
    #expect(rig.launches.sweeps == 1)
    #expect(rig.launches.workerKeys.isEmpty)

    // a stamp from a moment ago: not due
    try SessionFiles.touch(rig.board.layout.sweepStampPath, date: rig.now.addingTimeInterval(-30))
    rig.front(.sessionStart, .claude, startJSON)
    #expect(rig.launches.sweeps == 1)

    // ... and from eleven minutes ago: due again
    try SessionFiles.touch(rig.board.layout.sweepStampPath, date: rig.now.addingTimeInterval(-660))
    rig.front(.sessionStart, .claude, startJSON)
    #expect(rig.launches.sweeps == 2)
  }

  @Test func stopStartsTheSweepToo() {
    let rig = FrontRig()
    rig.front(.stop, .claude, #"{"session_id":"s1"}"#)
    #expect(rig.launches.sweeps == 1)
    #expect(rig.launches.all == [["session-hook", "--sweep"]])
  }

  @Test func aPromptNeverStartsTheSweep() {
    let rig = FrontRig()
    rig.front(.prompt, .claude, promptJSON)
    #expect(rig.launches.sweeps == 0)
  }

  @Test func antigravityPreInvocationsStartTheWorkerOnlyOnce() throws {
    let rig = FrontRig()
    let json = #"{"conversationId":"c1","cwd":"/work","invocationNum":1,"lastUserInput":"検索を速くして"}"#
    for _ in 0..<4 { rig.front(.prompt, .antigravity, json) }
    #expect(rig.launches.workerKeys == ["t3:thr-1"])
    #expect(try #require(rig.record()).promptSeq == 1)
  }

  @Test func aPayloadThatIsNotJSONIsLoggedForAT3Thread() {
    let rig = FrontRig()
    rig.front(.prompt, .claude, "not json")
    #expect(rig.log.contains("not a JSON object"))
    #expect(rig.record() == nil)
    let outside = FrontRig()
    outside.front(.prompt, .claude, "not json", thread: nil)
    #expect(!outside.sessionsExist)
  }

  @Test func aWorkerThatCannotBeStartedIsLoggedAndTheRecordKeptForTheNextHook() throws {
    let rig = FrontRig()
    rig.front(.prompt, .claude, promptJSON, failWorkerLaunch: true)
    #expect(rig.log.contains("could not start `session-hook --worker t3:thr-1`"))
    #expect(try #require(rig.record()).pendingPrompt != nil)
    #expect(rig.spoolFiles.isEmpty)  // merged: the spool file is gone
  }

  @Test func anIngestThatCannotBeStartedIsLoggedAndTheSpoolFileKeptForTheSweep() throws {
    let rig = FrontRig()
    rig.front(.prompt, .claude, promptJSON, failLaunch: true, ingest: false)
    #expect(rig.log.contains("could not start `session-hook --ingest"))
    #expect(rig.spoolFiles.count == 1)
    #expect(rig.record() == nil)
  }

  @Test func theSweepDueRule() throws {
    let board = TempBoard()
    let now = epoch
    #expect(SessionIngest.sweepIsDue(layout: board.layout, now: now))
    try SessionFiles.ensureDirectory(board.layout.sessionsDirectory)
    try SessionFiles.touch(board.layout.sweepStampPath, date: now.addingTimeInterval(-599))
    #expect(!SessionIngest.sweepIsDue(layout: board.layout, now: now))
    try SessionFiles.touch(board.layout.sweepStampPath, date: now.addingTimeInterval(-600))
    #expect(SessionIngest.sweepIsDue(layout: board.layout, now: now))
  }

  // The ingest is detached: it may wait for the record's lock a little, and when it cannot get it the event stays spooled.
  @Test(.tags(.timing)) func aRecordHeldByAStuckProcessKeepsTheEventInTheSpoolInsteadOfDroppingIt() throws {
    let rig = FrontRig()
    try SessionFiles.ensureDirectory(rig.board.layout.sessionsDirectory)
    rig.front(.prompt, .claude, promptJSON, ingest: false)
    let spooled = try #require(rig.spoolFiles.first)
    let lock = try #require(FileLock.acquire(path: rig.board.layout.recordLockPath(forKey: "t3:thr-1"), timeout: 0))
    let outcome = SessionIngest.run(
      path: spooled, environment: rig.board.environment(), home: rig.board.home, launch: { _ in .success(()) },
      now: { epoch }, lockTimeout: 0.2)
    #expect(outcome == .kept)
    #expect(rig.spoolFiles == [spooled])
    #expect(rig.log.contains("record busy, the event stays in the spool"))
    lock.release()
    #expect(
      SessionIngest.run(
        path: spooled, environment: rig.board.environment(), home: rig.board.home, launch: { _ in .success(()) },
        now: { epoch }) == .ingested)
    #expect(rig.spoolFiles.isEmpty)
    #expect(try #require(rig.record()).pendingPrompt == "検索を速くして")
  }
}

@Suite("Front: the public entry")
struct SessionHooksFrontTests {
  @Test func theFrontReadsItsPayloadFromTheDescriptor() throws {
    let board = TempBoard()
    let launches = LaunchLog()
    let descriptor = payloadPipe(promptJSON)
    defer { close(descriptor) }
    let context = board.hookContext(launcher: launches.launcher)
    SessionHooks.front(event: "prompt", agent: "claude", stdin: descriptor, context: context)
    // the front only spooled the event and asked for an ingest; the record comes with the ingest
    #expect(board.records.loadAll().isEmpty)
    let ingest = try #require(launches.all.first)
    #expect(ingest.count == 3 && ingest[0] == "session-hook" && ingest[1] == "--ingest")
    #expect(SessionHooks.ingest(path: ingest[2], context: context) == 0)
    #expect(launches.workerKeys == ["t3:thr-1"])
    if case .record(let record) = board.records.load(key: "t3:thr-1") {
      #expect(record.pendingPrompt == "検索を速くして")
    } else {
      Issue.record("no record")
    }
  }

  @Test(arguments: [("nonsense", "claude"), ("prompt", "gemini"), ("", ""), ("prompt", "")])
  func anUnknownEventOrAgentIsALogLineNotAFailure(event: String, agent: String) {
    let board = TempBoard()
    let launches = LaunchLog()
    SessionHooks.front(
      event: event, agent: agent, stdin: -1, context: board.hookContext(launcher: launches.launcher))
    #expect(launches.all.isEmpty)
    #expect((board.read(board.layout.logPath) ?? "").contains("unknown event"))
  }

  @Test func unknownIsSilentWhenOff() {
    let board = TempBoard()
    var context = board.hookContext()
    context.environment["GNOME_SESSION_HOOK"] = "off"
    SessionHooks.front(event: "nonsense", agent: "claude", stdin: -1, context: context)
    #expect(!SessionFiles.exists(board.layout.sessionsDirectory))
  }
}

@Suite("Hook stdin")
struct SessionStdinTests {
  @Test func readsEverythingUntilEndOfFile() {
    let descriptor = payloadPipe("hello 日本語")
    defer { close(descriptor) }
    #expect(String(decoding: SessionStdin.read(descriptor: descriptor), as: UTF8.self) == "hello 日本語")
  }

  @Test func isCappedAtTheLimit() {
    let descriptor = payloadPipe(String(repeating: "x", count: 10_000))
    defer { close(descriptor) }
    #expect(SessionStdin.read(descriptor: descriptor, limit: 1000).count == 1000)
  }

  @Test func theLimitIsOneMebibyteAndThreeHundredMilliseconds() {
    #expect(SessionLimits.stdinBytes == 1_048_576)
    #expect(SessionLimits.stdinSeconds == 0.3)
  }

  @Test(.tags(.timing)) func anAgentThatNeverClosesThePipeIsNotWaitedForForever() {
    var descriptors: [Int32] = [-1, -1]
    #expect(pipe(&descriptors) == 0)
    defer {
      close(descriptors[0])
      close(descriptors[1])
    }
    _ = "partial".withCString { write(descriptors[1], $0, 7) }
    let started = Date()
    let bytes = SessionStdin.read(descriptor: descriptors[0], timeout: 0.4)
    let waited = Date().timeIntervalSince(started)
    #expect(String(decoding: bytes, as: UTF8.self) == "partial")
    #expect(waited >= 0.3)
    #expect(waited < 3)
  }
}
