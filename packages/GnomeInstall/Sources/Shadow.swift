// `gnome-mcp doctor --shadow`: before any agent is moved, prove that the native server answers the live data exactly
// as the Node reference does. READ-ONLY on the live directory: its `board.json`, `notifications.json` and
// `config.json` are read once and copied into two scratch directories; both servers then run against those COPIES
// with the same requests, and the replies and the resulting files are compared with the shared comparator
// (`TaskboardParity`), so the normalization is the one the conformance suite trusts.
//
// A shadow run that tests nothing must not pass: the REFERENCE has to answer `list_tasks`, `add_task` and `notify`
// without an error and hand back a new task id (both servers saying "MCP is off" would agree perfectly), so the copied
// `config.json` is forced to `mcp.enabled: true` (and the report says so), and `notify` runs with a 300 ms wait.
//
// Both servers read the REAL clock here, so the clock normalization is a window: instants inside
// `[start - 2 min, end + 2 min]` of the run are alpha-renamed by first appearance, older seeded data is compared
// verbatim (a legacy date spelling that one side normalizes differently is exactly what this is looking for).

internal import Foundation
internal import JSCompat
internal import TaskboardParity

extension Doctor {
  /// Cap on the per-item queries, so a very large board cannot make the shadow run take minutes.
  static let shadowQueryLimit = 400

  /// `doctor --shadow`: copy the live board / notifications / config (READ-ONLY on the live files)
  /// into a temp directory, run the reference server (`referenceServer` argv, e.g. node +
  /// ~/.taskboard/mcp-server.mjs) and gnome-mcp (`layout.stableBinary`) against that copy with tools/list,
  /// list_tasks, get_task per id, per status, tag, source and overdue, then add_task / update_task / complete_task
  /// on the copy, and diff the replies and resulting files. Any difference is a failed check and stops the
  /// migration (a bug or a missing registered divergence).
  public static func shadow(layout: InstallLayout, liveDirectory: String, referenceServer: [String]) async
    -> DoctorReport
  {
    await offload { shadowBlocking(layout: layout, liveDirectory: liveDirectory, referenceServer: referenceServer) }
  }

  static func shadowBlocking(layout: InstallLayout, liveDirectory: String, referenceServer: [String]) -> DoctorReport {
    let name = "shadow"
    guard let program = referenceServer.first, FileManager.default.isExecutableFile(atPath: program) else {
      return DoctorReport(checks: [
        .init(
          name: "\(name): reference server", ok: false,
          detail: "cannot run `\(referenceServer.joined(separator: " "))` (is node installed? is mcp-server.mjs there?)"
        )
      ])
    }
    guard FileManager.default.isExecutableFile(atPath: layout.stableBinary) else {
      return DoctorReport(checks: [
        .init(
          name: "\(name): gnome-mcp", ok: false,
          detail: "\(layout.stableBinary) is not installed (run `gnome-mcp install`)")
      ])
    }

    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("gnome-shadow-\(UUID().uuidString)")
      .path
    defer { try? FileManager.default.removeItem(atPath: scratch) }
    let referenceDirectory = Files.join(scratch, "reference")
    let candidateDirectory = Files.join(scratch, "candidate")
    do throws(InstallError) {
      try Files.makeDirectory(referenceDirectory, mode: 0o700)
      try Files.makeDirectory(candidateDirectory, mode: 0o700)
    } catch {
      return DoctorReport(checks: [.init(name: "\(name): scratch directory", ok: false, detail: error.message)])
    }

    // The only touch of the live directory: three reads.
    var seedBoard: Data?
    var notes: [DoctorReport.Check] = []
    for file in Installer.dataFiles {
      guard var bytes = Files.read(Files.join(liveDirectory, file)) else { continue }
      if file == "board.json" { seedBoard = bytes }
      if file == "config.json", let forced = forcingMCPOn(bytes) {
        bytes = forced
        notes.append(
          .init(
            name: "\(name): config", ok: true,
            detail:
              "mcp.enabled is false in the live config.json: forced to true on the copies, or every tool would answer \"MCP is off\" and the comparison would test nothing"
          ))
      }
      for directory in [referenceDirectory, candidateDirectory] {
        do throws(InstallError) { try Files.writeAtomically(bytes, to: Files.join(directory, file), mode: 0o600) } catch
        {
          return DoctorReport(checks: [.init(name: "\(name): scratch copy", ok: false, detail: error.message)])
        }
      }
    }

    let startedAt = Date().timeIntervalSince1970 * 1000
    var reference: Lane
    var candidate: Lane
    do throws(InstallError) {
      reference = try Lane(
        label: "reference", argv: referenceServer, directory: referenceDirectory, scratch: scratch)
      candidate = try Lane(
        label: "gnome-mcp", argv: [layout.stableBinary], directory: candidateDirectory, scratch: scratch)
    } catch {
      return DoctorReport(checks: [.init(name: "\(name): start", ok: false, detail: error.message)])
    }
    defer {
      reference.close()
      candidate.close()
    }

    var labels: [String] = []
    var referenceReplies: [String] = []
    var candidateReplies: [String] = []
    func step(_ label: String, _ method: String, _ params: JSONValue? = nil) -> (reference: MCPReply?, Bool) {
      labels.append(label)
      let a = reference.send(method, params)
      let b = candidate.send(method, params)
      referenceReplies.append(a.line)
      candidateReplies.append(b.line)
      return (a.reply, a.reply != nil)
    }
    func call(_ label: String, _ tool: String, _ arguments: JSONValue) -> MCPReply? {
      step("\(tool) \(label)", "tools/call", ["name": .text(tool), "arguments": arguments]).reference
    }
    /// What the reference said when it answered with an error (a tool error, or no reply at all).
    var guards: [DoctorReport.Check] = []
    func requireAnswer(_ tool: String, _ reply: MCPReply?) {
      guard let reply else {
        guards.append(.init(name: "\(name): reference \(tool)", ok: false, detail: "the reference gave no reply"))
        return
      }
      if reply.result == nil || reply.result?.member("isError")?.jsTruthy == true {
        let text = reply.result?.member("content")?.arrayValue?.first?.member("text")?.text ?? reply.line
        guards.append(
          .init(
            name: "\(name): reference \(tool)", ok: false,
            detail: "the reference answered with an error, so the comparison tests nothing: \(text.prefix(200))"))
      }
    }

    // static
    _ = step("initialize", "initialize", MCPSessionParams.initialize)
    reference.notifyInitialized()
    candidate.notifyInitialized()
    let listing = step("tools/list", "tools/list").reference
    let statuses = statusNames(fromToolsList: listing)

    // reads, derived from the copy
    let facts = BoardFacts(seedBoard)
    requireAnswer("list_tasks", call("{}", "list_tasks", [:]))
    for id in facts.ids.prefix(shadowQueryLimit) { _ = call(id, "get_task", ["id": .text(id)]) }
    for status in statuses { _ = call("status=\(status)", "list_tasks", ["status": .text(status)]) }
    for tag in facts.tags.prefix(shadowQueryLimit) { _ = call("tag=\(tag)", "list_tasks", ["tag": .text(tag)]) }
    for source in facts.sources.prefix(shadowQueryLimit) {
      _ = call("source=\(source)", "list_tasks", ["source": .text(source)])
    }
    _ = call("overdue=true", "list_tasks", ["overdue": .bool(true)])
    _ = call("overdue=false", "list_tasks", ["overdue": .bool(false)])

    // writes, on the copies
    let added = call(
      "probe", "add_task",
      [
        "title": "doctor --shadow probe", "description": "- [ ] first\n- [ ] second",
        "tags": ["Shadow", "shadow", "日本語"], "links": ["https://github.com/acme/repo/issues/1"],
        "due": "2099-12-31", "source": "doctor:shadow",
      ])
    requireAnswer("add_task", added)
    let newID = added?.result?.member("structuredContent")?.member("id")?.text
    if added != nil, added?.result?.member("isError")?.jsTruthy != true, newID == nil {
      guards.append(
        .init(
          name: "\(name): reference add_task", ok: false,
          detail:
            "no new task id came back (structuredContent.id), so the writes below cannot follow it: \(added?.line.prefix(200) ?? "")"
        ))
    }
    // an update of a task that was already there (the seed's own data meets the update path), then of the new one
    if let existing = facts.ids.first {
      _ = call(existing, "update_task", ["id": .text(existing), "add_tags": ["shadow-existing"]])
    }
    if let newID {
      var update: JSObject = JSObject()
      update["id"] = .text(newID)
      if statuses.count > 1 { update["status"] = .text(statuses[1]) }
      update["add_tags"] = ["probe"]
      update["due"] = .null
      _ = call(newID, "update_task", .object(update))
      _ = call(newID, "complete_task", ["id": .text(newID), "report": "- [x] shadow check"])
      _ = call(newID, "get_task", ["id": .text(newID)])
    }
    // an error path: both servers must refuse the same way
    _ = call("missing", "get_task", ["id": .text(Self.missingTaskID)])
    // a notice nobody is there to show: the queued reply text
    requireAnswer("notify", call("probe", "notify", ["message": "doctor --shadow probe"]))
    _ = call("{}", "list_tasks", [:])

    let endedAt = Date().timeIntervalSince1970 * 1000
    reference.close()
    candidate.close()

    // compare
    var comparator = ParityComparator(
      clock: ClockDomain(windowStartEpochMilliseconds: startedAt, endEpochMilliseconds: endedAt),
      liveServers: true,
      scrubReference: { $0.replacingOccurrences(of: referenceDirectory, with: "<DIR>") },
      scrubCandidate: { $0.replacingOccurrences(of: candidateDirectory, with: "<DIR>") })
    let replyDifferences = comparator.compareReplies(
      reference: referenceReplies, candidate: candidateReplies, labels: labels)
    func files(_ directory: String) -> [String: String] {
      var out: [String: String] = [:]
      for file in Installer.dataFiles {
        if let bytes = Files.read(Files.join(directory, file)) { out[file] = String(decoding: bytes, as: UTF8.self) }
      }
      return out
    }
    let fileDifferences = comparator.compareFiles(
      reference: files(referenceDirectory), candidate: files(candidateDirectory))

    var checks: [DoctorReport.Check] =
      notes + guards + [
        .init(
          name: "\(name): replies", ok: replyDifferences.isEmpty,
          detail: replyDifferences.isEmpty
            ? "\(referenceReplies.count) replies identical to the reference"
            : "\(replyDifferences.count) of \(referenceReplies.count) replies differ"),
        .init(
          name: "\(name): files", ok: fileDifferences.isEmpty,
          detail: fileDifferences.isEmpty
            ? "resulting files identical to the reference" : "\(fileDifferences.count) resulting files differ"),
      ]
    for difference in replyDifferences + fileDifferences {
      checks.append(.init(name: "\(name): \(difference.subject)", ok: false, detail: difference.description))
    }
    return DoctorReport(checks: checks)
  }

  /// An id no board has: the error path of `get_task`.
  static let missingTaskID = "shadow-missing-id"

  /// `config.json` with `mcp.enabled` set to true when the live one says `false` (the only value the reference treats
  /// as "off"); nil when nothing needs to change (not JSON, or not off).
  static func forcingMCPOn(_ config: Data) -> Data? {
    guard let root = JSONText.parse(config), var object = root.objectValue,
      var mcp = object["mcp"]?.objectValue, mcp["enabled"] == .bool(false)
    else { return nil }
    mcp["enabled"] = .bool(true)
    object["mcp"] = .object(mcp)
    return Data((JSONText.pretty(.object(object)) + "\n").utf8)
  }

  /// `list_tasks`' `status` enum from the reference's own `tools/list` reply (so no status is spelled here).
  static func statusNames(fromToolsList reply: MCPReply?) -> [String] {
    let tools = reply?.result?.member("tools")?.arrayValue ?? []
    for tool in tools where tool.member("name")?.text == "list_tasks" {
      let names = tool.member("inputSchema")?.member("properties")?.member("status")?.member("enum")?.textArray
      if let names { return names }
    }
    return []
  }

  /// What the seed board holds, as far as the read queries need it.
  struct BoardFacts {
    var ids: [String] = []
    var tags: [String] = []
    var sources: [String] = []

    init(_ board: Data?) {
      guard let board, let root = JSONText.parse(board), let tasks = root.member("tasks")?.arrayValue else { return }
      var seenTags = Set<String>(), seenSources = Set<String>()
      for task in tasks {
        if let id = task.member("id")?.text { ids.append(id) }
        for tag in task.member("tags")?.textArray ?? [] where seenTags.insert(tag).inserted { tags.append(tag) }
        if let source = task.member("source")?.text, !source.isEmpty, seenSources.insert(source).inserted {
          sources.append(source)
        }
      }
    }
  }

  /// One server under test: a stdio session on a scratch directory's board, tolerant of a dead server (every later
  /// request records the failure as its reply, which then shows up as a difference).
  struct Lane {
    let label: String
    private var session: MCPSession?
    private var failure: String?

    init(label: String, argv: [String], directory: String, scratch: String) throws(InstallError) {
      self.label = label
      let environment = Spawner.environment(
        overrides: [
          "TASKBOARD_FILE": Files.join(directory, "board.json"),
          // `notify` waits for an app that is not there: 300 ms instead of the default four seconds
          "TASKBOARD_NOTIFY_WAIT_MS": "300",
        ], removing: ["CLAUDE_CONFIG_DIR"])
      session = try MCPSession.start(
        executable: argv[0], arguments: Array(argv.dropFirst()), environment: environment, directory: scratch)
    }

    mutating func send(_ method: String, _ params: JSONValue?) -> (line: String, reply: MCPReply?) {
      guard var live = session else { return ("<\(label) is not running: \(failure ?? "closed")>", nil) }
      do throws(InstallError) {
        let reply = try live.request(method, params, timeout: 30)
        session = live
        return (reply.line, reply)
      } catch {
        failure = error.message
        live.child.terminate()
        session = nil
        return ("<\(label): \(error.message)>", nil)
      }
    }

    func notifyInitialized() { try? session?.notify("notifications/initialized") }

    mutating func close() {
      session?.close()
      session = nil
    }
  }
}

/// The `initialize` params the probe sends (kept next to the other probe constants).
enum MCPSessionParams {
  static let initialize: JSONValue = [
    "protocolVersion": .text(MCPSession.protocolVersion), "capabilities": [:],
    "clientInfo": ["name": "gnome-mcp", "version": "1"],
  ]
}
