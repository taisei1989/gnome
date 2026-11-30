// The ONE string table (rule A6): every user-visible string, verbatim from docs/spec/02 section A.13 (mixed EN/JA on
// purpose; rule R13: do not translate, rephrase or add strings without listing them here). `NEW` marks the few strings
// native surfaces need that the reference did not have; each is listed in docs/adr/0002-ui-map.md section 5.
//
// MARK: Usage
//
//   Text(verbatim: L10n.newIssue)                       // views never write a literal (repo-checks banned)
//   Button(L10n.cancel, role: .cancel) { ... }          // an `L10n` value is a String, which SwiftUI takes verbatim
//   Text(verbatim: L10n.addToColumn(.todo))             // "Todoにissueを追加"
//   .help(L10n.linkErrorHelp(code))                     // exhaustive over the persisted codes (rule I5)

internal import GnomeInstall
internal import GnomeIntegrations

nonisolated public enum L10n {
  // Shell / sidebar / toolbar
  public static let appName = "Gnome"
  public static let issues = "Issues"
  public static let settings = "設定"
  public static let searchPrompt = "Search issues"
  public static let newIssue = "New issue"
  public static let clearTagFilter = "タグの絞り込みを解除"
  public static func addToColumn(_ status: StatusID) -> String { status.label + "にissueを追加" }
  public static func agentRuns(_ count: Int) -> String { "エージェント実行 \(count)件" }

  // Inspector
  public static let close = "閉じる (Esc)"
  public static let issueTitle = "Issue title"
  public static let addDescription = "説明を追加…"
  public static let titleLabel = "タイトル"
  public static let descriptionLabel = "説明"
  public static let statusLabel = "Status"
  public static let addTag = "タグを追加"
  public static let tagLabel = "タグ"
  public static let addURL = "URLを追加"
  public static let linkLabel = "リンク"
  public static func removeTag(_ tag: String) -> String { "\(tag) を外す" }
  public static let removeLink = "リンクを削除"
  public static let fetchFailed = "取得失敗"
  public static let runWithAgent = "エージェントで実行"
  public static let delete = "Delete"
  public static let deleteConfirm = "削除しますか?"
  public static let cancel = "キャンセル"
  public static let deleteConfirmAction = "削除する"
  public static let openInT3 = "T3 Code で開く"
  public static let couldNotOpenT3 = "T3 Code を開けませんでした"
  public static func parentCrumb(_ id: String, _ title: String) -> String { "親イシュー \(id) \(title)" }
  public static let due = "期限"
  public static let dueTime = "期限の時刻"
  public static let removeDue = "期限を外す"
  public static let today = "今日"
  public static let tomorrow = "明日"
  public static let overdue = "期限切れ"
  /// `期限 {full}` / `期限切れ {full}` (the card's due item, VoiceOver).
  public static func dueAccessibility(full: String, overdue isOverdue: Bool) -> String {
    (isOverdue ? overdue : due) + " " + full
  }
  public static let addDue = "期限を追加"  // NEW: label of the empty due chip (was an empty date input)
  public static let specifyTime = "時刻を指定"  // NEW: toggle inside the due popover (was the time input)
  public static let subIssues = "サブイシュー"
  public static let addSubIssue = "サブイシューを追加"
  public static let subIssueTitle = "サブイシューのタイトル"
  public static let subIssuePlaceholder = "タイトル"
  public static func subIssueProgress(_ done: Int, _ total: Int) -> String { "完了 \(done) / \(total)" }
  public static let activity = "アクティビティ"
  public static let created = "作成"
  public static let completed = "完了"
  public static let reopened = "再開"
  public static let commentPlaceholder = "コメントを残す…"
  public static let commentLabel = "コメント"
  public static let sendComment = "コメントを送信"
  public static let checklistItemFallback = "項目"
  public static func checklistProgress(_ done: Int, _ total: Int) -> String { "チェックリスト \(done)/\(total)" }
  public static func moveTo(_ status: StatusID) -> String { status.label + "に移動" }  // NEW: VoiceOver / context
  public static let statusMenu = "ステータス"  // NEW: Issue menu / context submenu
  public static let issueMenu = "Issue"  // NEW: menu-bar menu title
  public static let runWithAgentMenu = "エージェントで実行…"  // NEW: menu item (the ellipsis = opens a dialog)
  public static let deleteMenu = "Delete…"  // NEW
  public static let parentSeparator = "›"
  /// "{done}/{total}" for card checklist progress and the sub-issue count (tabular digits via the role).
  public static func fraction(_ done: Int, _ total: Int) -> String { "\(done)/\(total)" }
  public static func subIssueRow(_ title: String, _ id: String, _ status: StatusID) -> String {
    "\(title), \(id), \(status.label)"
  }
  public static func linkErrorSummaryLine(_ code: String, _ count: Int) -> String {
    "\(code) ×\(count) \(linkErrorHelp(code))"
  }

  // New issue sheet
  public static let createIssue = "Create issue"

  // Run sheet
  public static let connectingT3 = "T3 Code に接続しています…"
  public static let agentInstruction = "エージェントへの指示"
  public static let project = "プロジェクト"
  public static let provider = "プロバイダー"
  public static let model = "モデル"
  public static let effort = "Effort"
  public static let on = "オン"
  public static let off = "オフ"
  public static let run = "実行"
  public static let starting = "開始中…"
  public static let reload = "再読み込み"
  public static let instructionRequired = "指示を入力してください"
  public static let noRunTarget = "T3 Code に使えるプロジェクトまたはプロバイダーがありません"
  public static let runStarted = "T3 Code でスレッドを開始しました"
  public static func runNotRecorded(_ message: String) -> String {
    "スレッドは開始しましたが、チケットに記録できませんでした: \(message)"
  }

  // Toasts / gate
  public static let refetchingLinks = "リンク情報を再取得しています"
  public static func cannotAccessFiles(_ reason: String) -> String { "ファイルにアクセスできません: \(reason)" }
  public static let retry = "再試行"
  public static let copy = "コピー"
  public static let copied = "コピーしました"
  public static let copyFailed = "コピーできません"

  // Settings
  public static let general = "一般"
  public static let integrations = "連携"
  public static let mcp = "MCP"
  public static let theme = "テーマ"
  public static let system = "システム"
  public static let dark = "ダーク"
  public static let light = "ライト"
  public static let appIcon = "アプリアイコン"
  public static let notifications = "通知"
  public static let granted = "許可済み"
  public static let notGranted = "未許可"
  public static let allow = "許可"
  public static let denied = "拒否済み"
  public static let managePermissions = "権限を管理"
  public static let checking = "確認中…"
  public static let connected = "接続済み"
  public static let notConnected = "未接続"
  public static let connect = "接続"
  public static func connectedAs(_ account: String) -> String { "接続済み (\(account))" }
  public static let reconnectNeeded = "再接続が必要です"
  public static let refetchLinks = "リンク情報を再取得"
  public static let disconnect = "切断"  // NEW
  public static let slackToken = "User OAuth Token"  // NEW
  public static let saveToken = "保存"  // NEW
  public static let createSlackApp = "Slack アプリを作成"  // NEW
  public static let googleClientID = "クライアント ID"  // NEW
  public static let googleClientSecret = "クライアントシークレット"  // NEW
  public static let createGoogleClient = "Google Cloud で OAuth クライアントを作成"  // NEW
  public static let googleSignIn = "Google でログイン"  // NEW

  // Settings > MCP: the names of the copy boxes (product names, not translated) and the helper install failure, which the
  // reference worded `${label}の書き出しに失敗しました: ${msg}` with the label `MCPサーバー`.
  public static let copyLabelClaude = "Claude Code"  // NEW
  public static let copyLabelCodex = "Codex"  // NEW
  public static let copyLabelJSON = "JSON"  // NEW
  public static func helperInstallFailed(_ detail: String) -> String { "MCPサーバーの書き出しに失敗しました: \(detail)" }

  // Settings > 一般 > アップデート, the Gnome menu and the release-notes sheet (ADR 0003). NEW: product strings, not reference
  // text; every one is listed in the ADR's string table. The failure texts are exhaustive over `UpdateErrorCode` below.
  public static let updates = "アップデート"  // NEW: the Settings section header
  public static let currentVersion = "現在のバージョン"  // NEW
  public static let checkForUpdates = "アップデートを確認"  // NEW: the Settings button
  public static let checkForUpdatesMenu = "アップデートを確認…"  // NEW: the Gnome menu item (the ellipsis: it may open a sheet)
  public static let installUpdate = "アップデートして再起動"  // NEW
  public static let autoCheckForUpdates = "自動的に確認する"  // NEW
  public static let updateNotChecked = "まだ確認していません"  // NEW
  public static func updateUpToDate(_ version: String) -> String { "最新です (\(version))" }  // NEW
  /// NEW: the status line and the sidebar row.
  public static func updateAvailable(_ version: String) -> String { "新しいバージョン \(version)" }
  public static func updateAvailableToast(_ version: String) -> String { "新しいバージョン \(version) があります" }  // NEW
  public static let updateDownloading = "ダウンロード中…"  // NEW
  public static let updateVerifying = "検証中…"  // NEW
  public static let updateRestarting = "再起動しています…"  // NEW
  public static let updateReleaseNotes = "リリースノート"  // NEW
  public static let updateNoNotes = "リリースノートはありません"  // NEW
  public static func updatePublished(_ day: String) -> String { "\(day) 公開" }  // NEW
  public static func updatePromptTitle(_ version: String) -> String { "Gnome \(version) にアップデートしますか?" }  // NEW
  public static let updatePromptMessage = "ダウンロードして検証したあと、Gnome を終了して入れ替え、自動的に開き直します。"  // NEW
  public static let updateBlockedDebug = "開発ビルドではアップデートをインストールできません。"  // NEW
  public static let updateBlockedNotInApplications =
    "Gnome を「アプリケーション」フォルダに移すとアップデートできます。"  // NEW
  public static let updateBlockedNotWritable = "インストール先のフォルダに書き込めないため、アップデートできません。"  // NEW

  /// Why a bundle cannot install an update; internal because `UpdateEligibility.Reason` is a GnomeInstall type.
  static func updateBlocked(_ reason: UpdateEligibility.Reason) -> String {
    switch reason {
    case .debugBuild: updateBlockedDebug
    case .notInApplications: updateBlockedNotInApplications
    case .notWritable: updateBlockedNotWritable
    }
  }

  /// The status line of a failed check or install. Parses the code with `UpdateErrorCode(rawValue:)` and then an EXHAUSTIVE
  /// switch (like `linkErrorHelp`): a new code without a text does not compile.
  public static func updateFailure(_ code: String) -> String {
    guard let known = UpdateErrorCode(rawValue: code) else { return "アップデートに失敗しました。" }
    switch known {
    case .ghNotFound: return "gh が見つかりません。brew install gh を実行してください。"
    case .ghNotLoggedIn: return "gh にログインしていません。gh auth login を実行してください。"
    case .noRelease: return "公開されているリリースが見つかりません。"
    case .network: return "GitHub に接続できません。ネットワークを確認してください。"
    case .checksumMismatch: return "ダウンロードしたファイルの検証に失敗しました。"
    case .invalidBundle: return "ダウンロードしたアプリが正しくありません。"
    case .notInstalled: return updateBlockedNotInApplications
    case .applyFailed: return "アップデートを適用できませんでした。"
    }
  }

  /// `ERROR_HELP` (docs/spec/03 section J) + the round-2 codes, shown as the "取得失敗" tooltip and in the Settings
  /// error summary. Parses the persisted string with `LinkErrorCode(rawValue:)`, falling back to `failed`, then an
  /// EXHAUSTIVE switch: a new `LinkErrorCode` without a help text does not compile (rule I5).
  public static func linkErrorHelp(_ code: String) -> String {
    switch LinkErrorCode(rawValue: code) ?? .failed {
    case .noChildprocess: "このリンクの取得にはMacアプリ(フルアクセス)が必要です。"
    case .noMCP: "Claudeのコネクタを利用できません。"
    case .serverNotConnected: "コネクタが未接続です。claude.ai の設定 → コネクタで追加してください。"
    case .needsReauth: "認証が切れています。設定の連携で再接続してください。"  // CHANGE: no claude.ai wording
    case .notInManifest: "このコネクタの利用が許可されていません。設定の連携で許可してください。"
    case .approvalRequired: "コネクタの利用に承認が必要です。設定の連携で「接続」を押してください。"
    case .ghNotLoggedIn: "gh にログインしていません。gh auth login を実行してください。"
    case .ghNotFound: "GitHubで見つかりません。権限がない可能性があります。"
    case .ghFailed: "gh の実行に失敗しました。"
    case .noTitle: "タイトルを取得できませんでした。"
    case .fetchFailed: "ページを取得できませんでした。"
    case .badURL: "このURLは取得に対応していません。"
    case .unsupported: "このURLの形式には対応していません。"
    case .failed: "取得に失敗しました。"
    case .notionNotConnected: "Notion が未接続です。設定の連携で接続してください。"  // NEW
    case .slackNotConnected: "Slack が未接続です。設定の連携でトークンを保存してください。"  // NEW
    case .slackNotFound: "Slackで見つかりません。チャンネルに参加しているか確認してください。"  // NEW
    case .googleNotConnected: "Google が未接続です。設定の連携で接続してください。"  // NEW
    case .googleNotFound: "Googleで見つかりません。アクセス権があるか確認してください。"  // NEW
    }
  }
}
