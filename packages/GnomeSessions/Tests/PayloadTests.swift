import Foundation
import Testing

@testable import GnomeSessions

// Hook payloads as the three agents send them (realistic JSON, extra fields included), the session identity and the
// record file names.

private func normalize(_ agent: SessionAgent, _ kind: SessionEventKind, _ json: String) -> SessionEvent? {
  PayloadNormalizer.normalize(agent: agent, kind: kind, payload: Array(json.utf8))
}

private let worktree = "/Users/someone/.t3/worktrees/gnome/t3-0f3c"

@Suite("Payloads: Claude Code")
struct ClaudePayloadTests {
  @Test func userPromptSubmit() throws {
    let json = """
      {"session_id":"6f2f4c1e-7e1d-4d57-9a5b-0d1a1d3f3a10","transcript_path":"/Users/someone/.claude/projects/p/6f2f.jsonl",
       "cwd":"\(worktree)","permission_mode":"default","hook_event_name":"UserPromptSubmit",
       "prompt":"  TB-12 の検索を速くして\\n二行目  "}
      """
    let event = try #require(normalize(.claude, .prompt, json))
    #expect(event.agent == .claude)
    #expect(event.kind == .prompt)
    #expect(event.sessionId == "6f2f4c1e-7e1d-4d57-9a5b-0d1a1d3f3a10")
    #expect(event.cwd == worktree)
    #expect(event.prompt == "TB-12 の検索を速くして\n二行目")
    #expect(event.mentionsPullRequest == false)
  }

  @Test func sessionStartCarriesNoPrompt() throws {
    let json = """
      {"session_id":"s1","cwd":"\(worktree)","hook_event_name":"SessionStart","source":"startup","model":"claude-opus-4"}
      """
    let event = try #require(normalize(.claude, .sessionStart, json))
    #expect(event.sessionId == "s1")
    #expect(event.prompt == nil)
  }

  @Test func aPromptFieldOnAnotherEventIsNotAPrompt() throws {
    let event = try #require(normalize(.claude, .stop, #"{"session_id":"s1","prompt":"leftover"}"#))
    #expect(event.prompt == nil)
  }

  @Test func bashGhPrCreateWithTheUrlInTheOutput() throws {
    let json = """
      {"session_id":"s1","cwd":"\(worktree)","hook_event_name":"PostToolUse","tool_name":"Bash",
       "tool_input":{"command":"gh pr create --title \\"Faster search\\" --body done","description":"Open the PR"},
       "tool_response":{"stdout":"https://github.com/taisei1989/gnome/pull/42\\n","stderr":"","interrupted":false}}
      """
    let event = try #require(normalize(.claude, .tool, json))
    #expect(event.toolName == "Bash")
    #expect(event.mentionsPullRequest)
  }

  @Test func bashThatPrintsAPullRequestUrl() throws {
    let json = """
      {"session_id":"s1","tool_name":"Bash","tool_input":{"command":"git push -u origin HEAD"},
       "tool_response":{"stdout":"remote: https://github.com/o/r/pull/7 \\n","stderr":""}}
      """
    #expect(try #require(normalize(.claude, .tool, json)).mentionsPullRequest)
  }

  @Test func theT3PullRequestTools() throws {
    for name in [
      "mcp__t3-code__pull_request_create", "mcp__t3-code__pull_request_merge", "mcp__github__create_pull_request",
    ] {
      let json = #"{"session_id":"s1","tool_name":"\#(name)","tool_input":{},"tool_response":{}}"#
      #expect(try #require(normalize(.claude, .tool, json)).mentionsPullRequest, "\(name)")
    }
  }

  @Test func anOrdinaryToolCallMentionsNothing() throws {
    let json = """
      {"session_id":"s1","tool_name":"Bash","tool_input":{"command":"ls -la /tmp"},
       "tool_response":{"stdout":"total 0\\nREADME about pull requests in general\\n","stderr":""}}
      """
    #expect(try #require(normalize(.claude, .tool, json)).mentionsPullRequest == false)
    let read =
      #"{"session_id":"s1","tool_name":"Read","tool_input":{"file_path":"/x/pull/notes.md"},"tool_response":"x"}"#
    #expect(try #require(normalize(.claude, .tool, read)).mentionsPullRequest == false)
  }

  @Test func theToolResponseIsOnlySearchedOnAToolEvent() throws {
    let json = #"{"session_id":"s1","tool_name":"Bash","tool_response":{"stdout":"https://github.com/o/r/pull/7"}}"#
    #expect(try #require(normalize(.claude, .stop, json)).mentionsPullRequest == false)
  }

  @Test(arguments: ["", "not json", "[1,2]", "\"text\"", "null", "{"])
  func whatIsNotAJSONObjectIsNothing(text: String) {
    #expect(normalize(.claude, .prompt, text) == nil)
  }

  @Test func emptyAndNonStringFieldsAreNil() throws {
    let event = try #require(normalize(.claude, .prompt, #"{"session_id":"","cwd":7,"prompt":"   "}"#))
    #expect(event.sessionId == nil)
    #expect(event.cwd == nil)
    #expect(event.prompt == nil)
  }

  @Test func aHugeToolResponseIsCutBeforeTheSearch() throws {
    let filler = String(repeating: "x", count: PayloadNormalizer.scanLimit + 10)
    let json =
      #"{"session_id":"s1","tool_name":"Bash","tool_response":{"stdout":"\#(filler) https://github.com/o/r/pull/7"}}"#
    #expect(try #require(normalize(.claude, .tool, json)).mentionsPullRequest == false)
  }
}

@Suite("Payloads: Codex")
struct CodexPayloadTests {
  @Test func userPromptSubmit() throws {
    let json = """
      {"session_id":"019a8f3e-0b1c-7c52-9d3a-1f2e3d4c5b6a","turn_id":"turn-3","transcript_path":null,
       "cwd":"\(worktree)","hook_event_name":"UserPromptSubmit","model":"gpt-5-codex","prompt":"レビューの指摘を直して"}
      """
    let event = try #require(normalize(.codex, .prompt, json))
    #expect(event.agent == .codex)
    #expect(event.sessionId == "019a8f3e-0b1c-7c52-9d3a-1f2e3d4c5b6a")
    #expect(event.cwd == worktree)
    #expect(event.prompt == "レビューの指摘を直して")
  }

  @Test func postToolUseWithAGhCommand() throws {
    let json = """
      {"session_id":"c1","turn_id":"t1","cwd":"\(worktree)","hook_event_name":"PostToolUse","model":"gpt-5-codex",
       "tool_name":"Bash","tool_use_id":"call_1","tool_input":{"command":"gh pr create --fill"},
       "tool_response":"{\\"output\\":\\"https://github.com/o/r/pull/9\\\\n\\",\\"metadata\\":{\\"exit_code\\":0}}"}
      """
    let event = try #require(normalize(.codex, .tool, json))
    #expect(event.toolName == "Bash")
    #expect(event.mentionsPullRequest)
  }

  @Test func aShellToolThatOnlyListsFiles() throws {
    let json = #"{"session_id":"c1","tool_name":"shell","tool_input":{"command":["ls","-la"]},"tool_response":"ok"}"#
    #expect(try #require(normalize(.codex, .tool, json)).mentionsPullRequest == false)
  }

  @Test func stop() throws {
    let event = try #require(
      normalize(
        .codex, .stop, #"{"session_id":"c1","cwd":"\#(worktree)","hook_event_name":"Stop","stop_hook_active":false}"#))
    #expect(event.kind == .stop)
    #expect(event.sessionId == "c1")
  }
}

@Suite("Payloads: Antigravity")
struct AntigravityPayloadTests {
  @Test func preInvocationCarriesTheLastUserInput() throws {
    let json = """
      {"conversationId":"conv-7d2","cwd":"\(worktree)","invocationNum":4,"lastUserInput":"TB-3 を進めて","trajectoryId":"tr-1"}
      """
    let event = try #require(normalize(.antigravity, .prompt, json))
    #expect(event.agent == .antigravity)
    #expect(event.sessionId == "conv-7d2")
    #expect(event.cwd == worktree)
    #expect(event.prompt == "TB-3 を進めて")
    #expect(event.invocation == 4)
  }

  @Test func theSnakeCaseNamesAreNotRead() throws {
    let event = try #require(normalize(.antigravity, .prompt, #"{"session_id":"x","prompt":"y"}"#))
    #expect(event.sessionId == nil)
    #expect(event.prompt == nil)
  }

  @Test func aToolCallThatCreatesAPullRequest() throws {
    let json = """
      {"conversationId":"conv-7d2","cwd":"\(worktree)","toolCall":{"name":"run_command","args":{"CommandLine":"gh pr create --fill","Cwd":"\(worktree)"}},
       "toolResult":"Creating pull request...\\nhttps://github.com/o/r/pull/21\\n"}
      """
    let event = try #require(normalize(.antigravity, .tool, json))
    #expect(event.toolName == "run_command")
    #expect(event.mentionsPullRequest)
  }

  @Test func aToolCallThatMentionsNothing() throws {
    let json = #"{"conversationId":"c","toolCall":{"name":"view_file","args":{"AbsolutePath":"/x/README.md"}}}"#
    let event = try #require(normalize(.antigravity, .tool, json))
    #expect(event.toolName == "view_file")
    #expect(event.mentionsPullRequest == false)
  }

  // `Int(number)` traps on a Double that is not a whole number in range: a payload is not trusted with that.
  @Test(arguments: ["1e300", "9223372036854775807", "9223372036854775808", "-1e300", "1.5", "4.0000001"])
  func aNumberThatIsNotASmallWholeIsNoInvocationNumberAndNeverATrap(number: String) throws {
    let json = #"{"conversationId":"c","lastUserInput":"x","invocationNum":\#(number)}"#
    let event = try #require(normalize(.antigravity, .prompt, json))
    #expect(event.invocation == nil)
    #expect(event.prompt == "x")
  }

  @Test func aWholeNumberWrittenWithAnExponentIsStillOne() throws {
    let event = try #require(normalize(.antigravity, .prompt, #"{"conversationId":"c","invocationNum":4e0}"#))
    #expect(event.invocation == 4)
  }

  @Test func theInvocationNumberMayBeMissing() throws {
    #expect(
      try #require(normalize(.antigravity, .prompt, #"{"conversationId":"c","lastUserInput":"x"}"#)).invocation == nil)
  }
}

@Suite("Pull request mentions")
struct PullRequestMentionTests {
  @Test(arguments: [
    "https://github.com/o/r/pull/1", "see https://github.com/o/r/pull/123/files", "(/pull/9)", "a/pull/0",
  ])
  func urls(text: String) {
    #expect(PullRequestMention.containsPullRequestURL(text))
  }

  @Test(arguments: ["", "/pull/", "/pull/x", "pull/12", "/pulls/12", "/pull", "https://example.com/pull-requests"])
  func notUrls(text: String) {
    #expect(PullRequestMention.containsPullRequestURL(text) == false)
  }

  @Test func aToolCallThatPrintsThePullRequestUrlCarriesItAsACandidate() throws {
    let json = """
      {"session_id":"s1","tool_name":"Bash","tool_input":{"command":"gh pr create --fill"},
       "tool_response":{"stdout":"https://github.com/taisei1989/gnome/pull/42\\n","stderr":""}}
      """
    let event = try #require(normalize(.claude, .tool, json))
    #expect(event.pullRequestURLs == ["https://github.com/taisei1989/gnome/pull/42"])
  }

  @Test func theUrlsOfAnAntigravityToolResultAreCandidatesToo() throws {
    let json = """
      {"conversationId":"c","toolCall":{"name":"run_command","args":{"CommandLine":"gh pr create --fill"}},
       "toolResult":"Creating pull request...\\nhttps://github.com/o/r/pull/21\\n"}
      """
    #expect(try #require(normalize(.antigravity, .tool, json)).pullRequestURLs == ["https://github.com/o/r/pull/21"])
  }

  @Test func urlsAreCutAtTheEndOfThePathDeduplicatedAndKeptInOrder() {
    let text =
      "see (https://github.com/o/r/pull/7/files), https://github.com/o/r/pull/7#issuecomment-1 and https://github.com/x-y/z_w.v/pull/12."
    #expect(
      PullRequestMention.urls(in: [text]) == ["https://github.com/o/r/pull/7", "https://github.com/x-y/z_w.v/pull/12"])
    #expect(
      PullRequestMention.urls(in: [
        "https://github.com/a/b/pull/1", "https://github.com/a/b/pull/1 https://github.com/a/b/pull/2",
      ])
        == ["https://github.com/a/b/pull/1", "https://github.com/a/b/pull/2"])
  }

  @Test(arguments: [
    "https://github.com/o/r/issues/7", "https://github.com/o/r/pull/", "https://github.com/o/pull/7",
    "https://example.com/o/r/pull/7", "github.com/o/r/pull/7", "https://github.com/o/r/pull/x",
  ])
  func textThatIsNotAPullRequestUrlYieldsNoCandidate(text: String) {
    #expect(PullRequestMention.urls(in: [text]).isEmpty)
  }

  @Test func aListingOfManyPullRequestsIsNotATrailOfThisSession() {
    let listing = (1...(PullRequestMention.maxURLs + 1)).map { "https://github.com/o/r/pull/\($0)" }.joined(
      separator: "\n")
    #expect(PullRequestMention.urls(in: [listing]).isEmpty)
    let few = (1...PullRequestMention.maxURLs).map { "https://github.com/o/r/pull/\($0)" }.joined(separator: "\n")
    #expect(PullRequestMention.urls(in: [few]).count == PullRequestMention.maxURLs)
  }

  @Test func ghPrCommandsInTheInput() {
    #expect(PullRequestMention.detect(toolName: "Bash", input: #"{"command":"gh pr view 12"}"#, output: ""))
    #expect(PullRequestMention.detect(toolName: "Bash", input: "gh pr checks", output: ""))
    // a JSON-encoded newline right after `gh pr` (`gh pr` alone lists the pull requests)
    #expect(PullRequestMention.detect(toolName: "Bash", input: #"{"command":"echo; gh pr\nls"}"#, output: ""))
    #expect(
      PullRequestMention.detect(toolName: "Bash", input: #"{"command":"echo ghpr 1; gh prefix"}"#, output: "") == false)
    #expect(PullRequestMention.detect(toolName: "Bash", input: #"{"command":"gh issue list"}"#, output: "") == false)
    #expect(PullRequestMention.detect(toolName: nil, input: "", output: "") == false)
  }
}

@Suite("Session identity")
struct SessionIdentityTests {
  private let home = "/Users/someone"

  @Test func theThreadEnvironmentNamesTheRecord() throws {
    let identity = try #require(
      SessionIdentity.resolve(
        agent: .claude, sessionId: "s1", cwd: "/anywhere", environment: ["T3CODE_THREAD_ID": " thr-9 \n"], home: home))
    #expect(identity == SessionIdentity(key: "t3:thr-9", threadId: "thr-9"))
  }

  @Test func theSameThreadKeepsItsRecordAcrossAgentSessions() throws {
    let environment = ["T3CODE_THREAD_ID": "thr-9"]
    let first = SessionIdentity.resolve(agent: .claude, sessionId: "a", cwd: nil, environment: environment, home: home)
    let second = SessionIdentity.resolve(agent: .codex, sessionId: "b", cwd: nil, environment: environment, home: home)
    #expect(first == second)
  }

  @Test func withoutTheEnvironmentTheWorktreePathDecides() throws {
    let identity = try #require(
      SessionIdentity.resolve(
        agent: .codex, sessionId: "019a-x", cwd: home + "/.t3/worktrees/gnome/t3-1", environment: [:], home: home))
    #expect(identity == SessionIdentity(key: "codex:019a-x", threadId: nil))
  }

  @Test func aT3ProfileNeedsNeitherTheEnvironmentNorTheWorktreePath() throws {
    // Codex run by T3 Code from its own home: the hook was installed with `--t3`
    let codex = try #require(
      SessionIdentity.resolve(
        agent: .codex, sessionId: "019a-x", cwd: "/anywhere/at/all", environment: [:], home: home, t3Profile: true))
    #expect(codex == SessionIdentity(key: "codex:019a-x", threadId: nil))
    let antigravity = try #require(
      SessionIdentity.resolve(
        agent: .antigravity, sessionId: "conv-7d2", cwd: nil, environment: [:], home: home, t3Profile: true))
    #expect(antigravity == SessionIdentity(key: "antigravity:conv-7d2", threadId: nil))
  }

  @Test func aT3ProfileWithoutASessionIdCannotBeKeyed() {
    for id in [nil, ""] {
      #expect(
        SessionIdentity.resolve(agent: .codex, sessionId: id, cwd: "/x", environment: [:], home: home, t3Profile: true)
          == nil)
    }
  }

  @Test func theThreadEnvironmentStillWinsOverAT3Profile() throws {
    let identity = try #require(
      SessionIdentity.resolve(
        agent: .codex, sessionId: "s", cwd: nil, environment: ["T3CODE_THREAD_ID": "thr-9"], home: home, t3Profile: true
      ))
    #expect(identity == SessionIdentity(key: "t3:thr-9", threadId: "thr-9"))
  }

  @Test func withoutTheFlagTheSameSessionIsNotOurs() {
    #expect(
      SessionIdentity.resolve(agent: .codex, sessionId: "019a-x", cwd: "/anywhere", environment: [:], home: home)
        == nil)
  }

  @Test func theWorktreePathWithoutASessionIdCannotBeKeyed() {
    #expect(
      SessionIdentity.resolve(
        agent: .claude, sessionId: nil, cwd: home + "/.t3/worktrees/x", environment: [:], home: home)
        == nil)
    #expect(
      SessionIdentity.resolve(
        agent: .claude, sessionId: "", cwd: home + "/.t3/worktrees/x", environment: [:], home: home)
        == nil)
  }

  @Test func anythingElseIsNotOurs() {
    for cwd in [home + "/code/gnome", "/tmp", home + "/.t3/worktrees-old/x", home + "/.t3", "/other/.t3/worktrees/x"] {
      #expect(
        SessionIdentity.resolve(agent: .claude, sessionId: "s", cwd: cwd, environment: [:], home: home) == nil, "\(cwd)"
      )
    }
    #expect(SessionIdentity.resolve(agent: .claude, sessionId: "s", cwd: nil, environment: [:], home: home) == nil)
    #expect(
      SessionIdentity.resolve(
        agent: .claude, sessionId: "s", cwd: home + "/.t3/worktrees/x", environment: ["T3CODE_THREAD_ID": "  "],
        home: home)
        != nil)  // an empty thread id falls back to the path
  }

  @Test func theWorktreeRootItselfAndATrailingSlashHome() {
    #expect(SessionIdentity.isUnderT3Worktrees(home + "/.t3/worktrees", home: home))
    #expect(SessionIdentity.isUnderT3Worktrees(home + "/.t3/worktrees/a/b", home: home + "/"))
    #expect(SessionIdentity.isUnderT3Worktrees("/.t3/worktrees/a", home: "") == false)
  }
}

@Suite("Record file names")
struct FileNameTests {
  @Test func aT3KeyKeepsItsShape() {
    #expect(SessionFiles.fileName(forKey: "t3:0f3c-9a") == "t3_0f3c-9a")
    #expect(SessionFiles.fileName(forKey: "claude:6f2f4c1e-7e1d") == "claude_6f2f4c1e-7e1d")
  }

  @Test func nothingCanLeaveTheDirectoryOrHideItself() {
    for key in ["../../etc/passwd", "t3:/abs", "..", ".hidden", "a/b", "a\\b", "x\u{0}y", ""] {
      let name = SessionFiles.fileName(forKey: key)
      #expect(!name.contains("/"), "\(key)")
      #expect(!name.hasPrefix("."), "\(key)")
      #expect(!name.isEmpty, "\(key)")
      #expect(name.unicodeScalars.allSatisfy { $0.isASCII }, "\(key)")
    }
  }

  @Test func replacedCharactersKeepTwoKeysApart() {
    let slash = SessionFiles.fileName(forKey: "a/b")
    let space = SessionFiles.fileName(forKey: "a b")
    #expect(slash != space)
    #expect(SessionFiles.fileName(forKey: "a/b") == slash)  // stable
    #expect(SessionFiles.fileName(forKey: "日本語") != SessionFiles.fileName(forKey: "中文字"))
  }

  @Test func aLongKeyIsShortenedWithAHash() {
    let a = SessionFiles.fileName(forKey: String(repeating: "a", count: 300) + "1")
    let b = SessionFiles.fileName(forKey: String(repeating: "a", count: 300) + "2")
    #expect(a.count < 120)
    #expect(a != b)
  }

  @Test func theHashIsEightHexDigits() {
    #expect(SessionFiles.shortHash("") == "811c9dc5")  // the FNV-1a offset basis
    #expect(SessionFiles.shortHash("a").count == 8)
  }
}
