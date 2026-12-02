// Every piece of text this module writes to the board, the run records or the manifest, in one file (Japanese: these
// are the owner's tickets). Callers turn them into `JSString` (R3: board text is JSString, never Foundation strings).

enum SessionTexts {
  // MARK: manifest (docs/AUTOMATIONS.md)

  static let manifestID = "t3-sessions"
  static let manifestName = "T3 セッション連携"
  static let manifestDescription = "T3 Code のスレッドが担当するチケットを自動で更新します。着手で作業中、PR の紐付けでレビュー中、マージで完了。"
  static let manifestSchedule = "常駐なし。T3 Code の各セッションのフックから起動（マージの確認は新しいセッションの開始・停止時に最大10分ごと）"

  // MARK: names

  static func agentLabel(_ agent: String) -> String {
    switch agent {
    case "claude": "Claude Code"
    case "codex": "Codex"
    case "antigravity": "Antigravity"
    case "manual": "手動"
    default: agent
    }
  }

  /// `source` of a run record's task entry: what the change came from.
  static func runSource(agent: String) -> String { "T3 セッション (\(agentLabel(agent)))" }

  // MARK: board text

  /// The comment left when a session is tied to an existing ticket.
  static func startedComment(agent: String, repository: String?, branch: String?, prompt: String?) -> String {
    var lines = ["T3 セッション（\(agentLabel(agent))）がこのチケットの作業を始めました。"]
    if let repository { lines.append("- リポジトリ: \(repository)") }
    if let branch { lines.append("- ブランチ: \(branch)") }
    if let prompt, !prompt.isEmpty { lines.append("- プロンプト: \(prompt)") }
    return lines.joined(separator: "\n")
  }

  /// The description of a ticket the session created: the classifier's text, then who made it and the quoted prompt.
  static func createdDescription(
    summary: String, agent: String, repository: String?, branch: String?, threadId: String?, prompt: String
  ) -> String {
    var lines: [String] = []
    if !summary.isEmpty { lines += [summary, ""] }
    lines.append("T3 セッション（\(agentLabel(agent))）から自動で作成しました。")
    if let repository { lines.append("- リポジトリ: \(repository)") }
    if let branch { lines.append("- ブランチ: \(branch)") }
    if let threadId { lines.append("- スレッド: \(threadId)") }
    if !prompt.isEmpty {
      lines += ["", "最初のプロンプト:"]
      lines += prompt.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }
    }
    return lines.joined(separator: "\n")
  }

  /// The completion report when the pull request merges.
  static func mergedReport(number: Int, url: String, title: String) -> String {
    title.isEmpty ? "PR #\(number) がマージされました: \(url)" : "PR #\(number) がマージされました: \(url)\n\n\(title)"
  }

  // MARK: run record summaries

  static func linkedSummary(task: String, agent: String) -> String { "\(agentLabel(agent)) のセッションを \(task) に紐付け" }
  static func updatedSummary(task: String) -> String { "T3 セッションが \(task) を更新" }
  static func createdSummary(task: String) -> String { "T3 セッションから \(task) を作成" }
  static func pullRequestLinkedSummary(task: String, number: Int) -> String { "PR #\(number) を \(task) に追加" }
  static func inReviewSummary(task: String, number: Int) -> String { "PR #\(number) を \(task) に追加してレビュー中へ" }
  static func readySummary(task: String, number: Int) -> String { "PR #\(number) が Ready になり \(task) をレビュー中へ" }
  static func mergedSummary(task: String, number: Int) -> String { "PR #\(number) のマージで \(task) を完了" }
  static func closedSummary(task: String, number: Int) -> String {
    "PR #\(number) がマージされずに閉じたため \(task) を作業中へ戻す"
  }
}
