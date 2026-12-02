import Foundation
import Testing

@testable import MCPCommand

// `gnome-mcp session-hook ...` (ADR 0005) through `AdminVerbs`: arguments, output and exit codes. The behaviour behind each
// verb is covered in GnomeSessionsTests; here the verbs run against a temp board (`TASKBOARD_FILE`, never the live one:
// rule R6), a temp home, FAKE `claude` / `gh` scripts on a private tool path and a recording launcher instead of the
// detached spawn.

private final class Launches: @unchecked Sendable {  // SAFETY: every access goes through `lock`
  private let lock = NSLock()
  private var calls: [[String]] = []
  private var spools: [[String]] = []
  /// What the ingest (or the verb under test) started: the worker, the sweep.
  func record(_ arguments: [String]) { lock.withLock { calls.append(arguments) } }
  /// What the front started: `--ingest <spool file>`.
  func recordIngest(_ arguments: [String]) { lock.withLock { spools.append(arguments) } }
  var all: [[String]] { lock.withLock { calls } }
  var ingests: [[String]] { lock.withLock { spools } }
}

private final class SessionWorld {
  let root = NSTemporaryDirectory() + "gnome-session-verb-test-" + UUID().uuidString
  var home: String { root + "/home" }
  var boardDirectory: String { root + "/board" }
  var boardFile: String { boardDirectory + "/board.json" }
  var tools: String { root + "/tools" }
  var sessions: String { boardDirectory + "/sessions" }
  let capture = Capture()
  let launches = Launches()
  private var ingested = 0

  init() {
    for directory in [home, boardDirectory, tools] {
      try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    }
  }

  deinit { try? FileManager.default.removeItem(atPath: root) }

  var toolDirectories: [String] { [tools, "/usr/bin", "/bin"] }

  /// The process environment a hook has, minus anything of the real one.
  func environment(thread: String? = "thr-1", extra: [String: String] = [:]) -> [String: String] {
    var environment = ["HOME": home, "TASKBOARD_FILE": boardFile, "PATH": "/usr/bin:/bin"]
    if let thread { environment["T3CODE_THREAD_ID"] = thread }
    return environment.merging(extra) { _, mine in mine }
  }

  func context(thread: String? = "thr-1", extra: [String: String] = [:]) -> AdminContext {
    let capture = self.capture
    return AdminContext(
      home: home, executable: "/unused/gnome-mcp", tools: nil, referenceServer: nil,
      out: { capture.writeOut($0) }, err: { capture.writeErr($0) },
      environment: environment(thread: thread, extra: extra))
  }

  /// `session-hook <arguments>` with `stdin` as the payload. A front event also runs the `--ingest` it asked for (what the
  /// detached process would do), so a record exists afterwards; `ingest: false` leaves the spool file.
  @discardableResult
  func run(
    _ arguments: [String], stdin text: String = "", thread: String? = "thr-1", extra: [String: String] = [:],
    ingest: Bool = true
  ) async -> Int32 {
    let status = await runOnce(arguments, stdin: text, thread: thread, extra: extra)
    guard ingest, status == 0 else { return status }
    while ingested < launches.ingests.count {
      let next = launches.ingests[ingested]
      ingested += 1
      _ = await runOnce(Array(next.dropFirst()), stdin: "", thread: thread, extra: extra)
    }
    return status
  }

  private func runOnce(_ arguments: [String], stdin text: String, thread: String?, extra: [String: String]) async
    -> Int32
  {
    var descriptors: [Int32] = [-1, -1]
    guard pipe(&descriptors) == 0 else { return -99 }
    let bytes = Array(text.utf8)
    _ = bytes.withUnsafeBytes { write(descriptors[1], $0.baseAddress, $0.count) }
    close(descriptors[1])
    defer { close(descriptors[0]) }
    let launches = self.launches
    return await AdminVerbs.sessionHook(
      arguments, context(thread: thread, extra: extra), stdin: descriptors[0],
      launcher: { arguments in
        if arguments.count == 3, arguments[1] == "--ingest" {
          launches.recordIngest(arguments)
        } else {
          launches.record(arguments)
        }
      }, toolDirectories: toolDirectories)
  }

  var printed: [String] { capture.stdout + capture.stderr }

  func put(_ path: String, _ text: String, mode: Int = 0o644) {
    try? FileManager.default.createDirectory(
      atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: path, contents: Data(text.utf8), attributes: [.posixPermissions: mode])
  }

  func read(_ path: String) -> String? {
    FileManager.default.contents(atPath: path).map { String(decoding: $0, as: UTF8.self) }
  }

  func script(_ name: String, _ body: String) {
    put(tools + "/" + name, "#!/bin/sh\n" + body + "\n", mode: 0o755)
  }

  func record(_ key: String) -> [String: Any]? {
    let name = key.replacingOccurrences(of: ":", with: "_")
    return (read(sessions + "/" + name + ".json"))
      .flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
  }

  var sessionsExist: Bool { FileManager.default.fileExists(atPath: sessions) }

  var spoolFiles: [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: sessions + "/spool")) ?? []).sorted().map {
      sessions + "/spool/" + $0
    }
  }
}

private let promptPayload =
  #"{"session_id":"s1","cwd":"/work","hook_event_name":"UserPromptSubmit","prompt":"検索を速くして"}"#

@Suite("session-hook: the front")
struct SessionFrontVerbTests {
  @Test(arguments: ["session-start", "prompt", "tool", "stop", "session-end"])
  func everyEventExitsZeroAndPrintsNothing(event: String) async {
    let world = SessionWorld()
    let status = await world.run([event, "--agent", "claude"], stdin: promptPayload)
    #expect(status == 0)
    #expect(world.printed.isEmpty)
  }

  @Test func aPromptRecordsTheThreadAndStartsTheWorkerDetached() async throws {
    let world = SessionWorld()
    #expect(await world.run(["prompt", "--agent", "claude"], stdin: promptPayload) == 0)
    #expect(world.printed.isEmpty)
    let record = try #require(world.record("t3:thr-1"))
    #expect(record["pendingPrompt"] as? String == "検索を速くして")
    #expect(record["threadId"] as? String == "thr-1")
    #expect(world.launches.all == [["session-hook", "--worker", "t3:thr-1"]])
  }

  @Test func theFrontOnlySpoolsTheEventAndTheIngestVerbMergesIt() async throws {
    let world = SessionWorld()
    #expect(await world.run(["prompt", "--agent", "claude"], stdin: promptPayload, ingest: false) == 0)
    #expect(world.printed.isEmpty)
    // the front returned after writing the spool file and asking for an ingest: no record, no worker yet
    #expect(world.record("t3:thr-1") == nil)
    #expect(world.launches.all.isEmpty)
    let spooled = try #require(world.spoolFiles.first)
    #expect(world.launches.ingests == [["session-hook", "--ingest", spooled]])

    #expect(await world.run(["--ingest", spooled], ingest: false) == 0)
    #expect(world.printed.isEmpty)
    #expect(world.spoolFiles.isEmpty)
    #expect(world.record("t3:thr-1")?["pendingPrompt"] as? String == "検索を速くして")
    #expect(world.launches.all == [["session-hook", "--worker", "t3:thr-1"]])
  }

  @Test func theIngestVerbTakesBothSpellingsAndNeedsAFile() async throws {
    let world = SessionWorld()
    await world.run(["prompt", "--agent", "claude"], stdin: promptPayload, ingest: false)
    let spooled = try #require(world.spoolFiles.first)
    #expect(await world.run(["--ingest=\(spooled)"], ingest: false) == 0)
    #expect(world.record("t3:thr-1") != nil)
    #expect(await world.run(["--ingest"], ingest: false) == 2)
    #expect(world.capture.stderr.first?.contains("--ingest needs a spool file") == true)
    #expect(await world.run(["--ingest="], ingest: false) == 2)
    // a path outside the spool is nothing the ingest touches
    let stray = world.root + "/stray.json"
    world.put(stray, "{}")
    #expect(await world.run(["--ingest", stray], ingest: false) == 0)
    #expect(FileManager.default.fileExists(atPath: stray))
  }

  @Test func theAgentOptionTakesBothSpellings() async {
    let world = SessionWorld()
    #expect(await world.run(["prompt", "--agent=codex"], stdin: promptPayload) == 0)
    #expect(world.record("t3:thr-1")?["agent"] as? String == "codex")
  }

  @Test(arguments: [
    ["prompt"], ["prompt", "--agent"], ["prompt", "--agent", "gemini"], ["prompt", "--agent", ""],
    ["prompt", "--agent", "claude", "--bogus"],
  ])
  func aMissingOrUnknownAgentIsStillQuietAndZero(arguments: [String]) async {
    let world = SessionWorld()
    #expect(await world.run(arguments, stdin: promptPayload) == 0)
    #expect(world.printed.isEmpty)
  }

  @Test(arguments: ["", "not json", "[1]", "{", "null", String(repeating: "x", count: 2_000)])
  func aGarbagePayloadIsQuietAndZero(payload: String) async {
    let world = SessionWorld()
    #expect(await world.run(["prompt", "--agent", "claude"], stdin: payload) == 0)
    #expect(world.printed.isEmpty)
    #expect(world.launches.all.isEmpty)
  }

  // `--t3`: the hook of a Codex home or an Antigravity profile only T3 Code uses (no thread environment, any directory)
  @Test func theT3FlagTracksACodexSessionOutsideTheThreadEnvironment() async throws {
    let world = SessionWorld()
    let payload = #"{"session_id":"019a","cwd":"/Users/x/code/gnome","prompt":"検索を速くして"}"#
    #expect(await world.run(["prompt", "--agent", "codex", "--t3"], stdin: payload, thread: nil) == 0)
    #expect(world.printed.isEmpty)
    let record = try #require(world.record("codex:019a"))
    #expect(record["agent"] as? String == "codex")
    #expect(record["pendingPrompt"] as? String == "検索を速くして")
    #expect(world.launches.all == [["session-hook", "--worker", "codex:019a"]])
  }

  @Test func theT3FlagTracksAnAntigravityConversationByItsConversationId() async throws {
    let world = SessionWorld()
    let payload = #"{"conversationId":"conv-7d2","cwd":"/elsewhere","invocationNum":1,"lastUserInput":"検索を速くして"}"#
    #expect(await world.run(["prompt", "--t3", "--agent", "antigravity"], stdin: payload, thread: nil) == 0)
    #expect(world.record("antigravity:conv-7d2") != nil)
  }

  @Test func theSameCodexSessionWithoutTheFlagIsNotOurs() async {
    let world = SessionWorld()
    let payload = #"{"session_id":"019a","cwd":"/Users/x/code/gnome","prompt":"検索を速くして"}"#
    #expect(await world.run(["prompt", "--agent", "codex"], stdin: payload, thread: nil) == 0)
    #expect(!world.sessionsExist)
    #expect(world.launches.all.isEmpty)
  }

  @Test func offAndOutsideT3CodeDoNothingAtAll() async {
    let off = SessionWorld()
    #expect(
      await off.run(["prompt", "--agent", "claude"], stdin: promptPayload, extra: ["GNOME_SESSION_HOOK": "off"]) == 0)
    #expect(!off.sessionsExist)
    #expect(off.launches.all.isEmpty)

    let outside = SessionWorld()
    #expect(await outside.run(["prompt", "--agent", "claude"], stdin: promptPayload, thread: nil) == 0)
    #expect(!outside.sessionsExist)
    #expect(outside.launches.all.isEmpty)
    #expect(outside.printed.isEmpty)
  }

  @Test func theFrontNeverWritesTheBoard() async {
    let world = SessionWorld()
    await world.run(["prompt", "--agent", "claude"], stdin: promptPayload)
    await world.run(["stop", "--agent", "claude"], stdin: #"{"session_id":"s1"}"#)
    #expect(!FileManager.default.fileExists(atPath: world.boardFile))
  }

  @Test func theFrontIsReachableThroughTheAdminDispatcher() async {
    let world = SessionWorld()
    #expect(await AdminVerbs.run(["session-hook", "status"], context: world.context()) == 0)
    #expect(world.capture.stdout.first?.hasPrefix("no session records in ") == true)
  }
}

@Suite("session-hook: the worker and the sweep")
struct SessionWorkerVerbTests {
  @Test func theWorkerClassifiesCreatesTheTicketAndLogsNothingToTheTerminal() async throws {
    let world = SessionWorld()
    world.script(
      "claude",
      "cat >/dev/null\necho '{\"action\":\"create\",\"title\":\"検索を速くする\",\"description\":\"索引を見直す。\"}'")
    await world.run(["prompt", "--agent", "claude"], stdin: promptPayload)

    #expect(await world.run(["--worker", "t3:thr-1"]) == 0)
    #expect(world.printed.isEmpty)
    let board = try #require(world.read(world.boardFile))
    #expect(board.contains("検索を速くする"))
    #expect(board.contains("t3-session:thr-1"))
    #expect(board.contains("in_progress"))
    let record = try #require(world.record("t3:thr-1"))
    let link = try #require(record["link"] as? [String: Any])
    #expect(link["taskId"] as? String == "TB-1")
    #expect(link["via"] as? String == "created")
    #expect(FileManager.default.fileExists(atPath: world.boardDirectory + "/automations/t3-sessions.json"))
  }

  @Test func theEqualsSpellingWorksToo() async throws {
    let world = SessionWorld()
    world.script("claude", "cat >/dev/null\necho '{\"action\":\"skip\",\"reason\":\"質問\"}'")
    await world.run(["prompt", "--agent", "claude"], stdin: promptPayload)
    #expect(await world.run(["--worker=t3:thr-1"]) == 0)
    #expect(world.record("t3:thr-1")?["attempts"] as? Int == 1)
  }

  @Test func theWorkerIsASilentNoOpWhenOff() async {
    let world = SessionWorld()
    world.script(
      "claude", "echo ran >> '\(world.root)/ran'\ncat >/dev/null\necho '{\"action\":\"skip\",\"reason\":\"x\"}'")
    await world.run(["prompt", "--agent", "claude"], stdin: promptPayload)
    #expect(await world.run(["--worker", "t3:thr-1"], extra: ["GNOME_SESSION_HOOK": "off"]) == 0)
    #expect(world.read(world.root + "/ran") == nil)
  }

  @Test func aWorkerWithoutAKeyIsAUsageError() async {
    let world = SessionWorld()
    #expect(await world.run(["--worker"]) == 2)
    #expect(world.capture.stderr.first?.contains("--worker needs a record key") == true)
    #expect(world.capture.stderr.contains { $0.contains("usage: gnome-mcp session-hook") })
    #expect(await world.run(["--worker="]) == 2)
  }

  @Test func theSweepTakesOnlyForce() async {
    let world = SessionWorld()
    #expect(await world.run(["--sweep", "--force"]) == 0)
    #expect(await world.run(["--sweep"]) == 0)
    #expect(await world.run(["--sweep", "--everything"]) == 2)
    #expect(world.capture.stderr.contains { $0.contains("unknown option for --sweep") })
  }
}

@Suite("session-hook: link, unlink, ignore, status")
struct SessionCommandVerbTests {
  /// A world whose board has one In Progress ticket, TB-1, made by a classifier that creates it.
  private func worldWithATicket() async -> SessionWorld {
    let world = SessionWorld()
    world.script("claude", "cat >/dev/null\necho '{\"action\":\"create\",\"title\":\"検索を速くする\",\"description\":\"\"}'")
    await world.run(["prompt", "--agent", "claude"], stdin: promptPayload)
    await world.run(["--worker", "t3:thr-1"])
    world.capture.reset()
    return world
  }

  @Test func linkTiesAnotherThreadToTheTicket() async throws {
    let world = await worldWithATicket()
    #expect(await world.run(["link", "tb-1", "--key", "t3:thr-2"], thread: nil) == 0)
    #expect(world.capture.stdout == ["linked t3:thr-2 to TB-1"])
    #expect(world.capture.stderr.isEmpty)
    let link = try #require(world.record("t3:thr-2")?["link"] as? [String: Any])
    #expect(link["taskId"] as? String == "TB-1")
    #expect(link["via"] as? String == "manual")
    #expect(link["applied"] as? Bool == true)
    let board = try #require(world.read(world.boardFile))
    #expect(board.contains("手動"))  // the comment a manual link leaves on the ticket
  }

  @Test func linkInsideAThreadNeedsNoKey() async {
    let world = await worldWithATicket()
    #expect(await world.run(["link", "TB-1"], thread: "thr-3") == 0)
    #expect(world.record("t3:thr-3") != nil)
  }

  @Test func linkErrorsAreExitOneOrTwoWithAMessage() async {
    let world = await worldWithATicket()
    #expect(await world.run(["link"]) == 2)
    #expect(world.capture.stderr.first?.contains("link needs a ticket id") == true)
    #expect(await world.run(["link", "--key", "x"]) == 2)

    world.capture.reset()
    #expect(await world.run(["link", "TB-1"], thread: nil) == 1)
    #expect(world.capture.stderr.first?.contains("T3CODE_THREAD_ID") == true)
    #expect(await world.run(["link", "nope"]) == 1)
    #expect(await world.run(["link", "TB-99"]) == 1)
    #expect(world.capture.stderr.contains { $0.contains("no task TB-99") })
    #expect(world.capture.stdout.isEmpty)
  }

  @Test func unlinkAndIgnore() async throws {
    let world = await worldWithATicket()
    #expect(await world.run(["unlink"]) == 0)
    #expect(world.capture.stdout == ["unlinked t3:thr-1"])
    #expect(world.record("t3:thr-1")?["link"] == nil)

    world.capture.reset()
    #expect(await world.run(["ignore", "--key=t3:thr-1"], thread: nil) == 0)
    #expect(world.capture.stdout == ["ignored t3:thr-1"])
    #expect(world.record("t3:thr-1")?["ignored"] as? Bool == true)

    world.capture.reset()
    #expect(await world.run(["ignore"], thread: nil) == 1)
    #expect(world.capture.stderr.first?.contains("not inside a T3 Code thread") == true)
  }

  @Test func statusListsRecordsAndCanPrintJSON() async throws {
    let world = await worldWithATicket()
    #expect(await world.run(["status"]) == 0)
    #expect(world.capture.stdout.count == 1)
    #expect(world.capture.stdout[0].contains("t3:thr-1  claude  TB-1 (created)"))

    world.capture.reset()
    #expect(await world.run(["status", "--json"]) == 0)
    let text = world.capture.stdout.joined(separator: "\n")
    let parsed = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [[String: Any]])
    #expect(parsed.count == 1)
    #expect(parsed[0]["key"] as? String == "t3:thr-1")
  }

  @Test func statusReportsAnUnreadableRecordOnStderr() async {
    let world = await worldWithATicket()
    world.put(world.sessions + "/t3_broken.json", "{ nope")
    world.capture.reset()
    #expect(await world.run(["status"]) == 0)
    #expect(world.capture.stderr.contains { $0.contains("unreadable record") && $0.hasSuffix("t3_broken.json") })
  }

  @Test func helpAndUnknownCommands() async {
    let world = SessionWorld()
    #expect(await world.run(["--help"]) == 0)
    #expect(world.capture.stdout.joined(separator: "\n").contains("gnome-mcp session-hook --worker <key>"))
    world.capture.reset()
    #expect(await world.run([]) == 2)
    #expect(world.capture.stderr.contains { $0.contains("usage: gnome-mcp session-hook") })
    world.capture.reset()
    #expect(await world.run(["frobnicate"]) == 2)
    #expect(world.capture.stderr.first?.contains("unknown session-hook command 'frobnicate'") == true)
  }
}
