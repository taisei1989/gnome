// `<board dir>/sessions/hook.log`: one line per decision or failure, written by the front and the worker (the detached
// worker has no other voice). A write failure is swallowed: logging must never be why a hook fails. Rotated at 1 MiB
// (`hook.log` -> `hook.log.1`).
//
//   2026-12-02T15:48:10+09:00 [t3:0f3c...] linked TB-12 (classifier)

internal import Darwin
internal import Foundation

struct HookLog: Sendable {
  let layout: SessionLayout
  var now: @Sendable () -> Date = { Date() }

  func write(_ message: String, key: String? = nil) {
    let single = message.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
    let tag = key.map { " [\($0)]" } ?? ""
    let line = "\(SessionClock.localStamp(now()))\(tag) \(single)\n"
    do {
      try SessionFiles.ensureDirectory(layout.sessionsDirectory, mode: 0o700)
    } catch {
      return
    }
    if let size = SessionFiles.size(layout.logPath), size > SessionLimits.logRotateBytes {
      _ = Darwin.rename(layout.logPath, layout.logPath + ".1")
    }
    SessionFiles.append(layout.logPath, bytes: Array(line.utf8))
  }
}

enum SessionClock {
  /// `2026-12-01T10:31:40+09:00`: ISO 8601 with the local offset (what `docs/AUTOMATIONS.md` run records and log lines use).
  static func localStamp(_ date: Date, zone: TimeZone = .current) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.timeZone = zone
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.string(from: date)
  }
}
