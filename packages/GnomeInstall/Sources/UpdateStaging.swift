// The fetch half of the updater, in two steps so the app can show each phase: `download` (gh release download of the
// archive and SHA256SUMS), then `stage` (SHA-256 against SHA256SUMS, `ditto -x -k`, bundle validation). `fetch` is both.
//
// A bundle is staged only when ALL of this holds: the archive's SHA-256 equals its line in SHA256SUMS; it unpacks to a
// top-level `Gnome.app` that is a real directory; its Info.plist says CFBundleIdentifier `dev.gnome.app` and
// CFBundleShortVersionString == the offered version; `codesign --verify --deep --strict` passes; and the embedded
// `Contents/Helpers/gnome-mcp --version` prints that version. The SHA-256 comes from the same authenticated release, so
// it is an integrity check, not authenticity (ADR 0003, tradeoffs).

internal import CryptoKit
internal import Darwin
internal import Foundation

enum AppBundle {
  static let identifier = "dev.gnome.app"
  static let name = "Gnome.app"
  static let helperRelativePath = "Contents/Helpers/gnome-mcp"

  /// A string value of `Contents/Info.plist` (nil when the file or the key is missing).
  static func info(_ bundle: String, _ key: String) -> String? {
    guard let data = FileManager.default.contents(atPath: Files.join(bundle, "Contents/Info.plist")),
      let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
    else { return nil }
    return plist[key] as? String
  }

  static func version(of bundle: String) -> String? { info(bundle, "CFBundleShortVersionString") }
}

extension AppUpdater {
  /// Fetch and validate in one go: what `gnome-mcp app-update fetch` does. `directory` defaults to
  /// `~/Library/Caches/dev.gnome.app/Updates/<x>`.
  public func fetch(_ offer: UpdateOffer, into directory: String? = nil) throws(UpdateError) -> StagedUpdate {
    try stage(try download(offer, into: directory))
  }

  /// `gh release download <tag> --pattern Gnome-<x>.zip --pattern SHA256SUMS`: into `<directory>/download`, after
  /// clearing what an earlier attempt left in `<directory>`.
  public func download(_ offer: UpdateOffer, into directory: String? = nil) throws(UpdateError) -> DownloadedUpdate {
    let repository = try validatedRepository()
    try requireAssets(of: offer)
    let staging = directory ?? stagingDirectory(for: offer.version)
    let target = Files.join(staging, "download")
    log.write("download", "\(offer.tag) into \(staging)")
    try io { () throws(InstallError) in
      try Files.makeDirectory(staging, mode: 0o700)
      for stale in [target, Files.join(staging, AppBundle.name)] where Files.exists(stale) {
        try Files.remove(stale)
      }
      try Files.makeDirectory(target, mode: 0o700)
    }
    _ = try gh(
      [
        "release", "download", offer.tag, "--repo", repository, "--pattern", offer.archiveName, "--pattern",
        UpdateOffer.checksumsName, "--dir", target, "--clobber",
      ], timeout: configuration.timeouts.download)
    let archive = Files.join(target, offer.archiveName)
    let checksums = Files.join(target, UpdateOffer.checksumsName)
    for path in [archive, checksums] where !Files.exists(path) {
      throw UpdateError(
        .noRelease, "`gh release download` finished but \(Files.lastComponent(path)) is not in \(target)")
    }
    return DownloadedUpdate(offer: offer, directory: staging, archive: archive, checksums: checksums)
  }

  /// Verify the archive against SHA256SUMS, unpack it to `<directory>/Gnome.app` and validate the bundle. On success the
  /// downloaded files are removed; on failure the unpacked bundle is.
  public func stage(_ download: DownloadedUpdate) throws(UpdateError) -> StagedUpdate {
    do {
      return try verifyAndUnpack(download)
    } catch {
      // A download that failed verification is not kept: the next attempt starts clean, and nothing unverified lingers.
      try? Files.remove(Files.join(download.directory, "download"))
      throw error
    }
  }

  private func verifyAndUnpack(_ download: DownloadedUpdate) throws(UpdateError) -> StagedUpdate {
    let offer = download.offer
    let bundle = Files.join(download.directory, AppBundle.name)

    log.write("verify", "SHA-256 of \(offer.archiveName)")
    let expected = try Self.expectedChecksum(of: offer.archiveName, in: download.checksums)
    let actual: String
    do throws(InstallError) {
      actual = try Digest.sha256Hex(ofFile: download.archive)
    } catch {
      throw UpdateError(.checksumMismatch, "cannot read \(download.archive): \(error.message)")
    }
    guard actual == expected else {
      log.write("verify", "MISMATCH expected \(expected) got \(actual)")
      throw UpdateError(
        .checksumMismatch, "\(offer.archiveName) has SHA-256 \(actual); SHA256SUMS says \(expected)")
    }

    log.write("verify", "unpacking with ditto")
    let unpack = try tool(
      "/usr/bin/ditto", ["-x", "-k", download.archive, download.directory], timeout: configuration.timeouts.tool,
      failure: .invalidBundle)
    guard unpack.status == 0 else {
      throw UpdateError(.invalidBundle, "`ditto -x -k` failed (exit \(unpack.status)): \(unpack.stderr)")
    }
    do {
      try validate(bundle: bundle, version: offer.version)
    } catch {
      try? Files.remove(bundle)
      throw error
    }
    try? Files.remove(Files.join(download.directory, "download"))
    log.write("verify", "staged \(bundle)")
    return StagedUpdate(version: offer.version, bundlePath: bundle, directory: download.directory)
  }

  /// The checks of the header comment on an unpacked bundle. `version` nil skips the version comparisons (an `apply` of a
  /// bundle someone else staged only insists on the identity).
  func validate(bundle: String, version: String?) throws(UpdateError) {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: bundle, isDirectory: &isDirectory), isDirectory.boolValue,
      !Files.isSymlink(bundle)
    else {
      throw UpdateError(.invalidBundle, "the archive did not unpack to a \(AppBundle.name) directory at \(bundle)")
    }
    guard let identifier = AppBundle.info(bundle, "CFBundleIdentifier") else {
      throw UpdateError(.invalidBundle, "\(bundle)/Contents/Info.plist is missing or has no CFBundleIdentifier")
    }
    guard identifier == AppBundle.identifier else {
      throw UpdateError(.invalidBundle, "CFBundleIdentifier is \(identifier), expected \(AppBundle.identifier)")
    }
    guard let version else { return }
    let shown = AppBundle.version(of: bundle) ?? "none"
    guard shown == version else {
      throw UpdateError(.invalidBundle, "CFBundleShortVersionString is \(shown), the release is \(version)")
    }
    let sign = try tool(
      "/usr/bin/codesign", ["--verify", "--deep", "--strict", bundle], timeout: configuration.timeouts.tool,
      failure: .invalidBundle)
    guard sign.status == 0 else {
      throw UpdateError(
        .invalidBundle,
        "`codesign --verify --deep --strict` failed (exit \(sign.status)): \(sign.stderr.trimmingCharacters(in: .whitespacesAndNewlines))"
      )
    }
    let helper = Files.join(bundle, AppBundle.helperRelativePath)
    guard FileManager.default.isExecutableFile(atPath: helper) else {
      throw UpdateError(.invalidBundle, "the bundle has no executable \(AppBundle.helperRelativePath)")
    }
    let run = try tool(helper, ["--version"], timeout: 30, failure: .invalidBundle)
    let printed = run.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    guard run.status == 0, printed == version else {
      throw UpdateError(
        .invalidBundle,
        "the embedded gnome-mcp `--version` exited \(run.status) and printed `\(printed)`, expected \(version)")
    }
  }

  /// The hex digest `SHA256SUMS` lists for `name`: `<64 hex>  <name>` or `<64 hex> *<name>` per line (what `shasum -a 256`
  /// writes), the name optionally prefixed `./`.
  static func expectedChecksum(of name: String, in file: String) throws(UpdateError) -> String {
    guard let data = FileManager.default.contents(atPath: file) else {
      throw UpdateError(.checksumMismatch, "cannot read \(file)")
    }
    for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
      let parts = line.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" })
      guard parts.count == 2, parts[0].count == 64, parts[0].utf8.allSatisfy(isHexDigit) else { continue }
      var listed = parts[1].drop { $0 == " " || $0 == "\t" || $0 == "*" }
      if listed.hasPrefix("./") { listed = listed.dropFirst(2) }
      if listed == name { return parts[0].lowercased() }
    }
    throw UpdateError(.checksumMismatch, "SHA256SUMS lists no \(name)")
  }

  private static func isHexDigit(_ byte: UInt8) -> Bool {
    (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x46) || (byte >= 0x61 && byte <= 0x66)
  }

  // MARK: helpers

  /// A system tool with explicit argv and a minimal explicit environment (no `gh` search path, no inherited state).
  func tool(_ executable: String, _ arguments: [String], timeout: Double, failure code: UpdateErrorCode)
    throws(UpdateError) -> SpawnResult
  {
    let environment = Spawner.environment(
      overrides: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"], base: ["HOME": configuration.home])
    let result: SpawnResult
    do throws(InstallError) {
      result = try Spawner.run(executable, arguments, environment: environment, timeout: timeout)
    } catch {
      throw UpdateError(code, "could not run `\(executable)`: \(error.message)")
    }
    if result.timedOut {
      let command = ([Files.lastComponent(executable)] + arguments).joined(separator: " ")
      throw UpdateError(code, "`\(command)` did not finish within \(Int(timeout)) s")
    }
    return result
  }

  /// A file-system step of the updater: an `InstallError` becomes `apply_failed`.
  func io<T>(_ body: () throws(InstallError) -> T) throws(UpdateError) -> T {
    do throws(InstallError) {
      return try body()
    } catch {
      throw UpdateError(.applyFailed, error.message)
    }
  }
}

// MARK: - SHA-256 of a file, and removal

extension Digest {
  /// The full SHA-256 of a file as 64 lowercase hex digits, read in 1 MiB chunks (an archive is tens of megabytes).
  static func sha256Hex(ofFile path: String) throws(InstallError) -> String {
    guard let handle = FileHandle(forReadingAtPath: path) else { throw .binaryNotFound(path) }
    defer { try? handle.close() }
    var hasher = SHA256()
    while true {
      let chunk: Data
      do {
        chunk = try handle.read(upToCount: 1 << 20) ?? Data()
      } catch {
        throw .io("cannot read \(path): \(error.localizedDescription)")
      }
      if chunk.isEmpty { break }
      hasher.update(data: chunk)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }
}

extension Files {
  /// Remove a file or a whole directory tree; nothing there is fine.
  static func remove(_ path: String) throws(InstallError) {
    guard exists(path) || isSymlink(path) else { return }
    do {
      try FileManager.default.removeItem(atPath: path)
    } catch {
      throw .io("cannot remove \(path): \(error.localizedDescription)")
    }
  }
}
