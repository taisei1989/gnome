// App updates (ADR 0003): find a newer Gnome release on GitHub, download and verify it, and swap it in for the running
// app. UI-free and synchronous like the rest of this module: the app calls it from a `@concurrent` function, `gnome-mcp
// app-update` calls it directly.
//
// Transport is the user's own `gh` (Gnome stores no token). `gh` is spawned through this
// module's `Spawner` (explicit argv, explicit PATH, a timeout, no shell): `GnomeIntegrations.ProcessRunner` is the same
// idea, but this module must not depend on it (the `gnome-mcp` binary links `GnomeInstall` and must not link the
// integrations).
//
// Files: this file = public values, errors, configuration, eligibility. UpdateCheck.swift = `gh api .../releases/latest`
// and the wire parse (internal types). UpdateStaging.swift = `gh release download`, SHA-256, `ditto -x -k`, bundle
// validation. UpdateApply.swift = the swap with rollback and the detached launch. UpdateLog.swift = update.log.
//
// Layout (outside the data contract):
//   ~/Library/Caches/dev.gnome.app/Updates/<x>/Gnome.app    the staged, validated bundle (download/ is removed after)
//   ~/Library/Logs/Gnome/update.log                         one line per step, check through apply
//   <target>/../Gnome.app.old-<stamp>                       the replaced bundle, until the new one is in and launched
//
// MARK: Usage
//
//   let updater = AppUpdater(.standard(home: home))                        // repository taisei1989/gnome
//   switch try updater.check(current: .current) {                           // gh api repos/<slug>/releases/latest
//   case .upToDate(let version): ...
//   case .available(let offer):                                            // offer.version, offer.notes, offer.published
//     let staged = try updater.fetch(offer)                                // gh release download, SHA-256, ditto, codesign
//     try updater.launchApply(staged, target: bundlePath, waitingFor: getpid())   // staged helper, detached; then quit
//   }
//   // the staged helper (gnome-mcp app-update apply ...) calls this once the app has exited:
//   try updater.apply(ApplyRequest(staged: s, target: t, waitPID: pid, relaunch: true))
//   // eligibility: install only a Release build that lives in /Applications or ~/Applications
//   switch AppUpdater.eligibility(bundlePath: path, home: home, isReleaseBuild: true) { case .eligible: ...; case .blocked(let why): ... }
//
// HARD RULE for tests and agents developing here: a fake `gh` script on a temp search path, fake bundles, temp targets.
// Never the real `~/Applications/Gnome.app`, never a real release.

internal import Darwin
public import Foundation

/// The version a release offers and what to show about it. Built from the GitHub release JSON, which never leaves this
/// module (wire types are internal).
public struct UpdateOffer: Sendable, Equatable {
  /// `1.0.1`
  public let version: String
  /// `v1.0.1`
  public let tag: String
  /// The release body (Markdown), shown as plain text; empty when the release has none.
  public let notes: String
  /// When GitHub published it; nil when the field is absent or unreadable.
  public let published: Date?
  /// Names of the attached assets.
  public let assets: [String]

  public init(version: String, tag: String, notes: String, published: Date?, assets: [String]) {
    self.version = version
    self.tag = tag
    self.notes = notes
    self.published = published
    self.assets = assets
  }

  /// `Gnome-1.0.1.zip`
  public var archiveName: String { "Gnome-\(version).zip" }
  public static let checksumsName = "SHA256SUMS"
}

public enum UpdateCheck: Sendable, Equatable {
  /// No release newer than the running version (its version is carried).
  case upToDate(String)
  case available(UpdateOffer)
}

/// Every way an update step can fail. The raw values are the persisted/printed codes (`gnome-mcp app-update --json`,
/// `GnomeModel.L10n.updateFailure`).
public enum UpdateErrorCode: String, Sendable, CaseIterable {
  case ghNotFound = "gh_not_found"
  case ghNotLoggedIn = "gh_not_logged_in"
  case noRelease = "no_release"
  case network
  case checksumMismatch = "checksum_mismatch"
  case invalidBundle = "invalid_bundle"
  /// Running from a build directory (or a Debug build): updates are disabled with an explanation.
  case notInstalled = "not_installed"
  case applyFailed = "apply_failed"
}

public struct UpdateError: Error, Sendable, Equatable, CustomStringConvertible {
  public let code: UpdateErrorCode
  /// What was being done and what went wrong, in English (for the log and the terminal).
  public let detail: String

  public init(_ code: UpdateErrorCode, _ detail: String) {
    self.code = code
    self.detail = detail
  }

  public var message: String { "\(code.rawValue): \(detail)" }
  public var description: String { message }
}

/// Where the update machinery looks and writes. Every path derives from `home`, so tests run on a temp home.
public struct UpdateConfiguration: Sendable {
  /// `owner/name`; the Info.plist key `GnomeUpdateRepository` in the app, `--repo` on the command line.
  public var repository: String
  public var home: String
  /// The environment children start from (PATH is replaced by `searchDirectories`).
  public var environment: [String: String]
  /// Searched before `$PATH` for `gh` (a GUI app's PATH does not reach Homebrew). Tests pass their own so a developer's
  /// real `gh` is never run.
  public var toolDirectories: [String]
  /// `~/Library/Caches/dev.gnome.app/Updates`
  public var stagingRoot: String
  /// `~/Library/Logs/Gnome/update.log`
  public var logFile: String
  public var timeouts = Timeouts()

  public struct Timeouts: Sendable {
    public var check: Double = 30
    public var download: Double = 600
    public var tool: Double = 120
    /// How long `apply` waits for the app to exit.
    public var quit: Double = 60
    public init() {}
  }

  public static let defaultRepository = "taisei1989/gnome"

  public static func standard(
    home: String, repository: String = defaultRepository,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> UpdateConfiguration {
    var root = home
    while root.count > 1 && root.hasSuffix("/") { root.removeLast() }
    return UpdateConfiguration(
      repository: repository, home: root, environment: environment,
      toolDirectories: [root + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"],
      stagingRoot: root + "/Library/Caches/dev.gnome.app/Updates", logFile: root + "/Library/Logs/Gnome/update.log")
  }

  /// The directories searched for a bare tool name: `toolDirectories`, then every entry of PATH.
  var searchDirectories: [String] {
    toolDirectories
      + (environment["PATH"] ?? "").split(separator: ":", omittingEmptySubsequences: true).map(String.init)
  }

  /// `owner/name` with nothing a command line could misread (no leading dash, no extra slash).
  static func isValidRepository(_ slug: String) -> Bool {
    let parts = slug.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 2 else { return false }
    return parts.allSatisfy { part in
      !part.isEmpty && part.first != "-" && part.first != "."
        && part.utf8.allSatisfy { byte in
          (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
            || byte == 0x2D || byte == 0x5F || byte == 0x2E
        }
    }
  }
}

/// Whether the running bundle may be replaced by an update.
public enum UpdateEligibility: Sendable, Equatable {
  case eligible
  case blocked(Reason)

  public enum Reason: Sendable, Equatable {
    /// A Debug build (the dev board): it can check but never installs.
    case debugBuild
    /// Not directly inside `/Applications` or `~/Applications` (a build directory, a disk image, a download folder).
    case notInApplications(path: String)
    /// The folder that holds the bundle is not writable by this user.
    case notWritable(folder: String)
  }

  public var isEligible: Bool { self == .eligible }
}

extension AppUpdater {
  /// Install only a Release build whose bundle sits directly in `/Applications` or `<home>/Applications` (symlinks
  /// resolved), in a folder this user can write.
  public static func eligibility(bundlePath: String, home: String, isReleaseBuild: Bool) -> UpdateEligibility {
    guard isReleaseBuild else { return .blocked(.debugBuild) }
    let bundle = URL(fileURLWithPath: bundlePath).resolvingSymlinksInPath()
    let folder = bundle.deletingLastPathComponent().path
    let allowed = ["/Applications", URL(fileURLWithPath: home + "/Applications").resolvingSymlinksInPath().path]
    guard bundle.pathExtension == "app", allowed.contains(folder) else {
      return .blocked(.notInApplications(path: bundle.path))
    }
    guard Darwin.access(folder, W_OK) == 0 else { return .blocked(.notWritable(folder: folder)) }
    return .eligible
  }
}

/// What `apply` is asked to do. Built from `gnome-mcp app-update apply` flags.
public struct ApplyRequest: Sendable, Equatable {
  /// The validated `Gnome.app` to move in.
  public var staged: String
  /// The bundle to replace (or create).
  public var target: String
  /// The app's pid: `apply` starts only once it is gone. nil or 0: do not wait.
  public var waitPID: Int32?
  /// Open the target when done (and the old one again after a rollback).
  public var relaunch: Bool

  public init(staged: String, target: String, waitPID: Int32? = nil, relaunch: Bool = false) {
    self.staged = staged
    self.target = target
    self.waitPID = waitPID
    self.relaunch = relaunch
  }
}

public struct ApplyOutcome: Sendable, Equatable {
  /// The version now at `target`, read from its Info.plist.
  public let installedVersion: String?
  /// The version that was replaced; nil for a fresh install.
  public let replacedVersion: String?
  public let relaunched: Bool
}

/// A validated bundle waiting to be applied.
public struct StagedUpdate: Sendable, Equatable {
  public let version: String
  /// `<staging>/Gnome.app`
  public let bundlePath: String
  /// `<staging>`: removed after a successful apply.
  public let directory: String
}

/// What `download` left behind: the archive and its checksums, not yet trusted.
public struct DownloadedUpdate: Sendable, Equatable {
  public let offer: UpdateOffer
  public let directory: String
  let archive: String
  let checksums: String
}

public struct AppUpdater: Sendable {
  public let configuration: UpdateConfiguration
  let log: UpdateLog

  public init(_ configuration: UpdateConfiguration) {
    self.configuration = configuration
    log = UpdateLog(path: configuration.logFile)
  }

  /// `~/Library/Caches/dev.gnome.app/Updates/<x>`
  public func stagingDirectory(for version: String) -> String {
    Files.join(configuration.stagingRoot, version)
  }
}

// MARK: - Versions

enum ReleaseTag {
  /// `v1.2.3` and nothing else: a pre-release tag (`v1.2.3-rc1`), a tag without the `v` or a 4-part number is ignored.
  static func version(ofTag tag: String) -> MCPVersion? {
    guard tag.hasPrefix("v") else { return nil }
    let parts = tag.dropFirst().split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 3 else { return nil }
    for part in parts {
      guard !part.isEmpty, part.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return nil }
      if part.count > 1 && part.first == "0" { return nil }
    }
    return MCPVersion(String(tag.dropFirst()))
  }
}
