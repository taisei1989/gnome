import CryptoKit
import Foundation
import GnomeInstall
import Testing

@testable import MCPCommand

extension Tag {
  /// Tests whose outcome depends on real elapsed time or scheduling latency. `make test` runs them alone, serially, after
  /// the parallel pass (scripts/test.sh), so nothing starves them.
  @Tag static var timing: Self
}

// `gnome-mcp app-update check | fetch | apply` driven through `AdminVerbs.run` on a temp home with a FAKE `gh` (a script on a
// private tool path) and a fake signed `Gnome.app` release (rule R6: no real GitHub, no real ~/Applications). The updater's
// own behaviour is covered in GnomeInstallTests; these tests cover the verbs: arguments, output, exit codes.

/// The running version and the next patch release: tests never spell a version, so `make release` cannot break them.
private let currentVersion = MCPVersion.current.description
private let followingVersion: String = {
  let v = MCPVersion.current.semver
  return "\(v.0).\(v.1).\(v.2 + 2)"
}()

private let newerVersion: String = {
  let v = MCPVersion.current.semver
  return "\(v.0).\(v.1).\(v.2 + 1)"
}()

private final class UpdateWorld {
  let admin = AdminHome()
  var tools: String { admin.root + "/gh-bin" }
  var releases: String { admin.root + "/releases" }
  var ghLog: String { admin.root + "/gh.log" }
  var applications: String { admin.home + "/Applications" }

  var calls: [String] {
    ((try? String(contentsOfFile: ghLog, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
  }

  /// A context whose `gh` lookup is the fake's directory only (a developer's own `gh` is never found).
  func context(environment: [String: String] = [:]) -> AdminContext {
    var context = admin.context(tools: false)
    context.environment = ["PATH": "/usr/bin:/bin"].merging(environment) { _, mine in mine }
    context.updateToolDirectories = [tools]
    return context
  }

  func run(_ arguments: [String], environment: [String: String] = [:]) async -> Int32 {
    await admin.run(["app-update"] + arguments, context: context(environment: environment))
  }

  func installGH(failing stderr: String? = nil) {
    try? FileManager.default.createDirectory(atPath: tools, withIntermediateDirectories: true)
    let body: String
    if let stderr {
      body = "echo '\(stderr)' >&2; exit 1"
    } else {
      body = """
        case "$1" in
          api)
            case "$2" in
              repos/*/releases/latest) cat '\(releases)/latest.json' ;;
              repos/*/releases/tags/*)
                f='\(releases)'/"${2##*/}"/release.json
                if [ -f "$f" ]; then cat "$f"; else echo "gh: Not Found (HTTP 404)" >&2; exit 1; fi ;;
              *) exit 2 ;;
            esac ;;
          release)
            tag="$3"; dir=""
            while [ $# -gt 0 ]; do [ "$1" = --dir ] && dir="$2"; shift; done
            cp '\(releases)'/"$tag"/Gnome-*.zip '\(releases)'/"$tag"/SHA256SUMS "$dir"/ || exit 1 ;;
          *) exit 2 ;;
        esac
        """
    }
    let script = "#!/bin/sh\nprintf '%s\\n' \"$*\" >> '\(ghLog)'\n\(body)\n"
    FileManager.default.createFile(
      atPath: tools + "/gh", contents: Data(script.utf8), attributes: [.posixPermissions: 0o755])
  }

  @discardableResult
  func bundle(at path: String, version: String, identifier: String = "dev.gnome.app") -> String {
    let fm = FileManager.default
    try? fm.removeItem(atPath: path)
    try? fm.createDirectory(atPath: path + "/Contents/MacOS", withIntermediateDirectories: true)
    try? fm.createDirectory(atPath: path + "/Contents/Helpers", withIntermediateDirectories: true)
    let plist: [String: Any] = [
      "CFBundleIdentifier": identifier, "CFBundleShortVersionString": version, "CFBundleExecutable": "Gnome",
      "CFBundlePackageType": "APPL",
    ]
    (plist as NSDictionary).write(toFile: path + "/Contents/Info.plist", atomically: true)
    try? fm.copyItem(atPath: "/usr/bin/true", toPath: path + "/Contents/MacOS/Gnome")
    let helper = "#!/bin/sh\nif [ \"$1\" = --version ]; then echo \(version); fi\n"
    fm.createFile(
      atPath: path + "/Contents/Helpers/gnome-mcp", contents: Data(helper.utf8), attributes: [.posixPermissions: 0o755])
    run("/usr/bin/codesign", ["--force", "--deep", "--sign", "-", path])
    return path
  }

  func publish(version: String, notes: String = "- one\n- two", assets: [String]? = nil) {
    let directory = releases + "/v" + version
    let work = admin.root + "/work-" + version
    try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    bundle(at: work + "/Gnome.app", version: version)
    let archive = directory + "/Gnome-\(version).zip"
    run("/usr/bin/ditto", ["-c", "-k", "--keepParent", work + "/Gnome.app", archive])
    let digest = SHA256.hash(data: FileManager.default.contents(atPath: archive) ?? Data()).map {
      String(format: "%02x", $0)
    }.joined()
    try? Data("\(digest)  Gnome-\(version).zip\n".utf8).write(to: URL(fileURLWithPath: directory + "/SHA256SUMS"))
    let json: [String: Any] = [
      "tag_name": "v\(version)", "body": notes, "draft": false, "prerelease": false,
      "published_at": "2026-12-01T09:30:00Z",
      "assets": (assets ?? ["Gnome-\(version).zip", "SHA256SUMS"]).map { ["name": $0] },
    ]
    let data = (try? JSONSerialization.data(withJSONObject: json)) ?? Data()
    try? data.write(to: URL(fileURLWithPath: directory + "/release.json"))
    try? data.write(to: URL(fileURLWithPath: releases + "/latest.json"))
  }

  private func run(_ tool: String, _ arguments: [String]) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    process.standardError = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    try? process.run()
    process.waitUntilExit()
  }

  func version(of bundle: String) -> String? {
    (NSDictionary(contentsOfFile: bundle + "/Contents/Info.plist"))?["CFBundleShortVersionString"] as? String
  }
}

@Suite("gnome-mcp app-update")
struct AppUpdateVerbTests {
  // MARK: check

  @Test func checkReportsAnAvailableUpdateWithItsNotes() async {
    let world = UpdateWorld()
    world.installGH()
    world.publish(version: newerVersion, notes: "- fixed the thing")
    #expect(await world.run(["check"]) == 0)
    let out = world.admin.capture.stdout
    #expect(out.first == "update available: \(newerVersion) (running \(currentVersion))")
    #expect(out.contains("published: 2026-12-01T09:30:00Z"))
    #expect(out.contains("- fixed the thing"))
    #expect(world.calls == ["api repos/taisei1989/gnome/releases/latest"])
  }

  @Test func checkSaysUpToDateWhenThereIsNothingNewer() async {
    let world = UpdateWorld()
    world.installGH()
    world.publish(version: currentVersion)
    #expect(await world.run(["check"]) == 0)
    #expect(world.admin.capture.stdout == ["up to date: running \(currentVersion)"])
  }

  @Test func checkJSONIsOneObjectWithTheOfferFields() async throws {
    let world = UpdateWorld()
    world.installGH()
    world.publish(version: newerVersion, notes: "line one\nline \"two\"")
    #expect(await world.run(["check", "--json"]) == 0)
    let text = try #require(world.admin.capture.stdout.first)
    #expect(world.admin.capture.stdout.count == 1)
    let object = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    #expect(object["current"] as? String == currentVersion)
    #expect(object["available"] as? Bool == true)
    #expect(object["latest"] as? String == newerVersion)
    #expect(object["tag"] as? String == "v\(newerVersion)")
    #expect(object["published"] as? String == "2026-12-01T09:30:00Z")
    #expect(object["notes"] as? String == "line one\nline \"two\"")
    #expect(object["assets"] as? [String] == ["Gnome-\(newerVersion).zip", "SHA256SUMS"])
    // an up-to-date answer is just the two keys
    world.publish(version: currentVersion)
    #expect(await world.run(["check", "--json"]) == 0)
    #expect(world.admin.capture.stdout.last == #"{"current":"\#(currentVersion)","available":false}"#)
  }

  @Test func checkFailuresAreOneAndKeepTheirCode() async throws {
    let missing = UpdateWorld()
    #expect(await missing.run(["check"]) == 1)
    #expect(missing.admin.capture.stderr.first?.hasPrefix("gnome-mcp: gh_not_found: ") == true)
    #expect(missing.admin.capture.stdout.isEmpty)

    let loggedOut = UpdateWorld()
    loggedOut.installGH(failing: "To get started with GitHub CLI, please run:  gh auth login")
    #expect(await loggedOut.run(["check", "--json"]) == 1)
    let text = try #require(loggedOut.admin.capture.stdout.first)
    let object = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    let error = try #require(object["error"] as? [String: Any])
    #expect(error["code"] as? String == "gh_not_logged_in")
    #expect((error["message"] as? String)?.contains("gh auth login") == true)
    #expect(loggedOut.admin.capture.stderr.isEmpty, "--json keeps stderr quiet")
  }

  @Test func theRepositoryComesFromTheFlagThenTheEnvironment() async {
    let world = UpdateWorld()
    world.installGH()
    world.publish(version: newerVersion)
    #expect(await world.run(["check", "--repo", "acme/widgets"]) == 0)
    #expect(await world.run(["check"], environment: ["GNOME_UPDATE_REPOSITORY": "env/owned"]) == 0)
    #expect(await world.run(["check", "--repo=flag/wins"], environment: ["GNOME_UPDATE_REPOSITORY": "env/owned"]) == 0)
    #expect(
      world.calls == [
        "api repos/acme/widgets/releases/latest", "api repos/env/owned/releases/latest",
        "api repos/flag/wins/releases/latest",
      ])
  }

  @Test func aMalformedRepositoryNeverReachesGH() async {
    let world = UpdateWorld()
    world.installGH()
    #expect(await world.run(["check", "--repo", "not-a-slug"]) == 1)
    #expect(world.calls.isEmpty)
  }

  // MARK: fetch

  @Test func fetchPrintsTheStagedBundleAfterVerifyingIt() async {
    let world = UpdateWorld()
    world.installGH()
    world.publish(version: newerVersion)
    let destination = world.admin.root + "/staging"
    #expect(await world.run(["fetch", "--to", destination]) == 0)
    #expect(world.admin.capture.stdout == [destination + "/Gnome.app"])
    #expect(world.version(of: destination + "/Gnome.app") == newerVersion)
    #expect(world.admin.capture.stderr.contains { $0.contains("fetched v\(newerVersion)") })
  }

  @Test func fetchTakesAnyReleaseNotJustANewerOne() async {
    let world = UpdateWorld()
    world.installGH()
    world.publish(version: "0.9.0")  // older than the running version
    let destination = world.admin.root + "/staging"
    #expect(await world.run(["fetch", "--to", destination]) == 0)
    #expect(world.version(of: destination + "/Gnome.app") == "0.9.0")
  }

  @Test func fetchCanTargetAVersion() async {
    let world = UpdateWorld()
    world.installGH()
    world.publish(version: newerVersion)
    world.publish(version: followingVersion)
    let destination = world.admin.root + "/staging"
    #expect(await world.run(["fetch", "--to", destination, "--version", newerVersion]) == 0)
    #expect(world.version(of: destination + "/Gnome.app") == newerVersion)
    #expect(world.calls.first == "api repos/taisei1989/gnome/releases/tags/v\(newerVersion)")
  }

  @Test func fetchFailsWithTheErrorCode() async {
    let world = UpdateWorld()
    world.installGH()
    world.publish(version: newerVersion)
    #expect(await world.run(["fetch", "--to", world.admin.root + "/s", "--version", "7.7.7"]) == 1)
    #expect(world.admin.capture.stderr.first?.hasPrefix("gnome-mcp: no_release: ") == true)
  }

  @Test func fetchNeedsADestinationAndAReadableVersion() async {
    let world = UpdateWorld()
    world.installGH()
    #expect(await world.run(["fetch"]) == 2)
    #expect(await world.run(["fetch", "--to", "x", "--version", "v" + newerVersion]) == 2)
    #expect(world.calls.isEmpty)
  }

  // MARK: apply

  @Test func applySwapsTheBundleAndSaysWhatChanged() async {
    let world = UpdateWorld()
    let target = world.bundle(at: world.applications + "/Gnome.app", version: currentVersion)
    let staged = world.bundle(at: world.admin.root + "/staged/Gnome.app", version: newerVersion)
    #expect(await world.run(["apply", "--staged", staged, "--target", target]) == 0)
    #expect(world.admin.capture.stdout == ["installed \(newerVersion) at \(target) (was \(currentVersion))"])
    #expect(world.version(of: target) == newerVersion)
    #expect(((try? FileManager.default.contentsOfDirectory(atPath: world.applications)) ?? []) == ["Gnome.app"])
  }

  @Test(.tags(.timing)) func applyWaitsForThePidToExit() async throws {
    let world = UpdateWorld()
    let target = world.bundle(at: world.applications + "/Gnome.app", version: currentVersion)
    let staged = world.bundle(at: world.admin.root + "/staged/Gnome.app", version: newerVersion)
    let sleeper = Process()
    sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
    sleeper.arguments = ["0.5"]
    try sleeper.run()
    let started = Date()
    #expect(
      await world.run([
        "apply", "--staged", staged, "--target", target, "--wait-pid", String(sleeper.processIdentifier),
      ]) == 0)
    sleeper.waitUntilExit()
    #expect(Date().timeIntervalSince(started) >= 0.4)
    #expect(world.version(of: target) == newerVersion)
  }

  @Test func applyGivesUpOnAPidThatStaysAndChangesNothing() async throws {
    let world = UpdateWorld()
    let target = world.bundle(at: world.applications + "/Gnome.app", version: currentVersion)
    let staged = world.bundle(at: world.admin.root + "/staged/Gnome.app", version: newerVersion)
    let sleeper = Process()
    sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
    sleeper.arguments = ["30"]
    try sleeper.run()
    defer { sleeper.terminate() }
    #expect(
      await world.run([
        "apply", "--staged", staged, "--target", target, "--wait-pid", String(sleeper.processIdentifier),
        "--wait-timeout", "1",
      ]) == 1)
    #expect(world.admin.capture.stderr.first?.contains("apply_failed") == true)
    #expect(world.version(of: target) == currentVersion)
  }

  @Test func applyRefusesAnythingThatIsNotAGnomeBundle() async {
    let world = UpdateWorld()
    let other = world.bundle(at: world.applications + "/Gnome.app", version: "9.0.0", identifier: "com.example.other")
    let staged = world.bundle(at: world.admin.root + "/staged/Gnome.app", version: newerVersion)
    #expect(await world.run(["apply", "--staged", staged, "--target", other]) == 1)
    #expect(world.version(of: other) == "9.0.0")
  }

  @Test func applyArgumentsAreChecked() async {
    let world = UpdateWorld()
    for arguments in [
      ["apply"], ["apply", "--staged", "a"], ["apply", "--target", "b"],
      ["apply", "--staged", "a", "--target", "b", "--wait-pid", "soon"],
      ["apply", "--staged", "a", "--target", "b", "--wait-pid", "-4"],
      ["apply", "--staged", "a", "--target", "b", "--wait-timeout", "forever"],
      ["apply", "--staged", "a", "--target", "b", "--bogus"],
    ] {
      #expect(await world.run(arguments) == 2, "\(arguments)")
    }
  }

  // MARK: the verb itself

  @Test func appUpdateNeedsAKnownSubcommand() async {
    let world = UpdateWorld()
    #expect(await world.run([]) == 2)
    #expect(await world.run(["--json"]) == 2)
    #expect(await world.run(["upgrade"]) == 2)
    #expect(world.admin.capture.stderr.contains { $0.contains("unknown app-update command 'upgrade'") })
    #expect(world.admin.capture.stderr.joined(separator: "\n").contains("gnome-mcp app-update apply"))
  }

  @Test func theUsageListsTheThreeVerbs() {
    for line in ["app-update check", "app-update fetch", "app-update apply"] {
      #expect(AdminVerbs.usage.contains(line))
    }
  }
}
