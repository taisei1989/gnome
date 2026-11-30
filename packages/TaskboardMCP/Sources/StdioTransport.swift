// The process end of the wire: stdin as chunks, stdout as a line sink. Shared by `gnome-mcp` and the conformance
// testhost, so the shipped binary and the thing the goldens are replayed against cannot differ here.
//
// MARK: Usage
//
//   try await server.run(chunks: StdioTransport.standardInput(), output: StdioTransport.standardOutput())

internal import Foundation
internal import JSCompat

public enum StdioTransport {
  /// stdin as chunks, like Node's `data` events: one `read(2)` is one chunk, so the reference's "the replies that
  /// need no `await` go first" order is reproduced per chunk (see `MCPServer.run`). The blocking read runs on its
  /// own thread, never on the cooperative pool.
  public static func standardInput() -> AsyncThrowingStream<[UInt8], any Error> {
    AsyncThrowingStream { continuation in
      let thread = Thread {
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
          let count = buffer.withUnsafeMutableBytes { read(STDIN_FILENO, $0.baseAddress, $0.count) }
          if count > 0 {
            continuation.yield(Array(buffer[0..<count]))
          } else if count < 0 && errno == EINTR {
            continue
          } else {
            break
          }
        }
        continuation.finish()
      }
      thread.name = "taskboard.stdin"
      thread.start()
    }
  }

  /// stdout. One actor, so two replies never interleave. A closed pipe ends the process quietly (the agent is
  /// gone), and `SIGPIPE` is ignored so that surfaces as a write error instead of a signal.
  public static func standardOutput() -> some LineSink {
    signal(SIGPIPE, SIG_IGN)
    return StandardOutputSink()
  }
}

private actor StandardOutputSink: LineSink {
  func write(_ line: JSString) async {
    let bytes = line.utf8Bytes + [0x0A]
    var written = 0
    while written < bytes.count {
      let count = bytes[written...].withUnsafeBytes { Foundation.write(STDOUT_FILENO, $0.baseAddress, $0.count) }
      if count < 0 {
        if errno == EINTR { continue }
        exit(0)
      }
      written += count
    }
  }
}
