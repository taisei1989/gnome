// A child process with explicit argv (never a shell), an explicit environment, line-oriented stdout, and timeouts.
// Used for: Claude Code's own CLI (`claude mcp ...`), `gnome-mcp --version`, and the stdio MCP
// handshakes of `install`, `doctor` and `doctor --shadow`. Synchronous on purpose: every caller is a short, bounded
// exchange, and `Doctor` moves the whole thing off the cooperative pool (see `Doctor.offload`).

internal import Darwin
internal import Foundation
internal import Synchronization

/// What a one-shot run produced.
struct SpawnResult: Sendable {
  let status: Int32
  let stdout: String
  let stderr: String
  let timedOut: Bool
}

/// Everything the pipe callbacks and the termination handler write, read by the owner. Sendable by construction:
/// the state sits behind a `Mutex` and the wake-up is a semaphore.
private final class ChildState: Sendable {
  struct Snapshot {
    var lines: [String] = []
    var all: [UInt8] = []
    var pending: [UInt8] = []
    var eof = false
    var errorTail: [UInt8] = []
    var errorEOF = false
    var exitStatus: Int32?
  }

  let snapshot = Mutex(Snapshot())
  let wake = DispatchSemaphore(value: 0)

  func appendOutput(_ data: Data) {
    snapshot.withLock { state in
      state.all.append(contentsOf: data)
      state.pending.append(contentsOf: data)
      while let newline = state.pending.firstIndex(of: 0x0A) {
        var line = Array(state.pending[..<newline])
        if line.last == 0x0D { line.removeLast() }
        state.lines.append(String(decoding: line, as: UTF8.self))
        state.pending.removeSubrange(...newline)
      }
    }
    wake.signal()
  }

  func finishOutput() {
    snapshot.withLock { state in
      if !state.pending.isEmpty {
        state.lines.append(String(decoding: state.pending, as: UTF8.self))
        state.pending.removeAll()
      }
      state.eof = true
    }
    wake.signal()
  }

  func appendError(_ data: Data) {
    snapshot.withLock { state in
      state.errorTail.append(contentsOf: data)
      if state.errorTail.count > 16_384 { state.errorTail.removeFirst(state.errorTail.count - 16_384) }
    }
    wake.signal()
  }

  func finishError() {
    snapshot.withLock { $0.errorEOF = true }
    wake.signal()
  }

  func exited(_ status: Int32) {
    snapshot.withLock { $0.exitStatus = status }
    wake.signal()
  }
}

final class ChildProcess: Sendable {
  private let process: Process
  private let input: FileHandle
  private let state: ChildState
  let command: String

  /// Starts `executable arguments...` with exactly `environment` (the caller merges what it wants to inherit).
  init(executable: String, arguments: [String], environment: [String: String], directory: String?) throws(InstallError)
  {
    signal(SIGPIPE, SIG_IGN)  // a server that exits early must not kill us on the next write
    let state = ChildState()
    self.state = state
    command = ([executable] + arguments).joined(separator: " ")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.environment = environment
    if let directory { process.currentDirectoryURL = URL(fileURLWithPath: directory) }
    let stdin = Pipe()
    let stdout = Pipe()
    let stderr = Pipe()
    process.standardInput = stdin
    process.standardOutput = stdout
    process.standardError = stderr
    stdout.fileHandleForReading.readabilityHandler = { handle in
      let data = handle.availableData
      if data.isEmpty {
        handle.readabilityHandler = nil
        state.finishOutput()
      } else {
        state.appendOutput(data)
      }
    }
    stderr.fileHandleForReading.readabilityHandler = { handle in
      let data = handle.availableData
      if data.isEmpty {
        handle.readabilityHandler = nil
        state.finishError()
      } else {
        state.appendError(data)
      }
    }
    process.terminationHandler = { finished in state.exited(finished.terminationStatus) }
    do {
      try process.run()
    } catch {
      stdout.fileHandleForReading.readabilityHandler = nil
      stderr.fileHandleForReading.readabilityHandler = nil
      throw .spawnFailed(command: executable, reason: error.localizedDescription)
    }
    self.process = process
    input = stdin.fileHandleForWriting
  }

  /// Writes `text` (and nothing else) to the child's stdin.
  func send(_ text: String) throws(InstallError) {
    do {
      try input.write(contentsOf: Data(text.utf8))
    } catch {
      throw .io("cannot write to `\(command)`: \(error.localizedDescription)")
    }
  }

  func closeInput() { try? input.close() }

  /// The next complete stdout line; nil on timeout or when stdout is closed and drained.
  func readLine(timeout: TimeInterval) -> String? {
    let deadline = Date().addingTimeInterval(timeout)
    while true {
      let next: (line: String?, eof: Bool) = state.snapshot.withLock { snapshot in
        if snapshot.lines.isEmpty { return (nil, snapshot.eof) }
        return (snapshot.lines.removeFirst(), snapshot.eof)
      }
      if let line = next.line { return line }
      if next.eof { return nil }
      let remaining = deadline.timeIntervalSinceNow
      if remaining <= 0 { return nil }
      _ = state.wake.wait(timeout: .now() + remaining)
    }
  }

  /// Waits for the process to exit and for BOTH its pipes to drain (within a short grace, for a grandchild that keeps
  /// one open), so what it wrote to stderr is complete when this returns; nil when it is still running at `timeout`.
  func waitForExit(timeout: TimeInterval) -> Int32? {
    let deadline = Date().addingTimeInterval(timeout)
    var drainDeadline: Date?
    while true {
      let (status, drained) = state.snapshot.withLock { ($0.exitStatus, $0.eof && $0.errorEOF) }
      if let status {
        if drained { return status }
        let grace = drainDeadline ?? Date().addingTimeInterval(1)
        drainDeadline = grace
        if Date() >= grace { return status }
      } else if Date() >= deadline {
        return nil
      }
      _ = state.wake.wait(timeout: .now() + 0.05)
    }
  }

  /// SIGTERM, then SIGKILL one second later if it is still there.
  func terminate() {
    guard process.isRunning else { return }
    process.terminate()
    if waitForExit(timeout: 1) == nil { kill(process.processIdentifier, SIGKILL) }
  }

  /// Closes stdin, gives a well-behaved server two seconds to leave, then kills it.
  func shutDown() {
    closeInput()
    if waitForExit(timeout: 2) == nil { terminate() }
  }

  var stdoutText: String { state.snapshot.withLock { String(decoding: $0.all, as: UTF8.self) } }
  var stderrText: String { state.snapshot.withLock { String(decoding: $0.errorTail, as: UTF8.self) } }
}

enum Spawner {
  /// The environment a child starts with: this process's, then `overrides`; keys in `removing` are dropped first.
  static func environment(
    overrides: [String: String] = [:], removing: [String] = [], base: [String: String]? = nil
  ) -> [String: String] {
    var env = base ?? ProcessInfo.processInfo.environment
    for key in removing { env.removeValue(forKey: key) }
    for (key, value) in overrides { env[key] = value }
    return env
  }

  /// Run to completion (or `timeout`, then kill) and collect both streams.
  static func run(
    _ executable: String, _ arguments: [String], environment: [String: String], directory: String? = nil,
    input: String? = nil, timeout: TimeInterval
  ) throws(InstallError) -> SpawnResult {
    let child = try ChildProcess(
      executable: executable, arguments: arguments, environment: environment, directory: directory)
    if let input { try? child.send(input) }
    child.closeInput()
    guard let status = child.waitForExit(timeout: timeout) else {
      child.terminate()
      return SpawnResult(status: -1, stdout: child.stdoutText, stderr: child.stderrText, timedOut: true)
    }
    return SpawnResult(status: status, stdout: child.stdoutText, stderr: child.stderrText, timedOut: false)
  }
}
