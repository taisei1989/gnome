// In-process golden replay: run the PRODUCTION server (`MCPServer` over a real `TaskboardStore` on a
// temp directory) against a recorded scenario with the frozen clock and the oracle's LCG, then compare
// replies and final files with the normalizing comparator. No Node, no subprocess: this is what
// `swift test` runs for every scenario in conformance/goldens (the Node side, `make conformance`,
// adds differential fuzzing, lock interop and the shipped binary).
//
// MARK: Usage
//
//   let scenario = try Scenario.load(name: name, from: goldens)
//   let run = try await InProcessDriver().run(scenario)
//   let problems = Verdict.compare(scenario, run)            // [] == conforms
//   #expect(problems.isEmpty, "\(problems.joined(separator: "\n"))")

public import Foundation
public import JSCompat
internal import TaskboardCore
public import TaskboardMCP
internal import TaskboardParity
internal import TaskboardStore

/// What one replay produced.
public struct ReplayRun: Sendable {
  public let replies: [String]
  public let files: [String: Data?]
  /// Violated timing assertions (`elapsed_ms in [lo, hi]` of the recording), empty when all held.
  public let timingProblems: [String]
  public init(replies: [String], files: [String: Data?], timingProblems: [String] = []) {
    self.replies = replies
    self.files = files
    self.timingProblems = timingProblems
  }
}

/// Collects the server's output lines in arrival order.
public actor CollectingSink: LineSink {
  public private(set) var lines: [String] = []
  public init() {}
  public func write(_ line: JSString) async { lines.append(line.string) }

  /// Waits (polling) until a reply whose `id` is `id` (canonical JSON text) arrived. The timeout only turns a lost
  /// reply into a failure instead of a hang, so it is far above what any loaded machine needs.
  func waitForReply(id: String, timeout: Duration = .seconds(60)) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
      if lines.contains(where: { Verdict.replyID($0) == id }) { return true }
      try? await Task.sleep(for: .milliseconds(5))
    }
    return false
  }

  func waitForCount(_ count: Int, timeout: Duration = .seconds(60)) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
      if lines.count >= count { return true }
      try? await Task.sleep(for: .milliseconds(5))
    }
    return false
  }
}

public struct InProcessDriver: Sendable {
  public init() {}

  /// Plan (every step is mandatory, they are what makes the replay equal the oracle run):
  /// 1. temp scratch dir; write `scenario.seedFiles`; `TASKBOARD_FILE` = <scratch>/board.json unless
  ///    `!scenario.setsBoardFile` (then HOME = scratch and the default path applies).
  /// 2. `store = TaskboardStore(location:, clock: FrozenClock(scenario.freeze) | SystemClock(),
  ///    zone: SystemTimeZone(identifier: scenario.timeZone), random: FreezeLCG())`;
  ///    `environment = MCPEnvironment.fromProcess(scenario.environment + HOME/TASKBOARD_FILE, ...)`.
  /// 3. feed `scenario.requests` as stdin chunks, close at the end, run `MCPServer.run` to completion collecting
  ///    replies in a `CollectingSink`.
  /// 4. read the scratch dir back (`ReplayRun.files`), remove it.
  /// The recording's sequencing is reproduced like the harness did it: a `tools/call` is sent alone and its reply
  /// awaited (`callWait`), everything else goes in one chunk with its neighbours (so the reference's "synchronous
  /// replies first" order is exercised). The scenarios whose harness step ran an external actor or sent without
  /// waiting (12, 16, 26, 27, 29) have a script of their own below. File mtimes are not recorded: 25 backdates its
  /// lock by 20 s, as the harness did.
  public func run(_ scenario: Scenario) async throws -> ReplayRun {
    let fm = FileManager.default
    let scratch = fm.temporaryDirectory.appendingPathComponent("gnome-replay-\(UUID().uuidString)").path
    try fm.createDirectory(atPath: scratch, withIntermediateDirectories: true)
    defer { try? fm.removeItem(atPath: scratch) }
    for (name, bytes) in scenario.seedFiles { try bytes.write(to: URL(fileURLWithPath: scratch + "/" + name)) }
    for name in scenario.seedDirectories {
      try fm.createDirectory(atPath: scratch + "/" + name, withIntermediateDirectories: false)
    }
    if scenario.number == 25 {
      let old = Date(timeIntervalSinceNow: -20)
      try fm.setAttributes([.modificationDate: old], ofItemAtPath: scratch + "/board.lock")
    }

    var env = scenario.environment
    env["HOME"] = scratch
    if scenario.setsBoardFile { env["TASKBOARD_FILE"] = scratch + "/board.json" }
    let location = StoreLocation.fromEnvironment(env)
    let clock: any TimestampClock =
      scenario.freeze.map {
        FrozenClock(baseEpochMilliseconds: $0.baseEpochMilliseconds, stepMilliseconds: $0.stepMilliseconds)
      } ?? SystemClock()
    let random: any RandomSource = scenario.freeze == nil ? SystemRandom() : FreezeLCG()
    let store = TaskboardStore(
      location: location, clock: clock, zone: SystemTimeZone(identifier: scenario.timeZone), random: random)
    let server = MCPServer(store: store, environment: .fromProcess(env, location: location))

    let sink = CollectingSink()
    let (stream, input) = AsyncThrowingStream.makeStream(of: [UInt8].self, throwing: (any Error).self)
    let serving = Task { try await server.run(chunks: stream, output: sink) }
    var sequence = Sequencer(scenario: scenario, scratch: scratch, send: { input.yield($0) }, sink: sink)
    try await sequence.play()
    input.finish()
    try await serving.value

    var replies = await sink.lines.map { $0.replacingOccurrences(of: scratch, with: "<DIR>") }
    var files: [String: Data?] = [:]
    for name in try fm.contentsOfDirectory(atPath: scratch) {
      var isDirectory: ObjCBool = false
      fm.fileExists(atPath: scratch + "/" + name, isDirectory: &isDirectory)
      files[name] =
        isDirectory.boolValue ? .some(nil) : try Data(contentsOf: URL(fileURLWithPath: scratch + "/" + name))
    }
    files = files.mapValues { data in
      data.map { Data(String(decoding: $0, as: UTF8.self).replacingOccurrences(of: scratch, with: "<DIR>").utf8) }
    }
    if scenario.number == 27 { (replies, files) = Canonical.concurrentAdds(replies: replies, files: files) }
    return ReplayRun(replies: replies, files: files, timingProblems: sequence.timingProblems)
  }
}

/// Plays the recorded requests into the server.
struct Sequencer {
  let scenario: Scenario
  let scratch: String
  /// Writes one chunk to the server's stdin.
  let send: @Sendable ([UInt8]) -> Void
  let sink: CollectingSink
  var sendTimes: [Int: ContinuousClock.Instant] = [:]
  var replyTimes: [Int: ContinuousClock.Instant] = [:]

  init(scenario: Scenario, scratch: String, send: @escaping @Sendable ([UInt8]) -> Void, sink: CollectingSink) {
    self.scenario = scenario
    self.scratch = scratch
    self.send = send
    self.sink = sink
  }

  var timingProblems: [String] {
    scenario.timingAssertions.compactMap { assertion in
      guard let sent = sendTimes[assertion.requestIndex], let replied = replyTimes[assertion.requestIndex] else {
        return "\(assertion.label): the call was never answered"
      }
      return assertion.violation(elapsedMilliseconds: (replied - sent).milliseconds)
    }
  }

  private func chunk(_ lines: [String]) {
    guard !lines.isEmpty else { return }
    let text = lines.map { $0.replacingOccurrences(of: "<DIR>", with: scratch) }.joined(separator: "\n") + "\n"
    send(Array(text.utf8))
  }

  /// `{"id": ..., "method": "tools/call"}` -> the id as canonical JSON text; nil for anything else.
  private func callID(_ line: String) -> String? {
    guard let value = try? JSON.parse(JSString(line)), case .object(let object) = value,
      object["method"] == "tools/call", let id = object["id"], !id.isNull
    else { return nil }
    return JSON.stringify(id).string
  }

  /// Sends one request alone (like `callWait`) and, when it has an id, waits for its reply.
  private mutating func sendCall(_ index: Int, wait: Bool = true) async {
    sendTimes[index] = .now
    chunk([scenario.requests[index]])
    guard wait, let id = callID(scenario.requests[index]) else { return }
    if await sink.waitForReply(id: id) { replyTimes[index] = .now }
  }

  mutating func play() async throws {
    switch scenario.number {
    case 12:
      // The recorded step: call, sleep 500 ms, the app marks every undelivered entry delivered, wait for the reply.
      sendTimes[0] = .now
      chunk([scenario.requests[0]])
      try await Task.sleep(for: .milliseconds(500))
      try Actors.appMarksDelivered(in: scratch)
      if let id = callID(scenario.requests[0]), await sink.waitForReply(id: id) { replyTimes[0] = .now }
    case 16:
      // notify (no wait), until the entry was appended, then ping / list_tasks / add_task each awaited.
      sendTimes[0] = .now
      chunk([scenario.requests[0]])
      for _ in 0..<300 where !FileManager.default.fileExists(atPath: scratch + "/notifications.json") {
        try await Task.sleep(for: .milliseconds(10))
      }
      for index in 1..<scenario.requests.count {
        if callID(scenario.requests[index]) != nil {
          await sendCall(index)
        } else {
          chunk([scenario.requests[index]])
          _ = await sink.waitForReply(id: String(index + 1))  // `rpcWait(2, 'ping')`: the id is the position + 1
        }
      }
      _ = await sink.waitForCount(scenario.requests.count)
    case 26:
      // add_task without waiting, the lock is released by "another process" after 400 ms.
      sendTimes[0] = .now
      chunk([scenario.requests[0]])
      try await Task.sleep(for: .milliseconds(400))
      rmdir(scratch + "/board.lock")
      if let id = callID(scenario.requests[0]), await sink.waitForReply(id: id) { replyTimes[0] = .now }
    case 27:
      // Back-to-back writes, no waiting: one chunk.
      chunk(scenario.requests)
      _ = await sink.waitForCount(scenario.requests.count)
    case 29:
      // The request, then stdin closes (the caller finishes the stream): the reply must still come.
      chunk(scenario.requests)
    default:
      var pending: [String] = []
      for (index, line) in scenario.requests.enumerated() {
        if let id = callID(line) {
          chunk(pending)
          pending = []
          try Actors.beforeCall(scenario.number, id: id, scratch: scratch)
          await sendCall(index)
        } else {
          pending.append(line)
        }
      }
      chunk(pending)
    }
  }
}

/// What a harness step did outside the server.
enum Actors {
  /// Files the harness changed between two calls (the app toggling the MCP switch, in scenario 17).
  static func beforeCall(_ scenario: Int, id: String, scratch: String) throws {
    let config = URL(fileURLWithPath: scratch + "/config.json")
    switch (scenario, id) {
    case (17, "10"): try Data(#"{"mcp":{"enabled":true}}"#.utf8 + [0x0A]).write(to: config)
    case (17, "11"): try Data(#"{"mcp":{"enabled":false}}"#.utf8 + [0x0A]).write(to: config)
    case (17, "12"): try FileManager.default.removeItem(at: config)
    default: break
    }
  }

  /// `appMarksDelivered(dir)` of s05.mjs: every undelivered entry gets `deliveredAt: 2026-01-01T00:00:09.000Z`,
  /// written as tmp + rename.
  static func appMarksDelivered(in scratch: String) throws {
    let file = scratch + "/notifications.json"
    let data = try Data(contentsOf: URL(fileURLWithPath: file))
    // Rewritten through the domain codec so key order and formatting are the file protocol's, not Foundation's.
    let notices = NoticeList.decode(JSString(utf8Decoding: data))
    let marked = notices.markingDelivered(
      Set(notices.undelivered.map(\.id)), now: Timestamp(epochMilliseconds: 1_767_225_609_000))
    try Data(marked.encodedForDisk().utf8Bytes).write(to: URL(fileURLWithPath: file + ".tmp-app"))
    rename(file + ".tmp-app", file)
  }
}

/// The canonical form the recording of scenario 27 stored (`canonical` of s06.mjs): the order of the racy replies
/// does not matter, only the invariants do.
enum Canonical {
  static func concurrentAdds(replies: [String], files: [String: Data?]) -> ([String], [String: Data?]) {
    struct Reply { let id: Int; let ok: Bool; let title: String; let taskID: String }
    var parsed: [Reply] = []
    for line in replies {
      guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
        let id = object["id"] as? Int, let result = object["result"] as? [String: Any]
      else { continue }
      let structured = result["structuredContent"] as? [String: Any]
      parsed.append(
        Reply(
          id: id, ok: result["isError"] == nil, title: structured?["title"] as? String ?? "",
          taskID: structured?["id"] as? String ?? ""))
    }
    parsed.sort { $0.id < $1.id }
    let lines = parsed.map { #"{"id":\#($0.id),"ok":\#($0.ok),"title":"\#($0.title)"}"# }
    var ids: [String] = []
    var titles: [String] = []
    var next = 0
    if let data = files["board.json"] ?? nil,
      let board = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    {
      next = board["nextNumber"] as? Int ?? 0
      for task in board["tasks"] as? [[String: Any]] ?? [] {
        ids.append(task["id"] as? String ?? "")
        titles.append(task["title"] as? String ?? "")
      }
    }
    let wanted = (1...15).map { "t\($0)" }
    let summary = """
      {
        "tasks": \(ids.count),
        "nextNumber": \(next),
        "ids_are_TB_1_to_15_in_file_order": \(ids == (1...15).map { "TB-\($0)" }),
        "titles_are_t1_to_t15": \(titles.sorted() == wanted.sorted()),
        "responses": \(parsed.count),
        "every_response_ok_and_distinct_id": \(parsed.allSatisfy(\.ok) && Set(parsed.map(\.taskID)).count == 15),
        "response_title_matches_request_id": \(parsed.allSatisfy { $0.title == "t\($0.id)" })
      }

      """
    return (lines, ["summary.json": Data(summary.utf8)])
  }
}

public enum Verdict {
  /// Compares a run with the recorded scenario after normalization; returns human-readable problems
  /// (empty = conforms). Registered divergences (docs/DIVERGENCES.md, `conformance/divergences.json`)
  /// replace the golden expectation for their one item; a divergence that stops diverging is itself a
  /// problem (stale registry).
  public static func compare(
    _ scenario: Scenario, _ run: ReplayRun, registry: DivergenceRegistry = .standard
  ) -> [String] {
    var expected = Normalizer(clock: clockDomain(scenario))
    var actual = Normalizer(clock: clockDomain(scenario))
    // The scenario-independent rewrites of the registry (D19, D20) come first: they change the golden text itself.
    let golden = scenario.expectedReplies.map { expected.normalize(registry.rewritten($0)) }
    let got = run.replies.map { actual.normalize($0) }
    // Files, in the transcript's order, after the replies (the same numbering order on both sides).
    var goldenFiles: [String: String] = [:]
    var gotFiles: [String: String] = [:]
    for name in scenario.expectedFileOrder {
      if let value = scenario.expectedFiles[name] {
        goldenFiles[name] = expected.normalize(registry.rewritten(form(value)))
      }
      if let value = run.files[name] { gotFiles[name] = actual.normalize(form(value)) }
    }
    for (name, value) in run.files.sorted(by: { $0.key < $1.key }) where gotFiles[name] == nil {
      gotFiles[name] = actual.normalize(form(value))
    }

    var problems = run.timingProblems
    var wantFiles = goldenFiles
    let entries = registry.entries(for: scenario.name)
    // `replace` entries first, so a `replies` script of another entry resolves `n` to the replaced line.
    var replaced: [Int: String] = [:]
    var replacedBy: [Int: String] = [:]
    for entry in entries {
      for (index, line) in entry.replace.sorted(by: { $0.key < $1.key }) {
        if golden.indices.contains(index) {
          if let first = replacedBy[index] {
            problems.append(
              "\(entry.id): \(scenario.name) replaces golden reply \(index), which \(first) already replaces")
          }
          replacedBy[index] = replacedBy[index] ?? entry.id
          replaced[index] = line
        } else {
          problems.append("\(entry.id): \(scenario.name) replaces golden reply \(index), which does not exist")
        }
      }
    }
    let baseline = golden.indices.map { replaced[$0] ?? golden[$0] }
    var wantReplies = baseline
    for entry in entries {
      var changed = entry.replace.contains { golden.indices.contains($0.key) && golden[$0.key] != $0.value }
      if let script = entry.replies {
        var scripted: [String] = []
        for element in script {
          switch element {
          case .golden(let index) where baseline.indices.contains(index): scripted.append(baseline[index])
          case .golden(let index):
            problems.append("\(entry.id): \(scenario.name) refers to golden reply \(index), which does not exist")
          case .line(let line): scripted.append(line)
          }
        }
        changed = changed || scripted != baseline
        wantReplies = scripted
      }
      for override in entry.files {
        wantFiles[override.name] = override.expected == "<absent>" ? nil : override.expected
        changed = changed || goldenFiles[override.name] != wantFiles[override.name]
      }
      if !changed {
        problems.append(
          "\(entry.id): registered divergence of \(scenario.name) does not differ from the golden (stale registry)")
      }
    }

    let replyProblems = compareReplies(want: wantReplies, got: got, by: scenario.comparison)
    let fileProblems = compareFiles(want: wantFiles, got: gotFiles)
    if !entries.isEmpty, !replyProblems.isEmpty || !fileProblems.isEmpty {
      // Did the run match the unmodified golden instead? Then the registry entry is stale.
      if compareReplies(want: golden, got: got, by: scenario.comparison).isEmpty,
        compareFiles(want: goldenFiles, got: gotFiles).isEmpty
      {
        problems.append(
          "\(entries.map(\.id).joined(separator: ", ")): \(scenario.name) matches the golden: the registered divergence no longer diverges (stale registry)"
        )
        return problems
      }
    }
    // Development aid for a NEW divergence: `CONFORMANCE_DRAFT=<file>` appends the script that would make this
    // scenario pass (a JSON object per line). It never decides anything: review it, then register it by hand.
    if entries.isEmpty, let draftFile = ProcessInfo.processInfo.environment["CONFORMANCE_DRAFT"],
      !(replyProblems + fileProblems).isEmpty
    {
      let script: [Any] = DivergenceRegistry.draftScript(golden: golden, got: got).map { element -> Any in
        switch element {
        case .golden(let index): return index
        case .line(let line): return line
        }
      }
      var files: [[String: String]] = []
      for name in Set(gotFiles.keys).union(goldenFiles.keys).sorted() where gotFiles[name] != goldenFiles[name] {
        files.append(["name": name, "expected": gotFiles[name] ?? "<absent>"])
      }
      let draft: [String: Any] = ["scenario": scenario.name, "replies": script, "files": files]
      if let data = try? JSONSerialization.data(
        withJSONObject: draft, options: [.withoutEscapingSlashes, .sortedKeys]),
        let handle = FileHandle(forWritingAtPath: draftFile)
          ?? {
            FileManager.default.createFile(atPath: draftFile, contents: nil);
            return FileHandle(forWritingAtPath: draftFile)
          }()
      {
        handle.seekToEndOfFile()
        handle.write(data + Data("\n".utf8))
        try? handle.close()
      }
    }
    return problems + replyProblems + fileProblems
  }

  /// The scratch file as the transcript prints it (the final newline is shown as `\n(EOF)`).
  static func transcriptForm(_ data: Data) -> String {
    let text = String(decoding: data, as: UTF8.self)
    return text.hasSuffix("\n") ? String(text.dropLast()) + "\\n(EOF)" : text
  }

  private static func form(_ value: Data?) -> String { value.map(transcriptForm) ?? "<directory>" }

  private static func compareFiles(want: [String: String], got: [String: String]) -> [String] {
    var problems: [String] = []
    for name in Set(want.keys).union(got.keys).sorted() where want[name] != got[name] {
      problems.append(
        "file \(name) differs:\n  expected: \(want[name] ?? "<absent>")\n  actual:   \(got[name] ?? "<absent>")")
    }
    return problems
  }

  /// Reply comparison. `.ordered`: line i against line i. `.byID`: replies are grouped by their
  /// JSON-RPC `id` (canonical text of the id value; lines without an id are keyed by their position
  /// among id-less lines) and each group must match, in any arrival order.
  public static func compareReplies(want: [String], got: [String], by mode: Scenario.Comparison) -> [String] {
    switch mode {
    case .ordered:
      var problems: [String] = []
      if want.count != got.count { problems.append("reply count: expected \(want.count), got \(got.count)") }
      for (i, (w, g)) in zip(want, got).enumerated() where w != g {
        problems.append("reply \(i) differs:\n  expected: \(w)\n  actual:   \(g)")
      }
      return problems
    case .byID:
      let w = group(want), g = group(got)
      var problems: [String] = []
      for key in Set(w.keys).union(g.keys).sorted() where w[key] ?? [] != g[key] ?? [] {
        problems.append(
          "reply for id \(key) differs:\n  expected: \(w[key] ?? [])\n  actual:   \(g[key] ?? [])")
      }
      return problems
    }
  }

  private static func clockDomain(_ scenario: Scenario) -> ClockDomain? {
    scenario.freeze.map {
      ClockDomain(baseEpochMilliseconds: $0.baseEpochMilliseconds, stepMilliseconds: $0.stepMilliseconds)
    }
  }

  /// A reply line's `id` as canonical JSON text; nil when it has none.
  static func replyID(_ line: String) -> String? {
    guard let value = try? JSON.parse(JSString(line)), case .object(let object) = value, let id = object["id"]
    else { return nil }
    return JSON.stringify(id).string
  }

  /// id (canonical text) -> lines, in the order they appear.
  private static func group(_ lines: [String]) -> [String: [String]] {
    var groups: [String: [String]] = [:]
    var idless = 0
    for line in lines {
      if let key = replyID(line) {
        groups[key, default: []].append(line)
      } else {
        groups["<no id #\(idless)>", default: []].append(line)
        idless += 1
      }
    }
    return groups
  }
}

extension Duration {
  fileprivate var milliseconds: Double {
    let parts = components
    return Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15
  }
}
