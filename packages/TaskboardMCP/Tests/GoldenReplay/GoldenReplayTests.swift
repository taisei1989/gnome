import ConformanceKit
import Foundation
import Testing

extension Tag {
  /// Tests whose outcome depends on real elapsed time (the replay of a scenario with a recorded timing range). The
  /// rules for them: serialized, lower bounds strict, upper bounds generous (see `Scenario.TimingAssertion`).
  @Tag static var timing: Self
}

/// The recorded scenarios, split by whether their replay depends on real elapsed time.
enum GoldenScenarios {
  static let directory = Scenario.goldensDirectory()
  static let all = directory.map { Scenario.names(in: $0) } ?? []

  /// Scenarios whose recording asserts an elapsed time (`elapsed_ms in [lo, hi]`): the notify wait, the lock timeout,
  /// a stale lock, a lock released mid-wait. They run in the serialized `.timing` suite.
  static let timed: [String] = all.filter { name in
    directory.flatMap { try? Scenario.load(name: name, from: $0) }?.hasTimingAssertions ?? false
  }

  /// Everything else: pure reply and file comparison, free to run in parallel with the rest of `swift test`.
  static let untimed: [String] = all.filter { !timed.contains($0) }
}

/// Replays every recorded scenario in conformance/goldens against the production server, in
/// process, with the oracle's frozen clock and LCG. No Node needed: this is the default `swift test`
/// conformance layer. `make conformance` adds the Node side (differential fuzz, lock interop, the
/// shipped binary). Scenario discovery is a plain directory listing, so it is safe at test discovery
/// time even while the replay itself is not implemented.
@Suite("Golden replay (in-process, frozen clock)")
struct GoldenReplayTests {
  @Test func goldensAreWiredAndNonEmpty() {
    #expect(GoldenScenarios.directory != nil, "could not locate conformance/goldens from \(#filePath)")
    #expect(GoldenScenarios.all.count >= 50, "found \(GoldenScenarios.all.count) scenarios")
    #expect(GoldenScenarios.timed.count >= 5, "found \(GoldenScenarios.timed.count) scenarios with timing assertions")
  }

  @Test(arguments: GoldenScenarios.untimed)
  func replay(_ name: String) async throws {
    try await replayScenario(name)
  }
}

/// The replays that depend on real elapsed time. Serialized so they never compete with each other. The recorded lower
/// bound is held exactly; the upper bound is the recording's budget widened to `3 x high + 500 ms` (a loaded machine
/// only ever makes a server slower, so holding the idle-machine budget would test the machine, not the server).
/// What each scenario proves about WHEN is asserted without a wall clock on a manual timer in TaskboardStoreTests.
@Suite("Golden replay (in-process, real-time scenarios)", .serialized, .tags(.timing))
struct TimedGoldenReplayTests {
  @Test(arguments: GoldenScenarios.timed)
  func replay(_ name: String) async throws {
    try await replayScenario(name)
  }
}

private func replayScenario(_ name: String) async throws {
  let directory = try #require(GoldenScenarios.directory)
  let scenario = try Scenario.load(name: name, from: directory)
  let run = try await InProcessDriver().run(scenario)
  let problems = Verdict.compare(scenario, run)
  #expect(problems.isEmpty, "\(name):\n\(problems.joined(separator: "\n"))")
}
