// The check half of the updater: `gh api repos/<slug>/releases/latest` -> `UpdateOffer`. The release JSON is a wire
// type: it is parsed here (through JSCompat, like every other JSON in this module) and only the domain `UpdateOffer`
// leaves. Also the one place that runs `gh` and turns its failures into `UpdateErrorCode`s.

internal import Darwin
internal import Foundation
internal import JSCompat

/// What a `gh` run produced, or why it did not run.
struct GHRun: Sendable {
  let status: Int32
  let stdout: String
  let stderr: String
}

extension AppUpdater {
  /// The newest published release, if it is newer than `current`. A draft, a pre-release, a tag that is not `vX.Y.Z` and
  /// a release that is not newer all read as `.upToDate`. Throws `no_release` when the newest release is newer but its
  /// archive or checksums are not attached (yet).
  public func check(current: MCPVersion = .current) throws(UpdateError) -> UpdateCheck {
    log.write("check", "latest release of \(configuration.repository), running \(current)")
    guard let offer = try latestOffer() else {
      log.write("check", "no usable release (draft, pre-release or a tag that is not vX.Y.Z): up to date")
      return .upToDate(current.description)
    }
    guard let version = MCPVersion(offer.version), version > current else {
      log.write("check", "latest is \(offer.version): up to date")
      return .upToDate(current.description)
    }
    try requireAssets(of: offer)
    log.write("check", "update available: \(offer.version)")
    return .available(offer)
  }

  /// The newest release as an offer, newer or not (nil: nothing usable). `fetch` uses it to download any release.
  public func latestOffer() throws(UpdateError) -> UpdateOffer? {
    try offer(endpoint: "releases/latest")
  }

  /// A specific release by version (`releases/tags/v<x>`); `no_release` when there is none.
  public func offer(version: MCPVersion) throws(UpdateError) -> UpdateOffer {
    guard let offer = try offer(endpoint: "releases/tags/v\(version)") else {
      throw UpdateError(.noRelease, "release v\(version) is a draft or a pre-release")
    }
    return offer
  }

  private func offer(endpoint: String) throws(UpdateError) -> UpdateOffer? {
    let repository = try validatedRepository()
    let run = try gh(["api", "repos/\(repository)/\(endpoint)"], timeout: configuration.timeouts.check)
    guard let release = ReleaseWire.parse(run.stdout) else {
      throw UpdateError(
        .noRelease, "GitHub answered `gh api repos/\(repository)/\(endpoint)` with something that is not a release")
    }
    if release.isDraft || release.isPrerelease { return nil }
    guard let version = ReleaseTag.version(ofTag: release.tag) else {
      log.write("check", "ignoring tag \(release.tag)")
      return nil
    }
    let offer = UpdateOffer(
      version: version.description, tag: release.tag, notes: release.notes, published: release.published,
      assets: release.assets)
    return offer
  }

  /// The archive and the checksums must be attached: a release that is still being uploaded is `no_release` until they are.
  func requireAssets(of offer: UpdateOffer) throws(UpdateError) {
    for name in [offer.archiveName, UpdateOffer.checksumsName] where !offer.assets.contains(name) {
      throw UpdateError(
        .noRelease, "release \(offer.tag) has no \(name) attached (assets: \(offer.assets.joined(separator: ", ")))")
    }
  }

  // MARK: gh

  func validatedRepository() throws(UpdateError) -> String {
    guard UpdateConfiguration.isValidRepository(configuration.repository) else {
      throw UpdateError(.noRelease, "`\(configuration.repository)` is not an owner/name repository")
    }
    return configuration.repository
  }

  /// `gh <arguments>` with an explicit PATH (`toolDirectories`, then `$PATH`), no prompts, no colours, no stdin. A failure
  /// is classified into an `UpdateErrorCode` from its stderr; the command line goes to the log either way.
  func gh(_ arguments: [String], timeout: Double) throws(UpdateError) -> GHRun {
    guard let executable = findTool("gh") else {
      let searched = configuration.searchDirectories.joined(separator: ":")
      log.write("gh", "gh not found in \(searched)")
      throw UpdateError(
        .ghNotFound, "the `gh` command was not found (looked in \(searched)); install it with `brew install gh`")
    }
    let environment = Spawner.environment(
      overrides: [
        "PATH": configuration.searchDirectories.joined(separator: ":"), "GH_PROMPT_DISABLED": "1", "NO_COLOR": "1",
        "GH_NO_UPDATE_NOTIFIER": "1", "GH_SPINNER_DISABLED": "1", "GH_PAGER": "cat",
      ], base: configuration.environment)
    let command = (["gh"] + arguments).joined(separator: " ")
    let result: SpawnResult
    do throws(InstallError) {
      result = try Spawner.run(executable, arguments, environment: environment, timeout: timeout)
    } catch {
      log.write("gh", "\(command): \(error.message)")
      throw UpdateError(.ghNotFound, "could not start `\(executable)`: \(error.message)")
    }
    if result.timedOut {
      log.write("gh", "\(command): timed out after \(Int(timeout)) s")
      throw UpdateError(.network, "`\(command)` did not finish within \(Int(timeout)) s")
    }
    guard result.status == 0 else {
      let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
      log.write("gh", "\(command): exit \(result.status): \(stderr)")
      throw Self.classify(command: command, stderr: stderr, status: result.status)
    }
    log.write("gh", "\(command): ok")
    return GHRun(status: result.status, stdout: result.stdout, stderr: result.stderr)
  }

  /// The first executable file named `name` in `toolDirectories`, then in `$PATH`.
  func findTool(_ name: String) -> String? {
    for directory in configuration.searchDirectories where !directory.isEmpty {
      let candidate = Files.join(directory, name)
      if FileManager.default.isExecutableFile(atPath: candidate) && !Files.isDirectory(candidate) { return candidate }
    }
    return nil
  }

  /// A failed `gh` is a login problem, a missing release, or (everything else) the network. The words are the ones `gh`
  /// prints; the same matching as the link-title resolver's `gh_not_logged_in` / `gh_not_found`.
  static func classify(command: String, stderr: String, status: Int32) -> UpdateError {
    let text = stderr.lowercased()
    func has(_ needles: String...) -> Bool { needles.contains { text.contains($0) } }
    let detail = "`\(command)` failed (exit \(status)): \(stderr.isEmpty ? "no output" : stderr)"
    if has("gh auth login", "not logged in", "gh_token", "bad credentials", "http 401", "authentication") {
      return UpdateError(.ghNotLoggedIn, detail)
    }
    if has("http 404", "not found") { return UpdateError(.noRelease, detail) }
    return UpdateError(.network, detail)
  }
}

// MARK: - The wire

/// The fields of a GitHub release this module reads (`GET /repos/{owner}/{repo}/releases/latest`). Internal: the app and
/// the CLI see `UpdateOffer`.
struct ReleaseWire: Sendable, Equatable {
  let tag: String
  let notes: String
  let published: Date?
  let assets: [String]
  let isDraft: Bool
  let isPrerelease: Bool

  static func parse(_ text: String) -> ReleaseWire? {
    guard let root = JSONText.parse(text), let tag = root.member("tag_name")?.text, !tag.isEmpty else { return nil }
    let assets = (root.member("assets")?.arrayValue ?? []).compactMap { $0.member("name")?.text }
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return ReleaseWire(
      tag: tag, notes: root.member("body")?.text ?? "",
      published: root.member("published_at")?.text.flatMap { formatter.date(from: $0) }, assets: assets,
      isDraft: root.member("draft")?.boolValue ?? false, isPrerelease: root.member("prerelease")?.boolValue ?? false)
  }
}
