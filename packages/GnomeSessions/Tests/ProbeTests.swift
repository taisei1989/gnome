import Foundation
import Testing

@testable import GnomeSessions

private func ghJSON(
  number: Int = 42, state: String = "OPEN", draft: Bool = false, title: String = "検索を速くする", merged: String? = nil
) -> String {
  let mergedAt = merged.map { "\"\($0)\"" } ?? "null"
  return """
    {"number":\(number),"url":"https://github.com/o/r/pull/\(number)","state":"\(state)","isDraft":\(draft),"title":"\(title)","mergedAt":\(mergedAt)}
    """
}

@Suite("gh pr view output")
struct PullRequestParseTests {
  @Test func openDraftMergedAndClosed() throws {
    let open = try #require(PullRequestProbe.parse(ghJSON()))
    #expect(
      open == PullRequestObservation(url: "https://github.com/o/r/pull/42", number: 42, state: .open, title: "検索を速くする"))
    #expect(try #require(PullRequestProbe.parse(ghJSON(draft: true))).state == .draft)
    #expect(
      try #require(PullRequestProbe.parse(ghJSON(state: "MERGED", merged: "2026-12-01T01:02:03Z"))).state == .merged)
    #expect(try #require(PullRequestProbe.parse(ghJSON(state: "CLOSED"))).state == .closed)
  }

  @Test func aMergeTimestampWinsOverTheState() throws {
    #expect(
      try #require(PullRequestProbe.parse(ghJSON(state: "CLOSED", merged: "2026-12-01T01:02:03Z"))).state == .merged)
    #expect(try #require(PullRequestProbe.parse(ghJSON(state: "OPEN", draft: true, merged: "x"))).state == .merged)
  }

  @Test func theStateIsCaseInsensitive() throws {
    #expect(try #require(PullRequestProbe.parse(ghJSON(state: "open"))).state == .open)
  }

  @Test func aMissingTitleIsEmpty() throws {
    let text = #"{"number":1,"url":"https://github.com/o/r/pull/1","state":"OPEN"}"#
    #expect(try #require(PullRequestProbe.parse(text)).title == "")
  }

  @Test(arguments: [
    "", "gh: not found", "[]", "{}", #"{"number":1,"state":"OPEN"}"#, #"{"url":"u","number":1,"state":"WEIRD"}"#,
    #"{"url":"","number":1,"state":"OPEN"}"#, #"{"url":"u","number":-1,"state":"OPEN"}"#,
    #"{"url":"u","state":"OPEN"}"#,
    #"{"url":"u","number":1}"#,
    #"{"url":"u","number":1e300,"state":"OPEN"}"#, #"{"url":"u","number":1.5,"state":"OPEN"}"#,
    #"{"url":"u","number":9223372036854775807000,"state":"OPEN"}"#,
  ])
  func whatIsNotAPullRequestIsNil(text: String) {
    #expect(PullRequestProbe.parse(text) == nil)
  }
}

@Suite("git facts")
struct GitFactsTests {
  @Test(arguments: [
    ("https://github.com/taisei1989/gnome.git", "taisei1989/gnome"),
    ("https://github.com/taisei1989/gnome", "taisei1989/gnome"),
    ("git@github.com:taisei1989/gnome.git", "taisei1989/gnome"), ("ssh://git@github.com/o/r.git", "o/r"),
    ("https://github.com/o/r/", "o/r"), ("https://user:token@github.com/o/r.git", "o/r"),
    ("ssh://git@ghe.example.com:2222/team/proj.git", "team/proj"),
  ])
  func remotes(remote: String, repository: String) {
    #expect(GitProbe.repository(fromRemote: remote) == repository)
  }

  @Test(arguments: ["", "origin", "/", ".git"])
  func notARemote(remote: String) {
    #expect(GitProbe.repository(fromRemote: remote) == nil)
  }

  @Test func theDefaultBranchesAreNotLookedUp() {
    #expect(GitProbe.isDefaultBranch("main"))
    #expect(GitProbe.isDefaultBranch("master"))
    #expect(GitProbe.isDefaultBranch(nil))
    #expect(!GitProbe.isDefaultBranch("feat/search"))
    #expect(!GitProbe.isDefaultBranch("main-2"))
  }

  @Test func factsFromGit() async {
    let board = TempBoard()
    board.fakeGit(branch: "feat/tb-3-search", remote: "git@github.com:o/r.git")
    let facts = await GitProbe.facts(cwd: board.root, locator: board.locator, base: board.environment())
    #expect(facts == GitProbe.Facts(branch: "feat/tb-3-search", repository: "o/r"))
  }

  @Test func aDetachedHeadHasNoBranch() async {
    let board = TempBoard()
    board.fakeGit(branch: "HEAD", remote: "https://github.com/o/r.git")
    let facts = await GitProbe.facts(cwd: board.root, locator: board.locator, base: board.environment())
    #expect(facts == GitProbe.Facts(branch: nil, repository: "o/r"))
  }

  @Test func aFailingGitKnowsNothing() async {
    let board = TempBoard()
    board.script("git", "echo 'fatal: not a git repository' >&2\nexit 128")
    let facts = await GitProbe.facts(cwd: board.root, locator: board.locator, base: board.environment())
    #expect(facts == GitProbe.Facts())
  }
}

@Suite("gh pr list output")
struct PullRequestListParseTests {
  @Test func headAndCreationTimeAreRead() throws {
    let text = """
      {"number":3,"url":"https://github.com/o/r/pull/3","state":"OPEN","isDraft":false,"title":"t","mergedAt":null,"headRefName":"feat/x","createdAt":"2026-12-01T10:20:30Z"}
      """
    let pull = try #require(PullRequestProbe.parse(text))
    #expect(pull.head == "feat/x")
    #expect(pull.createdAt == Date(timeIntervalSince1970: 1_796_120_430))
    #expect(try #require(PullRequestProbe.parse(ghJSON())).head == nil)
  }

  @Test func aListIsParsedInOrderAndAnEmptyListIsEmpty() throws {
    let list = try #require(PullRequestProbe.parseList("[\(ghJSON(number: 2, state: "CLOSED")),\(ghJSON(number: 5))]"))
    #expect(list.map(\.number) == [2, 5])
    #expect(list.map(\.state) == [.closed, .open])
    #expect(try #require(PullRequestProbe.parseList("[]")).isEmpty)
  }

  @Test(arguments: ["", "{}", "[1]", "[{}]", "nope", #"[{"url":"u","number":1,"state":"WEIRD"}]"#])
  func whatIsNotAListOfPullRequestsIsNil(text: String) {
    #expect(PullRequestProbe.parseList(text) == nil)
  }

  @Test(arguments: [
    ("https://github.com/o/r/pull/12", "o/r", 12),
    ("https://github.com/my-org/my.repo_x/pull/1", "my-org/my.repo_x", 1),
  ])
  func aPullRequestUrl(url: String, repository: String, number: Int) {
    #expect(PullRequestURL.parse(url) == PullRequestURL(repository: repository, number: number))
  }

  @Test(arguments: [
    "", "https://github.com/o/r/pull/", "https://github.com/o/r/pull/x", "https://github.com/o/r/pulls/3",
    "https://github.com/o/r/pull/3/files", "https://example.com/o/r/pull/3", "http://github.com/o/r/pull/3",
    "https://github.com/o/pull/3", "https://github.com/o/r/pull/12345678901",
  ])
  func notAPullRequestUrl(text: String) {
    #expect(PullRequestURL.parse(text) == nil)
  }
}

@Suite("gh probes")
struct PullRequestProbeTests {
  private func viewBranch(_ board: TempBoard, timeout: TimeInterval = 20) async -> ProbeResult<PullRequestObservation> {
    await PullRequestProbe.viewBranch(
      cwd: board.root, locator: board.locator, base: board.environment(), timeout: timeout)
  }

  @Test func theBranchsPullRequestIsViewedInTheSessionsDirectory() async throws {
    let board = TempBoard()
    board.fakeGH(response: ghJSON())
    guard case .found(let observation) = await viewBranch(board) else { Issue.record("not found"); return }
    #expect(observation.number == 42)
    #expect(observation.state == .open)
    let call = try #require(board.ghCalls().first)
    #expect(call.hasSuffix(": pr view --json \(PullRequestProbe.fields)"))
    #expect(call.contains((board.root as NSString).lastPathComponent))
  }

  @Test func aPullRequestByUrl() async throws {
    let board = TempBoard()
    board.fakeGH(response: ghJSON(number: 7, state: "MERGED", merged: "2026-12-01T00:00:00Z"))
    let result = await PullRequestProbe.view(
      url: "https://github.com/o/r/pull/7", locator: board.locator, base: board.environment())
    guard case .found(let observation) = result else { Issue.record("not found: \(result)"); return }
    #expect(observation.state == .merged)
    #expect(
      try #require(board.ghCalls().first).hasSuffix(
        ": pr view https://github.com/o/r/pull/7 --json \(PullRequestProbe.fields)"))
  }

  @Test func theBranchsPullRequestsAreListedByRepositoryFromAnyDirectory() async throws {
    let board = TempBoard()
    board.fakeGH(
      response: "[\(ghJSON(number: 4)),\(ghJSON(number: 5, state: "MERGED", merged: "2026-12-01T00:00:00Z"))]")
    let result = await PullRequestProbe.list(
      repository: "o/r", branch: "feat/x", locator: board.locator, base: board.environment())
    guard case .found(let list) = result else { Issue.record("not found: \(result)"); return }
    #expect(list.map(\.number) == [4, 5])
    let call = try #require(board.ghCalls().first)
    #expect(
      call.hasSuffix(
        ": pr list --repo o/r --head feat/x --state all --json \(PullRequestProbe.fields) --limit 5"))
  }

  @Test func aBranchWithoutPullRequestsIsAnEmptyListNotAFailure() async {
    let board = TempBoard()
    board.fakeGH(response: "[]")
    #expect(
      await PullRequestProbe.list(repository: "o/r", branch: "b", locator: board.locator, base: board.environment())
        == .found([]))
  }

  @Test func aFailingOrNonsensicalListIsAFailure() async {
    let board = TempBoard()
    board.fakeGH(stderr: "HTTP 502", status: 1)
    guard
      case .failed(let message) = await PullRequestProbe.list(
        repository: "o/r", branch: "b", locator: board.locator, base: board.environment())
    else { Issue.record("not a failure"); return }
    #expect(message.contains("gh exited 1"))
    board.fakeGH(response: "{}")
    #expect(
      await PullRequestProbe.list(repository: "o/r", branch: "b", locator: board.locator, base: board.environment())
        == .failed("gh printed something unexpected"))
  }

  @Test func theRepositoryNameComesFromGhRepoView() async throws {
    let board = TempBoard()
    board.fakeGH(response: #"{"nameWithOwner":"owner/name"}"#)
    #expect(
      await PullRequestProbe.repositoryName(cwd: board.root, locator: board.locator, base: board.environment())
        == "owner/name")
    #expect(try #require(board.ghCalls().first).hasSuffix(": repo view --json nameWithOwner"))
    board.fakeGH(response: #"{"nameWithOwner":"nonsense"}"#)
    #expect(
      await PullRequestProbe.repositoryName(cwd: board.root, locator: board.locator, base: board.environment()) == nil)
  }

  @Test func noPullRequestForTheBranchIsAbsentNotAFailure() async {
    let board = TempBoard()
    board.fakeGH(stderr: #"no pull requests found for branch "feat/x""#, status: 1)
    #expect(await viewBranch(board) == .absent)
  }

  @Test func anyOtherFailureSaysWhy() async {
    let board = TempBoard()
    board.fakeGH(stderr: "HTTP 401: Bad credentials", status: 1)
    guard case .failed(let message) = await viewBranch(board) else { Issue.record("not failed"); return }
    #expect(message.contains("gh exited 1"))
    #expect(message.contains("Bad credentials"))
  }

  @Test func ghMissing() async {
    let board = TempBoard()
    #expect(await viewBranch(board) == .failed("gh not found"))
  }

  @Test func unexpectedOutputIsAFailure() async {
    let board = TempBoard()
    board.fakeGH(response: "not json at all")
    #expect(await viewBranch(board) == .failed("gh printed something unexpected"))
  }

  @Test func ghRunsWithoutPromptsColorOrAnInheritedPath() async throws {
    let board = TempBoard()
    board.script(
      "gh",
      "echo \"prompt=$GH_PROMPT_DISABLED color=$NO_COLOR pager=$GH_PAGER path=$PATH\" > '\(board.tools)/gh.env'\necho '\(ghJSON())'"
    )
    _ = await PullRequestProbe.viewBranch(
      cwd: board.root, locator: board.locator, base: ["PATH": "/evil", "HOME": board.home])
    #expect(board.read(board.tools + "/gh.env") == "prompt=1 color=1 pager=cat path=\(board.locator.pathValue)\n")
  }

  @Test(.tags(.timing)) func aGhThatHangsIsStoppedAtTheTimeout() async {
    let board = TempBoard()
    board.script("gh", "sleep 30")
    let started = Date()
    guard case .failed(let message) = await viewBranch(board, timeout: 0.5) else { Issue.record("not failed"); return }
    #expect(message.contains("timed out"))
    #expect(Date().timeIntervalSince(started) < 10)
  }
}

@Suite("Child processes")
struct ChildRunnerTests {
  private let environment = ["PATH": "/usr/bin:/bin"]

  @Test func exitCodeAndBothStreams() {
    let result = ChildRunner.run(
      executable: "/bin/sh", arguments: ["-c", "echo out; echo err >&2; exit 3"], environment: environment, timeout: 10)
    #expect(result.status == 3)
    #expect(result.stdoutText == "out\n")
    #expect(result.stderrText == "err\n")
    #expect(!result.timedOut)
    #expect(result.launchError == nil)
    #expect(!result.succeeded)
  }

  @Test func stdinIsDeliveredAndClosed() {
    let result = ChildRunner.run(
      executable: "/bin/cat", arguments: [], environment: environment, input: Array("こんにちは\n".utf8), timeout: 10)
    #expect(result.stdoutText == "こんにちは\n")
    #expect(result.succeeded)
  }

  @Test func inputLargerThanAPipeDoesNotDeadlock() {
    let input = [UInt8](repeating: UInt8(ascii: "x"), count: 600_000)
    let result = ChildRunner.run(
      executable: "/bin/cat", arguments: [], environment: environment, input: input, timeout: 30, outputLimit: 1 << 20)
    #expect(result.stdout.count == 600_000)
    #expect(result.succeeded)
  }

  @Test func outputBeyondTheLimitIsDroppedButStillDrained() {
    let result = ChildRunner.run(
      executable: "/bin/sh", arguments: ["-c", "head -c 300000 /dev/zero"], environment: environment, timeout: 30,
      outputLimit: 100)
    #expect(result.stdout.count == 100)
    #expect(result.succeeded)
  }

  @Test func theEnvironmentIsExactlyWhatWasPassed() {
    let result = ChildRunner.run(
      executable: "/usr/bin/env", arguments: [], environment: ["ONLY": "this"], timeout: 10)
    #expect(result.stdoutText == "ONLY=this\n")
  }

  @Test func theWorkingDirectory() throws {
    let board = TempBoard()
    let result = ChildRunner.run(
      executable: "/bin/pwd", arguments: [], environment: environment, directory: board.root, timeout: 10)
    let printed = result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
    #expect(
      URL(fileURLWithPath: printed).resolvingSymlinksInPath().path
        == URL(fileURLWithPath: board.root).resolvingSymlinksInPath().path)
  }

  @Test func aMissingExecutableIsALaunchError() {
    let result = ChildRunner.run(executable: "/nonexistent/tool", arguments: [], environment: environment, timeout: 10)
    #expect(result.status == -1)
    #expect(result.launchError?.contains("/nonexistent/tool") == true)
    #expect(!result.succeeded)
  }

  @Test func aSignalIsReportedAs128PlusTheSignal() {
    let result = ChildRunner.run(
      executable: "/bin/sh", arguments: ["-c", "kill -9 $$"], environment: environment, timeout: 10)
    #expect(result.status == 128 + 9)
    #expect(!result.timedOut)
  }

  @Test func aChildThatNeverReadsItsInputDoesNotHangUs() {
    let result = ChildRunner.run(
      executable: "/bin/sh", arguments: ["-c", "exit 0"], environment: environment,
      input: [UInt8](repeating: 1, count: 400_000), timeout: 10)
    #expect(result.succeeded)
  }

  @Test func runOffThreadIsTheSameThing() async {
    let result = await ChildRunner.runOffThread(
      executable: "/bin/echo", arguments: ["hi"], environment: environment, timeout: 10)
    #expect(result.stdoutText == "hi\n")
  }

  @Test(.tags(.timing)) func theWholeProcessGroupIsKilledAtTheTimeout() async throws {
    let board = TempBoard()
    let pidFile = board.root + "/grandchild.pid"
    let started = Date()
    let result = await ChildRunner.runOffThread(
      executable: "/bin/sh", arguments: ["-c", "sleep 60 & echo $! > '\(pidFile)'; wait"], environment: environment,
      timeout: 1)
    #expect(result.timedOut)
    #expect(!result.succeeded)
    #expect(result.status == 128 + 9)
    #expect(Date().timeIntervalSince(started) < 15)
    let text = try #require(board.read(pidFile)).trimmingCharacters(in: .whitespacesAndNewlines)
    let grandchild = try #require(pid_t(text))
    var gone = false
    for _ in 0..<50 {
      if kill(grandchild, 0) != 0 && errno == ESRCH {
        gone = true
        break
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    #expect(gone, "the grandchild \(grandchild) is still running")
    if !gone { kill(grandchild, SIGKILL) }
  }

  @Test(.tags(.timing)) func aChildThatClosesItsStreamsButLingersIsKilledAtTheDeadline() {
    let started = Date()
    let result = ChildRunner.run(
      executable: "/bin/sh", arguments: ["-c", "exec >&- 2>&-; sleep 60"], environment: environment, timeout: 1)
    #expect(result.timedOut)
    #expect(Date().timeIntervalSince(started) < 15)
  }
}

@Suite("Detached spawn")
struct DetachedSpawnTests {
  @Test(.tags(.timing)) func theChildLeadsItsOwnSessionAndHasNoStdio() throws {
    let board = TempBoard()
    let marker = board.root + "/marker"
    let script = board.script("detached", "cat >/dev/null\necho \"eof foo=$FOO\" > '\(marker)'\nsleep 3")
    let spawned = DetachedSpawn.spawn(
      executable: script, arguments: [], environment: ["FOO": "bar", "PATH": "/usr/bin:/bin"])
    guard case .success(let pid) = spawned else { Issue.record("not spawned: \(spawned)"); return }
    defer {
      kill(pid, SIGKILL)
      var status: Int32 = 0
      waitpid(pid, &status, 0)
    }
    #expect(getsid(pid) == pid)
    #expect(getpgid(pid) == pid)
    // stdin is /dev/null: `cat` sees EOF at once instead of waiting for whoever started us
    var seen = false
    for _ in 0..<50 {
      if board.read(marker) == "eof foo=bar\n" {
        seen = true
        break
      }
      usleep(100_000)
    }
    #expect(seen)
  }

  @Test func aMissingExecutableIsAFailure() {
    let result = DetachedSpawn.spawn(executable: "/nonexistent/gnome-mcp", arguments: [], environment: [:])
    guard case .failure(let error) = result else { Issue.record("spawned"); return }
    #expect(error.message.contains("/nonexistent/gnome-mcp"))
  }
}
