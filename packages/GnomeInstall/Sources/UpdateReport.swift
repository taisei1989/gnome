// What `gnome-mcp app-update check` prints: the human lines and the `--json` document (built with JSCompat like
// `DoctorReport.json`, so the key order is the insertion order below and the escaping is JSON.stringify's).
//
//   {"current":"1.0.0","available":true,"latest":"1.0.1","tag":"v1.0.1","published":"2026-12-01T09:30:00Z",
//    "notes":"...","assets":["Gnome-1.0.1.zip","SHA256SUMS"]}
//   {"current":"1.0.0","available":false}
//   {"error":{"code":"gh_not_logged_in","message":"gh_not_logged_in: ..."}}

internal import Foundation
internal import JSCompat

extension UpdateCheck {
  /// The `--json` document of a check made while running `current`.
  public func json(current: MCPVersion) -> String {
    var root = JSObject()
    root["current"] = .text(current.description)
    switch self {
    case .upToDate:
      root["available"] = .bool(false)
    case .available(let offer):
      root["available"] = .bool(true)
      root["latest"] = .text(offer.version)
      root["tag"] = .text(offer.tag)
      if let published = offer.published { root["published"] = .text(Self.iso(published)) }
      root["notes"] = .text(offer.notes)
      root["assets"] = .array(offer.assets.map { .text($0) })
    }
    return JSONText.compact(.object(root))
  }

  /// `up to date (1.0.0)`, or the new version, when it was published, and the release notes.
  public func lines(current: MCPVersion) -> [String] {
    switch self {
    case .upToDate: return ["up to date: running \(current)"]
    case .available(let offer):
      var lines = ["update available: \(offer.version) (running \(current))"]
      if let published = offer.published { lines.append("published: \(Self.iso(published))") }
      let notes = offer.notes.trimmingCharacters(in: .whitespacesAndNewlines)
      if !notes.isEmpty { lines += ["", notes] }
      return lines
    }
  }

  private static func iso(_ date: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.string(from: date)
  }
}

extension UpdateError {
  /// `{"error":{"code":...,"message":...}}`
  public var json: String {
    var error = JSObject()
    error["code"] = .text(code.rawValue)
    error["message"] = .text(message)
    var root = JSObject()
    root["error"] = .object(error)
    return JSONText.compact(.object(root))
  }
}
