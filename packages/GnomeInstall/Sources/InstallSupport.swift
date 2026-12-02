// Small shared pieces of GnomeInstall: the error type, byte-level file helpers (atomic write, backups, symlink flip),
// SHA-256, and JSON conveniences over JSCompat. Nothing here knows about agents or the board.

internal import CryptoKit
internal import Darwin
internal import Foundation
internal import JSCompat

/// Every way an install verb can fail. The message is what the human reads (`gnome-mcp` prints it verbatim), so it
/// names the path or command involved and, when a backup exists, where it is.
public enum InstallError: Error, Sendable, Equatable, CustomStringConvertible {
  case binaryNotFound(String)
  case notInstalled(String)
  case installVerificationFailed(binary: String, reason: String)
  case foreignFileAtStablePath(String)
  case corruptState(path: String, reason: String)
  case nothingToRollBackTo
  case unknownVersion(String)
  case agentCLINotFound(String)
  case spawnFailed(command: String, reason: String)
  case commandFailed(command: String, detail: String)
  case unparseableConfig(path: String, reason: String)
  case refusesToOverwrite(agent: String, entry: String)
  case registrationVerificationFailed(agent: String, differences: [String], backup: String?)
  case nothingRecorded(agent: String)
  case unknownAgent(String)
  case unknownHookAgent(String)
  case lockBusy(path: String, holder: Int32?)
  case io(String)

  public var description: String { message }

  public var message: String {
    switch self {
    case .binaryNotFound(let path): "binary not found or not readable: \(path)"
    case .notInstalled(let path):
      "\(path) is not an installed gnome-mcp (run `gnome-mcp install` first)"
    case .installVerificationFailed(let binary, let reason):
      "the copy at \(binary) failed verification, the stable symlink was not changed: \(reason)"
    case .foreignFileAtStablePath(let path):
      "\(path) exists and is not a symlink; refusing to replace it (move it away and run install again)"
    case .corruptState(let path, let reason): "cannot read \(path): \(reason)"
    case .nothingToRollBackTo: "nothing to roll back to: install-state.json records no previous version"
    case .unknownVersion(let sha): "no installed version \(sha) under versions/"
    case .agentCLINotFound(let name):
      "the `\(name)` command was not found (looked in PATH, ~/.local/bin, /opt/homebrew/bin, /usr/local/bin)"
    case .spawnFailed(let command, let reason): "could not start `\(command)`: \(reason)"
    case .commandFailed(let command, let detail): "`\(command)` failed: \(detail)"
    case .unparseableConfig(let path, let reason): "cannot parse \(path): \(reason)"
    case .refusesToOverwrite(let agent, let entry):
      "\(agent) already has a `taskboard` entry that is neither the node server nor gnome-mcp (\(entry)); "
        + "pass --force to replace it"
    case .registrationVerificationFailed(let agent, let differences, let backup):
      "\(agent): verification after the edit failed: \(differences.joined(separator: "; "))"
        + (backup.map { ". Config backup: \($0)" } ?? "")
    case .nothingRecorded(let agent):
      "\(agent): install-state.json records no previous entry to restore (was it registered with `gnome-mcp register`?)"
    case .unknownAgent(let spec): "unknown agent `\(spec)` (use claude, claude:<dir>, codex or all)"
    case .unknownHookAgent(let spec):
      "unknown agent `\(spec)` (use claude, claude:<dir>, codex, codex:<home>, antigravity, antigravity:<dir> or all; a directory is absolute or starts with ~/)"
    case .lockBusy(let path, let holder):
      "another gnome-mcp install, register, unregister or rollback"
        + (holder.map { " (pid \($0))" } ?? "")
        + " is running (lock \(path)); wait for it, or if none is running remove \(path)"
    case .io(let detail): detail
    }
  }
}

// MARK: - SHA-256

enum Digest {
  static func sha256Hex(_ bytes: some DataProtocol) -> String {
    SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
  }

  /// `sha12(ofFile:)`, or nil when the file is missing.
  static func sha12OrNil(ofFile path: String) -> String? {
    try? sha12(ofFile: path)
  }

  /// First 12 hex digits of the SHA-256 of a file: the content address of an installed version.
  static func sha12(ofFile path: String) throws(InstallError) -> String {
    guard let data = FileManager.default.contents(atPath: path) else { throw .binaryNotFound(path) }
    return String(sha256Hex(data).prefix(12))
  }
}

// MARK: - Files

enum Files {
  static func read(_ path: String) -> Data? { FileManager.default.contents(atPath: path) }

  static func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

  static func isDirectory(_ path: String) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
  }

  /// True for a symlink itself (dangling or not), without following it.
  static func isSymlink(_ path: String) -> Bool {
    (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil
  }

  static func makeDirectory(_ path: String, mode: Int = 0o755) throws(InstallError) {
    do {
      try FileManager.default.createDirectory(
        atPath: path, withIntermediateDirectories: true, attributes: [.posixPermissions: mode])
    } catch {
      throw .io("cannot create \(path): \(error.localizedDescription)")
    }
  }

  /// Write `data` to `path` atomically (tmp file in the same directory + rename), with `mode`. `check` runs after the
  /// tmp file is complete and immediately before the rename; when it throws, nothing is renamed and the tmp file goes.
  static func writeAtomically(
    _ data: Data, to path: String, mode: Int = 0o600, check: (() throws(InstallError) -> Void)? = nil
  ) throws(InstallError) {
    let tmp = path + ".tmp-" + UUID().uuidString.prefix(8)
    guard FileManager.default.createFile(atPath: tmp, contents: data, attributes: [.posixPermissions: mode]) else {
      throw .io("cannot write \(tmp)")
    }
    if let check {
      do throws(InstallError) {
        try check()
      } catch {
        try? FileManager.default.removeItem(atPath: tmp)
        throw error
      }
    }
    if Darwin.rename(tmp, path) != 0 {
      let reason = String(cString: strerror(errno))
      try? FileManager.default.removeItem(atPath: tmp)
      throw .io("cannot move \(tmp) to \(path): \(reason)")
    }
  }

  /// Replace the file at `path` with `data`, atomically (tmp file beside it, then rename), the way an editor that cares
  /// would: a symlinked `path` is followed so the link stays a link and the edit lands in its target, the target's mode
  /// is kept (`defaultMode` for a new file), and nothing is written when the file is no longer `original` (nil: still
  /// absent), which means another process wrote it since it was read. The file is read once more after the new bytes are
  /// staged and immediately before the rename, so the window another writer can fall into is the rename's own, not the
  /// whole edit. (No lock a foreign editor would honour exists: that last gap cannot be closed.) `beforeRename` runs
  /// between the staging and that last read; tests use it to write the file at the worst moment.
  static func replaceContents(
    of path: String, expecting original: Data?, with data: Data, defaultMode: Int = 0o600,
    beforeRename: (@Sendable () -> Void)? = nil
  ) throws(InstallError) {
    var target = path
    if isSymlink(path) {
      guard let real = realpath(path, nil) else { throw .io("\(path) is a symlink to a file that does not exist") }
      defer { free(real) }
      target = String(cString: real)
    }
    func unchanged() throws(InstallError) {
      guard read(target) == original else {
        throw .io("\(target) changed while gnome-mcp was editing it; nothing was written (run the command again)")
      }
    }
    try unchanged()
    let mode = ((try? FileManager.default.attributesOfItem(atPath: target)[.posixPermissions]) as? Int) ?? defaultMode
    try makeDirectory(parent(target))
    try writeAtomically(
      data, to: target, mode: mode,
      check: { () throws(InstallError) in
        beforeRename?()
        try unchanged()
      })
  }

  /// Atomically point `link` at `destination` (symlink to a tmp name, then rename over `link`).
  static func flipSymlink(_ link: String, to destination: String) throws(InstallError) {
    let tmp = link + ".tmp-" + UUID().uuidString.prefix(8)
    do {
      try FileManager.default.createSymbolicLink(atPath: tmp, withDestinationPath: destination)
    } catch {
      throw .io("cannot create \(tmp): \(error.localizedDescription)")
    }
    if Darwin.rename(tmp, link) != 0 {
      let reason = String(cString: strerror(errno))
      try? FileManager.default.removeItem(atPath: tmp)
      throw .io("cannot replace \(link): \(reason)")
    }
  }

  static func lastComponent(_ path: String) -> String { (path as NSString).lastPathComponent }

  static func parent(_ path: String) -> String { (path as NSString).deletingLastPathComponent }

  /// `dir/name`, collapsing nothing else (paths here are always absolute and normalized).
  static func join(_ directory: String, _ name: String) -> String {
    directory.hasSuffix("/") ? directory + name : directory + "/" + name
  }

  /// The real file behind a possibly-symlinked path (nil when it does not exist).
  static func resolved(_ path: String) -> String? {
    guard FileManager.default.fileExists(atPath: path) else { return nil }
    return URL(fileURLWithPath: path).resolvingSymlinksInPath().path
  }
}

// MARK: - The install lock

/// One mkdir lock in the bin directory for every verb that read-modify-writes `install-state.json`, flips the symlink
/// or prunes versions (`install`, `rollback`, `register`, `unregister --restore`) and for the app's launch-time install.
/// `mkdir` is atomic and works across processes. The holder writes its pid into the lock; a lock whose process is gone,
/// or that is older than `staleAfter`, is broken by renaming it away (only one waiter wins the rename).
enum InstallLock {
  static func withLock<T>(_ layout: InstallLayout, policy: InstallLockPolicy, _ body: () throws -> T) throws -> T {
    let path = Files.join(layout.binDirectory, "install.lock")
    try acquire(path, policy: policy)
    defer { release(path) }
    return try body()
  }

  private static func acquire(_ path: String, policy: InstallLockPolicy) throws(InstallError) {
    try Files.makeDirectory(Files.parent(path))
    let deadline = Date().addingTimeInterval(policy.waitFor)
    while true {
      if Darwin.mkdir(path, 0o700) == 0 {
        try? Data("\(getpid())\n".utf8).write(to: URL(fileURLWithPath: Files.join(path, "owner")))
        return
      }
      guard errno == EEXIST else { throw .io("cannot create \(path): \(String(cString: strerror(errno)))") }
      if isAbandoned(path, staleAfter: policy.staleAfter) {
        let aside = path + ".stale-" + UUID().uuidString.prefix(8)
        if Darwin.rename(path, aside) == 0 { try? FileManager.default.removeItem(atPath: aside) }
        continue
      }
      if Date() >= deadline { throw .lockBusy(path: path, holder: holder(path)) }
      usleep(50_000)
    }
  }

  private static func release(_ path: String) {
    // Our own lock only: if it was broken as stale while we ran, whoever holds it now keeps it.
    guard holder(path) == getpid() else { return }
    try? FileManager.default.removeItem(atPath: path)
  }

  static func holder(_ path: String) -> Int32? {
    guard let data = Files.read(Files.join(path, "owner")) else { return nil }
    return Int32(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
  }

  private static func isAbandoned(_ path: String, staleAfter: Double) -> Bool {
    if let pid = holder(path), pid > 0, kill(pid, 0) != 0, errno == ESRCH { return true }
    guard let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date else {
      return false  // gone between the mkdir and now: the next mkdir decides
    }
    return Date().timeIntervalSince(modified) > staleAfter
  }
}

// MARK: - Backups

enum Backups {
  /// `2026-11-30T12-34-56.789Z`: ISO-8601 UTC with `:` replaced (the name of a directory under `backups/`).
  static func stamp(_ date: Date = Date()) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: date).replacingOccurrences(of: ":", with: "-")
  }

  /// Creates `backups/<ISO>/` (mode 0700; these files hold other servers' secrets) and returns its path. A second
  /// call in the same millisecond gets a `-2`, `-3`, ... suffix.
  static func newDirectory(in backupsDirectory: String) throws(InstallError) -> String {
    try Files.makeDirectory(backupsDirectory, mode: 0o700)
    let base = Files.join(backupsDirectory, stamp())
    var path = base
    var counter = 1
    while Files.exists(path) {
      counter += 1
      path = base + "-\(counter)"
    }
    try Files.makeDirectory(path, mode: 0o700)
    return path
  }

  /// Copy the bytes of `source` to `directory/name` with mode 0600. False when `source` does not exist.
  @discardableResult
  static func copy(_ source: String, into directory: String, as name: String) throws(InstallError) -> Bool {
    guard let data = Files.read(source) else { return false }
    try Files.writeAtomically(data, to: Files.join(directory, name), mode: 0o600)
    return true
  }
}

// MARK: - JSON conveniences (JSCompat)

extension JSONValue {
  static func text(_ string: String) -> JSONValue { .string(JSString(string)) }

  func member(_ key: String) -> JSONValue? { self[JSString(key)] }

  var text: String? { stringValue?.string }

  /// An array whose elements are all strings (nil for any other shape).
  var textArray: [String]? {
    guard let items = arrayValue else { return nil }
    var out: [String] = []
    for item in items {
      guard let s = item.text else { return nil }
      out.append(s)
    }
    return out
  }

  /// Deep equality that ignores the key order of objects (a config rewrite may reorder keys; arrays stay ordered).
  func isEquivalent(to other: JSONValue) -> Bool {
    switch (self, other) {
    case (.object(let a), .object(let b)):
      guard a.count == b.count else { return false }
      for (key, value) in a.entries {
        guard let counterpart = b[key], value.isEquivalent(to: counterpart) else { return false }
      }
      return true
    case (.array(let a), .array(let b)):
      return a.count == b.count && zip(a, b).allSatisfy { $0.isEquivalent(to: $1) }
    default:
      return self == other
    }
  }

  /// An object whose values are all strings (nil for any other shape).
  var textMap: [String: String]? {
    guard let object = objectValue else { return nil }
    var out: [String: String] = [:]
    for (key, value) in object.entries {
      guard let s = value.text else { return nil }
      out[key.string] = s
    }
    return out
  }
}

enum JSONText {
  static func parse(_ bytes: some Collection<UInt8>) -> JSONValue? {
    try? JSON.parse(JSString(utf8Decoding: bytes))
  }

  static func parse(_ text: String) -> JSONValue? {
    try? JSON.parse(JSString(text))
  }

  static func compact(_ value: JSONValue) -> String { JSON.stringify(value).string }

  static func pretty(_ value: JSONValue) -> String { JSON.stringify(value, indent: 2).string }
}
