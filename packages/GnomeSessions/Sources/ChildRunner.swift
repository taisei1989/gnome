// Child processes, with explicit argv and an explicit environment, no shell (GnomeInstall N6's rule, restated here
// because `gnome-mcp` must not link GnomeIntegrations):
//
//   ChildRunner.run   run to completion or timeout, input on stdin, both streams collected, the whole process group killed
//                     on timeout (a classifier is `claude -p`, which has children of its own)
//   DetachedSpawn     `posix_spawn` with POSIX_SPAWN_SETSID and stdio on /dev/null: the front's worker, which must outlive
//                     the hook (and the agent's turn) and never hold the agent's pipes open

internal import Darwin
internal import Dispatch
internal import Foundation

struct ChildResult: Equatable, Sendable {
  /// The exit code; `128 + signal` when a signal ended it; -1 when it never started.
  var status: Int32
  var stdout: [UInt8]
  var stderr: [UInt8]
  var timedOut: Bool
  /// Set when the process could not be started (missing executable, ...).
  var launchError: String?

  var stdoutText: String { String(decoding: stdout, as: UTF8.self) }
  var stderrText: String { String(decoding: stderr, as: UTF8.self) }
  var succeeded: Bool { launchError == nil && !timedOut && status == 0 }
}

/// `argv` / `envp` as C arrays, freed with `deallocate()`.
private struct CStringArray {
  let pointer: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
  let count: Int

  init(_ strings: [String]) {
    count = strings.count
    pointer = .allocate(capacity: strings.count + 1)
    for (index, string) in strings.enumerated() { pointer[index] = strdup(string) }
    pointer[strings.count] = nil
  }

  func deallocate() {
    for index in 0..<count { free(pointer[index]) }
    pointer.deallocate()
  }
}

enum ChildRunner {
  /// `executable` is a path (callers resolve names through `ToolLocator`).
  static func run(
    executable: String, arguments: [String], environment: [String: String], directory: String? = nil,
    input: [UInt8] = [], timeout: TimeInterval, outputLimit: Int = 1 << 20
  ) -> ChildResult {
    signal(SIGPIPE, SIG_IGN)  // a child that exits before reading its stdin must not kill us
    var stdinPipe: [Int32] = [-1, -1]
    var stdoutPipe: [Int32] = [-1, -1]
    var stderrPipe: [Int32] = [-1, -1]
    guard pipe(&stdinPipe) == 0 else { return failure("pipe: \(String(cString: strerror(errno)))") }
    guard pipe(&stdoutPipe) == 0 else {
      closeAll(stdinPipe)
      return failure("pipe: \(String(cString: strerror(errno)))")
    }
    guard pipe(&stderrPipe) == 0 else {
      closeAll(stdinPipe + stdoutPipe)
      return failure("pipe: \(String(cString: strerror(errno)))")
    }

    var actions = posix_spawn_file_actions_t?.none
    var attributes = posix_spawnattr_t?.none
    posix_spawn_file_actions_init(&actions)
    posix_spawnattr_init(&attributes)
    defer {
      posix_spawn_file_actions_destroy(&actions)
      posix_spawnattr_destroy(&attributes)
    }
    posix_spawn_file_actions_adddup2(&actions, stdinPipe[0], 0)
    posix_spawn_file_actions_adddup2(&actions, stdoutPipe[1], 1)
    posix_spawn_file_actions_adddup2(&actions, stderrPipe[1], 2)
    if let directory { posix_spawn_file_actions_addchdir(&actions, directory) }
    var defaults = sigset_t()
    sigemptyset(&defaults)
    sigaddset(&defaults, SIGPIPE)
    posix_spawnattr_setsigdefault(&attributes, &defaults)
    var mask = sigset_t()
    sigemptyset(&mask)
    posix_spawnattr_setsigmask(&attributes, &mask)
    // Own process group (killed as one on timeout); every other descriptor is closed in the child.
    posix_spawnattr_setpgroup(&attributes, 0)
    posix_spawnattr_setflags(
      &attributes,
      Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))

    let argv = CStringArray([executable] + arguments)
    let envp = CStringArray(environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" })
    defer {
      argv.deallocate()
      envp.deallocate()
    }
    var pid: pid_t = 0
    let spawned = posix_spawn(&pid, executable, &actions, &attributes, argv.pointer, envp.pointer)
    close(stdinPipe[0])
    close(stdoutPipe[1])
    close(stderrPipe[1])
    guard spawned == 0 else {
      closeAll([stdinPipe[1], stdoutPipe[0], stderrPipe[0]])
      return failure("\(executable): \(String(cString: strerror(spawned)))")
    }

    var stdinFD = stdinPipe[1]
    var outFD = stdoutPipe[0]
    var errFD = stderrPipe[0]
    for descriptor in [stdinFD, outFD, errFD] {
      _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
    }
    if input.isEmpty {
      close(stdinFD)
      stdinFD = -1
    }

    var stdout: [UInt8] = []
    var stderr: [UInt8] = []
    var inputOffset = 0
    var buffer = [UInt8](repeating: 0, count: 64 << 10)
    let deadline = Date().addingTimeInterval(timeout)
    var timedOut = false

    while outFD >= 0 || errFD >= 0 {
      let remaining = deadline.timeIntervalSinceNow
      if remaining <= 0 {
        timedOut = true
        break
      }
      var polled: [pollfd] = []
      var roles: [Int] = []  // 0 stdin, 1 stdout, 2 stderr
      if stdinFD >= 0 {
        polled.append(pollfd(fd: stdinFD, events: Int16(POLLOUT), revents: 0))
        roles.append(0)
      }
      if outFD >= 0 {
        polled.append(pollfd(fd: outFD, events: Int16(POLLIN), revents: 0))
        roles.append(1)
      }
      if errFD >= 0 {
        polled.append(pollfd(fd: errFD, events: Int16(POLLIN), revents: 0))
        roles.append(2)
      }
      let ready = poll(&polled, nfds_t(polled.count), Int32(min(remaining * 1000, 500).rounded(.up)))
      if ready < 0 {
        if errno == EINTR { continue }
        break
      }
      if ready == 0 { continue }
      for (index, entry) in polled.enumerated() where entry.revents != 0 {
        switch roles[index] {
        case 0:
          let count = input.withUnsafeBytes {
            Darwin.write(stdinFD, $0.baseAddress.map { $0 + inputOffset }, input.count - inputOffset)
          }
          if count > 0 { inputOffset += count }
          if (count < 0 && errno != EAGAIN && errno != EINTR) || inputOffset >= input.count {
            close(stdinFD)
            stdinFD = -1
          }
        case 1:
          if !drain(outFD, into: &stdout, buffer: &buffer, limit: outputLimit) {
            close(outFD)
            outFD = -1
          }
        default:
          if !drain(errFD, into: &stderr, buffer: &buffer, limit: 64 << 10) {
            close(errFD)
            errFD = -1
          }
        }
      }
    }
    for descriptor in [stdinFD, outFD, errFD] where descriptor >= 0 { close(descriptor) }

    if !timedOut {
      // Both streams closed: the child is exiting. A process that closed them but lingers is killed at the deadline.
      if let code = waitForExit(pid, seconds: max(0.5, deadline.timeIntervalSinceNow)) {
        return ChildResult(status: code, stdout: stdout, stderr: stderr, timedOut: false, launchError: nil)
      }
    }
    killGroup(pid)
    if waitForExit(pid, seconds: 2) == nil { reap(pid) }
    return ChildResult(status: 128 + SIGKILL, stdout: stdout, stderr: stderr, timedOut: true, launchError: nil)
  }

  /// Reads what is available; false at EOF or on a real error.
  private static func drain(_ descriptor: Int32, into bytes: inout [UInt8], buffer: inout [UInt8], limit: Int) -> Bool {
    while true {
      let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
      if count > 0 {
        if bytes.count < limit { bytes.append(contentsOf: buffer[0..<min(count, limit - bytes.count)]) }
        continue
      }
      if count == 0 { return false }
      if errno == EINTR { continue }
      return errno == EAGAIN
    }
  }

  private static func failure(_ message: String) -> ChildResult {
    ChildResult(status: -1, stdout: [], stderr: [], timedOut: false, launchError: message)
  }

  private static func closeAll(_ descriptors: [Int32]) {
    for descriptor in descriptors where descriptor >= 0 { close(descriptor) }
  }

  private static func killGroup(_ pid: pid_t) {
    kill(-pid, SIGTERM)
    usleep(200_000)
    kill(-pid, SIGKILL)
    kill(pid, SIGKILL)
  }

  /// `waitpid` with a deadline; the exit code (`128 + signal` for a signal), or nil when it is still running.
  private static func waitForExit(_ pid: pid_t, seconds: TimeInterval) -> Int32? {
    let deadline = Date().addingTimeInterval(seconds)
    while true {
      var raw: Int32 = 0
      let result = waitpid(pid, &raw, WNOHANG)
      if result == pid {
        if raw & 0x7F == 0 { return (raw >> 8) & 0xFF }
        return 128 + (raw & 0x7F)
      }
      if result < 0 && errno != EINTR { return -1 }
      if Date() >= deadline { return nil }
      usleep(5_000)
    }
  }

  /// Last resort after SIGKILL: a blocking wait.
  private static func reap(_ pid: pid_t) {
    var raw: Int32 = 0
    _ = waitpid(pid, &raw, 0)
  }

  /// Runs on a global queue so a waiting worker does not hold a cooperative-pool thread.
  static func runOffThread(
    executable: String, arguments: [String], environment: [String: String], directory: String? = nil,
    input: [UInt8] = [], timeout: TimeInterval, outputLimit: Int = 1 << 20
  ) async -> ChildResult {
    await withCheckedContinuation { (continuation: CheckedContinuation<ChildResult, Never>) in
      DispatchQueue.global(qos: .utility).async {
        continuation.resume(
          returning: run(
            executable: executable, arguments: arguments, environment: environment, directory: directory,
            input: input, timeout: timeout, outputLimit: outputLimit))
      }
    }
  }
}

enum DetachedSpawn {
  /// Starts `executable arguments` as its own session leader with stdio on /dev/null, and returns at once. The child
  /// is not waited for: it outlives this process (the hook) and is adopted by launchd.
  static func spawn(executable: String, arguments: [String], environment: [String: String]) -> Result<
    pid_t, SessionError
  > {
    var actions = posix_spawn_file_actions_t?.none
    var attributes = posix_spawnattr_t?.none
    posix_spawn_file_actions_init(&actions)
    posix_spawnattr_init(&attributes)
    defer {
      posix_spawn_file_actions_destroy(&actions)
      posix_spawnattr_destroy(&attributes)
    }
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
    var defaults = sigset_t()
    sigemptyset(&defaults)
    sigaddset(&defaults, SIGPIPE)
    posix_spawnattr_setsigdefault(&attributes, &defaults)
    var mask = sigset_t()
    sigemptyset(&mask)
    posix_spawnattr_setsigmask(&attributes, &mask)
    posix_spawnattr_setflags(
      &attributes,
      Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
    let argv = CStringArray([executable] + arguments)
    let envp = CStringArray(environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" })
    defer {
      argv.deallocate()
      envp.deallocate()
    }
    var pid: pid_t = 0
    let status = posix_spawn(&pid, executable, &actions, &attributes, argv.pointer, envp.pointer)
    guard status == 0 else {
      return .failure(SessionError("spawn \(executable): \(String(cString: strerror(status)))"))
    }
    return .success(pid)
  }
}
