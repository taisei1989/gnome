// Finding `gh`, `git` and the classifier's executable. A hook (and the worker it starts) runs with whatever PATH the
// agent had, which on a GUI-launched T3 Code is not the user's shell PATH; the search is therefore explicit:
// `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, then `$PATH` (the same list GnomeInstall's updater uses for `gh`).

internal import Foundation

struct ToolLocator: Equatable, Sendable {
  var directories: [String]

  /// The standard list for `home`, followed by the entries of `path` (the process's `$PATH`).
  static func standard(home: String, path: String?) -> ToolLocator {
    var directories = [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
    for entry in (path ?? "").split(separator: ":") where !entry.isEmpty && !directories.contains(String(entry)) {
      directories.append(String(entry))
    }
    return ToolLocator(directories: directories)
  }

  /// A path with a `/` is used as it is (when executable); a bare name is looked up in `directories`.
  func find(_ name: String) -> String? {
    if name.contains("/") { return SessionFiles.isExecutable(name) ? name : nil }
    for directory in directories {
      let candidate = directory + "/" + name
      if SessionFiles.isExecutable(candidate) { return candidate }
    }
    return nil
  }

  /// The PATH a child gets.
  var pathValue: String { directories.joined(separator: ":") }

  /// The environment of a child: this process's `base`, `PATH` replaced by the explicit list, `overrides` on top, and
  /// `removing` dropped first (a classifier must not see `T3CODE_THREAD_ID`).
  func environment(
    base: [String: String], overrides: [String: String] = [:], removing: [String] = []
  ) -> [String: String] {
    var env = base
    for key in removing { env.removeValue(forKey: key) }
    env["PATH"] = pathValue
    for (key, value) in overrides { env[key] = value }
    return env
  }
}
