// T3Profiles — the agent profiles T3 Code itself runs (ADR 0005, rule N15).
//
// T3 Code starts Claude Code, Codex and Antigravity from provider instances of its own settings
// (`<home>/.t3/userdata/settings.json`, `providerInstances`), each with an optional `config.homePath`: a Codex instance
// may run with `CODEX_HOME=~/.codex-t3/personal-standalone`, a second Claude Code instance with
// `CLAUDE_CONFIG_DIR=~/.claude_personal`. Hooks written into `~/.codex/hooks.json` never reach such a Codex, so
// `gnome-mcp hooks` reads the settings to find where the hooks have to go:
//
//   {"providerInstances": {"<id>": {"driver": "codex"|"claudeAgent"|"antigravity", "enabled": true|false,
//                                   "config": {"homePath": "~/.codex-t3/personal-standalone"}}, ...}}
//
// Only ENABLED instances count (`enabled` missing = enabled). An instance without a `homePath` runs the shared default
// profile (`~/.claude`, `~/.codex`), which discovery finds on its own. Antigravity's profiles are not in the settings:
// T3 keeps one private profile directory per account under `<home>/.t3/userdata/providers/antigravity/<hash>/`.
// A missing, unreadable or malformed settings file is simply no instances (the caller falls back to plain discovery).
//
// Read-only: nothing here writes, and the paths are derived from the `home` it is given (tests use a temp home).

internal import Foundation
internal import JSCompat

struct T3Profiles: Equatable {
  /// `CLAUDE_CONFIG_DIR` of each enabled Claude Code instance that has a `homePath`.
  var claudeConfigDirs: [String] = []
  /// `CODEX_HOME` of each enabled Codex instance that has a `homePath`.
  var codexHomes: [String] = []
  /// Whether an enabled Antigravity instance exists, and the profile directories T3 holds for it.
  var antigravityProfiles: [String] = []

  var isEmpty: Bool { claudeConfigDirs.isEmpty && codexHomes.isEmpty && antigravityProfiles.isEmpty }

  static func settingsPath(home: String) -> String {
    Files.join(Files.join(Files.join(home, ".t3"), "userdata"), "settings.json")
  }

  static func antigravityProfilesDirectory(home: String) -> String {
    Files.join(Files.join(Files.join(Files.join(home, ".t3"), "userdata"), "providers"), "antigravity")
  }

  /// What T3's settings say, with `~` expanded against `home`. Directories that do not exist are not dropped here (the
  /// caller decides what a profile that never ran means).
  static func read(home: String) -> T3Profiles {
    var found = T3Profiles()
    guard let data = Files.read(settingsPath(home: home)), let root = JSONText.parse(data),
      let instances = root.member("providerInstances")
    else { return found }
    var antigravity = false
    for (id, instance) in entries(of: instances) {
      guard instance.objectValue != nil, instance.member("enabled") != .bool(false) else { continue }
      let driver = instance.member("driver")?.text ?? id.map { String($0.prefix { $0 != "_" }) } ?? ""
      let homePath = (instance.member("config")?.member("homePath") ?? instance.member("homePath"))?.text
      switch driver {
      case "claudeAgent", "claudeCode", "claude":
        if let dir = expanded(homePath, home: home) { found.claudeConfigDirs.append(dir) }
      case "codex":
        if let dir = expanded(homePath, home: home) { found.codexHomes.append(dir) }
      case "antigravity":
        antigravity = true
      default:
        break
      }
    }
    if antigravity {
      let directory = antigravityProfilesDirectory(home: home)
      let names = ((try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []).sorted()
      found.antigravityProfiles = names.map { Files.join(directory, $0) }.filter { Files.isDirectory($0) }
    }
    return found
  }

  /// `providerInstances` as `(id, instance)` pairs: an object keyed by instance id, or an array of instances (the id,
  /// when there is one, under `id` / `instanceId`).
  private static func entries(of instances: JSONValue) -> [(id: String?, value: JSONValue)] {
    if let object = instances.objectValue { return object.entries.map { ($0.key.string, $0.value) } }
    return (instances.arrayValue ?? []).map { ($0.member("id")?.text ?? $0.member("instanceId")?.text, $0) }
  }

  /// An absolute path: `~` and `~/x` against `home`, trailing slashes dropped. nil for nothing, a blank string or a
  /// path that is not absolute after the expansion.
  static func expanded(_ path: String?, home: String) -> String? {
    guard var path = path?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty else { return nil }
    if path == "~" {
      path = home
    } else if path.hasPrefix("~/") {
      path = Files.join(home, String(path.dropFirst(2)))
    }
    guard path.hasPrefix("/") else { return nil }
    return normalized(path)
  }

  /// `//`, `.` and `..` resolved and no trailing slash, by the text alone (symlinks are for the de-duplication to
  /// resolve; Foundation's `standardizingPath` would also drop a `/private` prefix, which is no business of ours).
  static func normalized(_ path: String) -> String {
    var parts: [Substring] = []
    for part in path.split(separator: "/", omittingEmptySubsequences: true) {
      if part == "." { continue }
      if part == ".." {
        if !parts.isEmpty { parts.removeLast() }
        continue
      }
      parts.append(part)
    }
    return "/" + parts.joined(separator: "/")
  }
}
