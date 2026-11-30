// The store's waiting time source. Every wait of the protocol goes through ONE injectable timer: lock retry sleeps,
// the lock timeout and staleness deadlines, the notify poll interval and its wait deadline, and the `Date.now()`
// prefix of notification ids. Production uses `SystemTimer` (the real clock, byte-identical to the reference's
// `Date.now()` / `setTimeout`); tests inject a manual one, so they assert the protocol (how many retries, which poll
// tick returns, when a lock goes stale) instead of wall-clock bounds that flake under CPU load.
//
// Persisted timestamps and `localNow()` are a different clock (`TimestampClock`, frozen in the conformance testhost):
// `Date.now()` stays real under freeze.cjs, and so does this timer there.
//
// MARK: Usage
//
//   let store = TaskboardStore(location: location)                       // SystemTimer
//   let store = TaskboardStore(location: location, timer: manualTimer)   // tests: time moves only when told to

/// `Date.now()` and `sleep` of the lock and notify protocols.
public protocol StoreTimer: Sendable {
  /// `Date.now()`: the wall clock in milliseconds since the epoch. Compared with a lock directory's mtime to decide
  /// staleness, so it must be on the same epoch as the file system.
  func epochMilliseconds() -> Double

  /// The reference's `sleep`: a plain timer. It is NOT cut short by cancellation (a cancelled task spinning through
  /// a lock-retry loop would burn the whole timeout). A zero or negative duration returns at once.
  func sleep(for duration: Duration) async
}

/// The real clock and the real timer.
public struct SystemTimer: StoreTimer {
  public init() {}

  public func epochMilliseconds() -> Double { wallClockMilliseconds() }

  public func sleep(for duration: Duration) async {
    guard duration > .zero else { return }
    await Task.detached { try? await Task.sleep(for: duration) }.value
  }
}
