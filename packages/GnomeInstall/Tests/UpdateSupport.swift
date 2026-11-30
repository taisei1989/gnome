import CryptoKit
import Foundation

@testable import GnomeInstall

// Everything the updater tests share (rule R6, N3): a temp home, a FAKE `gh` script on a private search path (a developer's
// real `gh` is never run), tiny fake `Gnome.app` bundles (a copied `/usr/bin/true` as the executable, a shell script as
// the embedded `gnome-mcp`, ad-hoc signed like the real ones), zips made with `ditto -c -k --keepParent`, and temp
// target folders. Never `~/Applications/Gnome.app`, never a real release.

enum GHMode {
  case normal
  case notLoggedIn
  case notFound
  case network
  /// Sleeps far longer than any test timeout.
  case hang
}

struct UpdateRig {
  let t = TempHome()
  let slug = UpdateConfiguration.defaultRepository

  var releases: String { t.root + "/releases" }
  var ghLog: String { t.root + "/gh.log" }
  var binDirectory: String { t.root + "/bin" }
  var applications: String { t.home + "/Applications" }
  var stagingRoot: String { t.home + "/Library/Caches/dev.gnome.app/Updates" }
  var logFile: String { t.home + "/Library/Logs/Gnome/update.log" }

  func configuration(tools: [String]? = nil, timeouts: UpdateConfiguration.Timeouts? = nil) -> UpdateConfiguration {
    var configuration = UpdateConfiguration.standard(
      home: t.home, environment: ["HOME": t.home, "PATH": "/usr/bin:/bin"])
    configuration.toolDirectories = tools ?? [binDirectory]
    if let timeouts { configuration.timeouts = timeouts }
    return configuration
  }

  func updater(tools: [String]? = nil, timeouts: UpdateConfiguration.Timeouts? = nil) -> AppUpdater {
    AppUpdater(configuration(tools: tools, timeouts: timeouts))
  }

  /// The argv lines the fake `gh` recorded, one per call.
  var ghCalls: [String] {
    guard let text = try? String(contentsOfFile: ghLog, encoding: .utf8) else { return [] }
    return text.split(separator: "\n").map(String.init)
  }

  var log: String { (try? String(contentsOfFile: logFile, encoding: .utf8)) ?? "" }

  // MARK: the fake gh

  func installGH(_ mode: GHMode = .normal) {
    let record = "printf '%s\\n' \"$*\" >> '\(ghLog)'"
    let body: String
    switch mode {
    case .normal:
      body = """
        case "$1" in
          api)
            case "$2" in
              repos/\(slug)/releases/latest) cat '\(releases)/latest.json' ;;
              repos/\(slug)/releases/tags/*)
                f='\(releases)'/"${2##*/}"/release.json
                if [ -f "$f" ]; then cat "$f"; else echo "gh: Not Found (HTTP 404)" >&2; exit 1; fi ;;
              *) echo "unexpected api: $2" >&2; exit 2 ;;
            esac ;;
          release)
            [ "$2" = download ] || { echo "unexpected release verb: $2" >&2; exit 2; }
            tag="$3"; dir=""
            while [ $# -gt 0 ]; do [ "$1" = --dir ] && dir="$2"; shift; done
            [ -n "$dir" ] || { echo "no --dir" >&2; exit 2; }
            cp '\(releases)'/"$tag"/Gnome-*.zip "$dir"/ || exit 1
            cp '\(releases)'/"$tag"/SHA256SUMS "$dir"/ || exit 1 ;;
          *) echo "unexpected: $*" >&2; exit 2 ;;
        esac
        """
    case .notLoggedIn:
      body = #"echo "To get started with GitHub CLI, please run:  gh auth login" >&2; exit 4"#
    case .notFound:
      body = #"echo "gh: Not Found (HTTP 404)" >&2; exit 1"#
    case .network:
      body = #"echo 'error connecting to api.github.com: dial tcp: lookup api.github.com: no such host' >&2; exit 1"#
    case .hang:
      body = "sleep 30"
    }
    t.script("gh", "#!/bin/sh\n\(record)\n\(body)\n")
  }

  // MARK: fake bundles and releases

  struct BundleOptions {
    var version = "1.0.1"
    var identifier = "dev.gnome.app"
    /// What the embedded helper prints for `--version`; nil = the bundle version.
    var helperVersion: String?
    var sign = true
    /// Change a file after signing: `codesign --verify` then fails.
    var tamper = false
    /// No `Contents/Helpers/gnome-mcp` at all.
    var omitHelper = false
  }

  /// A signed fake `Gnome.app` at `path`.
  @discardableResult
  func bundle(at path: String, _ options: BundleOptions = BundleOptions()) -> String {
    let fm = FileManager.default
    let contents = path + "/Contents"
    try? fm.removeItem(atPath: path)
    try? fm.createDirectory(atPath: contents + "/MacOS", withIntermediateDirectories: true)
    try? fm.createDirectory(atPath: contents + "/Helpers", withIntermediateDirectories: true)
    let plist: [String: Any] = [
      "CFBundleIdentifier": options.identifier, "CFBundleShortVersionString": options.version,
      "CFBundleExecutable": "Gnome", "CFBundlePackageType": "APPL", "CFBundleName": "Gnome",
    ]
    (plist as NSDictionary).write(toFile: contents + "/Info.plist", atomically: true)
    try? fm.copyItem(atPath: "/usr/bin/true", toPath: contents + "/MacOS/Gnome")
    if !options.omitHelper {
      let helper = contents + "/Helpers/gnome-mcp"
      let text = "#!/bin/sh\nif [ \"$1\" = --version ]; then echo \(options.helperVersion ?? options.version); fi\n"
      fm.createFile(atPath: helper, contents: Data(text.utf8), attributes: [.posixPermissions: 0o755])
    }
    if options.sign {
      _ = try? Spawner.run(
        "/usr/bin/codesign", ["--force", "--deep", "--sign", "-", path], environment: ["PATH": "/usr/bin:/bin"],
        timeout: 60)
    }
    if options.tamper, let handle = FileHandle(forWritingAtPath: contents + "/MacOS/Gnome") {
      _ = try? handle.seekToEnd()
      try? handle.write(contentsOf: Data("tampered".utf8))
      try? handle.close()
    }
    return path
  }

  struct ReleaseOptions {
    var bundle = BundleOptions()
    var notes = "- fixed things\n- added things"
    var published = "2026-12-01T09:30:00Z"
    var draft = false
    var prerelease = false
    /// nil = `v<bundle.version>`
    var tag: String?
    var assets: [String]?
    /// Written into SHA256SUMS instead of the real digest.
    var checksumOverride: String?
    var omitChecksumLine = false
    /// The directory name inside the zip (the real one is `Gnome.app`).
    var topLevel = "Gnome.app"
  }

  /// Builds `releases/v<x>/Gnome-<x>.zip`, `SHA256SUMS` and `release.json`, and makes it the `latest` release.
  @discardableResult
  func publish(_ options: ReleaseOptions = ReleaseOptions()) -> String {
    let version = options.bundle.version
    let tag = options.tag ?? "v\(version)"
    let directory = releases + "/" + tag
    let work = t.root + "/work-" + UUID().uuidString
    try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
    let source = work + "/" + options.topLevel
    bundle(at: source, options.bundle)
    let archive = directory + "/Gnome-\(version).zip"
    try? FileManager.default.removeItem(atPath: archive)
    _ = try? Spawner.run(
      "/usr/bin/ditto", ["-c", "-k", "--keepParent", source, archive], environment: ["PATH": "/usr/bin:/bin"],
      timeout: 60)
    let digest = SHA256.hash(data: FileManager.default.contents(atPath: archive) ?? Data()).map {
      String(format: "%02x", $0)
    }.joined()
    let line = "\(options.checksumOverride ?? digest)  Gnome-\(version).zip\n"
    let other = String(repeating: "a", count: 64) + "  unrelated.txt\n"
    try? Data((options.omitChecksumLine ? other : other + line).utf8).write(
      to: URL(fileURLWithPath: directory + "/SHA256SUMS"))
    let assets = options.assets ?? ["Gnome-\(version).zip", "SHA256SUMS"]
    let json: [String: Any] = [
      "tag_name": tag, "name": tag, "body": options.notes, "draft": options.draft,
      "prerelease": options.prerelease, "published_at": options.published,
      "assets": assets.map { ["name": $0, "size": 1234] },
    ]
    let data = (try? JSONSerialization.data(withJSONObject: json)) ?? Data()
    try? data.write(to: URL(fileURLWithPath: directory + "/release.json"))
    try? data.write(to: URL(fileURLWithPath: releases + "/latest.json"))
    try? FileManager.default.removeItem(atPath: work)
    return directory
  }

  /// A `latest.json` with exactly this body (for malformed answers).
  func publishRaw(latest: String) {
    try? FileManager.default.createDirectory(atPath: releases, withIntermediateDirectories: true)
    try? Data(latest.utf8).write(to: URL(fileURLWithPath: releases + "/latest.json"))
  }

  /// A staged bundle the way `fetch` leaves it, for the `apply` tests: `<stagingRoot>/<version>/Gnome.app`.
  @discardableResult
  func staged(version: String = "1.0.1", inStagingRoot: Bool = true) -> StagedUpdate {
    let directory = inStagingRoot ? stagingRoot + "/" + version : t.root + "/elsewhere-" + version
    let path = directory + "/Gnome.app"
    try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    bundle(at: path, BundleOptions(version: version))
    return StagedUpdate(version: version, bundlePath: path, directory: directory)
  }

  /// An installed bundle (the one an update replaces) in `~/Applications`.
  @discardableResult
  func installed(version: String = "1.0.0", at path: String? = nil) -> String {
    let target = path ?? applications + "/Gnome.app"
    try? FileManager.default.createDirectory(atPath: Files.parent(target), withIntermediateDirectories: true)
    bundle(at: target, BundleOptions(version: version))
    return target
  }

  func listing(_ path: String) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).sorted()
  }

  func version(of bundle: String) -> String? { AppBundle.version(of: bundle) }
}

/// Records what the injected system calls were asked, and fails the ones a test chooses.
final class HookProbe {
  var renames: [(String, String)] = []
  var opens: [String] = []
  var sleeps: [Double] = []
  var failRename: (Int) -> Bool = { _ in false }
  var failOpen: (Int) -> Bool = { _ in false }
  /// Calls to `isAlive` that still say "running".
  var aliveFor = 0
  var sameVolume = true
  private var clock = Date(timeIntervalSince1970: 1_800_000_000)
  private var renameCount = 0
  private var openCount = 0

  var hooks: ApplyHooks {
    ApplyHooks(
      rename: { [self] from, to throws(InstallError) in
        renameCount += 1
        renames.append((from, to))
        if failRename(renameCount) { throw .io("injected failure moving \(from) to \(to)") }
        try Self.systemRename(from, to)
      },
      open: { [self] path in
        openCount += 1
        opens.append(path)
        return !failOpen(openCount)
      },
      isAlive: { [self] _ in
        if aliveFor > 0 {
          aliveFor -= 1
          return true
        }
        return false
      },
      sleep: { [self] seconds in
        sleeps.append(seconds)
        clock = clock.addingTimeInterval(seconds)
      },
      now: { [self] in clock }, sameVolume: { [self] _, _ in sameVolume })
  }

  private static func systemRename(_ from: String, _ to: String) throws(InstallError) {
    try ApplyHooks.system.rename(from, to)
  }
}
