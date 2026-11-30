import Foundation
import Synchronization
import TaskboardStore

/// A `StoreTimer` whose time moves only when a test says so: the lock retry loop and the notify poll are asserted on
/// the PROTOCOL (how many sleeps, how long each, which tick answers, when a lock turns stale) and never against the
/// wall clock, so CPU load cannot change the outcome.
///
/// `epochMilliseconds()` starts at the real wall clock when the timer is made (a lock directory's mtime is a real
/// file-system time, and staleness compares the two), then moves only by the sleeps it grants. Backdate a lock
/// relative to `epochMilliseconds()`, never to `Date()`.
///
/// MARK: Usage
///
///     let timer = ManualTimer()
///     let store = s.store(timer: timer)
///     timer.at(milliseconds: 300) { rmdir(lock) }                 // "another process" releases at 300 ms
///     _ = try await timer.run { try await store.apply(.addTask(NewTask(title: "x"))) }
///     #expect(timer.sleptMilliseconds == [50, 50, 50, 50, 50, 50])
///
/// `run` drives ONE flow of control: whenever the operation is parked in `sleep`, time jumps to the earliest wake-up
/// (or to the earliest `at` event that is not later) and the sleeper resumes. It waits for the operation to park
/// again or finish before it decides the next step, so the order of events is fixed by the virtual times alone.
final class ManualTimer: StoreTimer {
  private struct Sleeper {
    let wake: Double
    let continuation: CheckedContinuation<Void, Never>
  }
  private struct Event {
    let at: Double
    let body: @Sendable () async -> Void
  }
  private struct State {
    var now: Double
    var sleepers: [Sleeper] = []
    var events: [Event] = []
    var requested: [Duration] = []
  }
  private enum Step {
    case event(@Sendable () async -> Void)
    case wake(CheckedContinuation<Void, Never>)
  }

  struct Stalled: Error, CustomStringConvertible {
    var description: String { "the operation neither finished nor went to sleep on the timer within 60 s" }
  }

  /// The wall-clock epoch (whole milliseconds) the timer started at.
  let origin: Double
  private let state: Mutex<State>

  init(originMilliseconds: Double = (Date().timeIntervalSince1970 * 1000).rounded(.down)) {
    origin = originMilliseconds
    state = Mutex(State(now: originMilliseconds))
  }

  func epochMilliseconds() -> Double { state.withLock { $0.now } }

  /// Virtual milliseconds granted so far.
  var elapsedMilliseconds: Double { state.withLock { $0.now } - origin }

  /// Every `sleep` that was asked for, in order, in milliseconds.
  var sleptMilliseconds: [Double] {
    state.withLock { $0.requested }.map {
      Double($0.components.seconds) * 1000 + Double($0.components.attoseconds) / 1e15
    }
  }

  func sleep(for duration: Duration) async {
    state.withLock { $0.requested.append(duration) }
    guard duration > .zero else { return }
    let ms = Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      state.withLock { $0.sleepers.append(Sleeper(wake: $0.now + ms, continuation: continuation)) }
    }
  }

  /// Runs `body` when virtual time reaches `milliseconds` after the start (before a sleeper due at the same instant
  /// resumes): what another process or the app does while the operation waits.
  func at(milliseconds: Double, _ body: @escaping @Sendable () async -> Void) {
    state.withLock { $0.events.append(Event(at: origin + milliseconds, body: body)) }
  }

  /// Runs `operation` on virtual time (see the type comment) and returns its result. Real time only passes while the
  /// driver waits for the operation to run; nothing about the outcome depends on how long that takes.
  func run<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T) async throws -> T {
    let finished = Mutex(false)
    let work = Task { () async throws -> T in
      defer { finished.withLock { $0 = true } }
      return try await operation()
    }
    let patience = ContinuousClock.now + .seconds(60)
    while !finished.withLock({ $0 }) {
      if let step = nextStep() {
        switch step {
        case .event(let body): await body()
        case .wake(let continuation): continuation.resume()
        }
      } else {
        // Not parked yet: the operation is still running (or just resumed). Let it get on with it.
        guard ContinuousClock.now < patience else {
          work.cancel()
          throw Stalled()
        }
        try await Task.sleep(for: .milliseconds(1))
      }
    }
    return try await work.value
  }

  /// The next thing to do while the operation is parked; nil while it is not parked.
  private func nextStep() -> Step? {
    state.withLock { state in
      guard let sleeper = state.sleepers.enumerated().min(by: { $0.element.wake < $1.element.wake }) else { return nil }
      if let event = state.events.enumerated().filter({ $0.element.at <= sleeper.element.wake }).min(by: {
        $0.element.at < $1.element.at
      }) {
        state.events.remove(at: event.offset)
        state.now = max(state.now, event.element.at)
        return .event(event.element.body)
      }
      state.sleepers.remove(at: sleeper.offset)
      state.now = max(state.now, sleeper.element.wake)
      return .wake(sleeper.element.continuation)
    }
  }
}
