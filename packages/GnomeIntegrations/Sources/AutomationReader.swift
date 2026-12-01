// Read-only access to the owner's schedulers (docs/AUTOMATIONS.md): the manifests in `<board dir>/automations/`, each
// scheduler's run records (JSONL), its launchd state, its heartbeat, its log tail and the text of its prompt files.
// Gnome only reads: nothing here writes a file (rule I3), and the data is not part of the frozen `taskboard` contract
// (R4). Every failure is a value (a broken manifest, an unreadable line, an unknown launchd state), never a crash.
//
// JSON is decoded with `JSONDecoder` here, not `JSCompat`: R3 covers wire text of the board (`JSString`), and these
// files are Gnome's own. Timestamps stay strings (`at` is ISO 8601 with an offset); the model parses them with
// `Date.parse` semantics (`JSDate`) because it owns the zone.
//
// MARK: Usage
//
//   let reader = AutomationReader(directory: location.directory + "/automations", home: processes.homeDirectory,
//                                 launchctl: { await processes.run("/bin/launchctl", $0, timeout: .seconds(5)) })
//   let snapshot = await reader.snapshot()                  // manifests, broken ones, runs, launchd, heartbeat
//   let text = await reader.text(of: path)                  // lazily, capped at `textCap` bytes
//   let tail = await reader.logTail(of: scheduler.manifest.log)

internal import Darwin
public import Foundation

// MARK: - Manifest

nonisolated public struct AutomationPrompt: Equatable, Sendable {
  /// `system` is appended to the system prompt, `user` is the prompt, `settings` are permissions and tool settings.
  public enum Role: String, Equatable, Sendable, CaseIterable {
    case system, user, settings
  }

  public let label: String
  public let role: Role
  /// Absolute: `~/` expanded, a relative path resolved against the manifest's directory.
  public let path: String

  public init(label: String, role: Role, path: String) {
    self.label = label
    self.role = role
    self.path = path
  }
}

nonisolated public struct AutomationManifest: Equatable, Sendable {
  /// The manifest file this was read from.
  public let file: String
  public let id: String
  public let name: String
  public let description: String?
  public let launchdLabel: String?
  public let schedule: String?
  public let prompts: [AutomationPrompt]
  public let runs: String?
  public let log: String?
  public let heartbeat: String?

  public init(
    file: String, id: String, name: String, description: String? = nil, launchdLabel: String? = nil,
    schedule: String? = nil, prompts: [AutomationPrompt] = [], runs: String? = nil, log: String? = nil,
    heartbeat: String? = nil
  ) {
    self.file = file
    self.id = id
    self.name = name
    self.description = description
    self.launchdLabel = launchdLabel
    self.schedule = schedule
    self.prompts = prompts
    self.runs = runs
    self.log = log
    self.heartbeat = heartbeat
  }
}

/// A manifest file that could not be used, and why. The model words the reason in the owner's language.
nonisolated public struct AutomationBroken: Equatable, Sendable {
  public enum Reason: Error, Equatable, Sendable {
    case unreadable
    case notJSON
    /// `v` is missing or not 1.
    case unsupportedVersion
    /// A required field (`id`, `name`) is missing, empty or not a string.
    case missingField(String)
    /// Another manifest already claimed this `id`.
    case duplicateID(String)
  }

  public let file: String
  public let reason: Reason

  public init(file: String, reason: Reason) {
    self.file = file
    self.reason = reason
  }
}

// MARK: - Runs

nonisolated public struct AutomationTouch: Equatable, Sendable {
  /// `added`, `updated`, `completed`; any other word is kept as written.
  public let id: String
  public let title: String?
  public let action: String?
  public let source: String?

  public init(id: String, title: String?, action: String?, source: String?) {
    self.id = id
    self.title = title
    self.action = action
    self.source = source
  }
}

nonisolated public struct AutomationRunRecord: Equatable, Sendable {
  public enum Status: String, Equatable, Sendable { case ok, failed }

  /// ISO 8601 with an offset, as written.
  public let at: String
  public let status: Status
  public let trigger: String?
  public let summary: String
  public let tasks: [AutomationTouch]
  public let skipped: [String]
  public let error: String?
  public let costUsd: Double?

  public init(
    at: String, status: Status, trigger: String? = nil, summary: String, tasks: [AutomationTouch] = [],
    skipped: [String] = [], error: String? = nil, costUsd: Double? = nil
  ) {
    self.at = at
    self.status = status
    self.trigger = trigger
    self.summary = summary
    self.tasks = tasks
    self.skipped = skipped
    self.error = error
    self.costUsd = costUsd
  }
}

// MARK: - launchd

nonisolated public struct AutomationLaunchd: Equatable, Sendable {
  public enum State: Equatable, Sendable {
    case loaded
    case running(pid: Int?)
    case notLoaded
    /// launchctl could not be asked, or said something this parser does not know.
    case unknown
  }

  public let state: State
  /// `last exit code`, when launchd reports a number.
  public let lastExitCode: Int?

  public init(state: State, lastExitCode: Int? = nil) {
    self.state = state
    self.lastExitCode = lastExitCode
  }

  /// `launchctl print gui/<uid>/<label>`: `state = running` or `state = not running`, `pid = N`, `last exit code = N`.
  /// A non-zero exit or "Could not find service" is not loaded; a launch failure, a timeout or output without a state
  /// line is unknown. Only the service's own top-level lines count (a nested block has `state =` lines of its own).
  public static func parse(_ outcome: ProcessRunner.Outcome) -> AutomationLaunchd {
    if outcome.launchFailure != nil || outcome.timedOut { return AutomationLaunchd(state: .unknown) }
    if outcome.code != 0 || outcome.stderr.contains("Could not find service")
      || outcome.stdout.contains("Could not find service")
    {
      return AutomationLaunchd(state: .notLoaded)
    }
    var state: String?
    var pid: Int?
    var exit: Int?
    var depth = 0
    for raw in outcome.stdout.split(separator: "\n", omittingEmptySubsequences: true) {
      let line = raw.trimmingCharacters(in: .whitespaces)
      if line.hasSuffix("{") {
        depth += 1
        continue
      }
      if line.hasPrefix("}") {
        depth -= 1
        continue
      }
      // depth 1 is the service block itself (depth 0 is the header line outside any braces, which also ends in "{").
      guard depth <= 1 else { continue }
      if state == nil, line.hasPrefix("state = ") { state = String(line.dropFirst("state = ".count)) }
      if pid == nil, line.hasPrefix("pid = "), let value = Int(line.dropFirst("pid = ".count)) { pid = value }
      if exit == nil, line.hasPrefix("last exit code = "), let value = Int(line.dropFirst("last exit code = ".count)) {
        exit = value
      }
    }
    switch state {
    case "running": return AutomationLaunchd(state: .running(pid: pid), lastExitCode: exit)
    case "not running": return AutomationLaunchd(state: .loaded, lastExitCode: exit)
    default: return AutomationLaunchd(state: .unknown, lastExitCode: exit)
    }
  }
}

// MARK: - Files

nonisolated public struct AutomationFileInfo: Equatable, Sendable {
  public let size: Int
  public let modified: Date

  public init(size: Int, modified: Date) {
    self.size = size
    self.modified = modified
  }
}

nonisolated public struct AutomationText: Equatable, Sendable {
  public enum Outcome: Equatable, Sendable {
    case text
    case missing
    case failed
  }

  public let outcome: Outcome
  public let text: String
  /// The file is longer than what `text` holds.
  public let truncated: Bool
  /// The file's size in bytes.
  public let size: Int

  public init(outcome: Outcome, text: String = "", truncated: Bool = false, size: Int = 0) {
    self.outcome = outcome
    self.text = text
    self.truncated = truncated
    self.size = size
  }
}

nonisolated public struct AutomationScheduler: Equatable, Sendable {
  public let manifest: AutomationManifest
  /// nil: the manifest names no launchd label.
  public let launchd: AutomationLaunchd?
  /// The heartbeat file's modification time; nil without a heartbeat or when it does not exist.
  public let heartbeat: Date?
  /// File order (oldest first), the last `AutomationReader.runLines` lines at most.
  public let runs: [AutomationRunRecord]
  /// Lines among those that are not valid version-1 records.
  public let unreadableRuns: Int
  /// Size and modified time of each prompt file, parallel to `manifest.prompts`; nil: the file is missing.
  public let promptFiles: [AutomationFileInfo?]

  public init(
    manifest: AutomationManifest, launchd: AutomationLaunchd?, heartbeat: Date?, runs: [AutomationRunRecord],
    unreadableRuns: Int, promptFiles: [AutomationFileInfo?]
  ) {
    self.manifest = manifest
    self.launchd = launchd
    self.heartbeat = heartbeat
    self.runs = runs
    self.unreadableRuns = unreadableRuns
    self.promptFiles = promptFiles
  }
}

nonisolated public struct AutomationSnapshot: Equatable, Sendable {
  /// `<board dir>/automations`.
  public let directory: String
  /// Sorted by name (then id).
  public let schedulers: [AutomationScheduler]
  public let broken: [AutomationBroken]

  public init(directory: String, schedulers: [AutomationScheduler], broken: [AutomationBroken]) {
    self.directory = directory
    self.schedulers = schedulers
    self.broken = broken
  }
}

// MARK: - Reader

nonisolated public struct AutomationReader: Sendable {
  /// What a launchctl call returns; `ProcessRunner.run` in the app, a canned outcome in tests.
  public typealias Launchctl = @Sendable ([String]) async -> ProcessRunner.Outcome

  /// How many trailing lines of a run file are read.
  public static let runLines = 500
  /// How many trailing lines of a log are shown.
  public static let logLines = 300
  /// The most a prompt file shows (256 KB).
  public static let textCap = 256 * 1024
  /// A file's tail is read from at most this many bytes before its end (more than enough for 500 records).
  private static let tailBytes = 4 * 1024 * 1024

  public let directory: String
  public let home: String
  public let uid: UInt32
  private let launchctl: Launchctl

  public init(directory: String, home: String, uid: UInt32 = getuid(), launchctl: @escaping Launchctl) {
    self.directory = directory
    self.home = home
    self.uid = uid
    self.launchctl = launchctl
  }

  // MARK: Snapshot

  public func snapshot() async -> AutomationSnapshot {
    let loaded = loadManifests()
    var schedulers: [AutomationScheduler] = []
    for manifest in loaded.manifests {
      let runs = manifest.runs.map(readRuns) ?? (records: [], unreadable: 0)
      var launchd: AutomationLaunchd?
      if let label = manifest.launchdLabel {
        launchd = AutomationLaunchd.parse(await launchctl(["print", "gui/\(uid)/\(label)"]))
      }
      schedulers.append(
        AutomationScheduler(
          manifest: manifest, launchd: launchd, heartbeat: manifest.heartbeat.flatMap(fileInfo)?.modified,
          runs: runs.records, unreadableRuns: runs.unreadable,
          promptFiles: manifest.prompts.map { fileInfo($0.path) }))
    }
    return AutomationSnapshot(directory: directory, schedulers: schedulers, broken: loaded.broken)
  }

  // MARK: Manifests

  /// `*.json` in the directory, sorted by name then id. A missing directory is an empty list.
  func loadManifests() -> (manifests: [AutomationManifest], broken: [AutomationBroken]) {
    let names = ((try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? [])
      .filter { $0.hasSuffix(".json") }.sorted()
    var manifests: [AutomationManifest] = []
    var broken: [AutomationBroken] = []
    var seen: Set<String> = []
    for name in names {
      let file = directory + "/" + name
      switch parseManifest(file: file) {
      case .failure(let reason): broken.append(AutomationBroken(file: file, reason: reason))
      case .success(let manifest):
        if seen.insert(manifest.id).inserted {
          manifests.append(manifest)
        } else {
          broken.append(AutomationBroken(file: file, reason: .duplicateID(manifest.id)))
        }
      }
    }
    manifests.sort { ($0.name, $0.id) < ($1.name, $1.id) }
    return (manifests, broken)
  }

  private struct RawManifest: Decodable {
    struct RawPrompt: Decodable {
      let label: String?
      let role: String?
      let path: String?
    }
    let v: Int?
    let id: String?
    let name: String?
    let description: String?
    let launchdLabel: String?
    let schedule: String?
    let prompts: [RawPrompt]?
    let runs: String?
    let log: String?
    let heartbeat: String?
  }

  func parseManifest(file: String) -> Result<AutomationManifest, AutomationBroken.Reason> {
    guard let data = FileManager.default.contents(atPath: file) else { return .failure(.unreadable) }
    guard (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else { return .failure(.notJSON) }
    guard let raw = try? JSONDecoder().decode(RawManifest.self, from: data) else { return .failure(.notJSON) }
    guard raw.v == 1 else { return .failure(.unsupportedVersion) }
    guard let id = raw.id, !id.isEmpty else { return .failure(.missingField("id")) }
    guard let name = raw.name, !name.isEmpty else { return .failure(.missingField("name")) }
    let base = (file as NSString).deletingLastPathComponent
    func resolved(_ path: String?) -> String? {
      guard let path, !path.isEmpty else { return nil }
      return resolve(path, base: base)
    }
    let prompts = (raw.prompts ?? []).compactMap { entry -> AutomationPrompt? in
      guard let path = resolved(entry.path) else { return nil }
      let role = entry.role.flatMap(AutomationPrompt.Role.init(rawValue:)) ?? .user
      return AutomationPrompt(label: entry.label ?? (path as NSString).lastPathComponent, role: role, path: path)
    }
    return .success(
      AutomationManifest(
        file: file, id: id, name: name, description: raw.description,
        launchdLabel: raw.launchdLabel.flatMap {
          $0.isEmpty ? nil : $0
        }, schedule: raw.schedule, prompts: prompts, runs: resolved(raw.runs), log: resolved(raw.log),
        heartbeat: resolved(raw.heartbeat)))
  }

  /// `~` and `~/x` are the home directory; an absolute path stays; anything else is relative to `base`.
  func resolve(_ path: String, base: String) -> String {
    if path == "~" { return home }
    if path.hasPrefix("~/") { return home + "/" + path.dropFirst(2) }
    if path.hasPrefix("/") { return path }
    return base + "/" + path
  }

  // MARK: Runs

  private struct RawRun: Decodable {
    struct RawTask: Decodable {
      let id: String?
      let title: String?
      let action: String?
      let source: String?
    }
    let v: Int?
    let at: String?
    let status: String?
    let trigger: String?
    let summary: String?
    let tasks: [RawTask]?
    let skipped: [String]?
    let error: String?
    let costUsd: Double?
  }

  /// The last `runLines` lines, in file order. A line that is not a version-1 record is counted, not shown.
  func readRuns(at path: String) -> (records: [AutomationRunRecord], unreadable: Int) {
    var records: [AutomationRunRecord] = []
    var unreadable = 0
    let decoder = JSONDecoder()
    for line in Self.tailLines(of: path, count: Self.runLines) {
      guard let raw = try? decoder.decode(RawRun.self, from: Data(line.utf8)), raw.v == 1,
        let at = raw.at, !at.isEmpty, let status = raw.status.flatMap(AutomationRunRecord.Status.init(rawValue:)),
        let summary = raw.summary
      else {
        unreadable += 1
        continue
      }
      let tasks = (raw.tasks ?? []).compactMap { task -> AutomationTouch? in
        guard let id = task.id, !id.isEmpty else { return nil }
        return AutomationTouch(id: id, title: task.title, action: task.action, source: task.source)
      }
      records.append(
        AutomationRunRecord(
          at: at, status: status, trigger: raw.trigger, summary: summary, tasks: tasks, skipped: raw.skipped ?? [],
          error: raw.error, costUsd: raw.costUsd))
    }
    return (records, unreadable)
  }

  // MARK: Files

  /// The last `count` non-empty lines of a file, oldest first. Reads at most `tailBytes` from the end.
  static func tailLines(of path: String, count: Int) -> [String] {
    guard let handle = FileHandle(forReadingAtPath: path) else { return [] }
    defer { try? handle.close() }
    guard let end = try? handle.seekToEnd() else { return [] }
    let start = end > UInt64(tailBytes) ? end - UInt64(tailBytes) : 0
    guard (try? handle.seek(toOffset: start)) != nil, let data = try? handle.readToEnd() else { return [] }
    var lines = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true)
      .map(String.init)
    // Reading began inside a line: its first fragment is not a whole line.
    if start > 0, !lines.isEmpty { lines.removeFirst() }
    return Array(lines.suffix(count))
  }

  /// The last `logLines` lines of the log, joined by newlines; empty when the file is missing.
  public func logTail(of path: String?) async -> String {
    guard let path else { return "" }
    return Self.tailLines(of: path, count: Self.logLines).joined(separator: "\n")
  }

  /// Size and modification time; nil when the file does not exist.
  public func fileInfo(_ path: String) -> AutomationFileInfo? {
    var info = stat()
    guard stat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
    let seconds = TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9
    return AutomationFileInfo(size: Int(info.st_size), modified: Date(timeIntervalSince1970: seconds))
  }

  /// The file's text, at most `textCap` bytes of it (a cut inside a UTF-8 sequence is repaired by the decoder).
  public func text(of path: String) async -> AutomationText {
    guard let info = fileInfo(path) else { return AutomationText(outcome: .missing) }
    guard let handle = FileHandle(forReadingAtPath: path) else { return AutomationText(outcome: .failed) }
    defer { try? handle.close() }
    guard let data = try? handle.read(upToCount: Self.textCap) else { return AutomationText(outcome: .failed) }
    return AutomationText(
      outcome: .text, text: String(decoding: data, as: UTF8.self), truncated: info.size > Self.textCap,
      size: info.size)
  }
}
