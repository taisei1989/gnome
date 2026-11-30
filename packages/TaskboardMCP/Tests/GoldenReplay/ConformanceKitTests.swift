import Foundation
import Testing

@testable import ConformanceKit

/// The comparator is itself part of the proof, so it has its own tests (it must never be able to
/// pass a wrong server): what it normalizes, and what it refuses to normalize.
@Suite("ConformanceKit")
struct ConformanceKitTests {
  @Test func lcgMatchesFreezeCjs() {
    let random = FreezeLCG()  // seed 12345; values computed with the oracle's own arithmetic in node
    #expect(random.next() == 0.02040268573909998)
    #expect(random.next() == 0.01654784823767841)
    #expect(random.next() == 0.5431557944975793)
  }

  @Test func frozenClockTicksOnePerReadAndStepZeroStops() {
    let clock = FrozenClock()
    #expect(clock.epochMilliseconds() == 1_767_225_600_000)
    #expect(clock.epochMilliseconds() == 1_767_225_601_000)
    let stopped = FrozenClock(stepMilliseconds: 0)
    #expect(stopped.epochMilliseconds() == stopped.epochMilliseconds())
  }

  // The normalizer's own tests (iso formatter, clock renaming, seed data, notice ids) moved with it to
  // packages/TaskboardParity/Tests, the shippable comparator `doctor --shadow` shares.

  @Test func byIDComparisonIgnoresArrivalOrderButNotContent() {
    let want = [#"{"jsonrpc":"2.0","id":1,"result":{}}"#, #"{"jsonrpc":"2.0","id":"b","result":{}}"#]
    let swapped = [want[1], want[0]]
    #expect(Verdict.compareReplies(want: want, got: swapped, by: .byID).isEmpty)
    #expect(!Verdict.compareReplies(want: want, got: swapped, by: .ordered).isEmpty)
    let changed = [want[0], #"{"jsonrpc":"2.0","id":"b","result":{"x":1}}"#]
    #expect(!Verdict.compareReplies(want: want, got: changed, by: .byID).isEmpty)
  }

  // MARK: scenario loading

  private func scenario(_ name: String) throws -> Scenario {
    let directory = try #require(Scenario.goldensDirectory())
    return try Scenario.load(name: name, from: directory)
  }

  @Test func scenarioLoaderReadsHeaderSeedsMarkersAndFinalFiles() throws {
    let s = try scenario("11-notify-undelivered")
    #expect(s.environment == ["TASKBOARD_NOTIFY_WAIT_MS": "700"] && s.timeZone == "Asia/Tokyo")
    #expect(s.freeze == Scenario.Freeze(baseEpochMilliseconds: 1_767_225_600_000, stepMilliseconds: 1000))
    #expect(s.requests.count == 1)  // the marker line is not a request
    #expect(s.timingAssertions.map { [$0.lowMilliseconds, $0.highMilliseconds] } == [[700, 1400]])
    #expect(s.expectedFileOrder == ["notifications.json"])
    #expect(
      String(decoding: try #require(s.expectedFiles["notifications.json"] ?? nil), as: UTF8.self).hasSuffix("}\n"))
    let lock = try scenario("24-lock-timeout")
    #expect(lock.seedDirectories == ["board.lock"] && lock.seedFiles.keys.sorted() == ["board.json"])
    #expect(lock.expectedFiles["board.lock"] == .some(nil))  // a directory
    let real = try scenario("27-in-process-concurrency")
    #expect(real.freeze == nil && real.comparison == .byID)
    let home = try scenario("48-default-board-path-from-home")
    #expect(!home.setsBoardFile)
    let frozen = try scenario("39-list-tasks-overdue-due-by-tz-utc")
    #expect(frozen.timeZone == "UTC" && frozen.freeze?.stepMilliseconds == 0)
  }

  @Test func blankLinesAndCarriageReturnsSurviveAsRequests() throws {
    let s = try scenario("02-malformed-input")
    #expect(s.requests.contains("") && s.requests.contains("   "))
    #expect(s.requests.contains { $0.hasSuffix("\r") })
  }

  // MARK: the comparator cannot pass a wrong server

  /// A run that reproduces the recording exactly.
  private func perfectRun(_ s: Scenario) -> ReplayRun {
    ReplayRun(replies: s.expectedReplies, files: s.expectedFiles)
  }

  @Test func aPerfectRunPassesAndAnyByteOfDifferencePerReplyOrFileFails() throws {
    let s = try scenario("20-board-repair-persisted-by-add")
    let none = DivergenceRegistry(entries: [])
    #expect(Verdict.compare(s, perfectRun(s), registry: none).isEmpty)
    var replies = s.expectedReplies
    replies[0] = replies[0].replacingOccurrences(of: "after repair", with: "after repaiR")
    #expect(!Verdict.compare(s, ReplayRun(replies: replies, files: s.expectedFiles), registry: none).isEmpty)
    var files = s.expectedFiles
    let board = String(decoding: try #require(files["board.json"] ?? nil), as: UTF8.self)
    files["board.json"] = .some(Data(String(board.dropLast()).utf8))  // the final newline is gone
    #expect(!Verdict.compare(s, ReplayRun(replies: s.expectedReplies, files: files), registry: none).isEmpty)
    files["board.json"] = nil
    // missing file
    #expect(!Verdict.compare(s, ReplayRun(replies: s.expectedReplies, files: files), registry: none).isEmpty)
    files = s.expectedFiles
    files["extra.tmp-abc"] = .some(Data("x".utf8))
    // leftover file
    #expect(!Verdict.compare(s, ReplayRun(replies: s.expectedReplies, files: files), registry: none).isEmpty)
  }

  @Test func aRegisteredDivergenceReplacesTheGoldenForItsScenarioAndGoesStaleWhenItStopsDiverging() throws {
    let s = try scenario("02-malformed-input")
    let entry = DivergenceRegistry.Entry(
      id: "DX", scenario: s.name, summary: "test",
      replies: [.line(#"{"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":"Parse error"}}"#)],
      replace: [:], files: [])
    let registry = DivergenceRegistry(entries: [entry])
    // the run that matches the registered sequence passes ...
    let diverging = ReplayRun(
      replies: [#"{"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":"Parse error"}}"#], files: s.expectedFiles
    )
    #expect(Verdict.compare(s, diverging, registry: registry).isEmpty)
    // ... the golden run now FAILS: the divergence no longer diverges (stale registry)
    let stale = Verdict.compare(s, perfectRun(s), registry: registry)
    #expect(stale.contains { $0.contains("no longer diverges") })
    // and a registered entry identical to the golden is stale by itself
    let same = DivergenceRegistry(entries: [
      DivergenceRegistry.Entry(
        id: "DY", scenario: s.name, summary: "", replies: s.expectedReplies.indices.map { .golden($0) }, replace: [:],
        files: [])
    ])
    #expect(
      Verdict.compare(s, perfectRun(s), registry: same).contains { $0.contains("does not differ from the golden") })
  }

  @Test func twoDivergencesReplacingTheSameGoldenReplyAreAProblem() throws {
    let s = try scenario("02-malformed-input")
    func entry(_ id: String, _ line: String) -> DivergenceRegistry.Entry {
      DivergenceRegistry.Entry(id: id, scenario: s.name, summary: "", replies: nil, replace: [0: line], files: [])
    }
    let both = DivergenceRegistry(entries: [entry("DA", "first"), entry("DB", "second")])
    let run = ReplayRun(replies: [s.expectedReplies[0]] + s.expectedReplies.dropFirst(), files: s.expectedFiles)
    #expect(Verdict.compare(s, run, registry: both).contains { $0.contains("DB") && $0.contains("already replaces") })
    let one = DivergenceRegistry(entries: [entry("DA", "first")])
    #expect(!Verdict.compare(s, run, registry: one).contains { $0.contains("already replaces") })
  }

  @Test func theTimingAssertionsOfARecordingAreEnforced() throws {
    let s = try scenario("11-notify-undelivered")
    let late = ReplayRun(
      replies: s.expectedReplies, files: s.expectedFiles, timingProblems: ["notify took 5 ms, expected [700, 1400]"])
    #expect(!Verdict.compare(s, late, registry: DivergenceRegistry(entries: [])).isEmpty)
  }

  @Test func theLowerTimingBoundIsStrictAndTheUpperOneIsGenerous() throws {
    let s = try scenario("11-notify-undelivered")
    #expect(s.hasTimingAssertions)
    let assertion = try #require(s.timingAssertions.first)  // recorded [700, 1400]
    #expect(assertion.ceilingMilliseconds == 4700)  // 3 x 1400 + 500
    // faster than the protocol allows: always a failure
    #expect(assertion.violation(elapsedMilliseconds: 699) != nil)
    #expect(assertion.violation(elapsedMilliseconds: 0) != nil)
    #expect(assertion.violation(elapsedMilliseconds: 700) == nil)
    // slower than the idle-machine budget is not a conformance failure (this exact run, 1440 ms, failed once under load)
    #expect(assertion.violation(elapsedMilliseconds: 1440) == nil)
    #expect(assertion.violation(elapsedMilliseconds: 4700) == nil)
    // but a hang or a lost wake-up still is
    let hang = try #require(assertion.violation(elapsedMilliseconds: 4701))
    #expect(hang.contains("took 4701 ms") && hang.contains("[700, 4700]") && hang.contains("recorded [700, 1400]"))
  }

  @Test func scenariosWithATimingRangeAreTheOnesThatNeedTheRealClock() throws {
    let goldens = try #require(Scenario.goldensDirectory())
    let timed = try Scenario.names(in: goldens).filter {
      try Scenario.load(name: $0, from: goldens).hasTimingAssertions
    }
    #expect(timed.map { String($0.prefix(2)) } == ["11", "12", "24", "25", "26"], "\(timed)")
  }

  // MARK: the registry and the prose agree

  @Test func everyRegisteredDivergenceIsDocumentedAndEveryDocumentedOneIsRegistered() throws {
    let goldens = try #require(Scenario.goldensDirectory())
    let doc = try String(
      contentsOf: goldens.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(
        "docs/DIVERGENCES.md"), encoding: .utf8)
    var documented = Set<String>()
    for line in doc.split(separator: "\n") where line.hasPrefix("| D") {
      let cells = line.split(separator: "|", omittingEmptySubsequences: false).map {
        $0.trimmingCharacters(in: .whitespaces)
      }
      guard cells.count > 2, !cells[2].hasPrefix("**Withdrawn") else { continue }
      documented.insert(cells[1])
    }
    #expect(DivergenceRegistry.standard.ids == documented)
    for entry in DivergenceRegistry.standard.entries where !entry.scenario.isEmpty {
      #expect(Scenario.names(in: goldens).contains(entry.scenario), "\(entry.id): unknown scenario \(entry.scenario)")
    }
  }
}
