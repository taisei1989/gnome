import Foundation
import JSCompat
import Synchronization
import TaskboardCore
import TaskboardStore
import Testing

@testable import GnomeSessions

extension Tag {
  /// Real clocks and child processes: `make test` runs these alone and serially (R10).
  @Tag static var timing: Self
}

/// A temp directory with a board, a home, a directory of fake tools and the environment a hook would have. Never the
/// live board, the agents' configs, a real `gh` or `claude` (rule R6, G8): the tools are scripts in `tools`, found through
/// `ToolLocator(directories:)`.
final class TempBoard: Sendable {
  let root: String
  let home: String
  let boardDirectory: String
  let boardFile: String
  let tools: String
  let layout: SessionLayout

  init() {
    root = NSTemporaryDirectory() + "gnome-sessions-test-" + UUID().uuidString
    home = root + "/home"
    boardDirectory = root + "/board"
    boardFile = boardDirectory + "/board.json"
    tools = root + "/tools"
    layout = SessionLayout(boardDirectory: boardDirectory)
    for directory in [home, boardDirectory, tools] {
      try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    }
  }

  deinit { try? FileManager.default.removeItem(atPath: root) }

  /// What a hook sees, minus anything of the real process.
  func environment(thread: String? = "thr-1", extra: [String: String] = [:]) -> [String: String] {
    var env = ["HOME": home, "TASKBOARD_FILE": boardFile, "PATH": "/usr/bin:/bin"]
    if let thread { env["T3CODE_THREAD_ID"] = thread }
    for (key, value) in extra { env[key] = value }
    return env
  }

  var location: StoreLocation { StoreLocation(boardFile: boardFile) }
  func store() -> TaskboardStore { TaskboardStore(location: location) }
  /// Where a hook looks for `gh`, `git` and the classifier: the fakes first, then the system directories the fake scripts
  /// themselves need (`cat`, `sleep`). Never `/opt/homebrew/bin` or `~/.local/bin`, where a developer's own tools are.
  var toolDirectories: [String] { [tools, "/usr/bin", "/bin"] }
  var locator: ToolLocator { ToolLocator(directories: toolDirectories) }
  var records: SessionStore { SessionStore(layout: layout) }

  /// `runDialogGrace` is 0 unless a test is about the wait: no test sits out the 8 seconds.
  func services(
    thread: String? = "thr-1", config: SessionConfig = SessionConfig(),
    now: @escaping @Sendable () -> Date = { Date() }, runDialogGrace: TimeInterval = 0
  ) -> WorkerServices {
    WorkerServices(
      layout: layout, board: store(), config: config, locator: locator, environment: environment(thread: thread),
      now: now, runDialogGrace: runDialogGrace)
  }

  func hookContext(
    thread: String? = "thr-1", launcher: (@Sendable ([String]) -> Void)? = nil,
    now: @escaping @Sendable () -> Date = { Date() }
  ) -> SessionHookContext {
    SessionHookContext(
      environment: environment(thread: thread), home: home, executable: "/nonexistent/gnome-mcp",
      toolDirectories: toolDirectories, launcher: launcher, now: now)
  }

  // MARK: files

  @discardableResult
  func write(_ path: String, _ text: String, mode: Int = 0o644) -> String {
    try? FileManager.default.createDirectory(
      atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: path, contents: Data(text.utf8), attributes: [.posixPermissions: mode])
    return path
  }

  func read(_ path: String) -> String? {
    FileManager.default.contents(atPath: path).map { String(decoding: $0, as: UTF8.self) }
  }

  /// An executable `#!/bin/sh` script in `tools`.
  @discardableResult
  func script(_ name: String, _ body: String) -> String {
    write(tools + "/" + name, "#!/bin/sh\n" + body + "\n", mode: 0o755)
  }

  /// A fake `gh` that answers every call with `response` on stdout (or `stderr` and `status`) and logs `cwd: argv`.
  func fakeGH(response: String = "", stderr: String = "", status: Int = 0) {
    let log = tools + "/gh.log"
    script(
      "gh",
      """
      echo "$PWD: $*" >> '\(log)'
      cat <<'GH_EOF'
      \(response)
      GH_EOF
      printf '%s' '\(stderr)' >&2
      exit \(status)
      """)
  }

  func ghCalls() -> [String] {
    (read(tools + "/gh.log") ?? "").split(separator: "\n").map(String.init)
  }

  /// A fake classifier named `claude` that logs its argv, a few environment variables and its stdin, then prints `answer`.
  func fakeClassifier(answer: String, status: Int = 0) {
    let base = tools
    script(
      "claude",
      """
      echo run >> '\(base)/claude.calls'
      echo "$@" > '\(base)/claude.argv'
      echo "off=${GNOME_SESSION_HOOK-unset} thread=${T3CODE_THREAD_ID-unset}" > '\(base)/claude.env'
      cat > '\(base)/claude.stdin'
      cat <<'ANSWER_EOF'
      \(answer)
      ANSWER_EOF
      exit \(status)
      """)
  }

  func classifierCalls() -> Int {
    (read(tools + "/claude.calls") ?? "").split(separator: "\n").count
  }

  /// A fake `git` that answers `rev-parse` with `branch` and `config --get remote.origin.url` with `remote`.
  func fakeGit(branch: String = "feat/search", remote: String = "git@github.com:o/r.git") {
    script(
      "git",
      """
      case "$*" in
        *rev-parse*) echo '\(branch)' ;;
        *config*) echo '\(remote)' ;;
      esac
      """)
  }

  // MARK: board

  /// The board's tasks as the store reads them.
  func board() async throws -> Board { try await store().readBoard() }

  @discardableResult
  func addTask(
    _ title: String, status: Status = .todo, source: String? = nil, description: String = "", tags: [String] = []
  ) async throws -> String {
    let result = try await store().apply(
      .addTask(
        NewTask(
          title: JSString(title), description: JSString(description), status: status.id,
          tags: tags.map { JSString($0) },
          source: source.map { JSString($0) })))
    return result.requireTask().id.raw.string
  }

  func task(_ id: String) async throws -> BoardTask? { try await board().task(id: JSString(id)) }

  /// A run of this T3 thread on the task, as Gnome's Run dialog records it (and moves a todo task to In Progress).
  func addRun(to id: String, thread: String) async throws {
    let raw = try JSON.parse(
      JSString(
        """
        {"threadId":"\(thread)","projectId":"p1","providerId":"claudeAgent","modelId":"m","url":"t3code://threads/e/\(thread)","at":"2026-12-01T10:00:00.000Z"}
        """))
    _ = try await store().apply(.recordRun(JSString(id), RunRecord(raw: raw)))
  }
}

/// A pipe holding `text`, already closed for writing: the descriptor a hook would read its payload from. The caller closes it.
func payloadPipe(_ text: String) -> Int32 {
  var descriptors: [Int32] = [-1, -1]
  guard pipe(&descriptors) == 0 else { return -1 }
  let bytes = Array(text.utf8)
  _ = bytes.withUnsafeBytes { write(descriptors[1], $0.baseAddress, $0.count) }
  close(descriptors[1])
  return descriptors[0]
}

/// Collects what a recording launcher was asked to start.
final class LaunchLog: Sendable {
  private let calls = Mutex<[[String]]>([])
  var launcher: @Sendable ([String]) -> Void { { [self] arguments in calls.withLock { $0.append(arguments) } } }
  var all: [[String]] { calls.withLock { $0 } }
  var workerKeys: [String] {
    all.compactMap { $0.count == 3 && $0[0] == "session-hook" && $0[1] == "--worker" ? $0[2] : nil }
  }
  var sweeps: Int { all.filter { $0.contains("--sweep") }.count }
}

/// A board of plain tasks, built with the pure interpreter (no files): for the planner.
struct BoardBuilder {
  var board = Board.empty
  private let zone = SystemTimeZone(identifier: "UTC")
  private var clock = 1_800_000_000_000.0

  @discardableResult
  mutating func add(
    _ title: String, status: Status = .todo, source: String? = nil, tags: [String] = [], description: String = ""
  ) throws -> String {
    clock += 1000
    let result = try board.applying(
      .addTask(
        NewTask(
          title: JSString(title), description: JSString(description), status: status.id,
          tags: tags.map { JSString($0) },
          source: source.map { JSString($0) })),
      now: Timestamp(epochMilliseconds: clock), zone: zone)
    board = result.board
    return result.requireTask().id.raw.string
  }

  /// A run of this T3 thread on the task, as the Run dialog records it.
  mutating func addRun(to id: String, thread: String) throws {
    clock += 1000
    let at = JSDate.isoString(epochMilliseconds: clock)
    let raw = try JSON.parse(
      JSString(
        """
        {"threadId":"\(thread)","projectId":"p1","providerId":"claudeAgent","modelId":"m","url":"t3code://threads/e/\(thread)","at":"\(at.string)"}
        """))
    board = try board.applying(
      .recordRun(JSString(id), RunRecord(raw: raw)), now: Timestamp(epochMilliseconds: clock), zone: zone
    ).board
  }

  /// Moves a task by hand (as the owner would).
  mutating func move(_ id: String, to status: Status) throws {
    clock += 1000
    board = try board.applying(
      .updateTask(JSString(id), .status(status)), now: Timestamp(epochMilliseconds: clock), zone: zone
    ).board
  }
}

func makeRecord(
  key: String = "t3:thr-1", agent: String = "claude", thread: String? = "thr-1",
  now: Date = Date(timeIntervalSince1970: 1_800_000_000)
) -> SessionRecord {
  var record = SessionRecord(key: key, agent: agent, now: now)
  record.threadId = thread
  return record
}

extension SessionRecord {
  /// What the worker would hold after a prompt arrived.
  func withPrompt(_ text: String, seq: Int = 1) -> SessionRecord {
    var copy = self
    copy.lastPrompt = text
    copy.promptSeq = seq
    copy.pendingPrompt = text
    copy.pendingSeq = seq
    return copy
  }

  func linked(to id: String, applied: Bool = true, via: SessionLink.Via = .classifier) -> SessionRecord {
    var copy = self
    copy.link = SessionLink(taskId: id, via: via, applied: applied)
    return copy
  }

  func plan(
    _ board: Board, _ observation: Observation = Observation(), now: Date = Date(timeIntervalSince1970: 1_800_100_000),
    others: [String: [TrackedPullRequest]] = [:], check: Bool = false
  ) -> Plan {
    Planner.plan(
      record: self, board: board, observation: observation,
      context: PlannerContext(now: now, otherPullRequests: others, checkPullRequests: check))
  }
}

/// Open pull requests of other records, per task (what the planner is told about the rest of the board).
func openOthers(_ urls: [String: Set<String>]) -> [String: [TrackedPullRequest]] {
  urls.mapValues { set in
    set.sorted().enumerated().map { TrackedPullRequest(url: $1, number: 100 + $0, state: .open, title: "other") }
  }
}

func pull(_ number: Int, _ state: PullRequestState, title: String = "Add the thing", repo: String = "o/r")
  -> PullRequestObservation
{
  PullRequestObservation(url: "https://github.com/\(repo)/pull/\(number)", number: number, state: state, title: title)
}

/// The commands of a plan, flattened.
extension Plan {
  var commands: [BoardCommand] { steps.flatMap { $0.commands.map(\.command) } }
}

extension BoardTask {
  var linkURLs: [String] { links.map(\.url.href.string) }
  var comments: [String] {
    timeline.compactMap { if case .comment(_, let body) = $0 { body.string } else { nil } }
  }
  var completionReports: [String] {
    timeline.compactMap { if case .completed(_, let report) = $0 { report.string } else { nil } }
  }
  var titleText: String { title.value.string }
  var sourceText: String? { source?.value.string }
}
