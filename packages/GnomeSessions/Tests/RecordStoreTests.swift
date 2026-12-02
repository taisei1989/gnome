import Foundation
import JSCompat
import Testing

@testable import GnomeSessions

private let epoch = Date(timeIntervalSince1970: 1_800_000_000)

@Suite("Session layout")
struct LayoutTests {
  @Test func theFilesLiveNextToTheBoard() {
    let layout = SessionLayout(boardDirectory: "/b")
    #expect(layout.sessionsDirectory == "/b/sessions")
    #expect(layout.configPath == "/b/sessions/config.json")
    #expect(layout.logPath == "/b/sessions/hook.log")
    #expect(layout.runsPath == "/b/sessions/runs-v1.jsonl")
    #expect(layout.manifestPath == "/b/automations/t3-sessions.json")
    #expect(layout.recordPath(forKey: "t3:abc") == "/b/sessions/t3_abc.json")
    #expect(layout.recordLockPath(forKey: "t3:abc") == "/b/sessions/t3_abc.lock")
    #expect(layout.workerLockPath(forKey: "t3:abc") == "/b/sessions/t3_abc.worker.lock")
  }

  @Test func theBoardFileEnvironmentMovesEverything() {
    let layout = SessionLayout(environment: ["TASKBOARD_FILE": "/dev/board/board.json", "HOME": "/h"])
    #expect(layout.boardDirectory == "/dev/board")
    #expect(layout.sessionsDirectory == "/dev/board/sessions")
  }
}

@Suite("Session config")
struct ConfigTests {
  private func parse(_ text: String) -> (config: SessionConfig, problems: [String]) {
    SessionConfig.parse(Array(text.utf8))
  }

  @Test func theDefaults() {
    let config = SessionConfig()
    #expect(config.enabled)
    #expect(config.classifier == SessionConfig.defaultClassifier)
  }

  @Test func theDefaultClassifierSwitchesEverythingThatCouldRecurseOff() {
    let argv = SessionConfig.defaultClassifier
    #expect(argv.first == "claude")
    #expect(argv.starts(with: ["claude", "-p", "--model", "haiku"]))
    #expect(argv.contains("--no-session-persistence"))
    #expect(argv.contains("--strict-mcp-config"))
    #expect(argv.contains("--disable-slash-commands"))
    #expect(argv.contains(#"{"disableAllHooks":true}"#))
    let tools = argv.firstIndex(of: "--tools")
    #expect(tools != nil)
    #expect(tools.map { argv[$0 + 1] } == "")
  }

  @Test func anEmptyObjectIsTheDefaults() {
    let (config, problems) = parse("{}")
    #expect(config == SessionConfig())
    #expect(problems.isEmpty)
  }

  @Test func disabled() {
    #expect(parse(#"{"enabled":false}"#).config.enabled == false)
  }

  @Test func aCustomClassifier() {
    let (config, problems) = parse(#"{"classifier":["codex","exec","--skip-git-repo-check","-"]}"#)
    #expect(config.classifier == ["codex", "exec", "--skip-git-repo-check", "-"])
    #expect(problems.isEmpty)
  }

  @Test(arguments: [
    #"{"classifier":[]}"#, #"{"classifier":"claude -p"}"#, #"{"classifier":["claude",3]}"#, #"{"classifier":[""]}"#,
    #"{"classifier":null}"#,
  ])
  func aBadClassifierKeepsTheDefaultAndSaysSo(text: String) {
    let (config, problems) = parse(text)
    #expect(config.classifier == SessionConfig.defaultClassifier)
    #expect(problems.count == 1)
  }

  @Test func aBadPartDoesNotSpoilTheRest() {
    let (config, problems) = parse(#"{"enabled":"yes","classifier":["x"]}"#)
    #expect(config.enabled)
    #expect(config.classifier == ["x"])
    #expect(problems.count == 1)
  }

  @Test(arguments: ["", "[]", "nope", "42"])
  func whatIsNotAnObjectIsTheDefaultsWithAProblem(text: String) {
    let (config, problems) = parse(text)
    #expect(config == SessionConfig())
    #expect(problems.count == 1)
  }

  @Test func aMissingFileIsTheDefaultsWithoutAProblem() {
    let (config, problems) = SessionConfig.load(path: NSTemporaryDirectory() + "no-such-" + UUID().uuidString)
    #expect(config == SessionConfig())
    #expect(problems.isEmpty)
  }

  @Test func loadReadsTheFile() throws {
    let board = TempBoard()
    board.write(board.layout.configPath, #"{"enabled":false}"#)
    #expect(SessionConfig.load(path: board.layout.configPath).config.enabled == false)
  }
}

@Suite("Record store")
struct RecordStoreTests {
  @Test func roundTripKeepsEveryField() throws {
    var record = makeRecord().withPrompt("検索を速くして")
    record.sessionId = "s1"
    record.cwd = "/work"
    record.repository = "o/r"
    record.branch = "feat/x"
    record.endedAt = epoch.addingTimeInterval(60)
    record.link = SessionLink(taskId: "TB-3", via: .mention, applied: true)
    record.attempts = 2
    record.lastOutcome = "skip: question"
    record.prs = [pull(5, .draft).tracked]
    record.request(.probeBranch)
    record.request(.recheckByURL)
    record.candidateURLs = ["https://github.com/o/r/pull/7"]
    record.lastPRCheck = epoch.addingTimeInterval(30)
    record.dirty = true
    let decoded = try SessionStore.decode(try SessionStore.encode(record))
    #expect(decoded == record)
  }

  @Test func theEncodingIsStableAndEndsWithANewline() throws {
    let bytes = try SessionStore.encode(makeRecord())
    #expect(bytes.last == 0x0A)
    #expect(bytes == (try SessionStore.encode(makeRecord())))
  }

  @Test func anOlderOrSparseRecordStillDecodes() throws {
    let record = try SessionStore.decode(Array(#"{"key":"t3:x"}"#.utf8))
    #expect(record.key == "t3:x")
    #expect(record.agent == "manual")
    #expect(record.link == nil)
    #expect(record.prs.isEmpty)
    #expect(record.attempts == 0)
  }

  @Test func updateCreatesThenChangesTheFreshRecord() throws {
    let board = TempBoard()
    let store = board.records
    let created = store.update(key: "t3:thr-1", create: { makeRecord() }) { record in
      record.attempts = 1
      return true
    }
    guard case .saved(let first) = created else { Issue.record("not saved: \(created)"); return }
    #expect(first.attempts == 1)
    #expect(store.load(key: "t3:thr-1") == .record(first))

    let again = store.update(key: "t3:thr-1", create: nil) { record in
      record.attempts += 1
      return true
    }
    guard case .saved(let second) = again else { Issue.record("not saved: \(again)"); return }
    #expect(second.attempts == 2)
  }

  @Test func aBodyThatChangesNothingWritesNothing() throws {
    let board = TempBoard()
    _ = board.records.update(key: "t3:thr-1", create: { makeRecord() }) { _ in true }
    let before = SessionFiles.modificationDate(board.layout.recordPath(forKey: "t3:thr-1"))
    let outcome = board.records.update(key: "t3:thr-1", create: nil) { _ in false }
    guard case .unchanged(let record) = outcome else { Issue.record("not unchanged: \(outcome)"); return }
    #expect(record?.key == "t3:thr-1")
    #expect(SessionFiles.modificationDate(board.layout.recordPath(forKey: "t3:thr-1")) == before)
  }

  @Test func aMissingRecordWithoutCreateIsLeftMissing() {
    let board = TempBoard()
    let outcome = board.records.update(key: "t3:none", create: nil) { _ in true }
    #expect(outcome == .unchanged(nil))
    #expect(board.records.load(key: "t3:none") == .missing)
  }

  @Test func aCorruptRecordIsReportedAndReplacedWhenTheCallerCanCreate() throws {
    let board = TempBoard()
    board.write(board.layout.recordPath(forKey: "t3:bad"), "{ not json")
    guard case .corrupt = board.records.load(key: "t3:bad") else { Issue.record("not corrupt"); return }
    #expect(board.records.corruptFiles() == ["t3_bad.json"])
    #expect(board.records.loadAll().isEmpty)

    let notes = NoteBox()
    let outcome = board.records.update(key: "t3:bad", create: { makeRecord(key: "t3:bad") }, note: { notes.add($0) }) {
      _ in
      true
    }
    guard case .saved = outcome else { Issue.record("not saved: \(outcome)"); return }
    #expect(notes.all.count == 1)
    #expect(board.records.corruptFiles().isEmpty)
    // ... and without `create` the broken file is left for a person to see
    board.write(board.layout.recordPath(forKey: "t3:bad2"), "[]")
    #expect(board.records.update(key: "t3:bad2", create: nil) { _ in true } == .unchanged(nil))
    #expect(board.records.corruptFiles() == ["t3_bad2.json"])
  }

  @Test func theSessionsDirectoryIsPrivateAndTheRecordToo() throws {
    let board = TempBoard()
    _ = board.records.update(key: "t3:thr-1", create: { makeRecord() }) { _ in true }
    func mode(_ path: String) -> Int? {
      (try? FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int) ?? nil
    }
    #expect(mode(board.layout.sessionsDirectory) == 0o700)
    #expect(mode(board.layout.recordPath(forKey: "t3:thr-1")) == 0o600)
  }

  @Test func noTemporaryFileIsLeftBehind() throws {
    let board = TempBoard()
    for index in 0..<5 {
      _ = board.records.update(key: "t3:thr-1", create: { makeRecord() }) { record in
        record.attempts = index
        return true
      }
    }
    // the record and its lock file (the lock file stays: flock needs a file to lock), nothing else
    #expect(SessionFiles.list(board.layout.sessionsDirectory) == ["t3_thr-1.json", "t3_thr-1.lock"])
  }

  @Test func loadAllIsOldestFirstAndSkipsTheConfig() throws {
    let board = TempBoard()
    board.write(board.layout.configPath, "{}")
    for (key, age) in [("t3:b", 20.0), ("t3:a", 30.0), ("t3:c", 10.0)] {
      _ = board.records.update(key: key, create: { makeRecord(key: key, now: epoch.addingTimeInterval(-age)) }) { _ in
        true
      }
    }
    #expect(board.records.loadAll().map(\.key) == ["t3:a", "t3:b", "t3:c"])
    #expect(board.records.corruptFiles().isEmpty)
  }

  @Test(.tags(.timing)) func theLockSerializesWritersSoNoIncrementIsLost() async throws {
    let board = TempBoard()
    _ = board.records.update(key: "t3:thr-1", create: { makeRecord() }) { _ in true }
    let layout = board.layout
    await withTaskGroup(of: Void.self) { group in
      for _ in 0..<8 {
        group.addTask {
          for _ in 0..<5 {
            _ = SessionStore(layout: layout).update(key: "t3:thr-1", create: nil, lockTimeout: 10) { record in
              record.attempts += 1
              return true
            }
          }
        }
      }
    }
    guard case .record(let record) = board.records.load(key: "t3:thr-1") else { Issue.record("no record"); return }
    #expect(record.attempts == 40)
  }

  @Test func aHeldLockMakesUpdateBusyAndNothingIsWritten() throws {
    let board = TempBoard()
    try SessionFiles.ensureDirectory(board.layout.sessionsDirectory)
    let lock = try #require(FileLock.acquire(path: board.layout.recordLockPath(forKey: "t3:thr-1"), timeout: 0))
    defer { lock.release() }
    let outcome = board.records.update(key: "t3:thr-1", create: { makeRecord() }, lockTimeout: 0.05) { _ in true }
    #expect(outcome == .busy)
    #expect(board.records.load(key: "t3:thr-1") == .missing)
  }

  @Test func deleteForgetsARecord() {
    let board = TempBoard()
    _ = board.records.update(key: "t3:thr-1", create: { makeRecord() }) { _ in true }
    board.records.delete(key: "t3:thr-1")
    #expect(board.records.load(key: "t3:thr-1") == .missing)
  }

  // MARK: prune

  @Test func pruneForgetsRecordsUntouchedForThirtyDaysButNeverOneWithAnUnfinishedPullRequest() throws {
    let board = TempBoard()
    let now = epoch.addingTimeInterval(200 * 86400)
    func add(_ key: String, idleDays: Double, open: Bool = false, draft: Bool = false, merged: Bool = false) {
      var record = makeRecord(key: key, now: now.addingTimeInterval(-idleDays * 86400))
      if open { record.prs = [pull(5, .open).tracked] }
      if draft { record.prs = [pull(6, .draft).tracked] }
      if merged { record.prs = [pull(7, .merged).tracked] }
      _ = board.records.update(key: key, create: { record }) { _ in true }
    }
    add("t3:fresh", idleDays: 1)
    add("t3:month", idleDays: 31)
    add("t3:open-60", idleDays: 60, open: true)
    add("t3:open-400", idleDays: 400, open: true)
    add("t3:draft-400", idleDays: 400, draft: true)
    add("t3:merged-400", idleDays: 400, merged: true)
    let removed = board.records.prune(now: now)
    #expect(Set(removed) == ["t3:month", "t3:merged-400"])
    #expect(Set(board.records.loadAll().map(\.key)) == ["t3:fresh", "t3:open-60", "t3:open-400", "t3:draft-400"])
    // the lock files of what was forgotten go with it
    #expect(!SessionFiles.exists(board.layout.recordLockPath(forKey: "t3:month")))
  }

  @Test func pruneTakesTheRecordLockAndJudgesTheFreshRecord() throws {
    let board = TempBoard()
    let now = epoch.addingTimeInterval(200 * 86400)
    let old = makeRecord(key: "t3:old", now: now.addingTimeInterval(-60 * 86400))
    _ = board.records.update(key: "t3:old", create: { old }) { _ in true }

    // a holder of the record's lock: not pruned (and not waited for for long)
    let held = try #require(FileLock.acquire(path: board.layout.recordLockPath(forKey: "t3:old"), timeout: 0))
    #expect(board.records.prune(now: now).isEmpty)
    #expect(board.records.load(key: "t3:old") != .missing)
    held.release()

    // touched since the listing: the stale copy that the caller holds does not decide
    var touched = old
    touched.updatedAt = now
    _ = board.records.update(key: "t3:old", create: nil) { record in
      record = touched
      return true
    }
    #expect(board.records.prune(now: now, records: [old]).isEmpty)
    #expect(board.records.load(key: "t3:old") != .missing)
  }

  @Test func aSessionEndCountsAsTheLastActivity() {
    var record = makeRecord(now: epoch)
    record.endedAt = epoch.addingTimeInterval(5 * 86400)
    #expect(record.lastActivity == epoch.addingTimeInterval(5 * 86400))
    record.endedAt = nil
    #expect(record.lastActivity == epoch)
  }
}

private final class NoteBox: @unchecked Sendable {  // SAFETY: a test-only collector, touched by one thread
  private(set) var all: [String] = []
  func add(_ note: String) { all.append(note) }
}

@Suite("File lock")
struct FileLockTests {
  private func path() -> String { NSTemporaryDirectory() + "gnome-lock-test-" + UUID().uuidString }

  @Test func exclusiveUntilReleased() throws {
    let path = path()
    defer { unlink(path) }
    let first = try #require(FileLock.acquire(path: path, timeout: 0))
    #expect(FileLock.acquire(path: path, timeout: 0) == nil)
    first.release()
    first.release()  // a second release is harmless
    let second = try #require(FileLock.acquire(path: path, timeout: 0))
    second.release()
  }

  @Test func aDoubleReleaseDoesNotFreeANewHolder() throws {
    let path = path()
    defer { unlink(path) }
    let first = try #require(FileLock.acquire(path: path, timeout: 0))
    first.release()
    let second = try #require(FileLock.acquire(path: path, timeout: 0))
    first.release()
    #expect(FileLock.acquire(path: path, timeout: 0) == nil)
    second.release()
  }

  @Test func theLockIsFreedWhenTheHolderIsDropped() throws {
    let path = path()
    defer { unlink(path) }
    var holder = FileLock.acquire(path: path, timeout: 0)
    #expect(holder != nil)
    #expect(FileLock.acquire(path: path, timeout: 0) == nil)
    holder = nil
    #expect(FileLock.acquire(path: path, timeout: 0) != nil)
  }

  @Test func withRunsTheBodyUnderTheLockAndReleasesIt() throws {
    let path = path()
    defer { unlink(path) }
    let inside = FileLock.with(path: path, timeout: 0) { FileLock.acquire(path: path, timeout: 0) == nil }
    #expect(inside == true)
    #expect(FileLock.acquire(path: path, timeout: 0) != nil)
  }

  @Test func withReturnsNilWhenItCannotTakeTheLock() throws {
    let path = path()
    defer { unlink(path) }
    let held = try #require(FileLock.acquire(path: path, timeout: 0))
    defer { held.release() }
    var ran = false
    let result: Void? = FileLock.with(path: path, timeout: 0) { ran = true }
    #expect(result == nil)
    #expect(!ran)
  }

  @Test func withReleasesWhenTheBodyThrows() throws {
    struct Boom: Error {}
    let path = path()
    defer { unlink(path) }
    #expect(throws: Boom.self) {
      try FileLock.with(path: path, timeout: 0) { () throws -> Int in throw Boom() }
    }
    #expect(FileLock.acquire(path: path, timeout: 0) != nil)
  }

  /// There is no age at which a lock is "stale": a live holder keeps it however long it has held it.
  @Test func aLockHeldForALongTimeIsNeverStolen() throws {
    let path = path()
    defer { unlink(path) }
    let held = try #require(FileLock.acquire(path: path, timeout: 0))
    defer { held.release() }
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: path)
    #expect(FileLock.acquire(path: path, timeout: 0) == nil)
  }

  /// A holder that dies (here: is killed) frees the lock at once: no staleness to wait out.
  @Test(.tags(.timing)) func aKilledHoldersLockIsFreeAtOnce() throws {
    let path = path()
    defer { unlink(path) }
    let holder = Process()
    holder.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
    holder.arguments = [
      "-e",
      "use Fcntl qw(:flock); open(my $f, '>>', $ARGV[0]) or die; flock($f, LOCK_EX) or die; print \"locked\\n\"; $|=1; sleep 60;",
      path,
    ]
    let output = Pipe()
    holder.standardOutput = output
    try holder.run()
    defer { if holder.isRunning { holder.terminate() } }
    // wait for the child to say it has the lock
    var told = Data()
    while !String(decoding: told, as: UTF8.self).contains("locked") {
      let chunk = output.fileHandleForReading.availableData
      if chunk.isEmpty { break }
      told.append(chunk)
    }
    #expect(String(decoding: told, as: UTF8.self).contains("locked"))
    #expect(FileLock.acquire(path: path, timeout: 0) == nil)
    holder.terminate()
    holder.waitUntilExit()
    #expect(FileLock.acquire(path: path, timeout: 2) != nil)
  }

  /// Pruning unlinks the lock file while holding it: a waiter queued on the old file ends up with the new one.
  @Test func aWaiterOnAnUnlinkedLockFileLocksTheReplacement() throws {
    let path = path()
    defer { unlink(path) }
    let first = try #require(FileLock.acquire(path: path, timeout: 0))
    unlink(path)
    let second = try #require(FileLock.acquire(path: path, timeout: 0))  // a new file: free
    #expect(FileLock.acquire(path: path, timeout: 0) == nil)
    first.release()
    #expect(FileLock.acquire(path: path, timeout: 0) == nil)  // the old holder's release frees nothing of the new file
    second.release()
  }

  @Test(.tags(.timing)) func acquireWaitsForARelease() async throws {
    let path = path()
    defer { unlink(path) }
    let held = try #require(FileLock.acquire(path: path, timeout: 0))
    let waiter = Task.detached { FileLock.acquire(path: path, timeout: 5) != nil }
    try await Task.sleep(for: .milliseconds(150))
    held.release()
    #expect(await waiter.value)
  }

  @Test(.tags(.timing)) func acquireGivesUpAtTheDeadline() throws {
    let path = path()
    defer { unlink(path) }
    let held = try #require(FileLock.acquire(path: path, timeout: 0))
    defer { held.release() }
    let started = Date()
    #expect(FileLock.acquire(path: path, timeout: 0.2) == nil)
    let waited = Date().timeIntervalSince(started)
    #expect(waited >= 0.15)
    #expect(waited < 3)
  }
}

@Suite("Session files")
struct SessionFilesTests {
  @Test func writeAtomicallyReplacesAndReads() throws {
    let board = TempBoard()
    let path = board.root + "/a.txt"
    try SessionFiles.writeAtomically(path, bytes: Array("one".utf8))
    try SessionFiles.writeAtomically(path, bytes: Array("two".utf8))
    #expect(SessionFiles.read(path) == Array("two".utf8))
    #expect(SessionFiles.size(path) == 3)
    #expect(SessionFiles.read(board.root + "/missing") == nil)
  }

  @Test func readIsCappedAtTheLimit() throws {
    let board = TempBoard()
    let path = board.write(board.root + "/big.txt", String(repeating: "x", count: 200_000))
    #expect((SessionFiles.read(path, limit: 1000) ?? []).count >= 1000)
    #expect((SessionFiles.read(path, limit: 1000) ?? []).count < 200_000)
  }

  @Test func writeToAMissingDirectoryThrowsAndLeavesNothing() {
    #expect(throws: SessionError.self) {
      try SessionFiles.writeAtomically(NSTemporaryDirectory() + "no-dir-\(UUID().uuidString)/x", bytes: [1])
    }
  }

  @Test func ensureDirectoryIsMkdirP() throws {
    let board = TempBoard()
    let deep = board.root + "/a/b/c"
    try SessionFiles.ensureDirectory(deep)
    try SessionFiles.ensureDirectory(deep)
    #expect(SessionFiles.exists(deep))
  }

  @Test func appendAddsLines() throws {
    let board = TempBoard()
    let path = board.root + "/log"
    #expect(SessionFiles.append(path, bytes: Array("a\n".utf8)))
    #expect(SessionFiles.append(path, bytes: Array("b\n".utf8)))
    #expect(board.read(path) == "a\nb\n")
  }

  @Test func touchSetsTheModificationTime() throws {
    let board = TempBoard()
    let path = board.root + "/stamp"
    let when = Date(timeIntervalSince1970: 1_700_000_000)
    try SessionFiles.touch(path, date: when)
    let modified = try #require(SessionFiles.modificationDate(path))
    #expect(abs(modified.timeIntervalSince(when)) < 1)
  }

  @Test func executableIsARegularExecutableFile() throws {
    let board = TempBoard()
    let plain = board.write(board.root + "/plain", "x")
    let tool = board.script("tool", "exit 0")
    #expect(!SessionFiles.isExecutable(plain))
    #expect(SessionFiles.isExecutable(tool))
    #expect(!SessionFiles.isExecutable(board.tools))  // a directory
    #expect(!SessionFiles.isExecutable(board.root + "/missing"))
  }
}

@Suite("Tool locator")
struct ToolLocatorTests {
  @Test func theStandardListComesBeforeThePath() {
    let locator = ToolLocator.standard(home: "/Users/x", path: "/usr/bin:/bin:/opt/homebrew/bin:")
    #expect(
      locator.directories == ["/Users/x/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"])
    #expect(locator.pathValue == "/Users/x/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin")
    #expect(ToolLocator.standard(home: "/h", path: nil).directories.count == 3)
  }

  @Test func findLooksInOrderAndUsesAPathAsItIs() throws {
    let board = TempBoard()
    let other = board.root + "/other"
    try SessionFiles.ensureDirectory(other)
    board.write(other + "/tool", "#!/bin/sh\n", mode: 0o755)
    let mine = board.script("tool", "exit 0")
    #expect(ToolLocator(directories: [board.tools, other]).find("tool") == mine)
    #expect(ToolLocator(directories: [other, board.tools]).find("tool") == other + "/tool")
    #expect(ToolLocator(directories: []).find("tool") == nil)
    #expect(ToolLocator(directories: []).find(mine) == mine)
    #expect(ToolLocator(directories: []).find(board.root + "/nope") == nil)
  }

  @Test func theChildEnvironmentIsExplicit() {
    let locator = ToolLocator(directories: ["/a", "/b"])
    let env = locator.environment(
      base: ["PATH": "/evil", "T3CODE_THREAD_ID": "t", "HOME": "/h"], overrides: ["GNOME_SESSION_HOOK": "off"],
      removing: ["T3CODE_THREAD_ID"])
    #expect(env == ["PATH": "/a:/b", "HOME": "/h", "GNOME_SESSION_HOOK": "off"])
  }
}

@Suite("Hook log")
struct HookLogTests {
  @Test func oneLinePerWriteWithTheStampAndTheKey() throws {
    let board = TempBoard()
    let log = HookLog(layout: board.layout, now: { epoch })
    log.write("first\nsecond", key: "t3:thr-1")
    log.write("third")
    let lines = (board.read(board.layout.logPath) ?? "").split(separator: "\n").map(String.init)
    #expect(lines.count == 2)
    #expect(lines[0].contains(" [t3:thr-1] first second"))
    #expect(lines[1].hasSuffix(" third"))
    #expect(lines[1].hasPrefix(SessionClock.localStamp(epoch)))
  }

  @Test func rotatesPastOneMebibyte() throws {
    let board = TempBoard()
    let log = HookLog(layout: board.layout)
    board.write(board.layout.logPath, String(repeating: "x", count: SessionLimits.logRotateBytes + 1))
    log.write("after")
    #expect(SessionFiles.size(board.layout.logPath + ".1") == SessionLimits.logRotateBytes + 1)
    #expect((board.read(board.layout.logPath) ?? "").hasSuffix(" after\n"))
    #expect((SessionFiles.size(board.layout.logPath) ?? 0) < 200)
  }

  @Test func theStampIsIso8601WithTheOffset() {
    let tokyo = TimeZone(identifier: "Asia/Tokyo") ?? .current
    #expect(SessionClock.localStamp(Date(timeIntervalSince1970: 0), zone: tokyo) == "1970-01-01T09:00:00+09:00")
  }

  @Test func aLogThatCannotBeWrittenIsSilent() {
    // the sessions directory path is a file: nothing can be created, and nothing throws
    let board = TempBoard()
    board.write(board.layout.sessionsDirectory, "a file, not a directory")
    HookLog(layout: board.layout).write("lost")
  }
}

@Suite("Automation report")
struct AutomationReportTests {
  @Test func theManifestDescribesTheTrackerForSettings() throws {
    let value = try JSON.parse(JSString(AutomationReport.manifestText()))
    #expect(value["id"]?.stringValue?.string == "t3-sessions")
    #expect(value["name"]?.stringValue?.string == "T3 セッション連携")
    #expect(value["runs"]?.stringValue?.string == "../sessions/runs-v1.jsonl")
    #expect(value["log"]?.stringValue?.string == "../sessions/hook.log")
    #expect(value["v"]?.numberValue == 1)
  }

  @Test func theManifestIsWrittenOnlyWhenMissingOrDifferent() throws {
    let board = TempBoard()
    #expect(try AutomationReport.ensureManifest(layout: board.layout))
    let first = SessionFiles.modificationDate(board.layout.manifestPath)
    #expect(try AutomationReport.ensureManifest(layout: board.layout) == false)
    #expect(SessionFiles.modificationDate(board.layout.manifestPath) == first)
    board.write(board.layout.manifestPath, "{}")
    #expect(try AutomationReport.ensureManifest(layout: board.layout))
    #expect(board.read(board.layout.manifestPath) == AutomationReport.manifestText())
  }

  @Test func aRunLineIsOneCompactJSONObject() throws {
    let tokyo = TimeZone(identifier: "Asia/Tokyo") ?? .current
    let record = RunRecord(
      at: Date(timeIntervalSince1970: 0), trigger: "hook", summary: "PR #5 を TB-1 に追加",
      tasks: [RunTouch(id: "TB-1", title: "検索", action: .updated, source: "T3 セッション (Claude Code)")])
    let line = AutomationReport.runLine(record, zone: tokyo)
    #expect(!line.contains("\n"))
    let value = try JSON.parse(JSString(line))
    #expect(value["v"]?.numberValue == 1)
    #expect(value["at"]?.stringValue?.string == "1970-01-01T09:00:00+09:00")
    #expect(value["status"]?.stringValue?.string == "ok")
    #expect(value["trigger"]?.stringValue?.string == "hook")
    #expect(value["summary"]?.stringValue?.string == "PR #5 を TB-1 に追加")
    let task = try #require(value["tasks"]?.arrayValue?.first)
    #expect(task["id"]?.stringValue?.string == "TB-1")
    #expect(task["action"]?.stringValue?.string == "updated")
    #expect(task["title"]?.stringValue?.string == "検索")
  }

  @Test func thePastIsCutBackToItsLastLinesOnceTheFileIsTooBig() throws {
    let board = TempBoard()
    board.write(board.layout.runsPath, (1...50).map { "{\"n\":\($0)}" }.joined(separator: "\n") + "\n")
    AutomationReport.trim(layout: board.layout, rotateBytes: 100, keepLines: 10)
    let kept = (board.read(board.layout.runsPath) ?? "").split(separator: "\n").map(String.init)
    #expect(kept == (41...50).map { "{\"n\":\($0)}" })
    #expect((board.read(board.layout.runsPath) ?? "").hasSuffix("\n"))
  }

  @Test func aFileUnderTheByteLimitOrWithFewLinesIsLeftAlone() throws {
    let board = TempBoard()
    let text = (1...50).map { "{\"n\":\($0)}" }.joined(separator: "\n") + "\n"
    board.write(board.layout.runsPath, text)
    AutomationReport.trim(layout: board.layout, rotateBytes: 1 << 20, keepLines: 10)
    #expect(board.read(board.layout.runsPath) == text)
    AutomationReport.trim(layout: board.layout, rotateBytes: 10, keepLines: 500)
    #expect(board.read(board.layout.runsPath) == text)
    AutomationReport.trim(layout: TempBoard().layout, rotateBytes: 0, keepLines: 1)  // no file at all: nothing to do
  }

  @Test func appendKeepsTheRunsFileBoundedAndTheNewestLineLast() throws {
    let board = TempBoard()
    let filler = String(repeating: "x", count: 700)
    let old = (0..<(SessionLimits.runsKeepLines + 1_000)).map { "{\"n\":\($0),\"pad\":\"\(filler)\"}" }
    board.write(board.layout.runsPath, old.joined(separator: "\n") + "\n")
    let before = try #require(SessionFiles.size(board.layout.runsPath))
    #expect(before > SessionLimits.runsRotateBytes)
    try AutomationReport.append(
      RunRecord(at: epoch, trigger: "sweep", summary: "the newest", tasks: []), layout: board.layout)
    let lines = (board.read(board.layout.runsPath) ?? "").split(separator: "\n").map(String.init)
    #expect(lines.count == SessionLimits.runsKeepLines)
    #expect(lines.last?.contains("the newest") == true)
    #expect(lines.first?.hasPrefix("{\"n\":\(old.count - SessionLimits.runsKeepLines + 1),") == true)
    #expect(try #require(SessionFiles.size(board.layout.runsPath)) < before)
  }

  @Test func appendAddsOneLinePerRecord() throws {
    let board = TempBoard()
    let record = RunRecord(at: epoch, trigger: "sweep", summary: "s", tasks: [])
    try AutomationReport.append(record, layout: board.layout)
    try AutomationReport.append(record, layout: board.layout)
    #expect((board.read(board.layout.runsPath) ?? "").split(separator: "\n").count == 2)
  }
}

@Suite("Monotonic clock")
struct MonotonicClockTests {
  @Test func itNeverGoesBackwardsAndCountsInSeconds() {
    let first = MonotonicClock.nanoseconds()
    let second = MonotonicClock.nanoseconds()
    #expect(first > 0)
    #expect(second >= first)
    let seconds = MonotonicClock.seconds()
    #expect(seconds > 0)
    #expect(abs(seconds - Double(MonotonicClock.nanoseconds()) / 1_000_000_000) < 1)
  }
}
