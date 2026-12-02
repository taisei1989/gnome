// How the session tracker shows up in Settings > 定期実行 (docs/AUTOMATIONS.md): a manifest next to the board's other
// schedulers, and one run record line per board change. Gnome only reads both.
//
//   <board dir>/automations/t3-sessions.json   {"v":1,"id":"t3-sessions","name":"T3 セッション連携","runs":"../sessions/runs-v1.jsonl",...}
//   <board dir>/sessions/runs-v1.jsonl         {"v":1,"at":"...+09:00","status":"ok","trigger":"hook","summary":"...","tasks":[...]}

internal import Foundation
internal import JSCompat

/// One task a run touched.
struct RunTouch: Equatable, Sendable {
  var id: String
  var title: String
  var action: ChangeAction
  var source: String
}

struct RunRecord: Equatable, Sendable {
  var at: Date
  /// `hook` (a session's worker), `sweep`, or `manual` (`session-hook link`).
  var trigger: String
  var summary: String
  var tasks: [RunTouch]
}

enum AutomationReport {
  /// The manifest, as text: stable, so "only when missing or different" is a byte comparison.
  static func manifestText() -> String {
    var object = JSObject()
    object["v"] = .number(1)
    object["id"] = .string(JSString(SessionTexts.manifestID))
    object["name"] = .string(JSString(SessionTexts.manifestName))
    object["description"] = .string(JSString(SessionTexts.manifestDescription))
    object["schedule"] = .string(JSString(SessionTexts.manifestSchedule))
    object["runs"] = .string("../sessions/runs-v1.jsonl")
    object["log"] = .string("../sessions/hook.log")
    return JSON.stringify(.object(object), indent: 2).string + "\n"
  }

  /// Writes the manifest when it is missing or differs. Returns true when it wrote.
  @discardableResult
  static func ensureManifest(layout: SessionLayout) throws -> Bool {
    let wanted = Array(manifestText().utf8)
    if SessionFiles.read(layout.manifestPath, limit: 1 << 20) == wanted { return false }
    try SessionFiles.ensureDirectory(layout.automationsDirectory)
    try SessionFiles.writeAtomically(layout.manifestPath, bytes: wanted, mode: 0o644)
    return true
  }

  /// One compact JSON line.
  static func runLine(_ record: RunRecord, zone: TimeZone = .current) -> String {
    var object = JSObject()
    object["v"] = .number(1)
    object["at"] = .string(JSString(SessionClock.localStamp(record.at, zone: zone)))
    object["status"] = .string("ok")
    object["trigger"] = .string(JSString(record.trigger))
    object["summary"] = .string(JSString(record.summary))
    var tasks: [JSONValue] = []
    for task in record.tasks {
      var entry = JSObject()
      entry["id"] = .string(JSString(task.id))
      entry["title"] = .string(JSString(task.title))
      entry["action"] = .string(JSString(task.action.rawValue))
      entry["source"] = .string(JSString(task.source))
      tasks.append(.object(entry))
    }
    object["tasks"] = .array(tasks)
    return JSON.stringify(.object(object)).string
  }

  static func append(_ record: RunRecord, layout: SessionLayout) throws {
    try SessionFiles.ensureDirectory(layout.sessionsDirectory, mode: 0o700)
    let line = Array((runLine(record) + "\n").utf8)
    // The append and the cut-back are one critical section (a cut-back is a read, a rewrite and a rename: an append
    // between the read and the rename would be lost). A lock that cannot be had still lets the line through.
    let written = FileLock.with(path: layout.runsLockPath, timeout: 2) {
      let appended = SessionFiles.append(layout.runsPath, bytes: line, mode: 0o644)
      if appended { trim(layout: layout) }
      return appended
    }
    guard written ?? SessionFiles.append(layout.runsPath, bytes: line, mode: 0o644) else {
      throw SessionError("cannot append to \(layout.runsPath)")
    }
  }

  /// Past `runsRotateBytes` the file is rewritten (atomically) with its last `runsKeepLines` lines.
  static func trim(
    layout: SessionLayout, rotateBytes: Int = SessionLimits.runsRotateBytes,
    keepLines: Int = SessionLimits.runsKeepLines
  ) {
    guard let size = SessionFiles.size(layout.runsPath), size > rotateBytes,
      let bytes = SessionFiles.read(layout.runsPath, limit: size + (1 << 20))
    else { return }
    var lines = bytes.split(separator: 0x0A, omittingEmptySubsequences: true)
    guard lines.count > keepLines else { return }
    lines.removeFirst(lines.count - keepLines)
    var kept: [UInt8] = []
    kept.reserveCapacity(lines.reduce(0) { $0 + $1.count + 1 })
    for line in lines {
      kept.append(contentsOf: line)
      kept.append(0x0A)
    }
    try? SessionFiles.writeAtomically(layout.runsPath, bytes: kept, mode: 0o644)
  }
}
