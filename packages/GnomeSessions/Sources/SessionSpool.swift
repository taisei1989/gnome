// The spool: what the front leaves for `session-hook --ingest` (ADR 0005 section 1). The front runs inside the agent's
// turn, so it neither locks nor reads a record: it writes the raw payload with the identity of the hook's environment to
// `<board dir>/sessions/spool/<ts>-<pid>-<rand>.json` (tmp + rename) and starts the detached ingest, which does the merge.
//
// A spool file is one header line (compact JSON, never a raw newline inside) and then the payload bytes untouched:
//
//   {"agent":"codex","at":"2026-12-02T09:00:00Z","cwd":"/Users/x/code","event":"prompt","t3":true,"threadId":"…","v":1}\n
//   <the agent's JSON payload, as read from stdin, up to 1 MiB>

internal import Foundation

struct SpooledEvent: Equatable, Sendable {
  var agent: SessionAgent
  var kind: SessionEventKind
  /// The hook was installed with `--t3`.
  var t3Profile: Bool
  /// `T3CODE_THREAD_ID` of the hook's environment.
  var threadId: String?
  /// The working directory of the hook process (the agent's).
  var cwd: String?
  var receivedAt: Date
  var payload: [UInt8]
}

enum SessionSpool {
  private struct Header: Codable {
    var v: Int
    var agent: String
    var event: String
    var t3: Bool
    var threadId: String?
    var cwd: String?
    var at: Date
  }

  static func encode(_ event: SpooledEvent) throws -> [UInt8] {
    let header = Header(
      v: 1, agent: event.agent.rawValue, event: event.kind.rawValue, t3: event.t3Profile, threadId: event.threadId,
      cwd: event.cwd, at: event.receivedAt)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    return Array(try encoder.encode(header)) + [0x0A] + event.payload
  }

  /// nil when the bytes are not a spool file (no header line, an unknown agent or event, a version this build does not know).
  static func decode(_ bytes: [UInt8]) -> SpooledEvent? {
    guard let newline = bytes.firstIndex(of: 0x0A) else { return nil }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    guard let header = try? decoder.decode(Header.self, from: Data(bytes[..<newline])), header.v == 1,
      let agent = SessionAgent(rawValue: header.agent), let kind = SessionEventKind(rawValue: header.event)
    else { return nil }
    return SpooledEvent(
      agent: agent, kind: kind, t3Profile: header.t3, threadId: header.threadId, cwd: header.cwd, receivedAt: header.at,
      payload: Array(bytes[(newline + 1)...]))
  }

  /// `<13 digit epoch milliseconds>-<pid>-<8 hex digits>.json`: sorts by time, and two hooks never share a name.
  static func fileName(now: Date, pid: Int32 = getpid()) -> String {
    let milliseconds = Int((now.timeIntervalSince1970 * 1000).rounded(.down).clamped(to: 0...9_999_999_999_999))
    let digits = String(milliseconds)
    let random = String(UInt32.random(in: 0...UInt32.max), radix: 16)
    return String(repeating: "0", count: max(0, 13 - digits.count)) + digits + "-\(pid)-"
      + String(repeating: "0", count: 8 - random.count) + random + ".json"
  }

  /// Writes the event (atomically) and returns the file's path.
  static func write(_ event: SpooledEvent, layout: SessionLayout) throws -> String {
    try SessionFiles.ensureDirectory(layout.spoolDirectory, mode: 0o700)
    let path = layout.spoolDirectory + "/" + fileName(now: event.receivedAt)
    try SessionFiles.writeAtomically(path, bytes: try encode(event), mode: 0o600)
    return path
  }

  /// A file directly inside the spool directory (an ingest is never pointed at anything else).
  static func isSpoolPath(_ path: String, layout: SessionLayout) -> Bool {
    let prefix = layout.spoolDirectory + "/"
    guard path.hasPrefix(prefix) else { return false }
    let name = path.dropFirst(prefix.count)
    return !name.isEmpty && !name.contains("/") && name != "." && name != ".."
  }

  /// The spool files (`*.json`) in time order, as paths; the temporary files of a writer that died are not among them.
  static func files(layout: SessionLayout) -> [String] {
    SessionFiles.list(layout.spoolDirectory).filter { $0.hasSuffix(".json") }.map { layout.spoolDirectory + "/" + $0 }
  }

  /// The leftovers of a writer that died between the first byte and the rename.
  static func temporaryFiles(layout: SessionLayout) -> [String] {
    SessionFiles.list(layout.spoolDirectory).filter { $0.contains(".json.tmp-") }.map {
      layout.spoolDirectory + "/" + $0
    }
  }

  // MARK: the front's cheap questions about raw bytes (no JSON parse)

  /// Whether `bytes` name `<home>/.t3/worktrees/` anywhere: a session whose `cwd` is a T3 worktree, found without parsing.
  /// A superset of "the payload's cwd is under it"; the ingest decides exactly.
  static func mentionsWorktrees(_ bytes: [UInt8], home: String) -> Bool {
    guard !home.isEmpty else { return false }
    let root = (home.hasSuffix("/") ? String(home.dropLast()) : home) + "/.t3/worktrees"
    // A JSON writer may escape `/` as `\/`: look for both spellings.
    return contains(bytes, Array(root.utf8))
      || contains(bytes, Array(root.replacingOccurrences(of: "/", with: "\\/").utf8))
  }

  /// Whether a tool call's payload could mention a pull request: a superset of `PullRequestMention.detect` on the raw
  /// bytes (`/pull/`, `gh pr`, a tool name with `pull_request` / `pull-request` / `pullrequest`, in any case, with `/` plain
  /// or escaped), so an ordinary tool call returns before any file is touched. The ingest decides exactly.
  static func toolMayMentionPullRequest(_ bytes: [UInt8]) -> Bool {
    for needle in ["/pull/", "\\/pull\\/", "gh pr", "pull_request", "pull-request", "pullrequest"]
    where contains(bytes, Array(needle.utf8), caseInsensitive: true) {
      return true
    }
    return false
  }

  /// A plain byte search (ASCII case folding on request): at most a few milliseconds for the 1 MiB cap.
  static func contains(_ haystack: [UInt8], _ needle: [UInt8], caseInsensitive: Bool = false) -> Bool {
    guard !needle.isEmpty, haystack.count >= needle.count else { return needle.isEmpty }
    func fold(_ byte: UInt8) -> UInt8 { caseInsensitive && byte >= 0x41 && byte <= 0x5A ? byte | 0x20 : byte }
    let wanted = needle.map(fold)
    let first = wanted[0]
    let last = haystack.count - wanted.count
    var index = 0
    while index <= last {
      if fold(haystack[index]) == first {
        var offset = 1
        while offset < wanted.count, fold(haystack[index + offset]) == wanted[offset] { offset += 1 }
        if offset == wanted.count { return true }
      }
      index += 1
    }
    return false
  }
}

extension Double {
  fileprivate func clamped(to range: ClosedRange<Double>) -> Double {
    guard isFinite else { return range.lowerBound }
    return Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
  }
}
