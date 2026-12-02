// `<board dir>/sessions/config.json`: {"enabled": true, "classifier": ["claude", "-p", ...]}. Absent means defaults; a
// part that is not valid is ignored (and reported), the rest still applies. The classifier receives the whole prompt on
// STDIN and must print one JSON object on stdout (`codex exec`, `agy -p` or any script can replace the default).

internal import Foundation
internal import JSCompat

struct SessionConfig: Equatable, Sendable {
  /// `claude -p` on a small model with everything that could recurse or cost context switched off, checked against
  /// `claude --help` (2.1.334): hooks (`disableAllHooks`), MCP servers (`--strict-mcp-config` with no `--mcp-config`), tools
  /// (`--tools ""`), skills and commands, and the session file. The prompt arrives on stdin.
  static let defaultClassifier: [String] = [
    "claude", "-p", "--model", "haiku", "--no-session-persistence", "--settings", "{\"disableAllHooks\":true}",
    "--strict-mcp-config", "--tools", "", "--disable-slash-commands",
  ]

  var enabled = true
  var classifier: [String] = SessionConfig.defaultClassifier

  /// The config and what was wrong with it (empty when nothing).
  static func load(path: String) -> (config: SessionConfig, problems: [String]) {
    guard let bytes = SessionFiles.read(path, limit: 1 << 20) else { return (SessionConfig(), []) }
    return parse(bytes)
  }

  static func parse(_ bytes: [UInt8]) -> (config: SessionConfig, problems: [String]) {
    var config = SessionConfig()
    var problems: [String] = []
    guard let root = try? JSON.parse(JSString(utf8Decoding: bytes)), case .object = root else {
      return (config, ["config.json is not a JSON object; using the defaults"])
    }
    if let value = root["enabled"] {
      if let flag = value.boolValue {
        config.enabled = flag
      } else {
        problems.append("`enabled` must be true or false")
      }
    }
    if let value = root["classifier"] {
      if let items = value.arrayValue, !items.isEmpty,
        items.allSatisfy({ $0.stringValue != nil }), let first = items.first?.stringValue, !first.isEmpty
      {
        config.classifier = items.compactMap { $0.stringValue?.string }
      } else {
        problems.append("`classifier` must be a non-empty array of strings; using the default")
      }
    }
    return (config, problems)
  }
}
