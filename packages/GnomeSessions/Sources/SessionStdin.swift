// Reads a hook's stdin: capped at 1 MiB, with a monotonic deadline (1 s), so a hook whose agent never closes the pipe
// cannot hold the agent's turn (ADR 1.2), whatever the wall clock does meanwhile.

internal import Darwin
internal import Foundation

enum SessionStdin {
  /// Everything readable from `descriptor` until EOF, `limit` bytes or `timeout` seconds, whichever comes first.
  /// A terminal is not read (a person running the verb by hand has nothing to pipe).
  static func read(
    descriptor: Int32 = STDIN_FILENO, limit: Int = SessionLimits.stdinBytes,
    timeout: TimeInterval = SessionLimits.stdinSeconds
  ) -> [UInt8] {
    if isatty(descriptor) != 0 { return [] }
    let deadline = MonotonicClock.seconds() + max(0, timeout.isFinite ? timeout : 0)
    var bytes: [UInt8] = []
    var buffer = [UInt8](repeating: 0, count: 64 << 10)
    while bytes.count < limit {
      let remaining = deadline - MonotonicClock.seconds()
      if remaining <= 0 { break }
      var poller = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
      // 1 ... 1000 ms: `remaining` is finite and positive here
      let ready = poll(&poller, 1, Int32(max(1, min(remaining * 1000, 1000).rounded(.up))))
      if ready < 0 {
        if errno == EINTR { continue }
        break
      }
      if ready == 0 { continue }
      let wanted = min(buffer.count, limit - bytes.count)
      let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, wanted) }
      if count < 0 {
        if errno == EINTR || errno == EAGAIN { continue }
        break
      }
      if count == 0 { break }
      bytes.append(contentsOf: buffer[0..<count])
    }
    return bytes
  }
}
