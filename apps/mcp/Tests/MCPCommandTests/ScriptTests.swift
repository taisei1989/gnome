import CryptoKit
import Foundation
import Testing

// The two release scripts (ADR 0003), run for real in sandboxes: a throwaway git repository with a LOCAL bare remote for
// the release script (never this repository, never GitHub: the real one is human-only and denied to agents), and a fake `gh`
// plus fake signed bundles for the install script (never `~/Applications/Gnome.app`, never a real release).

private let repositoryRoot = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().deletingLastPathComponent().path

private struct Ran {
  let status: Int32
  let out: String
  let err: String
  var text: String { out + err }
}

private func run(
  _ executable: String, _ arguments: [String], in directory: String? = nil, environment: [String: String] = [:]
) -> Ran {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: executable)
  process.arguments = arguments
  if let directory { process.currentDirectoryURL = URL(fileURLWithPath: directory) }
  var env = ProcessInfo.processInfo.environment
  for (key, value) in environment { env[key] = value }
  process.environment = env
  process.standardInput = FileHandle.nullDevice  // not a terminal: a script that asks must be told --yes
  let out = Pipe()
  let err = Pipe()
  process.standardOutput = out
  process.standardError = err
  do { try process.run() } catch { return Ran(status: -1, out: "", err: "\(error)") }
  let outData = out.fileHandleForReading.readDataToEndOfFile()
  let errData = err.fileHandleForReading.readDataToEndOfFile()
  process.waitUntilExit()
  return Ran(
    status: process.terminationStatus, out: String(decoding: outData, as: UTF8.self),
    err: String(decoding: errData, as: UTF8.self))
}

// MARK: - the release script

private final class ReleaseRepo {
  let root = NSTemporaryDirectory() + "gnome-release-test-" + UUID().uuidString
  var work: String { root + "/work" }
  var origin: String { root + "/origin.git" }
  static let xcconfig = "apps/macos/Config/Base.xcconfig"
  static let installer = "packages/GnomeInstall/Sources/GnomeInstall.swift"

  init(version: String = "1.0.0") {
    let fm = FileManager.default
    let parts = version.split(separator: ".").joined(separator: ", ")
    try? fm.createDirectory(atPath: work + "/scripts", withIntermediateDirectories: true)
    try? fm.createDirectory(atPath: work + "/apps/macos/Config", withIntermediateDirectories: true)
    try? fm.createDirectory(atPath: work + "/packages/GnomeInstall/Sources", withIntermediateDirectories: true)
    try? fm.copyItem(atPath: repositoryRoot + "/scripts/release.sh", toPath: work + "/scripts/release.sh")
    write(Self.xcconfig, "// stub\nMARKETING_VERSION = \(version)\nCURRENT_PROJECT_VERSION = 1\n")
    write(
      Self.installer, "public struct MCPVersion {\n  public static let current = MCPVersion(semver: (\(parts)))\n}\n")
    _ = run("/usr/bin/git", ["init", "--bare", "-q", "-b", "main", origin])
    git(["init", "-q", "-b", "main"])
    git(["config", "user.name", "Test"])
    git(["config", "user.email", "test@example.com"])
    git(["config", "commit.gpgsign", "false"])
    git(["config", "tag.gpgsign", "false"])
    git(["remote", "add", "origin", origin])
    git(["add", "-A"])
    git(["commit", "-q", "-m", "initial"])
    git(["push", "-q", "-u", "origin", "main"])
  }

  deinit { try? FileManager.default.removeItem(atPath: root) }

  @discardableResult
  func git(_ arguments: [String], in directory: String? = nil) -> Ran {
    run("/usr/bin/git", arguments, in: directory ?? work)
  }

  func write(_ relative: String, _ text: String) {
    try? Data(text.utf8).write(to: URL(fileURLWithPath: work + "/" + relative))
  }

  func read(_ relative: String) -> String {
    (try? String(contentsOfFile: work + "/" + relative, encoding: .utf8)) ?? ""
  }

  /// Runs the script in the sandbox. The checks default to `true` (the real ones build the whole package).
  func release(_ arguments: [String], checks: String = "true", branch: String = "main", path: String? = nil) -> Ran {
    var environment = ["GNOME_RELEASE_CHECK": checks, "RELEASE_BRANCH": branch]
    if let path { environment["PATH"] = path }
    return run("/bin/sh", ["scripts/release.sh"] + arguments, in: work, environment: environment)
  }

  var remoteTags: String { git(["ls-remote", "--tags", "origin"]).out }
  func remoteHead() -> String {
    git(["--git-dir", origin, "rev-parse", "main"]).out.trimmingCharacters(in: .whitespacesAndNewlines)
  }
  func localHead() -> String { git(["rev-parse", "HEAD"]).out.trimmingCharacters(in: .whitespacesAndNewlines) }
}

@Suite("release script")
struct ReleaseScriptTests {
  @Test func aReleaseBumpsBothVersionsCommitsTagsAndPushesBranchAndTag() {
    let repo = ReleaseRepo()
    let before = repo.localHead()
    let ran = repo.release(["--yes", "1.2.3"])
    #expect(ran.status == 0, "\(ran.text)")
    #expect(repo.read(ReleaseRepo.xcconfig).contains("MARKETING_VERSION = 1.2.3\n"))
    #expect(repo.read(ReleaseRepo.xcconfig).contains("CURRENT_PROJECT_VERSION = 1"), "nothing else in the file changes")
    #expect(repo.read(ReleaseRepo.installer).contains("MCPVersion(semver: (1, 2, 3))"))
    #expect(repo.git(["log", "-1", "--format=%s"]).out == "release: v1.2.3\n")
    #expect(repo.git(["rev-parse", "HEAD~1"]).out.trimmingCharacters(in: .whitespacesAndNewlines) == before)
    #expect(
      repo.git(["diff", "--name-only", "HEAD~1", "HEAD"]).out.split(separator: "\n").map(String.init).sorted() == [
        ReleaseRepo.xcconfig, ReleaseRepo.installer,
      ])
    #expect(repo.git(["cat-file", "-t", "v1.2.3"]).out == "tag\n", "an annotated tag")
    #expect(repo.git(["rev-parse", "v1.2.3^{commit}"]).out == repo.git(["rev-parse", "HEAD"]).out)
    #expect(repo.remoteTags.contains("refs/tags/v1.2.3"))
    #expect(repo.remoteHead() == repo.localHead(), "the branch was pushed with the tag")
    #expect(ran.out.contains("pushed"))
    #expect(repo.git(["status", "--porcelain"]).out.isEmpty)
  }

  @Test(arguments: [0, 1]) func githubCandidateMustPassBeforePublishing(_ outcome: Int) throws {
    let repo = ReleaseRepo()
    let before = repo.localHead()
    let remote = "https://github.com/example/release-test.git"
    repo.git(["config", "url." + repo.origin + ".insteadOf", remote])
    repo.git(["remote", "set-url", "origin", remote])
    let gh = repo.root + "/gh"
    let script = """
      #!/bin/sh
      case "$1 $2" in
        'run list') echo 42 ;;
        'run watch') test "$3" = 42 || exit 2; exit \(outcome) ;;
        *) exit 2 ;;
      esac
      """
    try script.write(toFile: gh, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gh)
    let ran = repo.release(["--yes", "1.2.3"], path: repo.root + ":/usr/bin:/bin")
    #expect(ran.status == Int32(outcome), "\(ran.text)")
    #expect(
      repo.git(["--git-dir", repo.origin, "rev-parse", "refs/heads/release-check/v1.2.3"]).out
        == repo.git(["rev-parse", "HEAD"]).out)
    #expect(repo.remoteHead() == (outcome == 0 ? repo.localHead() : before))
    #expect(repo.remoteTags.contains("refs/tags/v1.2.3") == (outcome == 0))
  }

  @Test func aLeadingVIsAccepted() {
    let repo = ReleaseRepo()
    #expect(repo.release(["--yes", "v1.0.1"]).status == 0)
    #expect(repo.remoteTags.contains("refs/tags/v1.0.1"))
  }

  @Test func aDryRunPrintsThePlanAndChangesNothing() {
    let repo = ReleaseRepo()
    let before = repo.localHead()
    let ran = repo.release(["--dry-run", "1.0.1"])
    #expect(ran.status == 0, "\(ran.text)")
    #expect(ran.out.contains("release: 1.0.0 -> 1.0.1"))
    #expect(ran.out.contains("--dry-run, nothing was changed"))
    #expect(repo.localHead() == before)
    #expect(repo.read(ReleaseRepo.xcconfig).contains("MARKETING_VERSION = 1.0.0"))
    #expect(repo.git(["status", "--porcelain"]).out.isEmpty)
    #expect(repo.remoteTags.isEmpty)
  }

  @Test func withoutATerminalAndWithoutYesItDoesNotGoAhead() {
    let repo = ReleaseRepo()
    let ran = repo.release(["1.0.1"])
    #expect(ran.status == 1)
    #expect(ran.err.contains("pass --yes"))
    #expect(repo.read(ReleaseRepo.xcconfig).contains("MARKETING_VERSION = 1.0.0"))
    #expect(repo.remoteTags.isEmpty)
  }

  @Test func versionsThatAreNotNewerOrNotPlainAreRefused() {
    for (argument, fragment) in [
      ("1.0.0", "not newer"), ("0.9.9", "not newer"), ("1.0", "not a plain x.y.z"), ("1.0.1-rc1", "not a plain x.y.z"),
      ("1.0.x", "not a plain x.y.z"), ("01.0.1", "not a plain x.y.z"),
    ] {
      let repo = ReleaseRepo()
      let ran = repo.release(["--yes", argument])
      #expect(ran.status == 1, "\(argument)")
      #expect(ran.err.contains(fragment), "\(argument): \(ran.err)")
      #expect(repo.remoteTags.isEmpty)
    }
  }

  @Test func numericOrderNotTextOrderDecidesNewer() {
    let repo = ReleaseRepo(version: "1.9.0")
    #expect(repo.release(["--yes", "1.10.0"]).status == 0, "1.10.0 is newer than 1.9.0")
    let lower = ReleaseRepo(version: "1.10.0")
    #expect(lower.release(["--yes", "1.9.9"]).status == 1)
  }

  @Test func aMissingVersionIsAUsageError() {
    let repo = ReleaseRepo()
    #expect(repo.release([]).status == 2)
    #expect(repo.release(["--bogus", "1.0.1"]).status == 2)
  }

  @Test func aDirtyTreeOrAnotherBranchOrAnExistingTagIsRefused() {
    let dirty = ReleaseRepo()
    dirty.write("notes.txt", "uncommitted")
    let dirtyRan = dirty.release(["--yes", "1.0.1"])
    #expect(dirtyRan.status == 1 && dirtyRan.err.contains("not clean"))

    let elsewhere = ReleaseRepo()
    elsewhere.git(["checkout", "-q", "-b", "topic"])
    let branchRan = elsewhere.release(["--yes", "1.0.1"])
    #expect(branchRan.status == 1 && branchRan.err.contains("'topic'"))

    let tagged = ReleaseRepo()
    tagged.git(["tag", "v1.0.1"])
    let localTag = tagged.release(["--yes", "1.0.1"])
    #expect(localTag.status == 1 && localTag.err.contains("already exists locally"))

    let published = ReleaseRepo()
    published.git(["tag", "v1.0.1"])
    published.git(["push", "-q", "origin", "v1.0.1"])
    published.git(["tag", "-d", "v1.0.1"])
    let remoteTag = published.release(["--yes", "1.0.1"])
    #expect(remoteTag.status == 1 && remoteTag.err.contains("already exists on origin"))
  }

  @Test func aBranchThatIsNotExactlyOriginsIsRefused() {
    let ahead = ReleaseRepo()
    ahead.write("extra.txt", "unpushed")
    ahead.git(["add", "-A"])
    ahead.git(["commit", "-q", "-m", "unpushed work"])
    let aheadRan = ahead.release(["--yes", "1.0.1"])
    #expect(aheadRan.status == 1 && aheadRan.err.contains("not exactly origin/main"))
    #expect(ahead.remoteTags.isEmpty)

    // behind: another clone pushed first
    let behind = ReleaseRepo()
    let other = behind.root + "/other"
    #expect(behind.git(["clone", "-q", behind.origin, other], in: behind.root).status == 0)
    behind.git(["config", "user.name", "T"], in: other)
    behind.git(["config", "user.email", "t@example.com"], in: other)
    behind.git(["config", "commit.gpgsign", "false"], in: other)
    try? Data("x".utf8).write(to: URL(fileURLWithPath: other + "/new.txt"))
    behind.git(["add", "-A"], in: other)
    behind.git(["commit", "-q", "-m", "someone else"], in: other)
    behind.git(["push", "-q", "origin", "main"], in: other)
    let behindRan = behind.release(["--yes", "1.0.1"])
    #expect(behindRan.status == 1 && behindRan.err.contains("not exactly origin/main"))
  }

  @Test func failingChecksRevertTheBumpAndCommitNothing() {
    let repo = ReleaseRepo()
    let before = repo.localHead()
    let ran = repo.release(["--yes", "1.0.1"], checks: "false")
    #expect(ran.status == 1)
    #expect(ran.err.contains("the checks failed; the version bump was reverted"))
    #expect(repo.localHead() == before)
    #expect(repo.read(ReleaseRepo.xcconfig).contains("MARKETING_VERSION = 1.0.0"))
    #expect(repo.read(ReleaseRepo.installer).contains("(1, 0, 0)"))
    #expect(repo.git(["status", "--porcelain"]).out.isEmpty)
    #expect(repo.remoteTags.isEmpty)
  }

  @Test func theTwoVersionPlacesMustAgreeBeforeAnythingIsEdited() {
    let repo = ReleaseRepo()
    repo.write(ReleaseRepo.installer, "public static let current = MCPVersion(semver: (0, 9, 0))\n")
    repo.git(["commit", "-qam", "drift"])
    repo.git(["push", "-q", "origin", "main"])
    let ran = repo.release(["--yes", "1.0.1"])
    #expect(ran.status == 1 && ran.err.contains("already disagree"))
  }

  @Test func theRealRepositoryAgrees() throws {
    // the script's own precondition holds for the checkout it ships in
    let xcconfig = try String(contentsOfFile: repositoryRoot + "/" + ReleaseRepo.xcconfig, encoding: .utf8)
    let installer = try String(contentsOfFile: repositoryRoot + "/" + ReleaseRepo.installer, encoding: .utf8)
    let line = try #require(xcconfig.split(separator: "\n").first { $0.hasPrefix("MARKETING_VERSION") })
    let version = try #require(line.split(separator: "=").last.map { $0.trimmingCharacters(in: .whitespaces) })
    let tuple = version.split(separator: ".").joined(separator: ", ")
    #expect(installer.contains("static let current = MCPVersion(semver: (\(tuple)))"))
  }
}

// MARK: - the install script

private final class InstallWorld {
  let root = NSTemporaryDirectory() + "gnome-install-app-test-" + UUID().uuidString
  var home: String { root + "/home" }
  var dest: String { root + "/Applications" }
  var releases: String { root + "/releases" }
  var ghLog: String { root + "/gh.log" }
  var applyLog: String { root + "/apply.log" }

  init() {
    try? FileManager.default.createDirectory(atPath: home + "/.local/bin", withIntermediateDirectories: true)
  }

  deinit { try? FileManager.default.removeItem(atPath: root) }

  /// A fake `gh` first on the script's PATH (`$HOME/.local/bin`).
  func installGH(latestTag: String? = "v1.4.0", failing: Bool = false) {
    let latest = latestTag.map { "{\"tag_name\":\"\($0)\"}" } ?? "{}"
    let body =
      failing
      ? "echo 'To get started with GitHub CLI, please run:  gh auth login' >&2; exit 4"
      : """
      case "$1" in
        api) printf '%s' '\(latest)' ;;
        release) tag="$3"; dir=""; while [ $# -gt 0 ]; do [ "$1" = --dir ] && dir="$2"; shift; done
          cp '\(releases)'/"$tag"/Gnome-*.zip '\(releases)'/"$tag"/SHA256SUMS "$dir"/ || exit 1 ;;
        *) exit 2 ;;
      esac
      """
    let script = "#!/bin/sh\nprintf '%s\\n' \"$*\" >> '\(ghLog)'\n\(body)\n"
    FileManager.default.createFile(
      atPath: home + "/.local/bin/gh", contents: Data(script.utf8), attributes: [.posixPermissions: 0o755])
  }

  /// A signed fake bundle whose helper answers `--version` and records (and performs) `app-update apply`.
  func bundle(at path: String, version: String, identifier: String = "dev.gnome.app") {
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
    let helper = """
      #!/bin/sh
      if [ "$1" = --version ]; then echo \(version); exit 0; fi
      printf '%s\\n' "$*" >> '\(applyLog)'
      # a stand-in for `app-update apply`: staged -> target (the real swap is tested in GnomeInstallTests)
      staged=""; target=""
      while [ $# -gt 0 ]; do case "$1" in --staged) staged="$2" ;; --target) target="$2" ;; esac; shift; done
      mkdir -p "$(dirname "$target")"; rm -rf "$target"; cp -R "$staged" "$target"
      """
    fm.createFile(
      atPath: path + "/Contents/Helpers/gnome-mcp", contents: Data(helper.utf8), attributes: [.posixPermissions: 0o755])
    _ = run("/usr/bin/codesign", ["--force", "--deep", "--sign", "-", path])
  }

  func publish(
    version: String, identifier: String = "dev.gnome.app", bundleVersion: String? = nil, corruptSums: Bool = false
  ) {
    let fm = FileManager.default
    let directory = releases + "/v" + version
    let work = root + "/work-" + version
    try? fm.createDirectory(atPath: directory, withIntermediateDirectories: true)
    bundle(at: work + "/Gnome.app", version: bundleVersion ?? version, identifier: identifier)
    let archive = directory + "/Gnome-\(version).zip"
    try? fm.removeItem(atPath: archive)
    _ = run("/usr/bin/ditto", ["-c", "-k", "--keepParent", work + "/Gnome.app", archive])
    var digest = SHA256.hash(data: fm.contents(atPath: archive) ?? Data()).map { String(format: "%02x", $0) }.joined()
    if corruptSums { digest = String(repeating: "0", count: 64) }
    try? Data("\(digest)  Gnome-\(version).zip\n".utf8).write(to: URL(fileURLWithPath: directory + "/SHA256SUMS"))
  }

  func install(_ arguments: [String] = []) -> Ran {
    run(
      "/bin/sh", ["scripts/install-app.sh", "--dest", dest, "--no-open"] + arguments, in: repositoryRoot,
      environment: ["HOME": home, "TMPDIR": root + "/"])
  }

  func installedVersion() -> String? {
    NSDictionary(contentsOfFile: dest + "/Gnome.app/Contents/Info.plist")?["CFBundleShortVersionString"] as? String
  }
}

@Suite("install-app script")
struct InstallAppScriptTests {
  @Test func theLatestReleaseIsVerifiedAndInstalledByTheStagedHelper() {
    let world = InstallWorld()
    world.installGH(latestTag: "v1.4.0")
    world.publish(version: "1.4.0")
    let ran = world.install()
    #expect(ran.status == 0, "\(ran.text)")
    #expect(world.installedVersion() == "1.4.0")
    #expect(ran.out.contains("SHA-256 ok") && ran.out.contains("bundle ok (1.4.0)"))
    let calls = (try? String(contentsOfFile: world.ghLog, encoding: .utf8)) ?? ""
    #expect(calls.contains("api repos/taisei1989/gnome/releases/latest"))
    #expect(
      calls.contains(
        "release download v1.4.0 --repo taisei1989/gnome --pattern Gnome-1.4.0.zip --pattern SHA256SUMS --dir "))
    // the swap is the downloaded bundle's own helper, told to wait for no one and not to open (--no-open)
    let apply = (try? String(contentsOfFile: world.applyLog, encoding: .utf8)) ?? ""
    #expect(apply.contains("app-update apply --staged "))
    #expect(apply.contains("--target \(world.dest)/Gnome.app --wait-pid 0"))
    #expect(!apply.contains("--relaunch"))
  }

  @Test func aSpecificTagAndRepositoryAreHonoured() {
    let world = InstallWorld()
    world.installGH(latestTag: "v9.9.9")
    world.publish(version: "1.2.0")
    let ran = world.install(["--tag", "v1.2.0", "--repo", "acme/widgets"])
    #expect(ran.status == 0, "\(ran.text)")
    #expect(world.installedVersion() == "1.2.0")
    let calls = (try? String(contentsOfFile: world.ghLog, encoding: .utf8)) ?? ""
    #expect(!calls.contains("api "), "an explicit tag needs no lookup")
    #expect(calls.contains("--repo acme/widgets"))
  }

  @Test func aDryRunDownloadsAndChangesNothing() {
    let world = InstallWorld()
    world.installGH(latestTag: "v1.4.0")
    world.publish(version: "1.4.0")
    let ran = world.install(["--dry-run"])
    #expect(ran.status == 0)
    #expect(ran.out.contains("v1.4.0 -> \(world.dest)/Gnome.app"))
    #expect(world.installedVersion() == nil)
    let calls = (try? String(contentsOfFile: world.ghLog, encoding: .utf8)) ?? ""
    #expect(!calls.contains("release download"))
  }

  @Test func aChecksumMismatchInstallsNothingAndLeavesTheOldBundleAlone() throws {
    let world = InstallWorld()
    world.installGH(latestTag: "v1.4.0")
    world.bundle(at: world.dest + "/Gnome.app", version: "1.3.0")
    try Data().write(to: URL(fileURLWithPath: world.dest + "/Gnome.app/Contents/KEEP-ME"))
    world.publish(version: "1.4.0", corruptSums: true)
    let ran = world.install()
    #expect(ran.status == 1)
    #expect(ran.err.contains("does not match SHA256SUMS"))
    #expect(world.installedVersion() == "1.3.0")
    #expect(FileManager.default.fileExists(atPath: world.dest + "/Gnome.app/Contents/KEEP-ME"))
    #expect(!FileManager.default.fileExists(atPath: world.applyLog), "the helper never ran")
  }

  @Test func aBundleThatIsNotGnomeOrNotTheReleasedVersionIsRefused() {
    let wrongIdentity = InstallWorld()
    wrongIdentity.installGH()
    wrongIdentity.publish(version: "1.4.0", identifier: "com.example.other")
    let first = wrongIdentity.install()
    #expect(first.status == 1 && first.err.contains("not dev.gnome.app"))
    #expect(wrongIdentity.installedVersion() == nil)

    let wrongVersion = InstallWorld()
    wrongVersion.installGH()
    wrongVersion.publish(version: "1.4.0", bundleVersion: "1.3.0")
    let second = wrongVersion.install()
    #expect(second.status == 1 && second.err.contains("not version 1.4.0"))
    #expect(wrongVersion.installedVersion() == nil)
  }

  @Test func ghProblemsAreExplainedAndNothingIsInstalled() {
    let loggedOut = InstallWorld()
    loggedOut.installGH(failing: true)
    let ran = loggedOut.install()
    #expect(ran.status == 1 && ran.err.contains("gh auth login"))
    #expect(loggedOut.installedVersion() == nil)

    let noRelease = InstallWorld()
    noRelease.installGH(latestTag: nil)
    let missing = noRelease.install()
    #expect(missing.status == 1 && missing.err.contains("has no tag"))
  }

  @Test func argumentsAreChecked() {
    let world = InstallWorld()
    world.installGH()
    #expect(world.install(["--bogus"]).status == 2)
    #expect(world.install(["--tag"]).status == 2)
    let badRepo = world.install(["--repo", "-evil/x"])
    #expect(badRepo.status == 1 && badRepo.err.contains("not an owner/name"))
    let badTag = world.install(["--tag", "latest"])
    #expect(badTag.status == 1 && badTag.err.contains("not vX.Y.Z"))
    let relative = run(
      "/bin/sh", ["scripts/install-app.sh", "--dest", "relative/dir", "--dry-run"], in: repositoryRoot,
      environment: ["HOME": world.home])
    #expect(relative.status == 1 && relative.err.contains("absolute"))
  }
}
