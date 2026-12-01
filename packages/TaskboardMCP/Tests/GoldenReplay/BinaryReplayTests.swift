import ConformanceKit
import Foundation
import Testing

/// Layer (a) of `make conformance`: the built `gnome-mcp` over real pipes against the clock-free scenarios.
/// Skipped unless `GNOME_MCP_BIN` names the binary (the Makefile sets it to the release build).
@Suite("Golden replay (gnome-mcp binary, real pipes, clock-free scenarios)")
struct BinaryReplayTests {
  static let binary = ProcessInfo.processInfo.environment["GNOME_MCP_BIN"]
  static let directory = Scenario.goldensDirectory()
  /// The scenarios the real clock can reproduce byte for byte.
  static let clockFree: [(name: String, timed: Bool)] =
    directory.map { dir in
      Scenario.names(in: dir).compactMap { name in
        guard let scenario = try? Scenario.load(name: name, from: dir), scenario.isClockFree else { return nil }
        return (name, scenario.hasTimingAssertions)
      }
    } ?? []
  static let names: [String] = clockFree.filter { !$0.timed }.map(\.name)
  static let timedNames: [String] = clockFree.filter(\.timed).map(\.name)

  /// The registry's scenario-independent rewrites (D19, D20) are part of what the replay proves: one that no longer
  /// changes any golden text is a stale registry entry and fails conformance (not gated on the binary).
  @Test func everyRegisteredRewriteStillChangesSomeGoldenText() throws {
    let directory = try #require(Self.directory)
    let scenarios = try Scenario.loadAll(from: directory)
    #expect(!DivergenceRegistry.standard.rewrites.isEmpty)
    let stale = DivergenceRegistry.standard.unusedRewrites(in: scenarios)
    #expect(stale.isEmpty, "\(stale.joined(separator: "\n"))")
  }

  @Test func aUsefulShareOfTheRecordingsIsClockFree() {
    #expect(Self.clockFree.count >= 20, "only \(Self.clockFree.count) clock-free scenarios")
  }

  @Test(.enabled(if: binary != nil, "set GNOME_MCP_BIN to the built gnome-mcp"), arguments: names)
  func replay(_ name: String) async throws {
    try await Self.replayBinary(name)
  }

  static func replayBinary(_ name: String) async throws {
    let directory = try #require(Self.directory)
    let scenario = try Scenario.load(name: name, from: directory)
    let run = try await ProcessDriver(executable: URL(fileURLWithPath: try #require(Self.binary))).run(scenario)
    let problems = Verdict.compare(scenario, run)
    #expect(problems.isEmpty, "\(name):\n\(problems.joined(separator: "\n"))")
  }
}

/// The clock-free scenarios that also assert elapsed time (the lock timeout, a stale lock): serialized, with the same
/// strict lower and generous upper bound as the in-process replay.
@Suite("Golden replay (gnome-mcp binary, real-time scenarios)", .serialized, .tags(.timing))
struct TimedBinaryReplayTests {
  @Test(
    .enabled(if: BinaryReplayTests.binary != nil, "set GNOME_MCP_BIN to the built gnome-mcp"),
    arguments: BinaryReplayTests.timedNames)
  func replay(_ name: String) async throws {
    try await BinaryReplayTests.replayBinary(name)
  }
}
