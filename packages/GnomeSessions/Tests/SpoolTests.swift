import Foundation
import Synchronization
import Testing

@testable import GnomeSessions

// ADR 0005 section 1 (second review round): the front is a few syscalls. It writes the payload and the identity of its
// environment to the spool and starts the detached `session-hook --ingest`; the merge, the record lock, the worker and
// the sweep are the ingest's. These tests prove what the front does NOT do (take a lock, read a record) as much as what it
// does, and what the sweep does with a spool file nobody ingested.

private let epoch = Date(timeIntervalSince1970: 1_800_000_000)
private let promptPayload = #"{"session_id":"s1","cwd":"/work","prompt":"検索を速くして"}"#

private final class SpoolRig: Sendable {
  let board = TempBoard()
  let spools = LaunchLog()
  let launches = LaunchLog()

  func front(
    _ kind: SessionEventKind = .prompt, _ agent: SessionAgent = .claude, _ json: String = promptPayload,
    thread: String? = "thr-1", t3: Bool = false, home: String? = nil
  ) {
    let spools = self.spools
    SessionFront.handle(
      kind: kind, agent: agent, t3Profile: t3, payload: { Array(json.utf8) },
      context: FrontContext(
        environment: board.environment(thread: thread), home: home ?? board.home,
        launch: { arguments in
          spools.launcher(arguments)
          return .success(())
        }, now: { epoch }, workingDirectory: { "/hook/cwd" }))
  }

  var spoolFiles: [String] { SessionSpool.files(layout: board.layout) }

  func ingest(_ path: String, now: Date = epoch) -> SessionIngest.Outcome {
    let launches = self.launches
    return SessionIngest.run(
      path: path, environment: board.environment(), home: board.home,
      launch: { arguments in
        launches.launcher(arguments)
        return .success(())
      }, now: { now })
  }
}

@Suite("Front: the spool")
struct FrontSpoolTests {
  @Test func theFrontWritesTheRawPayloadAndTheIdentityOfItsEnvironmentAndStartsTheIngest() throws {
    let rig = SpoolRig()
    rig.front(.prompt, .codex, promptPayload, thread: "thr-9", t3: true)

    let path = try #require(rig.spoolFiles.first)
    #expect(rig.spoolFiles.count == 1)
    #expect(rig.spools.all == [["session-hook", "--ingest", path]])
    let name = (path as NSString).lastPathComponent
    #expect(name.range(of: #"^\d{13}-\d+-[0-9a-f]{8}\.json$"#, options: .regularExpression) != nil, "\(name)")
    #expect(name.hasPrefix("1800000000000-"))

    let bytes = try #require(SessionFiles.read(path))
    let spooled = try #require(SessionSpool.decode(bytes))
    #expect(spooled.agent == .codex)
    #expect(spooled.kind == .prompt)
    #expect(spooled.t3Profile)
    #expect(spooled.threadId == "thr-9")
    #expect(spooled.cwd == "/hook/cwd")
    #expect(spooled.receivedAt == epoch)
    #expect(String(decoding: spooled.payload, as: UTF8.self) == promptPayload)

    var info = stat()
    #expect(stat(path, &info) == 0)
    #expect(info.st_mode & 0o777 == 0o600)
    #expect(stat(rig.board.layout.spoolDirectory, &info) == 0)
    #expect(info.st_mode & 0o777 == 0o700)
    // atomic: no temporary file is left behind
    #expect(SessionSpool.temporaryFiles(layout: rig.board.layout).isEmpty)
  }

  @Test func aPayloadIsKeptByteForByteEvenWhenItIsNotUTF8OrJSON() throws {
    let bytes: [UInt8] = [0x7B, 0xFF, 0xFE, 0x0A, 0x00, 0x7D]
    let event = SpooledEvent(
      agent: .claude, kind: .tool, t3Profile: false, threadId: nil, cwd: nil, receivedAt: epoch, payload: bytes)
    #expect(SessionSpool.decode(try SessionSpool.encode(event)) == event)
    #expect(SessionSpool.decode(Array("no header".utf8)) == nil)
    #expect(SessionSpool.decode(Array("{\"v\":2}\n{}".utf8)) == nil)
  }

  // The front's whole point: it never waits for anybody. The record's lock, the worker's, the sweep's and the runs' are
  // all held by "someone else" and a record file sits there too; the front neither touches nor creates any of them.
  @Test(.tags(.timing)) func theFrontNeverTakesALockOrReadsARecord() throws {
    let rig = SpoolRig()
    let layout = rig.board.layout
    try SessionFiles.ensureDirectory(layout.sessionsDirectory)
    let held = try [
      layout.recordLockPath(forKey: "t3:thr-1"), layout.workerLockPath(forKey: "t3:thr-1"), layout.sweepLockPath,
      layout.runsLockPath,
    ].map { try #require(FileLock.acquire(path: $0, timeout: 0)) }
    defer { held.forEach { $0.release() } }
    let recordBytes = Array("this is not a record".utf8)
    try SessionFiles.writeAtomically(layout.recordPath(forKey: "t3:thr-1"), bytes: recordBytes)
    let before = SessionFiles.list(layout.sessionsDirectory)

    let started = MonotonicClock.seconds()
    rig.front(.prompt, .claude, promptPayload)
    rig.front(.stop, .claude, #"{"session_id":"s1"}"#)
    rig.front(.sessionStart, .claude, #"{"session_id":"s1"}"#)
    let elapsed = MonotonicClock.seconds() - started

    #expect(elapsed < 0.25, "three fronts took \(elapsed) s with every lock held")
    #expect(rig.spoolFiles.count == 3)
    #expect(rig.spools.all.count == 3)
    // nothing but the spool directory was added to the sessions directory, and the record is exactly what it was
    #expect(SessionFiles.list(layout.sessionsDirectory) == (before + ["spool"]).sorted())
    #expect(SessionFiles.read(layout.recordPath(forKey: "t3:thr-1")) == recordBytes)
    #expect(rig.launches.all.isEmpty)  // no worker, no sweep: those are the ingest's
  }

  @Test(.tags(.timing)) func anAgentThatNeverClosesThePipeIsWaitedForThreeHundredMillisecondsAtMost() throws {
    let rig = SpoolRig()
    var descriptors: [Int32] = [-1, -1]
    #expect(pipe(&descriptors) == 0)
    defer {
      close(descriptors[0])
      close(descriptors[1])
    }
    let partial = #"{"session_id":"s1","cwd":"/work","prompt":"x"#
    _ = partial.withCString { write(descriptors[1], $0, strlen($0)) }
    let started = MonotonicClock.seconds()
    SessionHooks.front(
      event: "prompt", agent: "claude", stdin: descriptors[0],
      context: rig.board.hookContext(launcher: rig.spools.launcher))
    let elapsed = MonotonicClock.seconds() - started
    #expect(elapsed >= 0.25 && elapsed < 1.0, "\(elapsed) s")
    let path = try #require(rig.spoolFiles.first)
    let bytes = try #require(SessionFiles.read(path))
    let spooled = try #require(SessionSpool.decode(bytes))
    #expect(String(decoding: spooled.payload, as: UTF8.self) == partial)
  }

  @Test func theStdinCapIsOneMebibyteAndTheDeadlineThreeHundredMilliseconds() {
    #expect(SessionLimits.stdinBytes == 1 << 20)
    #expect(SessionLimits.stdinSeconds == 0.3)
  }

  @Test(arguments: [
    (#"{"session_id":"s1","tool_name":"Bash","tool_input":{"command":"ls -la"},"tool_response":"ok"}"#, false),
    (#"{"session_id":"s1","tool_name":"Bash","tool_input":{"command":"gh pr create --fill"}}"#, true),
    (#"{"session_id":"s1","tool_name":"Bash","tool_response":"https://github.com/o/r/pull/3"}"#, true),
    (#"{"session_id":"s1","tool_name":"Bash","tool_response":"https:\/\/github.com\/o\/r\/pull\/3"}"#, true),
    (#"{"session_id":"s1","tool_name":"mcp__github__create_pull_request","tool_input":{}}"#, true),
    (#"{"session_id":"s1","tool_name":"mcp__github__Create-Pull-Request","tool_input":{}}"#, true),
    (#"{"session_id":"s1","tool_name":"mcp__x__PullRequest","tool_input":{}}"#, true),
  ])
  func aToolCallThatCannotMentionAPullRequestIsNotEvenSpooled(payload: String, spooled: Bool) {
    let rig = SpoolRig()
    rig.front(.tool, .claude, payload)
    #expect((rig.spoolFiles.count == 1) == spooled, "\(payload)")
    #expect(rig.spools.all.count == (spooled ? 1 : 0))
    if !spooled { #expect(!SessionFiles.exists(rig.board.layout.sessionsDirectory)) }
  }

  @Test func theRawCheckIsASupersetOfTheExactOne() {
    // whatever the exact detector calls a mention, the raw one lets through
    let samples: [(tool: String?, input: String, output: String)] = [
      ("mcp__github__create_pull_request", "{}", ""), ("Bash", "gh pr view 3", ""), ("Bash", "gh pr\"", ""),
      ("Bash", "", "see https://github.com/o/r/pull/12 now"), ("Bash", "https://github.com/o/r/pull/1", ""),
    ]
    for sample in samples
    where PullRequestMention.detect(toolName: sample.tool, input: sample.input, output: sample.output) {
      let payload =
        "{\"tool_name\":\"\(sample.tool ?? "")\",\"tool_input\":\"\(sample.input.replacingOccurrences(of: "\"", with: "\\\""))\",\"tool_response\":\"\(sample.output)\"}"
      #expect(SessionSpool.toolMayMentionPullRequest(Array(payload.utf8)), "\(payload)")
    }
  }

  @Test func aSessionIsT3sByTheThreadTheFlagOrAPayloadThatNamesAT3Worktree() {
    let none = SpoolRig()
    none.front(.prompt, .claude, promptPayload, thread: nil)
    #expect(none.spoolFiles.isEmpty)
    #expect(none.spools.all.isEmpty)

    let flag = SpoolRig()
    flag.front(.prompt, .codex, #"{"session_id":"019a","cwd":"/anywhere"}"#, thread: nil, t3: true)
    #expect(flag.spoolFiles.count == 1)

    let rig = SpoolRig()
    let home = rig.board.home
    rig.front(.prompt, .codex, #"{"session_id":"019a","cwd":"\#(home)/.t3/worktrees/gnome/t3-1"}"#, thread: nil)
    #expect(rig.spoolFiles.count == 1)
    let other = SpoolRig()
    other.front(
      .prompt, .codex, #"{"session_id":"019a","cwd":"\#(other.board.home)/.t3/worktrees-old/x"}"#, thread: nil)
    // the raw check lets a near miss through (it is a prefix match on bytes) ...
    #expect(other.spoolFiles.count <= 1)
    if let path = other.spoolFiles.first {
      // ... and the ingest, which parses the payload, is exact
      #expect(other.ingest(path) == .discarded)
      #expect(other.spoolFiles.isEmpty)
      #expect(other.board.records.loadAll().isEmpty)
    }
  }

  @Test func offAndDisabledAreRejectedBeforeStdinIsRead() {
    let reads = Atomic<Int>(0)
    for (extra, config) in [(["GNOME_SESSION_HOOK": "off"], nil), ([:], #"{"enabled":false}"#)]
      as [([String: String], String?)]
    {
      let board = TempBoard()
      if let config { board.write(board.layout.configPath, config) }
      SessionFront.handle(
        kind: .prompt, agent: .claude,
        payload: {
          reads.add(1, ordering: .relaxed)
          return Array(promptPayload.utf8)
        },
        context: FrontContext(
          environment: board.environment(extra: extra), home: board.home, launch: { _ in .success(()) },
          now: { epoch }))
      #expect(!SessionFiles.exists(board.layout.spoolDirectory))
    }
    #expect(reads.load(ordering: .relaxed) == 0)
  }
}

@Suite("Ingest and the sweep of old spool files")
struct IngestTests {
  @Test func theIngestMergesTheEventStartsTheWorkerAndDeletesTheSpoolFile() throws {
    let rig = SpoolRig()
    rig.front(.prompt, .claude, promptPayload)
    let path = try #require(rig.spoolFiles.first)
    #expect(rig.ingest(path) == .ingested)
    #expect(rig.spoolFiles.isEmpty)
    guard case .record(let record) = rig.board.records.load(key: "t3:thr-1") else {
      Issue.record("no record")
      return
    }
    #expect(record.pendingPrompt == "検索を速くして")
    #expect(record.threadId == "thr-1")
    #expect(rig.launches.workerKeys == ["t3:thr-1"])
  }

  @Test func theIngestDedupesAntigravitysPreInvocationRepeatsAndMergesThemInOrder() throws {
    let rig = SpoolRig()
    let json = #"{"conversationId":"c1","cwd":"/work","invocationNum":1,"lastUserInput":"検索を速くして"}"#
    for _ in 0..<3 { rig.front(.prompt, .antigravity, json) }
    #expect(rig.spoolFiles.count == 3)
    for path in rig.spoolFiles { #expect(rig.ingest(path) == .ingested) }
    guard case .record(let record) = rig.board.records.load(key: "t3:thr-1") else {
      Issue.record("no record")
      return
    }
    #expect(record.promptSeq == 1)
    #expect(rig.launches.workerKeys == ["t3:thr-1"])
  }

  @Test func theIngestOnlyReadsFilesOfTheSpoolDirectory() throws {
    let rig = SpoolRig()
    let stray = rig.board.write(rig.board.boardDirectory + "/stray.json", "{}")
    #expect(rig.ingest(stray) == .discarded)
    #expect(SessionFiles.exists(stray))  // not ours to delete
    #expect(rig.ingest(rig.board.layout.spoolDirectory + "/../stray.json") == .discarded)
    #expect(SessionFiles.exists(stray))
    #expect(rig.ingest(rig.board.layout.spoolDirectory + "/missing.json") == .discarded)
  }

  @Test func aSpoolFileThatIsNotAnEventIsDroppedAndLogged() throws {
    let rig = SpoolRig()
    try SessionFiles.ensureDirectory(rig.board.layout.spoolDirectory)
    let path = rig.board.write(rig.board.layout.spoolDirectory + "/0000000000001-1-deadbeef.json", "garbage")
    #expect(rig.ingest(path) == .discarded)
    #expect(!SessionFiles.exists(path))
    #expect((rig.board.read(rig.board.layout.logPath) ?? "").contains("is not an event"))
  }

  private func spool(_ rig: SpoolRig, ageHours: Double, name: String) throws -> String {
    rig.front(.prompt, .claude, promptPayload)
    let path = try #require(rig.spoolFiles.last)  // the new one: its name starts with the (later) clock
    let renamed = rig.board.layout.spoolDirectory + "/" + name
    try FileManager.default.moveItem(atPath: path, toPath: renamed)
    try SessionFiles.touch(renamed, date: epoch.addingTimeInterval(-ageHours * 3600))
    return renamed
  }

  @Test func theSweepIngestsASpoolFileThatIsOlderThanAnHourAndLeavesAYoungerOneAlone() throws {
    let rig = SpoolRig()
    let young = try spool(rig, ageHours: 0.5, name: "0000000000001-1-aaaaaaaa.json")
    let old = try spool(rig, ageHours: 2, name: "0000000000002-1-bbbbbbbb.json")
    let result = SessionIngest.sweepStale(
      layout: rig.board.layout, environment: rig.board.environment(), home: rig.board.home,
      launch: { _ in .success(()) }, now: { epoch })
    #expect(result.ingested == 1 && result.dropped == 0)
    #expect(SessionFiles.exists(young))
    #expect(!SessionFiles.exists(old))
    #expect(rig.board.records.loadAll().count == 1)
  }

  @Test func theSweepDropsASpoolFileThatIsADayOldAndAWritersLeftoverTemporaryFile() throws {
    let rig = SpoolRig()
    let ancient = try spool(rig, ageHours: 30, name: "0000000000001-1-aaaaaaaa.json")
    let leftover = rig.board.write(rig.board.layout.spoolDirectory + "/0000000000002-2-cccccccc.json.tmp-9-1", "x")
    try SessionFiles.touch(leftover, date: epoch.addingTimeInterval(-2 * 3600))
    let freshLeftover = rig.board.write(rig.board.layout.spoolDirectory + "/0000000000003-3-dddddddd.json.tmp-9-2", "x")
    try SessionFiles.touch(freshLeftover, date: epoch)
    let result = SessionIngest.sweepStale(
      layout: rig.board.layout, environment: rig.board.environment(), home: rig.board.home,
      launch: { _ in .success(()) }, now: { epoch })
    #expect(result.ingested == 0 && result.dropped == 1)
    #expect(!SessionFiles.exists(ancient))
    #expect(!SessionFiles.exists(leftover))
    #expect(SessionFiles.exists(freshLeftover))
    #expect(rig.board.records.loadAll().isEmpty)
  }

  @Test func theWholeSweepDoesItBeforeLookingAtTheRecords() async throws {
    let rig = SpoolRig()
    _ = try spool(rig, ageHours: 2, name: "0000000000001-1-aaaaaaaa.json")
    var context = rig.board.hookContext(launcher: rig.launches.launcher, now: { epoch })
    context.environment["GNOME_SESSION_HOOK"] = nil
    #expect(await SessionHooks.sweep(force: true, context: context) == 0)
    #expect(rig.spoolFiles.isEmpty)
    #expect(rig.board.records.loadAll().count == 1)
  }
}
