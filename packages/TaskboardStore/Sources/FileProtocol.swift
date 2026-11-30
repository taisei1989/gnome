// Internal to TaskboardStore. These are the protocol primitives; nothing outside this module can
// call them (module-internal access + repo-checks bans mkdir/rename/rmdir/write outside
// TaskboardStore and GnomeInstall).

internal import Darwin
internal import Foundation
internal import JSCompat
internal import TaskboardCore

/// `Date.now()`: the real wall clock in milliseconds. `SystemTimer` (lock deadlines, lock staleness, notify polling)
/// and `SystemClock` read it (the reference's `Date.now()` is never frozen, not even by freeze.cjs).
func wallClockMilliseconds() -> Double {
  var ts = timespec()
  clock_gettime(CLOCK_REALTIME, &ts)
  return Double(ts.tv_sec) * 1000 + Double(ts.tv_nsec / 1_000_000)
}

extension Duration {
  /// The duration in (fractional) milliseconds.
  var milliseconds: Double {
    let parts = components
    return Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15
  }
}

/// mkdir-lock: a DIRECTORY created with non-recursive mkdir(2); EEXIST is the contention signal.
/// No owner info inside (reference format). Same algorithm for board.lock and notifications.lock.
struct DirLock {
  let path: String

  /// Loop: mkdir OK → return. errno != EEXIST → throw .fileSystem(nodeText(errno, "mkdir", path)).
  /// now >= deadline → throw .boardLocked(path) (the notifications lock uses the same message).
  /// stat(path).mtime older than `stale` → rmdir (ignore errors) and retry immediately.
  /// else sleep(retry + random()*retry/2).
  /// `Date.now()` and `sleep` come from `timer` (the real clock in production, a manual one in tests), the jitter
  /// from `random`.
  func acquire(timing: LockTiming, random: any RandomSource, timer: any StoreTimer) async throws(TaskboardError) {
    let deadline = timer.epochMilliseconds() + timing.timeout.milliseconds
    let retry = timing.retry.milliseconds
    while true {
      if mkdir(path, 0o777) == 0 { return }
      let code = errno
      if code != EEXIST { throw .fileSystem(nodeErrorText(errno: code, syscall: "mkdir", path: path)) }
      if timer.epochMilliseconds() >= deadline { throw .boardLocked(lockPath: JSString(path)) }
      if isStale(timing.stale.milliseconds, now: timer.epochMilliseconds()) {
        _ = rmdir(path)  // errors ignored, like `rmdir(lock).catch(() => {})`
        continue
      }
      await timer.sleep(for: .milliseconds(retry + random.next() * retry / 2))
    }
  }

  /// `now - stat(lock).mtimeMs > staleMs`; a stat failure is "not stale".
  private func isStale(_ staleMilliseconds: Double, now: Double) -> Bool {
    var info = stat()
    guard stat(path, &info) == 0 else { return false }
    let mtime = Double(info.st_mtimespec.tv_sec) * 1000 + Double(info.st_mtimespec.tv_nsec) / 1e6
    return now - mtime > staleMilliseconds
  }

  /// rmdir, errors ignored.
  func release() { _ = rmdir(path) }
}

/// `atomicWrite` of `text` as UTF-8 (`writeFile(path, text, 'utf8')`).
func atomicWrite(_ file: String, _ text: JSString, random: any RandomSource) throws(TaskboardError) {
  try atomicWrite(file, text.utf8Bytes, random: random)
}

/// `<file>.tmp-<Math.random().toString(36).slice(2,10)>` in the same directory, then rename(2).
/// No fsync (reference parity). On failure the tmp file is unlinked (divergence D6, invisible).
/// Takes bytes so that a caller that remembers what it put on disk encodes once.
func atomicWrite(_ file: String, _ bytes: [UInt8], mode: mode_t = 0o666, random: any RandomSource)
  throws(TaskboardError)
{
  let suffix = JSNumber.toString(random.next(), radix: 36).slice(2, 10)
  let tmp = file + ".tmp-" + suffix.string
  let fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, mode)
  guard fd >= 0 else { throw .fileSystem(nodeErrorText(errno: errno, syscall: "open", path: tmp)) }
  var written = 0
  var failure: Int32?
  while written < bytes.count {
    let n = bytes[written...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    if n < 0 {
      if errno == EINTR { continue }
      failure = errno
      break
    }
    written += n
  }
  close(fd)
  if let code = failure {
    unlink(tmp)
    throw .fileSystem(nodeErrorText(errno: code, syscall: "write", path: tmp))
  }
  if rename(tmp, file) != 0 {
    let code = errno
    unlink(tmp)
    throw .fileSystem(nodeErrorText(errno: code, syscall: "rename", path: tmp, destination: file))
  }
}

/// Reads a file as Node's `fs.readFile(path, 'utf8')`; nil on ENOENT.
func readText(_ file: String) throws(TaskboardError) -> JSString? {
  try readBytes(file).map { JSString(utf8Decoding: $0) }
}

/// The raw bytes of a file; nil on ENOENT. `readText` adds the UTF-8 decoding.
func readBytes(_ file: String) throws(TaskboardError) -> [UInt8]? {
  try readBytes(file, regularOnly: false)
}

/// `regularOnly` (the context file): opens with O_NONBLOCK so a FIFO cannot block the open, and throws
/// `.contextUnavailable` unless the opened file is a regular file.
func readBytes(_ file: String, regularOnly: Bool) throws(TaskboardError) -> [UInt8]? {
  let flags = regularOnly ? O_RDONLY | O_NONBLOCK : O_RDONLY
  var fd = open(file, flags)
  while fd < 0 && errno == EINTR { fd = open(file, flags) }
  guard fd >= 0 else {
    if errno == ENOENT { return nil }
    throw .fileSystem(nodeErrorText(errno: errno, syscall: "open", path: file))
  }
  defer { close(fd) }
  if regularOnly {
    var info = stat()
    guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw .contextUnavailable }
  }
  var bytes: [UInt8] = []
  var buffer = [UInt8](repeating: 0, count: 65536)
  while true {
    let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
    if n < 0 {
      if errno == EINTR { continue }
      throw .fileSystem(nodeErrorText(errno: errno, syscall: "read", path: file))
    }
    if n == 0 { break }
    bytes.append(contentsOf: buffer[0..<n])
  }
  return bytes
}

/// Byte equality as one `memcmp`: the board is about a megabyte, an element loop is not free.
func bytesEqual(_ a: [UInt8], _ b: [UInt8]) -> Bool {
  guard a.count == b.count else { return false }
  return a.withUnsafeBytes { x in
    b.withUnsafeBytes { y in x.isEmpty || memcmp(x.baseAddress, y.baseAddress, x.count) == 0 }
  }
}

/// `fs.mkdir(path, { recursive: true })`: creates missing parents; an existing directory is fine; an existing
/// non-directory is `EEXIST`.
func makeDirectories(_ path: String) throws(TaskboardError) {
  if mkdir(path, 0o777) == 0 { return }
  let code = errno
  switch code {
  case EEXIST:
    var info = stat()
    if stat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR { return }
    throw .fileSystem(nodeErrorText(errno: EEXIST, syscall: "mkdir", path: path))
  case ENOENT:
    let parent = PosixPath.dirname(path)
    guard parent != path else { throw .fileSystem(nodeErrorText(errno: code, syscall: "mkdir", path: path)) }
    try makeDirectories(parent)
    if mkdir(path, 0o777) != 0 && errno != EEXIST {
      throw .fileSystem(nodeErrorText(errno: errno, syscall: "mkdir", path: path))
    }
  default:
    throw .fileSystem(nodeErrorText(errno: code, syscall: "mkdir", path: path))
  }
}

/// libuv-style error text, because the reference surfaces Node's `e.message` verbatim:
/// "EISDIR: illegal operation on a directory, read '/x/board.json'",
/// "EACCES: permission denied, mkdir '/x/board.lock'", "ENOTDIR: not a directory, open '…'",
/// "EISDIR: illegal operation on a directory, rename '/x/board.json.tmp-ab' -> '/x/board.json'".
func nodeErrorText(errno code: Int32, syscall: String, path: String, destination: String? = nil) -> JSString {
  let (name, message) = errnoTable[code] ?? ("UNKNOWN", "unknown error")
  var text = name + ": " + message + ", " + syscall + " '" + path + "'"
  if let destination { text += " -> '" + destination + "'" }
  return JSString(text)
}

/// errno -> (Node `code`, libuv message), for the errors reachable from open/read/write/mkdir/rename/stat.
private let errnoTable: [Int32: (String, String)] = [
  EPERM: ("EPERM", "operation not permitted"),
  ENOENT: ("ENOENT", "no such file or directory"),
  EIO: ("EIO", "i/o error"),
  ENXIO: ("ENXIO", "no such device or address"),
  EBADF: ("EBADF", "bad file descriptor"),
  EAGAIN: ("EAGAIN", "resource temporarily unavailable"),
  ENOMEM: ("ENOMEM", "not enough memory"),
  EACCES: ("EACCES", "permission denied"),
  EFAULT: ("EFAULT", "bad address in system call argument"),
  EBUSY: ("EBUSY", "resource busy or locked"),
  EEXIST: ("EEXIST", "file already exists"),
  EXDEV: ("EXDEV", "cross-device link not permitted"),
  ENODEV: ("ENODEV", "no such device"),
  ENOTDIR: ("ENOTDIR", "not a directory"),
  EISDIR: ("EISDIR", "illegal operation on a directory"),
  EINVAL: ("EINVAL", "invalid argument"),
  ENFILE: ("ENFILE", "file table overflow"),
  EMFILE: ("EMFILE", "too many open files"),
  EFBIG: ("EFBIG", "file too large"),
  ENOSPC: ("ENOSPC", "no space left on device"),
  ESPIPE: ("ESPIPE", "invalid seek"),
  EROFS: ("EROFS", "read-only file system"),
  EMLINK: ("EMLINK", "too many links"),
  ENAMETOOLONG: ("ENAMETOOLONG", "name too long"),
  ENOTEMPTY: ("ENOTEMPTY", "directory not empty"),
  ELOOP: ("ELOOP", "too many symbolic links encountered"),
  ETIMEDOUT: ("ETIMEDOUT", "connection timed out"),
  ECANCELED: ("ECANCELED", "operation canceled"),
  ENOTSUP: ("ENOTSUP", "operation not supported on socket"),
]

/// Change fingerprint used by the watcher (stronger than the reference's mtime-only check).
struct FileFingerprint: Hashable, Sendable {
  let mtimeNanoseconds: Int64
  let size: Int64
  let inode: UInt64

  /// nil when the file does not exist (or cannot be stat'ed).
  static func of(_ path: String) -> FileFingerprint? {
    var info = stat()
    guard stat(path, &info) == 0 else { return nil }
    return FileFingerprint(
      mtimeNanoseconds: Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec),
      size: Int64(info.st_size), inode: UInt64(info.st_ino))
  }
}

/// The few `node:path` (posix) operations the reference uses to derive its paths.
enum PosixPath {
  /// `path.dirname(p)`
  static func dirname(_ p: String) -> String {
    let u = Array(p.utf8)
    if u.isEmpty { return "." }
    let hasRoot = u[0] == 0x2F
    var end = -1
    var matchedSlash = true
    var i = u.count - 1
    while i >= 1 {
      if u[i] == 0x2F {
        if !matchedSlash {
          end = i
          break
        }
      } else {
        matchedSlash = false
      }
      i -= 1
    }
    if end == -1 { return hasRoot ? "/" : "." }
    if hasRoot && end == 1 { return "//" }
    return String(decoding: u[0..<end], as: UTF8.self)
  }

  /// `path.join(...parts)`: join the non-empty parts with "/" and normalize.
  static func join(_ parts: String...) -> String {
    let joined = parts.filter { !$0.isEmpty }.joined(separator: "/")
    return joined.isEmpty ? "." : normalize(joined)
  }

  /// `path.normalize(p)`
  static func normalize(_ p: String) -> String {
    if p.isEmpty { return "." }
    let absolute = p.hasPrefix("/")
    let trailing = p.hasSuffix("/")
    var out: [Substring] = []
    for part in p.split(separator: "/", omittingEmptySubsequences: true) {
      if part == "." { continue }
      if part == ".." {
        if let last = out.last, last != ".." {
          out.removeLast()
        } else if !absolute {
          out.append(part)
        }
        continue
      }
      out.append(part)
    }
    var result = out.joined(separator: "/")
    if result.isEmpty { return absolute ? "/" : (trailing ? "./" : ".") }
    if trailing { result += "/" }
    return absolute ? "/" + result : result
  }
}
