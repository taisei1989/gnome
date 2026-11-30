import Foundation
import Testing

@testable import GnomeInstall

@Suite("MCPSession failures")
struct SessionFailureTests {
  /// Finding 9. A server that refuses its command line writes one line to stderr and exits at once. Whether the
  /// parent's first write reaches it (and the failure is "no reply") or hits the closed pipe (EPIPE) is a race that
  /// used to decide whether the report carried the server's own words: only the first path read stderr. Here the exit
  /// is awaited first, so the write path is the one under test every time.
  @Test func aServerThatExitsBeforeTheFirstWriteStillSaysWhy() throws {
    let t = TempHome()
    let server = t.script("refuses", "#!/bin/sh\necho 'wrong command line: --flag x expected' >&2\nexit 3\n")
    var session = try MCPSession.start(executable: server, arguments: [], environment: [:], directory: t.home)
    defer { session.close() }
    #expect(session.child.waitForExit(timeout: 30) == 3)

    do {
      _ = try session.initialize()
      Issue.record("the exited server cannot answer")
    } catch {
      #expect(error.message.contains("wrong command line: --flag x expected"), "\(error.message)")
      #expect(error.message.contains("status 3"), "\(error.message)")
    }
  }

  /// The other half of the same race: stdout reaches EOF before the stderr pipe is drained.
  @Test func stderrWrittenAfterStdoutClosedIsStillReported() throws {
    let t = TempHome()
    let server = t.script("late", "#!/bin/sh\nexec 1>&-\nread -r line\necho 'late words' >&2\nexit 4\n")
    var session = try MCPSession.start(executable: server, arguments: [], environment: [:], directory: t.home)
    defer { session.close() }
    do {
      _ = try session.initialize()
      Issue.record("the server never answers")
    } catch {
      #expect(error.message.contains("late words"), "\(error.message)")
      #expect(error.message.contains("status 4"), "\(error.message)")
    }
  }
}
