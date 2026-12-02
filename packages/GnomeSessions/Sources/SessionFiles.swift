// The few file operations the session files need: mkdir -p, atomic tmp+rename writes, appends, mtimes, and the flock
// lock. Everything here lives under `<board dir>/sessions` or `<board dir>/automations/t3-sessions.json`; the board
// itself is only ever written by `TaskboardStore.apply` (R1).

internal import Darwin
internal import Foundation

enum SessionFiles {
  /// `mkdir -p`.
  static func ensureDirectory(_ path: String, mode: mode_t = 0o755) throws {
    var isDirectory: ObjCBool = false
    if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue { return }
    let parent = (path as NSString).deletingLastPathComponent
    if !parent.isEmpty, parent != path { try ensureDirectory(parent, mode: mode) }
    if mkdir(path, mode) != 0 && errno != EEXIST {
      throw SessionError("mkdir \(path): \(String(cString: strerror(errno)))")
    }
  }

  /// The file's bytes (at most `limit`); nil when it does not exist or cannot be read.
  static func read(_ path: String, limit: Int = 16 << 20) -> [UInt8]? {
    let descriptor = open(path, O_RDONLY)
    guard descriptor >= 0 else { return nil }
    defer { close(descriptor) }
    var bytes: [UInt8] = []
    var buffer = [UInt8](repeating: 0, count: 64 << 10)
    while bytes.count < limit {
      let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
      if count < 0 {
        if errno == EINTR { continue }
        return nil
      }
      if count == 0 { break }
      bytes.append(contentsOf: buffer[0..<count])
    }
    return bytes
  }

  /// tmp + rename in the same directory: a reader sees the old or the new bytes, never a torn file.
  static func writeAtomically(_ path: String, bytes: [UInt8], mode: mode_t = 0o600) throws {
    let temporary = path + ".tmp-\(getpid())-\(UInt32.random(in: 0...UInt32.max))"
    let descriptor = open(temporary, O_WRONLY | O_CREAT | O_EXCL, mode)
    guard descriptor >= 0 else { throw SessionError("open \(temporary): \(String(cString: strerror(errno)))") }
    var failure: String?
    var written = 0
    while written < bytes.count {
      let count = bytes.withUnsafeBytes {
        Darwin.write(descriptor, $0.baseAddress.map { $0 + written }, bytes.count - written)
      }
      if count < 0 {
        if errno == EINTR { continue }
        failure = "write \(temporary): \(String(cString: strerror(errno)))"
        break
      }
      written += count
    }
    close(descriptor)
    if failure == nil, Darwin.rename(temporary, path) != 0 {
      failure = "rename \(temporary): \(String(cString: strerror(errno)))"
    }
    if let failure {
      unlink(temporary)
      throw SessionError(failure)
    }
  }

  /// One `write(2)` on an `O_APPEND` descriptor, so concurrent appenders do not interleave inside a line.
  @discardableResult
  static func append(_ path: String, bytes: [UInt8], mode: mode_t = 0o600) -> Bool {
    let descriptor = open(path, O_WRONLY | O_APPEND | O_CREAT, mode)
    guard descriptor >= 0 else { return false }
    defer { close(descriptor) }
    return bytes.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) } == bytes.count
  }

  static func modificationDate(_ path: String) -> Date? {
    var info = stat()
    guard stat(path, &info) == 0 else { return nil }
    return Date(
      timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9)
  }

  static func size(_ path: String) -> Int? {
    var info = stat()
    guard stat(path, &info) == 0 else { return nil }
    return Int(info.st_size)
  }

  static func exists(_ path: String) -> Bool { access(path, F_OK) == 0 }

  static func isExecutable(_ path: String) -> Bool {
    var info = stat()
    guard stat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return false }
    return access(path, X_OK) == 0
  }

  static func remove(_ path: String) { unlink(path) }

  /// Sets the modification time to `date` (creating the file when it is missing).
  static func touch(_ path: String, date: Date = Date()) throws {
    if !exists(path) { try writeAtomically(path, bytes: []) }
    let seconds = date.timeIntervalSince1970
    let whole = seconds.rounded(.down)
    // Never a trapping conversion: a date outside the representable range is the epoch.
    let sec = whole.isFinite ? (Int(exactly: whole) ?? 0) : 0
    let micro = Int32(exactly: ((seconds - whole) * 1_000_000).rounded(.down)) ?? 0
    var times = [timeval(tv_sec: sec, tv_usec: micro), timeval(tv_sec: sec, tv_usec: micro)]
    if utimes(path, &times) != 0 { throw SessionError("utimes \(path): \(String(cString: strerror(errno)))") }
  }

  /// Names (not paths) of a directory's entries, sorted; empty when it is missing.
  static func list(_ directory: String) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []).sorted()
  }

  /// A file name made of `[A-Za-z0-9._-]` from any text. `:` becomes `_`; any other replaced character appends a short
  /// hash of the original so two different keys never share a file; a leading `.` is replaced (no hidden files, no `..`).
  static func fileName(forKey key: String) -> String {
    var name = ""
    var lossy = false
    for scalar in key.unicodeScalars {
      switch scalar {
      case "a"..."z", "A"..."Z", "0"..."9", "-", "_": name.unicodeScalars.append(scalar)
      case ".": name.unicodeScalars.append(name.isEmpty ? "_" : scalar)
      case ":": name.unicodeScalars.append("_")
      default:
        name.unicodeScalars.append("_")
        lossy = true
      }
    }
    if name.isEmpty { name = "_" }
    if name.count > 100 {
      name = String(name.prefix(100))
      lossy = true
    }
    if lossy { name += "-" + shortHash(key) }
    return name
  }

  /// FNV-1a, 32 bit, as 8 hex digits: only a file-name disambiguator, not a security measure.
  static func shortHash(_ text: String) -> String {
    var hash: UInt32 = 2_166_136_261
    for byte in text.utf8 {
      hash ^= UInt32(byte)
      hash = hash &* 16_777_619
    }
    let hex = String(hash, radix: 16)
    return String(repeating: "0", count: 8 - hex.count) + hex
  }
}

/// A monotonic clock for deadlines (`CLOCK_MONOTONIC_RAW`): a wall-clock jump (NTP, the owner changing the time, a
/// sleep) can neither cut a deadline short nor stretch it. Never traps.
enum MonotonicClock {
  static func nanoseconds() -> UInt64 { clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) }
  static func seconds() -> Double { Double(nanoseconds()) / 1_000_000_000 }
}

/// An exclusive `flock(2)` lock on a file (`<key>.lock`, `<key>.worker.lock`, `sweep.lock`, `runs.lock`).
///
/// The kernel drops the lock when its holder dies, so there is no staleness to guess at and a live holder's lock can
/// never be stolen. The descriptor is `O_CLOEXEC`: a child the holder starts (`git`, `gh`, the classifier) does not keep
/// the lock alive. Pruning may unlink the file while holding it: a waiter that was queued on the old inode notices (the
/// path no longer names the file it locked) and starts over on the new one.
final class FileLock {
  let path: String
  private var descriptor: Int32

  private init(path: String, descriptor: Int32) {
    self.path = path
    self.descriptor = descriptor
  }

  deinit { release() }

  /// Tries until `timeout` seconds have passed (0: once). nil when someone else holds the lock (or it cannot be opened).
  static func acquire(path: String, timeout: TimeInterval) -> FileLock? {
    let deadline = MonotonicClock.seconds() + max(0, timeout.isFinite ? timeout : 0)
    while true {
      let descriptor = open(path, O_RDONLY | O_CREAT | O_CLOEXEC, 0o600)
      guard descriptor >= 0 else { return nil }
      if flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
        if namesSameFile(descriptor, path) { return FileLock(path: path, descriptor: descriptor) }
        close(descriptor)  // the file was replaced or removed while we waited: lock the new one
        continue
      }
      let failure = errno
      close(descriptor)
      guard failure == EWOULDBLOCK || failure == EINTR else { return nil }
      if MonotonicClock.seconds() >= deadline { return nil }
      usleep(10_000)
    }
  }

  /// The descriptor and the path are one file (a pruned lock file is a different one).
  private static func namesSameFile(_ descriptor: Int32, _ path: String) -> Bool {
    var byDescriptor = stat()
    var byPath = stat()
    guard fstat(descriptor, &byDescriptor) == 0, stat(path, &byPath) == 0 else { return false }
    return byDescriptor.st_dev == byPath.st_dev && byDescriptor.st_ino == byPath.st_ino
  }

  func release() {
    guard descriptor >= 0 else { return }
    flock(descriptor, LOCK_UN)
    close(descriptor)
    descriptor = -1
  }

  /// `body` under the lock; nil when the lock could not be taken in time.
  static func with<T>(path: String, timeout: TimeInterval, _ body: () throws -> T) rethrows -> T? {
    guard let lock = acquire(path: path, timeout: timeout) else { return nil }
    defer { lock.release() }
    return try body()
  }
}
