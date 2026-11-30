// The only place the product spawns child processes: explicit argv (never a shell string), an explicit PATH, stdin,
// a timeout that kills the whole process group, and cancellation that does the same (rule I2).
//
// `posix_spawn` instead of `Process` for three reasons: the exact errno of a failed launch (the bridge reports
// `spawn <file> ENOENT` like node), a process group of its own (a timeout also kills what the child started, so the
// pipes reach EOF), and no run-loop or thread-affinity surprises when called from many tasks at once.
//
// MARK: Usage
//
//   let processes = ProcessRunner()                                    // PATH = $HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH
//   let out = await processes.run("gh", ["api", "repos/a/b/issues/7", "--jq", ".title"], timeout: .seconds(20))
//   if out.code == 0 { print(out.stdout) } else if let why = out.launchFailure { print("could not start: \(why)") }
//   let started = await processes.run("t3", ["thread", "start", "--json", p, "-"], stdin: message, timeout: .seconds(90))

internal import Darwin
public import Foundation
internal import Synchronization

/// `childProcess.exec` replacement: explicit argv (no shell), explicit PATH
/// ($HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH), stdin, timeout then kill.
/// Where the integrations spawn child processes (repo-checks bans shells). `GnomeInstall` has its own small spawner for
/// the agents' CLIs and the `gnome-mcp` handshakes: the server binary links that module and must not link this one.
public struct ProcessRunner: Sendable {
  public struct Outcome: Sendable {
    /// The exit status; `128 + signal` when a signal ended the process (the shell convention); 127 when the tool
    /// was not found on the PATH.
    public let code: Int32
    public let stdout: String
    public let stderr: String
    public let timedOut: Bool
    /// Set when the process could not be started (node's `spawn` 'error' event): the errno name, e.g. "ENOENT" or
    /// "EACCES". `nil` for a process that ran, whatever its exit status.
    public let launchFailure: String?

    public init(code: Int32, stdout: String, stderr: String, timedOut: Bool, launchFailure: String? = nil) {
      self.code = code
      self.stdout = stdout
      self.stderr = stderr
      self.timedOut = timedOut
      self.launchFailure = launchFailure
    }
  }

  /// The environment children inherit (PATH is replaced by `searchPath`). Injected so tests and the conformance
  /// testhost control HOME, PATH and T3_BIN without touching the process environment.
  public let environment: [String: String]

  /// The directories searched before `$PATH`: `$HOME/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin` (where `gh`,
  /// `t3` and friends live and a GUI app's PATH does not reach). Tests pass their own, so a developer's real `gh` is
  /// never run by accident.
  public let searchPrefix: [String]

  public init(environment: [String: String] = ProcessInfo.processInfo.environment, searchPrefix: [String]? = nil) {
    self.environment = environment
    let home: String
    if let configured = environment["HOME"], !configured.isEmpty { home = configured } else { home = NSHomeDirectory() }
    self.searchPrefix = searchPrefix ?? ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
  }

  /// `$HOME`, like node's `os.homedir()`: the HOME variable first, then the account's home directory.
  public var homeDirectory: String {
    if let home = environment["HOME"], !home.isEmpty { return home }
    return NSHomeDirectory()
  }

  /// The directories searched for a bare tool name, in order: `searchPrefix`, then every entry of `$PATH`.
  public var searchDirectories: [String] {
    searchPrefix + (environment["PATH"] ?? "").split(separator: ":", omittingEmptySubsequences: true).map(String.init)
  }

  /// The first executable regular file named `tool` in `searchDirectories`; `tool` itself when it has a slash.
  public func resolve(_ tool: String) -> String? {
    if tool.contains("/") { return tool }
    for directory in searchDirectories {
      let candidate = "\(directory)/\(tool)"
      var info = stat()
      if stat(candidate, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, access(candidate, X_OK) == 0 {
        return candidate
      }
    }
    return nil
  }

  /// Runs `tool` with `args`. Never throws: a tool that is missing, cannot be started or times out is an `Outcome`.
  /// Cancelling the calling task kills the child's process group like a timeout does (without `timedOut`).
  public func run(_ tool: String, _ args: [String], stdin: String? = nil, timeout: Duration) async -> Outcome {
    guard let path = resolve(tool) else {
      return Outcome(
        code: 127, stdout: "", stderr: "\(tool): command not found", timedOut: false, launchFailure: "ENOENT")
    }
    var childEnvironment = environment
    childEnvironment["PATH"] = searchDirectories.joined(separator: ":")
    let request = ChildRequest(
      path: path, arguments: [tool] + args, environment: childEnvironment, stdin: stdin,
      timeoutSeconds: Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18)
    let handle = ChildHandle()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
          continuation.resume(returning: Self.runBlocking(request, handle))
        }
      }
    } onCancel: {
      handle.cancel()
    }
  }
}

// MARK: - Spawning

private struct ChildRequest: Sendable {
  let path: String
  /// argv, including argv[0].
  let arguments: [String]
  let environment: [String: String]
  let stdin: String?
  let timeoutSeconds: Double
}

/// What the cancellation handler and the timer need to reach the child: its pid, and what already happened.
private final class ChildHandle: Sendable {
  struct State {
    var pid: pid_t = 0
    var cancelled = false
    var timedOut = false
    var finished = false
  }

  let state = Mutex(State())

  func attach(pid: pid_t) {
    let shouldKill = state.withLock { state -> Bool in
      state.pid = pid
      return state.cancelled
    }
    if shouldKill { terminate() }
  }

  func cancel() {
    let pid = state.withLock { state -> pid_t in
      state.cancelled = true
      return state.finished ? 0 : state.pid
    }
    if pid > 0 { killpg(pid, SIGTERM) }
  }

  func timeOut() {
    let pid = state.withLock { state -> pid_t in
      if state.finished { return 0 }
      state.timedOut = true
      return state.pid
    }
    if pid > 0 { killpg(pid, SIGTERM) }
  }

  func terminate() {
    let pid = state.withLock { state -> pid_t in state.finished ? 0 : state.pid }
    if pid > 0 { killpg(pid, SIGTERM) }
  }

  func forceKill() {
    let pid = state.withLock { state -> pid_t in state.finished ? 0 : state.pid }
    if pid > 0 { killpg(pid, SIGKILL) }
  }
}

/// Bytes read from one pipe, appended by a reader thread and snapshotted by the waiter.
private final class Sink: Sendable {
  let data = Mutex(Data())
  func append(_ bytes: UnsafeBufferPointer<UInt8>) { data.withLock { $0.append(contentsOf: bytes) } }
  func snapshot() -> String { String(decoding: data.withLock { $0 }, as: UTF8.self) }
}

/// One process at a time may hold freshly created pipe ends before they are close-on-exec: without the lock a child
/// spawned by another task would inherit them and keep this child's pipes open past its exit.
private let spawnLock = Mutex(())

extension ProcessRunner {
  fileprivate static func errnoName(_ code: Int32) -> String {
    switch code {
    case ENOENT: "ENOENT"
    case EACCES: "EACCES"
    case ENOEXEC: "ENOEXEC"
    case ENOTDIR: "ENOTDIR"
    case E2BIG: "E2BIG"
    case ENOMEM: "ENOMEM"
    case EAGAIN: "EAGAIN"
    case ENAMETOOLONG: "ENAMETOOLONG"
    case ELOOP: "ELOOP"
    case ETXTBSY: "ETXTBSY"
    case EPERM: "EPERM"
    default: "E\(code)"
    }
  }

  /// Blocks the calling (GCD) thread until the child has exited and its output is read.
  fileprivate static func runBlocking(_ request: ChildRequest, _ handle: ChildHandle) -> Outcome {
    var inputPipe: [Int32] = [-1, -1]
    var outputPipe: [Int32] = [-1, -1]
    var errorPipe: [Int32] = [-1, -1]
    var pid: pid_t = 0
    var spawnStatus: Int32 = 0

    let argv: [UnsafeMutablePointer<CChar>?] = request.arguments.map { strdup($0) } + [nil]
    let environmentStrings = request.environment.map { "\($0.key)=\($0.value)" }.sorted()
    let envp: [UnsafeMutablePointer<CChar>?] = environmentStrings.map { strdup($0) } + [nil]
    defer {
      for pointer in argv { free(pointer) }
      for pointer in envp { free(pointer) }
    }

    let pipesOK: Bool = spawnLock.withLock { _ in
      guard pipe(&inputPipe) == 0, pipe(&outputPipe) == 0, pipe(&errorPipe) == 0 else { return false }
      for descriptor in inputPipe + outputPipe + errorPipe { _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC) }
      // The parent's write end of stdin must not raise SIGPIPE when the child stops reading.
      _ = fcntl(inputPipe[1], F_SETNOSIGPIPE, 1)

      var actions: posix_spawn_file_actions_t?
      posix_spawn_file_actions_init(&actions)
      defer { posix_spawn_file_actions_destroy(&actions) }
      posix_spawn_file_actions_adddup2(&actions, inputPipe[0], 0)
      posix_spawn_file_actions_adddup2(&actions, outputPipe[1], 1)
      posix_spawn_file_actions_adddup2(&actions, errorPipe[1], 2)

      var attributes: posix_spawnattr_t?
      posix_spawnattr_init(&attributes)
      defer { posix_spawnattr_destroy(&attributes) }
      posix_spawnattr_setflags(
        &attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
      posix_spawnattr_setpgroup(&attributes, 0)
      var defaulted = sigset_t()
      sigemptyset(&defaulted)
      sigaddset(&defaulted, SIGPIPE)
      posix_spawnattr_setsigdefault(&attributes, &defaulted)
      var mask = sigset_t()
      sigemptyset(&mask)
      posix_spawnattr_setsigmask(&attributes, &mask)

      spawnStatus = posix_spawn(&pid, request.path, &actions, &attributes, argv, envp)
      // The child's ends are closed here whatever happened; the parent keeps its own.
      close(inputPipe[0])
      close(outputPipe[1])
      close(errorPipe[1])
      return true
    }

    guard pipesOK else {
      for descriptor in inputPipe + outputPipe + errorPipe where descriptor >= 0 { close(descriptor) }
      return Outcome(
        code: 1, stdout: "", stderr: "pipe: \(String(cString: strerror(errno)))", timedOut: false,
        launchFailure: "EMFILE")
    }
    guard spawnStatus == 0 else {
      close(inputPipe[1])
      close(outputPipe[0])
      close(errorPipe[0])
      return Outcome(code: 1, stdout: "", stderr: "", timedOut: false, launchFailure: errnoName(spawnStatus))
    }

    handle.attach(pid: pid)
    let readers = DispatchGroup()
    let out = Sink()
    let err = Sink()
    let outDescriptor = outputPipe[0]
    let errDescriptor = errorPipe[0]
    let inDescriptor = inputPipe[1]
    let stdinBytes = Array((request.stdin ?? "").utf8)
    for (descriptor, sink) in [(outDescriptor, out), (errDescriptor, err)] {
      readers.enter()
      DispatchQueue.global(qos: .userInitiated).async {
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
          let count = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
          if count > 0 {
            buffer.withUnsafeBufferPointer { sink.append(UnsafeBufferPointer(rebasing: $0[0..<count])) }
          } else if count < 0 && errno == EINTR {
            continue
          } else {
            break
          }
        }
        close(descriptor)
        readers.leave()
      }
    }
    DispatchQueue.global(qos: .userInitiated).async {
      var offset = 0
      while offset < stdinBytes.count {
        let written = stdinBytes[offset...].withUnsafeBytes { write(inDescriptor, $0.baseAddress, $0.count) }
        if written > 0 {
          offset += written
        } else if written < 0 && errno == EINTR {
          continue
        } else {
          break
        }
      }
      close(inDescriptor)
    }

    // The timeout: TERM to the process group, KILL two seconds later if it is still there.
    let terminator = DispatchWorkItem { handle.timeOut() }
    let killer = DispatchWorkItem { handle.forceKill() }
    DispatchQueue.global().asyncAfter(deadline: .now() + request.timeoutSeconds, execute: terminator)
    DispatchQueue.global().asyncAfter(deadline: .now() + request.timeoutSeconds + 2, execute: killer)

    var status: Int32 = 0
    while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
    let timedOut = handle.state.withLock { state -> Bool in
      state.finished = true
      return state.timedOut
    }
    terminator.cancel()
    killer.cancel()
    // A grandchild that kept the pipes open must not hold this call hostage.
    _ = readers.wait(timeout: .now() + 5)

    let code: Int32
    if status & 0x7f == 0 {
      code = (status >> 8) & 0xff
    } else {
      code = 128 + (status & 0x7f)
    }
    return Outcome(code: code, stdout: out.snapshot(), stderr: err.snapshot(), timedOut: timedOut)
  }
}
