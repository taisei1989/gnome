// A golden scenario = one `conformance/goldens/<name>.*` set recorded from the frozen oracle by
// `conformance/harness/drive.mjs`. This file defines what the in-process replay needs from it.
//
// Files the loader reads (all written by the harness, never by hand):
//   <name>.in.jsonl          the raw stdin lines, one per line (a `{"marker": ...}` line is a timing
//                            note for the Node driver and is skipped)
//   <name>.out.jsonl         the raw stdout lines in arrival order (stderr is not recorded here)
//   <name>.transcript.txt    header `# env: {...} TZ=<zone> freeze=<base> +<n>ms per new Date() call`
//                            (or `freeze=off (real clock)`, `TASKBOARD_FILE=<unset> (default path
//                            under HOME=<DIR>)`, `# canonical: ...`), then `>>>`, `<<<` lines, then
//                            `=== <file>` sections: the scratch directory AFTER the run (`<directory>`
//                            for a directory, content ends with `\n(EOF)` when it ended with a newline;
//                            `<DIR>` and `n-<NOW36>-` are scrubbed placeholders)
//
// Seeds (see conformance/README.md, "Seeds"): `<name>.seed/` holds, byte for byte, the flat files the
// scenario's `setup` put into the scratch directory BEFORE the server started (an absent directory means an
// empty scratch dir). Directories that `setup` created (`board.lock/`, a `config.json/` that is a
// directory) carry no bytes and are named only in the transcript header line
// `# seed (scratch dir before the run): files [...] in <name>.seed/; directories without bytes [...]`.
// File mtimes are not recorded (`25-lock-stale-recovered` backdates its lock by 20 s), so scenarios that
// depend on them are replayed with an explicit step list or as properties.

public import Foundation

public struct Scenario: Sendable {
  public struct Freeze: Sendable, Hashable {
    public var baseEpochMilliseconds: Double
    public var stepMilliseconds: Double
  }

  /// A `c.within(label, t0, lo, hi)` of the harness: the call just before the marker must be answered within
  /// `[lowMilliseconds, highMilliseconds]` of being sent (timing is asserted as a range, never recorded).
  public struct TimingAssertion: Sendable, Hashable {
    public let label: String
    /// Index into `requests` of the `tools/call` that the marker follows.
    public let requestIndex: Int
    public let lowMilliseconds: Double
    public let highMilliseconds: Double

    /// What the replay accepts at most: `3 x high + 500 ms`.
    ///
    /// The two bounds of a recording are not the same kind of claim. The LOWER bound is the protocol (the first poll
    /// tick at or after the wait, the lock timeout, the delay before another process releases the lock): a correct
    /// server can never answer sooner, however fast the machine, so the replay holds it exactly. The UPPER bound is
    /// the oracle's budget on an idle machine; a loaded one (parallel test suites, CI) only ever makes a server
    /// slower, so a replay that held it would fail on load and say nothing about conformance. The replay therefore
    /// accepts up to three times the budget plus half a second, which still catches a hang or a lost wake-up. The
    /// protocol itself (how many retries, which tick answers, when a lock goes stale) is asserted without any
    /// wall clock on a manual `StoreTimer` in TaskboardStoreTests.
    public var ceilingMilliseconds: Double { highMilliseconds * 3 + 500 }

    /// `nil` when `elapsedMilliseconds` is acceptable, else the problem as one line.
    public func violation(elapsedMilliseconds elapsed: Double) -> String? {
      if elapsed >= lowMilliseconds && elapsed <= ceilingMilliseconds { return nil }
      return
        "\(label): took \(Int(elapsed)) ms, expected [\(Int(lowMilliseconds)), \(Int(ceilingMilliseconds))] "
        + "(recorded [\(Int(lowMilliseconds)), \(Int(highMilliseconds))], upper bound widened for loaded machines)"
    }
  }

  /// True when the recording asserts elapsed time: the replay of such a scenario depends on the real clock, so the
  /// tests run it in the serialized `.timing` suite.
  public var hasTimingAssertions: Bool { !timingAssertions.isEmpty }

  public let name: String
  /// The server's extra environment (TASKBOARD_NOTIFY_WAIT_MS, ...). TASKBOARD_FILE and HOME are
  /// always pointed into the scratch directory by the driver, never taken from here.
  public let environment: [String: String]
  /// `TZ` of the server process (the harness default is Asia/Tokyo): a conformance input.
  public let timeZone: String
  /// nil = real clock (`freeze=off`).
  public let freeze: Freeze?
  /// `false` for scenarios recorded with `TASKBOARD_FILE` unset (default path derived from HOME).
  public let setsBoardFile: Bool
  /// stdin lines in send order (markers removed).
  public let requests: [String]
  /// stdout lines as recorded.
  public let expectedReplies: [String]
  /// The scratch directory after the run: file name -> bytes, `nil` for a directory.
  public let expectedFiles: [String: Data?]
  /// The order of the `=== <file>` sections in the transcript (the comparator numbers clock values by first
  /// appearance, so both sides must be read in the same order).
  public let expectedFileOrder: [String]
  /// Scratch directory before the run: file name -> bytes (from `<name>.seed/`).
  public let seedFiles: [String: Data]
  /// Directories the setup created (no bytes): `board.lock`, a `config.json` that is a directory, ...
  public let seedDirectories: [String]
  /// The `{"marker": ...}` timing assertions of the recording.
  public let timingAssertions: [TimingAssertion]
  /// Scheduling-dependent scenarios (16, 27, 29, 30, 31): replies are matched by JSON-RPC id, and
  /// timing scenarios assert bounds instead of bytes (the `{"marker": ...}` lines record them).
  public let comparison: Comparison

  public enum Comparison: Sendable, Hashable {
    /// Replies must arrive in the recorded order.
    case ordered
    /// Replies are matched by JSON-RPC id (the reference itself replies out of order).
    case byID
  }

  /// The scenario number: `"34-complete-task-matrix"` is 34.
  public var number: Int { Int(name.prefix { $0.isNumber }) ?? -1 }

  /// All `*.in.jsonl` scenarios found in `directory`, sorted by name.
  public static func loadAll(from directory: URL) throws -> [Scenario] {
    try names(in: directory).map { try load(name: $0, from: directory) }
  }

  public struct LoadError: Error, CustomStringConvertible {
    public let description: String
  }

  public static func load(name: String, from directory: URL) throws -> Scenario {
    func read(_ file: String) throws -> Data { try Data(contentsOf: directory.appendingPathComponent(file)) }
    func fail(_ why: String) -> LoadError { LoadError(description: "\(name): \(why)") }
    let transcript = try textLines(read("\(name).transcript.txt"))

    // Header: `# env: {...} TZ=<zone> freeze=<ISO> +<n>ms per new Date() call` | `freeze=off (real clock)` and
    // optionally ` TASKBOARD_FILE=<unset> (default path under HOME=<DIR>)`.
    guard let envLine = transcript.first(where: { $0.hasPrefix("# env: ") }),
      let close = envLine.range(of: "} TZ=", options: .backwards)
    else { throw fail("no `# env:` header") }
    let envJSON = String(
      envLine[envLine.index(envLine.startIndex, offsetBy: 7)..<envLine.index(after: close.lowerBound)])
    guard let envObject = try JSONSerialization.jsonObject(with: Data(envJSON.utf8)) as? [String: String] else {
      throw fail("bad env JSON \(envJSON)")
    }
    let rest = envLine[close.upperBound...]
    let timeZone = String(rest.prefix { $0 != " " })
    var freeze: Freeze?
    if let range = rest.range(of: " freeze=") {
      let spec = rest[range.upperBound...]
      if !spec.hasPrefix("off") {
        let parts = spec.split(separator: " ")
        guard parts.count >= 2, let base = isoMilliseconds(String(parts[0])),
          let step = Double(parts[1].dropFirst().dropLast(2))
        else { throw fail("bad freeze spec \(spec)") }
        freeze = Freeze(baseEpochMilliseconds: base, stepMilliseconds: step)
      }
    }
    let setsBoardFile = !envLine.contains("TASKBOARD_FILE=<unset>")

    // Seed: files of `<name>.seed/` plus the directories named in the `# seed` header.
    var seedFiles: [String: Data] = [:]
    let seedDirectory = directory.appendingPathComponent("\(name).seed", isDirectory: true)
    if let names = try? FileManager.default.contentsOfDirectory(atPath: seedDirectory.path) {
      for file in names { seedFiles[file] = try Data(contentsOf: seedDirectory.appendingPathComponent(file)) }
    }
    var seedDirectories: [String] = []
    if let seedLine = transcript.first(where: { $0.hasPrefix("# seed (scratch dir before the run)") }),
      let marker = seedLine.range(of: "directories without bytes ")
    {
      let list = String(seedLine[marker.upperBound...])
      seedDirectories = (try JSONSerialization.jsonObject(with: Data(list.utf8)) as? [String]) ?? []
    }

    // stdin: one request per line (blank lines are requests too); markers are timing notes.
    var requests: [String] = []
    var timing: [TimingAssertion] = []
    for line in try textLines(read("\(name).in.jsonl")) {
      guard line.hasPrefix(#"{"marker":"#) else {
        requests.append(line)
        continue
      }
      if let assertion = timingAssertion(line, after: requests) { timing.append(assertion) }
    }

    let out = try textLines(read("\(name).out.jsonl")).filter { !$0.isEmpty }

    // The scratch directory after the run: `=== <file>` sections of the transcript.
    var files: [String: Data?] = [:]
    var order: [String] = []
    if let start = transcript.firstIndex(of: "# ---- scratch dir state after run ----") {
      var current: String?
      var content: [String] = []
      func flush() {
        guard let file = current else { return }
        order.append(file)
        if content == ["<directory>"] {
          files[file] = .some(nil)
        } else {
          var text = content.joined(separator: "\n")
          // The harness printed `\n(EOF)` + a newline in place of the file's final newline.
          if text.hasSuffix("\\n(EOF)\n") { text = String(text.dropLast(8)) + "\n" }
          files[file] = Data(text.utf8)
        }
      }
      for line in transcript[(start + 1)...] {
        if line.hasPrefix("# ---- extra ----") { break }
        if line.hasPrefix("=== ") {
          flush()
          current = String(line.dropFirst(4))
          content = []
        } else {
          content.append(line)
        }
      }
      flush()
    }
    let concurrent: Set<Int> = [16, 27, 29, 30, 31]
    let number = Int(name.prefix { $0.isNumber }) ?? -1
    return Scenario(
      name: name, environment: envObject, timeZone: timeZone, freeze: freeze, setsBoardFile: setsBoardFile,
      requests: requests, expectedReplies: out, expectedFiles: files, expectedFileOrder: order, seedFiles: seedFiles,
      seedDirectories: seedDirectories, timingAssertions: timing,
      comparison: concurrent.contains(number) ? .byID : .ordered)
  }

  /// `label elapsed_ms in [lo, hi]: yes`
  private static func timingAssertion(_ marker: String, after requests: [String]) -> TimingAssertion? {
    guard let data = marker.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: String], let text = object["marker"],
      let range = text.range(of: " elapsed_ms in ["),
      let close = text.range(of: "]:", range: range.upperBound..<text.endIndex),
      let index = requests.lastIndex(where: { $0.contains(#""method":"tools/call""#) })
    else { return nil }
    let bounds = text[range.upperBound..<close.lowerBound].split(separator: ",").compactMap {
      Double($0.trimmingCharacters(in: .whitespaces))
    }
    guard bounds.count == 2 else { return nil }
    return TimingAssertion(
      label: String(text[..<range.lowerBound]), requestIndex: index, lowMilliseconds: bounds[0],
      highMilliseconds: bounds[1])
  }

  /// Splits on "\n" only (a "\r" stays in the line: scenarios 02 and 32 contain carriage returns) and drops the
  /// empty element a trailing newline leaves.
  private static func textLines(_ data: Data) -> [String] {
    var lines = data.split(separator: 0x0A, omittingEmptySubsequences: false).map {
      String(decoding: $0, as: UTF8.self)
    }
    if lines.last == "" { lines.removeLast() }
    return lines
  }

  private static func isoMilliseconds(_ text: String) -> Double? {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.date(from: text).map { ($0.timeIntervalSince1970 * 1000).rounded() }
  }

  /// Scenario names (file prefixes) in `directory`, sorted. Pure directory listing: it does not
  /// parse anything, so it is safe to call at test discovery time.
  public static func names(in directory: URL) -> [String] {
    let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    let suffix = ".in.jsonl"
    return files.filter { $0.hasSuffix(suffix) }.map { String($0.dropLast(suffix.count)) }.sorted()
  }

  /// `conformance/goldens`, found by walking up from `anchor` (pass `#filePath`) to the directory
  /// that holds Package.swift. Honors `CONFORMANCE_GOLDENS` like the Node harness does.
  public static func goldensDirectory(from anchor: String = #filePath) -> URL? {
    if let override = ProcessInfo.processInfo.environment["CONFORMANCE_GOLDENS"] {
      return URL(fileURLWithPath: override, isDirectory: true)
    }
    var dir = URL(fileURLWithPath: anchor).deletingLastPathComponent()
    while dir.path != "/" {
      if FileManager.default.fileExists(atPath: dir.appendingPathComponent("Package.swift").path) {
        return dir.appendingPathComponent("conformance/goldens", isDirectory: true)
      }
      dir.deleteLastPathComponent()
    }
    return nil
  }
}
