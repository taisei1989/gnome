import Foundation
import JSCompat
import TaskboardCore
import Testing

@testable import TaskboardStore

extension Tag {
  /// Tests that wait on the real clock: the production `SystemTimer`, kqueue, dispatch timers. Everything the
  /// protocol promises about WHEN (retries, poll ticks, staleness) is asserted deterministically on a `ManualTimer`
  /// in StoreTests; these only prove that the real timer is wired to the same code.
  @Tag static var timing: Self
}

/// Real time, `SystemTimer`, nothing mocked. Rules for every test in here:
///
/// - The suite is `.serialized`, so two of these never compete with each other for the machine.
/// - A LOWER bound is strict: a correct implementation can never be faster than the protocol's own delay, however
///   idle the machine is.
/// - An UPPER bound is a ceiling against a hang or a lost wake-up, not a performance claim: CPU load (parallel test
///   suites, CI) only ever makes a wait longer, so it is generous (10 x the nominal time + 5 s) and, where the code
///   under test has its own deadline, that deadline is set above the ceiling so a slow machine cannot turn a late
///   success into a timeout.
@Suite("Real time (SystemTimer)", .serialized, .tags(.timing))
struct RealTimeTests {
  static func ceiling(nominal: Duration) -> Duration { nominal * 10 + .seconds(5) }

  @Test func systemTimerSleepsAtLeastWhatWasAskedAndReadsTheWallClock() async {
    let timer = SystemTimer()
    let before = Date().timeIntervalSince1970 * 1000
    let started = ContinuousClock.now
    await timer.sleep(for: .milliseconds(120))
    let elapsed = ContinuousClock.now - started
    #expect(elapsed >= .milliseconds(120), "\(elapsed)")
    #expect(elapsed < Self.ceiling(nominal: .milliseconds(120)), "\(elapsed)")
    let now = timer.epochMilliseconds()
    #expect(now >= before && now - before < 120_000)  // the wall clock, in milliseconds
    await timer.sleep(for: .zero)  // returns at once
    await timer.sleep(for: .milliseconds(-5))
  }

  @Test func aForeignLockReleasedMidWaitIsPickedUpInRealTime() async throws {
    let s = Scratch()
    let lock = s.directory + "/board.lock"
    try FileManager.default.createDirectory(atPath: lock, withIntermediateDirectories: false)
    // The store's own timeout (20 s) sits above the ceiling, so a slow machine cannot turn a late pick-up into a
    // lock timeout; only a lost wake-up (or a retry loop that never sees the release) can.
    let store = s.store(timing: LockTiming(retry: .milliseconds(50), timeout: .seconds(20), stale: .seconds(60)))
    let started = ContinuousClock.now  // taken BEFORE the releaser starts its 300 ms, so the lower bound is exact
    let release = Task {
      try? await Task.sleep(for: .milliseconds(300))
      rmdir(lock)
    }
    _ = try await store.apply(.addTask(NewTask(title: "waits")))
    await release.value
    let elapsed = ContinuousClock.now - started
    #expect(elapsed >= .milliseconds(300), "\(elapsed)")
    #expect(elapsed < Self.ceiling(nominal: .milliseconds(300) + .milliseconds(75)), "\(elapsed)")
    #expect(!s.names().contains("board.lock"))
  }

  @Test func theNotifyPollTicksInRealTimeAndStaysQueuedWithoutAnApp() async throws {
    let s = Scratch()
    let started = ContinuousClock.now
    let result = try await s.store().postNotice("queued", waitUpTo: .milliseconds(500))
    let elapsed = ContinuousClock.now - started
    #expect(result == .queued)
    // Nominally three 200 ms ticks (200 and 400 are before the 500 ms wait, 600 is the first one past it; the tick
    // count is pinned on virtual time in the unit tests). But the deadline is WALL-clock time, as in the reference
    // (`Date.now()`), and `elapsed` is continuous time: a VM's wall clock slewing forward ended the wait at the second
    // tick on CI (586 ms). The only real-time lower bound that holds is the reference's "always at least one tick".
    #expect(elapsed >= .milliseconds(200), "\(elapsed)")
    #expect(elapsed < Self.ceiling(nominal: .milliseconds(600)), "\(elapsed)")
  }

  @Test func theHandshakeRoundTripsInRealTime() async throws {
    let s = Scratch()
    let mcp = s.store()
    let app = s.store()
    let posting = Task { try await mcp.postNotice("hello", waitUpTo: .seconds(60)) }
    #expect(await eventually { s.read("notifications.json") != nil })
    let shown = Shown()
    #expect(try await app.deliverPendingNotices { await shown.add($0.string) } == 1)
    #expect(try await posting.value == .delivered)  // the 60 s wait is far above one 200 ms tick on any machine
    #expect(await shown.values == ["hello"])
  }
}
