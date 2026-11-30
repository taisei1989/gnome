// `~/Library/Logs/Gnome/update.log`: one line per update step (check, download, verify, apply), written by the app's
// updater and by the detached `gnome-mcp app-update apply`, which outlives the app and has no other voice.
//
//   2026-11-30T12:00:00.123Z [apply] moved /Users/me/Applications/Gnome.app aside to Gnome.app.old-20261130T120000Z
//
// A write failure is swallowed: logging must never be the reason an update fails.

internal import Darwin
internal import Foundation

struct UpdateLog: Sendable {
  let path: String
  /// Past this size the log is moved to `update.log.1` (replacing the previous one) before the next line.
  static let rotateAt = 512 * 1024

  func write(_ scope: String, _ message: String) {
    let line = "\(Self.stamp()) [\(scope)] \(message)\n"
    try? FileManager.default.createDirectory(atPath: Files.parent(path), withIntermediateDirectories: true)
    if let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size]) as? Int, size > Self.rotateAt {
      _ = Darwin.rename(path, path + ".1")
    }
    let descriptor = Darwin.open(path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
    guard descriptor >= 0 else { return }
    defer { Darwin.close(descriptor) }
    let bytes = Array(line.utf8)
    _ = bytes.withUnsafeBufferPointer { Darwin.write(descriptor, $0.baseAddress, $0.count) }
  }

  /// ISO-8601 UTC with milliseconds.
  static func stamp(_ date: Date = Date()) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: date)
  }

  /// `20261130T120000Z`: the suffix of a moved-aside bundle (sorts by time, no colons).
  static func compactStamp(_ date: Date = Date()) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.string(from: date).replacingOccurrences(of: "-", with: "").replacingOccurrences(of: ":", with: "")
  }
}
