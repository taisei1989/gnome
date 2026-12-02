import Foundation
import TaskboardCore
import Testing

@testable import GnomeSessions

@Suite("Classifier: parsing the answer")
struct ClassifierParseTests {
  @Test func link() {
    #expect(Classifier.parse(#"{"action":"link","id":"TB-12"}"#) == .link("TB-12"))
    #expect(Classifier.parse(#"{"action":"link","id":"  TB-12 "}"#) == .link("TB-12"))
  }

  @Test func create() {
    #expect(
      Classifier.parse(#"{"action":"create","title":"検索を速くする","description":"インデックスを見直す。"}"#)
        == .create(title: "検索を速くする", description: "インデックスを見直す。"))
    #expect(Classifier.parse(#"{"action":"create","title":" T "}"#) == .create(title: "T", description: ""))
  }

  @Test func aLongTitleIsCut() {
    let title = String(repeating: "あ", count: 300)
    guard case .create(let cut, _) = Classifier.parse(#"{"action":"create","title":"\#(title)"}"#) else {
      Issue.record("not a create")
      return
    }
    #expect(cut.count == 120)
  }

  @Test func skip() {
    #expect(Classifier.parse(#"{"action":"skip","reason":"ただの質問"}"#) == .skip(reason: "ただの質問"))
    #expect(Classifier.parse(#"{"action":"skip"}"#) == .skip(reason: ""))
  }

  @Test func theFirstObjectWinsEvenInsideProseOrAFence() {
    let fenced = """
      Here is my answer:
      ```json
      {"action":"link","id":"TB-3"}
      ```
      Hope that helps {"action":"skip","reason":"later"}
      """
    #expect(Classifier.parse(fenced) == .link("TB-3"))
  }

  @Test func bracesInsideStringsDoNotEndTheObject() {
    let text = #"noise {"action":"create","title":"fix } and { in \"quotes\"","description":"a\\b"} tail"#
    #expect(Classifier.parse(text) == .create(title: #"fix } and { in "quotes""#, description: #"a\b"#))
  }

  @Test(arguments: [
    ("", "no JSON object"), ("I cannot help with that.", "no JSON object"), ("{ unbalanced", "no JSON object"),
    (#"{"action":"link"}"#, "without an id"), (#"{"action":"link","id":"  "}"#, "without an id"),
    (#"{"action":"create","description":"x"}"#, "without a title"), (#"{"action":"delete"}"#, "unknown action"),
    (#"{"id":"TB-1"}"#, "no `action`"), (#"{"action":7}"#, "no `action`"),
    (#"{'action':'link'}"#, "not valid JSON"),
  ])
  func everythingElseIsAFailureThatSaysWhy(text: String, reason: String) {
    guard case .failure(let message) = Classifier.parse(text) else {
      Issue.record("not a failure: \(text)")
      return
    }
    #expect(message.contains(reason), "\(message)")
  }

  @Test func firstJSONObject() {
    #expect(Classifier.firstJSONObject(in: #"x {"a":{"b":1}} {"c":2}"#) == #"{"a":{"b":1}}"#)
    #expect(Classifier.firstJSONObject(in: #"{"a":"}"}"#) == #"{"a":"}"}"#)
    #expect(Classifier.firstJSONObject(in: "}{") == nil)
    #expect(Classifier.firstJSONObject(in: "no braces") == nil)
    #expect(Classifier.firstJSONObject(in: "日本語 {\"a\":\"あ\"} 終") == "{\"a\":\"あ\"}")
  }
}

@Suite("Classifier: the request")
struct ClassifierRequestTests {
  @Test func thePromptIsFencedAndTheTasksAreListed() {
    let text = Classifier.prompt(
      for: ClassifierRequest(
        prompt: "検索を速くして", agent: "claude", repository: "o/r", branch: "feat/x",
        taskLines: ["TB-2 [todo] 検索", "TB-1 [in_progress] 別件"]))
    #expect(text.hasPrefix(Classifier.instructions))
    #expect(text.contains("Agent: claude"))
    #expect(text.contains("Repository: o/r"))
    #expect(text.contains("Branch: feat/x"))
    #expect(text.contains("<prompt>\n検索を速くして\n</prompt>"))
    #expect(text.contains("Open tasks (newest first):\nTB-2 [todo] 検索\nTB-1 [in_progress] 別件"))
    #expect(text.hasSuffix("Answer with the JSON object now."))
  }

  @Test func noTasksAndNoFacts() {
    let text = Classifier.prompt(
      for: ClassifierRequest(prompt: "x", agent: "codex", repository: nil, branch: nil, taskLines: []))
    #expect(text.contains("Open tasks: (none)"))
    #expect(!text.contains("Repository:"))
    #expect(!text.contains("Branch:"))
  }

  @Test func aHugePromptIsCut() {
    let text = Classifier.prompt(
      for: ClassifierRequest(
        prompt: String(repeating: "あ", count: 10_000), agent: "claude", repository: nil, branch: nil, taskLines: []))
    #expect(text.filter { $0 == "あ" }.count == SessionLimits.promptCharacters)
  }

  @Test func theInstructionsTreatThePromptAsData() {
    #expect(Classifier.instructions.contains("DATA"))
    #expect(Classifier.instructions.contains("prefer create"))
  }

  @Test func taskLinesAreOpenTasksNewestFirstOnOneLine() throws {
    var builder = BoardBuilder()
    try builder.add("古い仕事", status: .todo)
    try builder.add("終わった", status: .done)
    try builder.add("検索を速くする", status: .inProgress, tags: ["perf", "search"], description: "一行目\n\n  二行目  ")
    try builder.add("消えた", status: .canceled)
    try builder.add("レビュー待ち\n改行入り", status: .inReview)
    let lines = Classifier.taskLines(board: builder.board)
    #expect(
      lines == [
        "TB-5 [in_review] レビュー待ち 改行入り", "TB-3 [in_progress] 検索を速くする (tags: perf, search) :: 一行目 二行目",
        "TB-1 [todo] 古い仕事",
      ])
  }

  @Test func aLongDescriptionIsCutAndTheListIsCapped() throws {
    var builder = BoardBuilder()
    for index in 0..<(SessionLimits.classifierTaskLimit + 5) {
      try builder.add("t\(index)", status: .todo, description: String(repeating: "x", count: 500))
    }
    let lines = Classifier.taskLines(board: builder.board)
    #expect(lines.count == SessionLimits.classifierTaskLimit)
    #expect(lines[0].hasPrefix("TB-\(SessionLimits.classifierTaskLimit + 5) "))
    let description = try #require(lines[0].components(separatedBy: " :: ").last)
    #expect(description.count == SessionLimits.classifierDescriptionCharacters)
  }
}

@Suite("Classifier: running it")
struct ClassifierRunTests {
  private func request(_ prompt: String = "検索を速くして") -> ClassifierRequest {
    ClassifierRequest(
      prompt: prompt, agent: "claude", repository: "o/r", branch: "feat/x", taskLines: ["TB-1 [todo] a"])
  }

  private func run(
    _ board: TempBoard, argv: [String] = ["claude", "-p", "--model", "haiku"], base: [String: String]? = nil,
    timeout: TimeInterval = 20
  ) async -> ClassifierOutcome {
    await Classifier.run(
      request: request(), argv: argv, locator: board.locator, base: base ?? board.environment(), directory: board.root,
      timeout: timeout)
  }

  @Test func theAnswerIsParsedAndThePromptArrivesOnStdin() async throws {
    let board = TempBoard()
    board.fakeClassifier(answer: #"{"action":"create","title":"検索を速くする","description":"索引"}"#)
    let outcome = await run(board)
    #expect(outcome == .create(title: "検索を速くする", description: "索引"))
    #expect(board.read(board.tools + "/claude.argv") == "-p --model haiku\n")
    let stdin = try #require(board.read(board.tools + "/claude.stdin"))
    #expect(stdin == Classifier.prompt(for: request()))
    #expect(stdin.contains("検索を速くして"))
  }

  @Test func theRecursionGuardIsInTheChildsEnvironment() async throws {
    let board = TempBoard()
    board.fakeClassifier(answer: #"{"action":"skip","reason":"x"}"#)
    // the hook's own environment names the thread; the classifier must neither see it nor be able to start a record
    let base = board.environment(thread: "thr-1", extra: ["GNOME_SESSION_HOOK": "on"])
    _ = await run(board, base: base)
    #expect(board.read(board.tools + "/claude.env") == "off=off thread=unset\n")
  }

  @Test func theChildDoesNotInheritThePathItWasStartedWith() async throws {
    let board = TempBoard()
    board.script(
      "claude",
      "echo \"$PATH\" > '\(board.tools)/path.txt'\ncat >/dev/null\necho '{\"action\":\"skip\",\"reason\":\"p\"}'")
    _ = await run(board, base: ["PATH": "/evil/bin"])
    #expect(board.read(board.tools + "/path.txt") == board.locator.pathValue + "\n")
  }

  @Test func aCustomArgvIsUsedAsIs() async throws {
    let board = TempBoard()
    board.script(
      "my-classifier",
      "echo \"$*\" > '\(board.tools)/args.txt'\ncat >/dev/null\necho '{\"action\":\"link\",\"id\":\"TB-1\"}'")
    let outcome = await run(board, argv: ["my-classifier", "--json", "-"])
    #expect(outcome == .link("TB-1"))
    #expect(board.read(board.tools + "/args.txt") == "--json -\n")
  }

  @Test func aMissingExecutableIsAFailure() async {
    let board = TempBoard()
    guard case .failure(let message) = await run(board) else { Issue.record("not a failure"); return }
    #expect(message.contains("not found"))
    guard case .failure = await run(board, argv: []) else { Issue.record("not a failure"); return }
  }

  @Test func aNonZeroExitIsAFailureWithTheTail() async {
    let board = TempBoard()
    board.script("claude", "cat >/dev/null\necho 'Not logged in' >&2\nexit 1")
    guard case .failure(let message) = await run(board) else { Issue.record("not a failure"); return }
    #expect(message.contains("exited 1"))
    #expect(message.contains("Not logged in"))
  }

  @Test func outputThatIsNotTheAnswerIsAFailure() async {
    let board = TempBoard()
    board.fakeClassifier(answer: "Sorry, I can't classify that.")
    guard case .failure(let message) = await run(board) else { Issue.record("not a failure"); return }
    #expect(message.contains("no JSON object"))
  }

  @Test(.tags(.timing)) func aClassifierThatNeverAnswersIsStoppedAtTheTimeout() async {
    let board = TempBoard()
    board.script("claude", "sleep 30")
    let started = Date()
    guard case .failure(let message) = await run(board, timeout: 0.5) else { Issue.record("not a failure"); return }
    #expect(message.contains("timed out"))
    #expect(Date().timeIntervalSince(started) < 10)
  }
}
