import CryptoKit
import Foundation
import GnomeInstall

@testable import GnomeModel

// The world of the update model tests (rule R6, N3, I9): a temp home, a FAKE `gh` on a private tool path, a fake signed
// `Gnome.app` release zipped with `ditto`, and a temp "Applications" folder. The real `gh`, GitHub and
// `~/Applications/Gnome.app` are never touched; the helper the install flow launches is a script that records its argv.

// SAFETY: configured once on the main actor before the model runs; read-only after.
final class UpdateWorld: @unchecked Sendable {
  let root = NSTemporaryDirectory() + "gnome-update-model-" + UUID().uuidString
  var home: String { root + "/home" }
  var tools: String { root + "/bin" }
  var releases: String { root + "/releases" }
  var ghLog: String { root + "/gh.log" }
  var applications: String { home + "/Applications" }
  var helperRecord: String { root + "/helper-run.txt" }
  /// The running version and the next patch release: the tests never spell a version, so `make release` cannot break them.
  static let current = MCPVersion.current.description
  static let newer: String = {
    let v = MCPVersion.current.semver
    return "\(v.0).\(v.1).\(v.2 + 1)"
  }()
  /// 2026-12-01T09:30:00Z
  static let published = Date(timeIntervalSince1970: 1_796_117_400)

  init() {
    try? FileManager.default.createDirectory(atPath: tools, withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(atPath: applications, withIntermediateDirectories: true)
  }

  deinit { try? FileManager.default.removeItem(atPath: root) }

  var calls: [String] {
    ((try? String(contentsOfFile: ghLog, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
  }

  var downloads: [String] { calls.filter { $0.hasPrefix("release download") } }

  /// The model's services: no store events are needed, only the updater and what decides eligibility.
  @MainActor
  func services(box: Sandbox, eligible: Bool = true, bundle: String? = nil) -> AppServices {
    var services = makeServices(box)
    var configuration = UpdateConfiguration.standard(
      home: home, environment: ["HOME": home, "PATH": "/usr/bin:/bin"])
    configuration.toolDirectories = [tools]
    services.updater = AppUpdater(configuration)
    services.updateEligibility = eligible ? .eligible : .blocked(.notInApplications(path: "/tmp/build/Gnome.app"))
    services.bundlePath = bundle ?? applications + "/Gnome.app"
    services.processID = 4242
    return services
  }

  enum Mode {
    case normal
    /// `release download` sleeps this long first (so a test can see `.downloading`).
    case slowDownload(Double)
    case failing(String)
    case failDownload(String)
  }

  func installGH(_ mode: Mode = .normal) {
    var delay = ""
    var failure = ""
    var downloadFailure = ""
    switch mode {
    case .normal: break
    case .slowDownload(let seconds): delay = "sleep \(seconds)"
    case .failing(let stderr): failure = "echo '\(stderr)' >&2; exit 1"
    case .failDownload(let stderr): downloadFailure = "echo '\(stderr)' >&2; exit 1"
    }
    let script = """
      #!/bin/sh
      printf '%s\\n' "$*" >> '\(ghLog)'
      \(failure)
      case "$1" in
        api) cat '\(releases)/latest.json' ;;
        release)
          \(downloadFailure)
          \(delay)
          tag="$3"; dir=""
          while [ $# -gt 0 ]; do [ "$1" = --dir ] && dir="$2"; shift; done
          cp '\(releases)'/"$tag"/Gnome-*.zip '\(releases)'/"$tag"/SHA256SUMS "$dir"/ || exit 1 ;;
        *) exit 2 ;;
      esac
      """
    FileManager.default.createFile(
      atPath: tools + "/gh", contents: Data(script.utf8), attributes: [.posixPermissions: 0o755])
  }

  /// Publishes `version` as the latest release: a signed fake bundle in `Gnome-<x>.zip` plus `SHA256SUMS`. The embedded
  /// helper records how it was started instead of swapping anything.
  func publish(version: String, notes: String = "- fixed things\n- added things") {
    let tag = "v" + version
    let directory = releases + "/" + tag
    let work = root + "/work-" + version
    let fm = FileManager.default
    try? fm.createDirectory(atPath: directory, withIntermediateDirectories: true)
    let app = work + "/Gnome.app"
    try? fm.removeItem(atPath: work)
    try? fm.createDirectory(atPath: app + "/Contents/MacOS", withIntermediateDirectories: true)
    try? fm.createDirectory(atPath: app + "/Contents/Helpers", withIntermediateDirectories: true)
    let plist: [String: Any] = [
      "CFBundleIdentifier": "dev.gnome.app", "CFBundleShortVersionString": version, "CFBundleExecutable": "Gnome",
      "CFBundlePackageType": "APPL",
    ]
    (plist as NSDictionary).write(toFile: app + "/Contents/Info.plist", atomically: true)
    try? fm.copyItem(atPath: "/usr/bin/true", toPath: app + "/Contents/MacOS/Gnome")
    let helper = """
      #!/bin/sh
      if [ "$1" = --version ]; then echo \(version); exit 0; fi
      printf '%s\\n' "$*" > '\(helperRecord)'
      """
    fm.createFile(
      atPath: app + "/Contents/Helpers/gnome-mcp", contents: Data(helper.utf8),
      attributes: [.posixPermissions: 0o755])
    run("/usr/bin/codesign", ["--force", "--deep", "--sign", "-", app])
    let archive = directory + "/Gnome-\(version).zip"
    try? fm.removeItem(atPath: archive)
    run("/usr/bin/ditto", ["-c", "-k", "--keepParent", app, archive])
    let digest = SHA256.hash(data: fm.contents(atPath: archive) ?? Data()).map { String(format: "%02x", $0) }.joined()
    try? Data("\(digest)  Gnome-\(version).zip\n".utf8).write(to: URL(fileURLWithPath: directory + "/SHA256SUMS"))
    let json: [String: Any] = [
      "tag_name": tag, "body": notes, "draft": false, "prerelease": false, "published_at": "2026-12-01T09:30:00Z",
      "assets": ["Gnome-\(version).zip", "SHA256SUMS"].map { ["name": $0] },
    ]
    try? (try? JSONSerialization.data(withJSONObject: json))?.write(to: URL(fileURLWithPath: releases + "/latest.json"))
    try? fm.removeItem(atPath: work)
  }

  private func run(_ tool: String, _ arguments: [String]) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try? process.run()
    process.waitUntilExit()
  }

  /// The day the offer's `published` shows, computed the way the model does (local zone).
  static func expectedDay() -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.string(from: published)
  }
}
