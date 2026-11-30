import Foundation
import Testing

@testable import GnomeIntegrations

@Suite("ProcessRunner", .tags(.timing))
struct ProcessRunnerTests {
  private func runner(_ temp: TempDirectory, path: String = "/usr/bin:/bin") -> ProcessRunner {
    ProcessRunner(environment: ["HOME": temp.path, "PATH": path])
  }

  /// I2: one argv item stays one item, whatever it contains.
  @Test func argumentsArriveAsIsWithNoShellInBetween() async throws {
    let temp = try TempDirectory()
    defer { temp.remove() }
    let tool = try temp.script("show", #"for a in "$@"; do printf '[%s]\n' "$a"; done"#)
    let hostile = ["two words", "it's", "\"q\"", "$HOME", "`x`", "a;b", "*", "", "日本語", "-n", "\\n", "a\nb"]
    let out = await runner(temp).run(tool, hostile, timeout: .seconds(5))
    #expect(out.code == 0 && out.launchFailure == nil && !out.timedOut)
    #expect(out.stdout == hostile.map { "[\($0)]\n" }.joined())
  }

  @Test func stdinStdoutStderrAndTheExitStatus() async throws {
    let temp = try TempDirectory()
    defer { temp.remove() }
    let tool = try temp.script("tool", #"read -r line; echo "got:$line"; echo oops >&2; exit 7"#)
    let out = await runner(temp).run(tool, [], stdin: "hello\nsecond\n", timeout: .seconds(5))
    #expect(out.code == 7)
    #expect(out.stdout == "got:hello\n")
    #expect(out.stderr == "oops\n")
  }

  @Test func aBareToolNameIsFoundOnTheExplicitPATH_homeLocalBinFirst() async throws {
    let temp = try TempDirectory()
    defer { temp.remove() }
    try temp.script(".local/bin/mytool", "echo from-local-bin")
    try temp.script("other/mytool", "echo from-path")
    let out = await runner(temp, path: temp.file("other") + ":/usr/bin:/bin").run("mytool", [], timeout: .seconds(5))
    #expect(out.stdout == "from-local-bin\n")
    let search = runner(temp, path: "/x:/y").searchDirectories
    #expect(search == [temp.path + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/x", "/y"])
    // the child sees the same PATH
    let echo = try temp.script("showpath", #"echo "$PATH""#)
    let seen = await runner(temp, path: "/x:/y").run(echo, [], timeout: .seconds(5))
    #expect(seen.stdout == search.joined(separator: ":") + "\n")
  }

  @Test func aMissingToolIsCommandNotFound() async throws {
    let temp = try TempDirectory()
    defer { temp.remove() }
    let out = await runner(temp).run("definitely-not-installed-tool", ["a"], timeout: .seconds(5))
    #expect(
      out.code == 127 && out.launchFailure == "ENOENT"
        && out.stderr == "definitely-not-installed-tool: command not found")
  }

  @Test func aPathThatCannotBeExecutedReportsTheErrno() async throws {
    let temp = try TempDirectory()
    defer { temp.remove() }
    let missing = await runner(temp).run(temp.file("nope"), [], timeout: .seconds(5))
    #expect(missing.launchFailure == "ENOENT")
    try temp.write("plain", "not executable")
    let plain = await runner(temp).run(temp.file("plain"), [], timeout: .seconds(5))
    #expect(plain.launchFailure == "EACCES")
    let directory = await runner(temp).run(temp.path, [], timeout: .seconds(5))
    #expect(directory.launchFailure == "EACCES")
  }

  @Test func aTimeoutKillsTheWholeProcessGroup() async throws {
    let temp = try TempDirectory()
    defer { temp.remove() }
    // a shell that starts a grandchild holding the pipes open
    let tool = try temp.script("slow", "sleep 30 & sleep 30; echo unreachable")
    let started = ContinuousClock.now
    let out = await runner(temp).run(tool, [], timeout: .milliseconds(300))
    let elapsed = ContinuousClock.now - started
    #expect(out.timedOut)
    #expect(out.code != 0)
    #expect(elapsed < .seconds(5), "took \(elapsed)")
    #expect(!out.stdout.contains("unreachable"))
  }

  @Test func cancellingTheCallerKillsTheChild() async throws {
    let temp = try TempDirectory()
    defer { temp.remove() }
    let tool = try temp.script("slow", "sleep 30")
    let processes = runner(temp)
    let task = Task { await processes.run(tool, [], timeout: .seconds(60)) }
    try await Task.sleep(for: .milliseconds(200))
    let started = ContinuousClock.now
    task.cancel()
    let out = await task.value
    #expect(ContinuousClock.now - started < .seconds(5))
    #expect(!out.timedOut && out.code != 0)
  }

  @Test func largeInputAndOutputDoNotDeadlock() async throws {
    let temp = try TempDirectory()
    defer { temp.remove() }
    let big = String(repeating: "0123456789abcdef", count: 100_000)  // 1.6 MB, far above a pipe buffer
    let out = await runner(temp).run("/bin/cat", [], stdin: big, timeout: .seconds(20))
    #expect(out.code == 0 && out.stdout.utf8.count == big.utf8.count)
  }

  @Test func aProcessThatStopsReadingStdinDoesNotKillUs() async throws {
    let temp = try TempDirectory()
    defer { temp.remove() }
    let tool = try temp.script("deaf", "exit 3")
    let big = String(repeating: "x", count: 2_000_000)
    let out = await runner(temp).run(tool, [], stdin: big, timeout: .seconds(10))
    #expect(out.code == 3 && out.launchFailure == nil)
  }

  @Test func manyRunsAtOnceStayIndependent() async throws {
    let temp = try TempDirectory()
    defer { temp.remove() }
    let tool = try temp.script("echoarg", #"echo "$1""#)
    let processes = runner(temp)
    let results = await withTaskGroup(of: String.self) { group in
      for index in 0..<40 { group.addTask { await processes.run(tool, ["n\(index)"], timeout: .seconds(20)).stdout } }
      return await group.reduce(into: []) { $0.append($1) }
    }
    #expect(Set(results) == Set((0..<40).map { "n\($0)\n" }))
  }
}
