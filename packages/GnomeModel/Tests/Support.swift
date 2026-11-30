// Test support: a board builder on the core's pure interpreter, a real `TaskboardStore` over a temp directory (the store
// is a concrete actor, so "the fake store" is the real one on a sandbox the test owns), fake notifier and T3 bridge, and a
// few polling helpers. Nothing here touches the live data directory or the Keychain (rule R6, A12).

import Foundation
import JSCompat
import Synchronization
import TaskboardCore
import TaskboardStore

@testable import GnomeIntegrations
@testable import GnomeModel

// MARK: - Boards

/// Builds core boards through `Board.applying`, one minute apart, so `updatedAt` orders them like real edits.
struct TestBoard {
  private(set) var board = Board.empty
  private(set) var milliseconds: Double = 1_764_500_000_000  // 2025-11-30T10:13:20Z

  var stamp: Timestamp { Timestamp(epochMilliseconds: milliseconds) }

  mutating func tick(minutes: Double = 1) { milliseconds += minutes * 60_000 }

  /// Sets what the next command records as its time (a task completed on a chosen day).
  mutating func travel(toMilliseconds value: Double) { milliseconds = value }

  @discardableResult
  mutating func add(
    _ title: String, status: Status = .todo, description: String = "", tags: [String] = [], links: [String] = [],
    due: String? = nil, parent: TaskID? = nil, tickFirst: Bool = true
  ) -> TaskID {
    let task = NewTask(
      title: JSString(title), description: JSString(description), status: status.id, tags: tags.map { JSString($0) },
      links: links.map { JSString($0) }, due: due.map { JSString($0) }, parent: parent?.raw)
    // An addTask result always carries its task.
    return apply(.addTask(task), tickFirst: tickFirst).task!.id
  }

  @discardableResult
  mutating func apply(_ command: BoardCommand, tickFirst: Bool = true) -> CommandResult {
    if tickFirst { tick() }
    let result = setup { try board.applying(command, now: stamp, zone: JSFixedOffsetTimeZone.utc) }
    board = result.board
    return result
  }

  mutating func update(_ id: TaskID, _ patch: TaskPatch) { apply(.updateTask(id.raw, patch)) }
}

func tbid(_ number: Int) -> TaskID { TaskID(validating: JSString("TB-\(number)"))! }

func issue(_ number: Int) -> IssueID { IssueID(text: "TB-\(number)") }

/// A T3 run record as the bridge returns it, ready for `.recordRun`.
func runRecord(thread: String, provider: String = "codex", model: String = "gpt-5", url: String = "") -> RunRecord {
  let text =
    "{\"threadId\":\"\(thread)\",\"projectId\":\"p1\",\"providerId\":\"\(provider)\",\"modelId\":\"\(model)\","
    + "\"options\":{},\"url\":\"\(url)\",\"at\":\"2025-11-30T11:00:00.000Z\"}"
  return RunRecord(raw: setup { try JSON.parse(JSString(text)) })
}

/// Test setup that cannot reasonably fail: a failure is a broken test, reported at once.
func setup<T>(_ body: () throws -> T) -> T {
  do {
    return try body()
  } catch {
    fatalError("test setup failed: \(error)")
  }
}

// MARK: - Sandbox, services, models

struct Sandbox {
  let directory: String
  var boardFile: String { directory + "/board.json" }

  init() throws {
    directory = NSTemporaryDirectory() + "gnome-model-tests-" + UUID().uuidString
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
  }

  func remove() { try? FileManager.default.removeItem(atPath: directory) }

  func store() -> TaskboardStore {
    TaskboardStore(
      location: StoreLocation(boardFile: boardFile),
      zone: SystemTimeZone(identifier: "Asia/Tokyo"),
      timing: LockTiming(retry: .milliseconds(5), timeout: .seconds(2), stale: .seconds(10)))
  }
}

/// Every network request fails at once: link resolution in a test never leaves the process.
final class DeadNetwork: URLProtocol {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
  override func stopLoading() {}
}

func deadSession() -> URLSession {
  let configuration = URLSessionConfiguration.ephemeral
  configuration.protocolClasses = [DeadNetwork.self]
  return URLSession(configuration: configuration)
}

/// A network whose answers (an empty 200) wait until the test calls `release()`: a request that is still out, like a Google
/// revocation. A `Hold` owns one fake host, so tests running in parallel never share one.
final class HeldNetwork: URLProtocol {
  final class Hold: Sendable {
    private struct State {
      var arrived = 0
      var released = false
      var waiting: [@Sendable () -> Void] = []
    }
    private let state = Mutex(State())
    fileprivate static let registry = Mutex<[String: Hold]>([:])
    let host = "held-\(UUID().uuidString.prefix(8).lowercased()).test"

    init() { Self.registry.withLock { $0[host] = self } }

    /// The requests that reached the network (answered or not).
    var arrived: Int { state.withLock { $0.arrived } }

    func release() {
      let waiting = state.withLock { state -> [@Sendable () -> Void] in
        state.released = true
        defer { state.waiting = [] }
        return state.waiting
      }
      for answer in waiting { answer() }
    }

    fileprivate func arrive(_ answer: @escaping @Sendable () -> Void) {
      let now = state.withLock { state -> Bool in
        state.arrived += 1
        if !state.released { state.waiting.append(answer) }
        return state.released
      }
      if now { answer() }
    }

    /// A session that reaches only held hosts (this one and the others like it).
    func session() -> URLSession {
      let configuration = URLSessionConfiguration.ephemeral
      configuration.protocolClasses = [HeldNetwork.self]
      return URLSession(configuration: configuration)
    }
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url, let host = url.host, let hold = Hold.registry.withLock({ $0[host] })
    else {
      client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
      return
    }
    let me = LoadingBox(self)
    hold.arrive {
      let instance = me.value
      guard
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])
      else { return }
      instance.client?.urlProtocol(instance, didReceive: response, cacheStoragePolicy: .notAllowed)
      instance.client?.urlProtocolDidFinishLoading(instance)
    }
  }

  override func stopLoading() {}

  /// URLProtocol instances are reference types the loading system hands to one queue; the answer closure only forwards to
  /// its `client`, which is thread-safe for these calls.
  private struct LoadingBox: @unchecked Sendable {  // SAFETY: see above; test support only
    let value: HeldNetwork
    init(_ value: HeldNetwork) { self.value = value }
  }
}

@MainActor
func makeServices(
  _ box: Sandbox, store: TaskboardStore? = nil, bridge: any T3Bridging = FakeBridge(),
  notifier: any SystemNotifier = FakeNotifier(), secrets: any SecretStore = InMemorySecretStore(),
  googleClient: GoogleClient? = nil, thumbnails: (any GoogleThumbnailResolver)? = nil, google: GoogleConnector? = nil
) -> AppServices {
  let store = store ?? box.store()
  let processes = ProcessRunner(environment: ["HOME": box.directory, "PATH": ""], searchPrefix: [])
  let notion = NotionConnector(secrets: secrets, session: deadSession())
  let slack = SlackConnector(secrets: secrets, session: deadSession())
  let google = google ?? GoogleConnector(secrets: secrets, session: deadSession())
  let enricher = LinkEnricher(
    sink: store, processes: processes, notion: notion, slack: slack, google: google,
    preview: PreviewClient(resolve: { _, _ in [] }, hop: { _, _, _, _ in .empty }))
  return AppServices(
    store: store, bridge: bridge, enricher: enricher, notion: notion, slack: slack, google: google,
    thumbnails: thumbnails ?? google, processes: processes,
    notifier: notifier, installer: nil, helperPath: nil, home: box.directory,
    zone: SystemTimeZone(identifier: "Asia/Tokyo"), googleClient: googleClient)
}

/// A `UserDefaults` that no other test and no real preference shares.
func freshDefaults() -> UserDefaults {
  let name = "gnome-model-tests-" + UUID().uuidString
  let defaults = UserDefaults(suiteName: name)!
  defaults.removePersistentDomain(forName: name)
  return defaults
}

let noon = LocalMinute(year: 2026, month: 11, day: 30, hour: 12, minute: 0)

@MainActor
func makeGnome(
  _ services: AppServices? = nil, clock: LocalClock? = nil, defaults: UserDefaults? = nil,
  timing: Attention.Timing = .reference, active: Bool = true
) -> Gnome {
  let gnome = Gnome(
    services: services, clock: clock ?? LocalClock(fixed: noon),
    preferences: Preferences(defaults: defaults ?? freshDefaults(), preferredLanguages: { ["ja-JP"] }), timing: timing,
    zone: JSFixedOffsetTimeZone(offsetMilliseconds: 9 * 3_600_000))
  gnome.windowActivityChanged(active)
  return gnome
}

/// Delivers a board the way the store's stream would.
@MainActor
func deliver(
  _ gnome: Gnome, _ board: Board, origin: StoreEvent.Origin = .external, added: [BoardTask] = []
) {
  gnome.receive(.board(board, origin: origin, added: added))
}

/// The filter without the Done age window. The boards these helpers read are dated a year before the fixed clock, so
/// the window would hide every Done card; the window has its own suite (CompletedWindowTests).
@MainActor
private func filterWithoutWindow(_ gnome: Gnome) -> BoardFilter {
  var filter = gnome.filter
  filter.completedSince = nil
  return filter
}

/// The ids in every column, in column order then card order.
@MainActor
func visibleIDs(_ gnome: Gnome) -> [String] {
  StatusID.allCases.flatMap { gnome.index.column($0, matching: filterWithoutWindow(gnome)).cards.map(\.idText) }
}

@MainActor
func column(_ gnome: Gnome, _ status: StatusID) -> [String] {
  gnome.index.column(status, matching: filterWithoutWindow(gnome)).cards.map(\.idText)
}

/// Polls the main actor until `condition` holds (or the timeout passes). The timeout only bounds a FAILING test (a
/// passing one returns as soon as the condition holds), so the default is generous: CI runs the whole suite in
/// parallel and a loaded main actor can stall for seconds.
@MainActor
func eventually(timeout: Duration = .seconds(60), _ condition: @MainActor () -> Bool) async -> Bool {
  let deadline = ContinuousClock.now + timeout
  while ContinuousClock.now < deadline {
    if condition() { return true }
    try? await Task.sleep(for: .milliseconds(5))
  }
  return condition()
}

/// Runs `work` on another thread and blocks the CALLER until it is done: the main actor stays held, so nothing queued on
/// it (the live loop that the work resumes) runs before the caller continues. Only for a test that needs that ordering;
/// everything else awaits.
nonisolated func blockUntilDone(_ work: @escaping @Sendable () async -> Void) {
  let done = DispatchSemaphore(value: 0)
  Task.detached {
    await work()
    done.signal()
  }
  done.wait()
}

/// True when `condition` still holds after the main actor has had a few turns: for "nothing changed" checks that
/// `eventually` cannot express.
@MainActor
func settles(_ condition: @MainActor () -> Bool) async -> Bool {
  for _ in 0..<20 {
    await Task.yield()
    if !condition() { return false }
  }
  return true
}

// MARK: - Fakes

struct PostFailed: Error {}

final class FakeNotifier: SystemNotifier {
  struct State {
    var authorization: NotificationAuthorization
    var posted: [String] = []
    var failPosts = false
    var requests = 0
  }
  private let state: Mutex<State>

  init(_ authorization: NotificationAuthorization = .granted, failPosts: Bool = false) {
    state = Mutex(State(authorization: authorization, failPosts: failPosts))
  }

  var posted: [String] { state.withLock { $0.posted } }
  var requests: Int { state.withLock { $0.requests } }

  func authorization() async -> NotificationAuthorization { state.withLock { $0.authorization } }

  func requestAuthorization() async -> NotificationAuthorization {
    state.withLock {
      $0.requests += 1
      if $0.authorization == .prompt { $0.authorization = .granted }
      return $0.authorization
    }
  }

  func post(body: String) async throws {
    try state.withLock {
      if $0.failPosts { throw PostFailed() }
      $0.posted.append(body)
    }
  }
}

final class FakeBridge: T3Bridging {
  struct State {
    var catalog: Result<T3Catalog, BridgeError>
    var started: Result<StartedThread, BridgeError>
    var requests: [StartRequest] = []
    var catalogCalls = 0
    var startDelay: Duration = .zero
  }
  private let state: Mutex<State>

  init(
    catalog: Result<T3Catalog, BridgeError> = .success(TestCatalog.standard),
    started: Result<StartedThread, BridgeError> = .success(
      StartedThread(threadId: "th-1", projectId: "p1", url: "t3code://threads/env/th-1"))
  ) {
    state = Mutex(State(catalog: catalog, started: started))
  }

  var requests: [StartRequest] { state.withLock { $0.requests } }
  var catalogCalls: Int { state.withLock { $0.catalogCalls } }
  func setCatalog(_ result: Result<T3Catalog, BridgeError>) { state.withLock { $0.catalog = result } }
  func setStartDelay(_ delay: Duration) { state.withLock { $0.startDelay = delay } }
  func setStarted(_ result: Result<StartedThread, BridgeError>) { state.withLock { $0.started = result } }

  func catalog() async throws(BridgeError) -> T3Catalog {
    let result = state.withLock { state -> Result<T3Catalog, BridgeError> in
      state.catalogCalls += 1
      return state.catalog
    }
    return try result.get()
  }

  func start(_ request: StartRequest) async throws(BridgeError) -> StartedThread {
    let (result, delay) = state.withLock { state -> (Result<StartedThread, BridgeError>, Duration) in
      state.requests.append(request)
      return (state.started, state.startDelay)
    }
    if delay > .zero { try? await Task.sleep(for: delay) }
    return try result.get()
  }
}

enum TestCatalog {
  private static func values(_ texts: String...) -> [RunOptionValue] { texts.map { .string(JSString($0)) } }

  /// Two projects; `codex` (gpt-5: Effort low/high + a boolean "fast" + a single-value "mode"; gpt-mini: no options) and
  /// `claude` (sonnet: effort low/medium/high; opus: none, a registry-style driver).
  static var standard: T3Catalog {
    let effort = T3Catalog.Option(id: "effort", values: values("low", "high"), default: .string("high"))
    let fast = T3Catalog.Option(id: "fast", values: [.bool(true), .bool(false)], default: .bool(false))
    let mode = T3Catalog.Option(id: "mode", values: values("auto"), default: .string("auto"))
    let claudeEffort = T3Catalog.Option(
      id: "reasoningEffort", values: values("low", "medium", "high"), default: .string("medium"))
    return T3Catalog(
      environmentID: "env",
      projects: [
        T3Catalog.Project(id: "p1", title: "Gnome", root: "/work/gnome"),
        T3Catalog.Project(id: "p2", title: "Docs", root: "/work/docs"),
      ],
      providers: [
        T3Catalog.Provider(
          id: "codex", name: "Codex", driver: "codex",
          models: [
            T3Catalog.Model(id: "gpt-5", label: "GPT-5", options: [effort, fast, mode]),
            T3Catalog.Model(id: "gpt-mini", label: "GPT Mini", options: []),
          ]),
        T3Catalog.Provider(
          id: "claude", name: "Claude", driver: "claudeAgent",
          models: [
            T3Catalog.Model(id: "sonnet", label: "Sonnet", options: [claudeEffort]),
            T3Catalog.Model(id: "opus", label: "Opus", options: []),
          ]),
        T3Catalog.Provider(
          id: "acpRegistry_devin", name: "Devin", driver: "acpRegistry",
          models: [T3Catalog.Model(id: "devin-1", label: "Devin 1", options: [])]),
      ])
  }
}

// MARK: - A model over a real store

/// A `Gnome` wired to a real store on a sandbox, WITHOUT `start()`: the test decides when a snapshot is delivered
/// (`sync()`), so every ordering is deterministic. Intents still run through the real `store.apply`.
@MainActor
struct Harness {
  let box: Sandbox
  let store: TaskboardStore
  let gnome: Gnome
  let bridge: FakeBridge
  let notifier: FakeNotifier
  let defaults: UserDefaults

  init(
    bridge: FakeBridge = FakeBridge(), notifier: FakeNotifier = FakeNotifier(), timing: Attention.Timing = .reference,
    active: Bool = true, defaults: UserDefaults = freshDefaults(), secrets: any SecretStore = InMemorySecretStore(),
    googleClient: GoogleClient? = nil, thumbnails: (any GoogleThumbnailResolver)? = nil,
    google: GoogleConnector? = nil
  ) throws {
    box = try Sandbox()
    store = box.store()
    self.bridge = bridge
    self.notifier = notifier
    self.defaults = defaults
    gnome = makeGnome(
      makeServices(
        box, store: store, bridge: bridge, notifier: notifier, secrets: secrets, googleClient: googleClient,
        thumbnails: thumbnails, google: google),
      defaults: defaults,
      timing: timing,
      active: active)
  }

  /// Adds a task through the store (as another writer would) and returns its id.
  @discardableResult
  func seed(
    _ title: String, status: Status = .todo, description: String = "", tags: [String] = [], links: [String] = [],
    parent: String? = nil
  ) async throws -> String {
    let result = try await store.apply(
      .addTask(
        NewTask(
          title: JSString(title), description: JSString(description), status: status.id,
          tags: tags.map { JSString($0) }, links: links.map { JSString($0) }, parent: parent.map { JSString($0) })))
    return result.task!.id.raw.string  // SAFETY: test code; an addTask result always carries its task
  }

  /// Delivers the store's current board to the model, like the event stream does.
  func sync() async throws { deliver(gnome, try await store.readBoard()) }

  func board() async throws -> Board { try await store.readBoard() }

  func task(_ id: String) async throws -> BoardTask? { try await store.readBoard().task(id: JSString(id)) }

  /// Runs an intent that takes a completion and waits for its outcome.
  func completion(_ call: (@escaping Completion) -> Void) async -> Bool {
    await withCheckedContinuation { continuation in call { continuation.resume(returning: $0) } }
  }

  func finish() {
    gnome.stop()
    box.remove()
  }
}

// MARK: - Time by hand

/// A clock the test advances: timers sleep on it (`Attention.Timing.sleep`), so toast, halo and watchdog tests never race the
/// wall clock. `waiting` is the number of timers currently sleeping on it.
final class ManualTime: Sendable {
  private struct Waiter {
    let id: Int
    let fireAt: Duration
    let continuation: CheckedContinuation<Void, any Error>
  }
  private struct State {
    var now: Duration = .zero
    var nextID = 0
    var waiters: [Waiter] = []
  }
  private let state = Mutex(State())

  var sleep: Sleep {
    { [self] duration in try await wait(duration) }
  }

  var waiting: Int { state.withLock { $0.waiters.count } }

  private func wait(_ duration: Duration) async throws {
    let id = state.withLock { state -> Int in
      state.nextID += 1
      return state.nextID
    }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
        state.withLock { $0.waiters.append(Waiter(id: id, fireAt: $0.now + duration, continuation: continuation)) }
        if Task.isCancelled { finish(id, throwing: CancellationError()) }  // cancelled before it was registered
      }
    } onCancel: {
      finish(id, throwing: CancellationError())
    }
  }

  private func finish(_ id: Int, throwing error: any Error) {
    let waiter = state.withLock { state -> Waiter? in
      guard let index = state.waiters.firstIndex(where: { $0.id == id }) else { return nil }
      return state.waiters.remove(at: index)
    }
    waiter?.continuation.resume(throwing: error)
  }

  /// Moves time forward and wakes every sleeper whose deadline has been reached.
  func advance(by duration: Duration) {
    let due = state.withLock { state -> [Waiter] in
      state.now += duration
      let due = state.waiters.filter { $0.fireAt <= state.now }
      state.waiters.removeAll { $0.fireAt <= state.now }
      return due
    }
    for waiter in due { waiter.continuation.resume() }
  }
}
