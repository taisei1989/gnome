// Layer (a) of `make conformance`: the SHIPPED binary (`gnome-mcp`) over real pipes, driven with the same
// sequencing as the in-process replay and judged by the same comparator. The binary reads the real clock, so only
// the scenarios whose recording contains nothing the clock produced can be compared byte for byte
// (`Scenario.isClockFree`): validation errors, protocol framing, the config gate, tools/list, repair on read of
// seeded data. Everything clock-dependent is covered by the in-process replay and the differential fuzzer.
//
// MARK: Usage
//
//   let driver = ProcessDriver(executable: URL(fileURLWithPath: ".build/release/gnome-mcp"))
//   let run = try await driver.run(scenario)
//   #expect(Verdict.compare(scenario, run).isEmpty)

public import Foundation
internal import JSCompat
internal import TaskboardParity

extension Scenario {
  /// True when no reply or final file of the recording contains an instant the frozen clock produced or a notice id
  /// (the two things the comparator has to rename), so a server on the real clock reproduces it exactly.
  public var isClockFree: Bool {
    guard let freeze else { return true }
    var normalizer = Normalizer(
      clock: ClockDomain(baseEpochMilliseconds: freeze.baseEpochMilliseconds, stepMilliseconds: freeze.stepMilliseconds)
    )
    let texts =
      expectedReplies
      + expectedFiles.values.compactMap { $0.map { String(decoding: $0, as: UTF8.self) } }
    return texts.allSatisfy { normalizer.normalize($0) == $0 }
  }
}

/// Spawns the binary per scenario: environment built from scratch (nothing inherited), `HOME` and
/// `TASKBOARD_FILE` inside a temp directory, `TZ` from the recording.
public struct ProcessDriver: Sendable {
  public let executable: URL

  public init(executable: URL) { self.executable = executable }

  public func run(_ scenario: Scenario) async throws -> ReplayRun {
    let fm = FileManager.default
    let scratch = fm.temporaryDirectory.appendingPathComponent("gnome-binary-replay-\(UUID().uuidString)").path
    try fm.createDirectory(atPath: scratch, withIntermediateDirectories: true)
    defer { try? fm.removeItem(atPath: scratch) }
    for (name, bytes) in scenario.seedFiles { try bytes.write(to: URL(fileURLWithPath: scratch + "/" + name)) }
    for name in scenario.seedDirectories {
      try fm.createDirectory(atPath: scratch + "/" + name, withIntermediateDirectories: false)
    }
    if scenario.number == 25 {
      try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -20)], ofItemAtPath: scratch + "/board.lock")
    }

    var env = ["PATH": "/usr/bin:/bin", "HOME": scratch, "TZ": scenario.timeZone]
    if scenario.setsBoardFile { env["TASKBOARD_FILE"] = scratch + "/board.json" }
    for (key, value) in scenario.environment { env[key] = value }

    let process = Process()
    process.executableURL = executable
    process.environment = env
    let stdin = Pipe()
    let stdout = Pipe()
    process.standardInput = stdin
    process.standardOutput = stdout
    process.standardError = FileHandle.nullDevice

    let sink = CollectingSink()
    let (chunks, chunkInput) = AsyncStream.makeStream(of: Data.self)
    stdout.fileHandleForReading.readabilityHandler = { handle in
      let data = handle.availableData
      if data.isEmpty {
        handle.readabilityHandler = nil
        chunkInput.finish()
      } else {
        chunkInput.yield(data)
      }
    }
    let reader = Task {
      var pending = Data()
      for await data in chunks {
        pending.append(data)
        while let newline = pending.firstIndex(of: 0x0A) {
          let line = pending[pending.startIndex..<newline]
          pending = Data(pending[pending.index(after: newline)...])
          await sink.write(JSString(utf8Decoding: line))
        }
      }
    }
    try process.run()
    let writer = stdin.fileHandleForWriting
    var sequence = Sequencer(
      scenario: scenario, scratch: scratch,
      send: { bytes in try? writer.write(contentsOf: Data(bytes)) }, sink: sink)
    try await sequence.play()
    try? writer.close()
    try await Self.waitForExit(process)
    await reader.value

    var replies = await sink.lines.map { $0.replacingOccurrences(of: scratch, with: "<DIR>") }
    var files: [String: Data?] = [:]
    for name in try fm.contentsOfDirectory(atPath: scratch) {
      var isDirectory: ObjCBool = false
      fm.fileExists(atPath: scratch + "/" + name, isDirectory: &isDirectory)
      if isDirectory.boolValue {
        files[name] = .some(nil)
      } else {
        let text = String(decoding: try Data(contentsOf: URL(fileURLWithPath: scratch + "/" + name)), as: UTF8.self)
        files[name] = Data(text.replacingOccurrences(of: scratch, with: "<DIR>").utf8)
      }
    }
    if scenario.number == 27 { (replies, files) = Canonical.concurrentAdds(replies: replies, files: files) }
    return ReplayRun(replies: replies, files: files, timingProblems: sequence.timingProblems)
  }

  /// Waits for the process to exit after stdin closed (in-flight requests finish first), killing it after 60 s (a
  /// ceiling against a hang, far above what a loaded machine needs).
  private static func waitForExit(_ process: Process) async throws {
    let deadline = ContinuousClock.now + .seconds(60)
    while process.isRunning && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    if process.isRunning {
      process.terminate()
      throw Scenario.LoadError(
        description: "\(process.executableURL?.path ?? "binary") did not exit after stdin was closed")
    }
  }
}
