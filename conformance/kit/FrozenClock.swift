// ConformanceKit: dev/CI-only support for proving gnome-mcp is the reference server. NOT shipped.
// Used by `taskboard-testhost` (the production server with a frozen clock, for the Node harness)
// and by TaskboardMCPTests (in-process golden replay, no Node needed for `swift test`).
//
// The two nondeterminism sources are replaced exactly like conformance/harness/freeze.cjs does for
// the oracle: `new Date()` (no args) is frozen, `Math.random` is a seeded LCG.
//
// MARK: Usage
//
//   let store = TaskboardStore(
//     location: loc, clock: FrozenClock(base: scenario.freeze.base, stepMilliseconds: scenario.freeze.step),
//     zone: SystemTimeZone(identifier: scenario.timeZone), random: FreezeLCG(seed: 12345))

internal import Synchronization
public import TaskboardStore

/// `new Date()` under freeze.cjs: `base + tick * step`, where tick counts the reads so far.
/// Defaults: base 2026-01-01T00:00:00.000Z, step 1000 ms (FREEZE_BASE / FREEZE_STEP_MS; a step of 0
/// means the clock never moves). `Date.now()` stays real under freeze.cjs, and so do the store's
/// deadlines: only persisted timestamps and `localNow()` read this clock.
public final class FrozenClock: TimestampClock {
  public static let defaultBaseMilliseconds: Double = 1_767_225_600_000  // 2026-01-01T00:00:00.000Z
  public static let defaultStepMilliseconds: Double = 1000

  private let base: Double
  private let step: Double
  private let tick = Mutex<Double>(0)

  public init(
    baseEpochMilliseconds: Double = FrozenClock.defaultBaseMilliseconds,
    stepMilliseconds: Double = FrozenClock.defaultStepMilliseconds
  ) {
    base = baseEpochMilliseconds
    step = stepMilliseconds
  }

  public func epochMilliseconds() -> Double {
    tick.withLock { t in
      defer { t += 1 }
      return base + t * step
    }
  }
}

/// freeze.cjs's `Math.random`: `seed = (seed * 1664525 + 1013904223) % 2^32; return seed / 2^32`.
public final class FreezeLCG: RandomSource {
  private let state: Mutex<UInt64>

  public init(seed: UInt64 = 12345) { state = Mutex(seed) }

  public func next() -> Double {
    state.withLock { s in
      s = (s &* 1_664_525 &+ 1_013_904_223) % 4_294_967_296
      return Double(s) / 4_294_967_296
    }
  }
}
