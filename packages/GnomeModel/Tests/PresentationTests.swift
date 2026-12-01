import Foundation
import GnomeIntegrations
import JSCompat
import TaskboardCore
import Testing

@testable import GnomeModel

@Suite("Presentation values")
struct PresentationTests {
  /// The presentation mirror of `Status` must not become a second list of statuses (rule R7).
  @Test func statusIDMirrorsTheCoreStatus() {
    #expect(StatusID.allCases.map(\.core) == Status.allCases)
    #expect(StatusID.allCases.map { StatusID($0.core) } == StatusID.allCases)
    #expect(StatusID.allCases.map(\.label) == Status.allCases.map { $0.label.string })
  }

  @Test func onlyBacklogAndTodoAreUnstarted() {
    #expect(StatusID.allCases.filter(\.isUnstarted) == [.backlog, .todo])
  }

  @Test func checklistIndentIsCappedAtTwelveSteps() {
    #expect(Presentation.checklistIndent(0) == 0)
    #expect(Presentation.checklistIndent(3) == 21)
    #expect(Presentation.checklistIndent(40) == 84)
  }

  @Test func everyLinkErrorCodeHasAHelpTextInBothLanguages() {
    // `L10n.linkErrorHelp` switches exhaustively over `LinkErrorCode` (rule I5); unknown strings fall back to `failed`.
    for language in AppLanguage.allCases {
      let l10n = L10n(language)
      #expect(l10n.linkErrorHelp("not-a-code") == l10n.linkErrorHelp("failed"))
      #expect(l10n.linkErrorHelp("needs_reauth").contains("claude.ai") == false)
    }
  }

  @Test func systemLanguageResolutionPicksFirstSupportedLanguage() {
    #expect(AppLanguage.resolve(preferredLanguages: ["ja-JP", "en-US"]) == .ja)
    #expect(AppLanguage.resolve(preferredLanguages: ["en-US", "ja-JP"]) == .en)
    #expect(AppLanguage.resolve(preferredLanguages: ["fr-FR", "ja"]) == .ja)
    #expect(AppLanguage.resolve(preferredLanguages: ["de-DE", "en_GB"]) == .en)
    #expect(AppLanguage.resolve(preferredLanguages: ["fr-FR"]) == .en)
    #expect(AppLanguage.resolve(preferredLanguages: []) == .en)
    // System locale preserves regional formatting (e.g. en_GB even when preferredLanguages says en-US).
    #expect(
      AppLanguage.resolveLocale(preferredLanguages: ["en-US"], currentLocale: Locale(identifier: "en_GB")).identifier
        == "en_GB")
    #expect(
      AppLanguage.resolveLocale(preferredLanguages: ["en-GB", "ja-JP"], currentLocale: Locale(identifier: "fr_FR"))
        .identifier == "en-GB")
    #expect(
      AppLanguage.resolveLocale(preferredLanguages: ["ja-JP"], currentLocale: Locale(identifier: "ja_JP")).identifier
        == "ja_JP")
    #expect(
      AppLanguage.resolveLocale(preferredLanguages: ["fr-FR"], currentLocale: Locale(identifier: "fr_FR")).identifier
        == "en_US")
  }

  @Test func localizedErrorsCoverConnectBridgeAndTaskboardInBothLanguages() {
    let ja = L10n(.ja)
    let en = L10n(.en)

    #expect(ja.connectError(.cancelled) == nil && en.connectError(.cancelled) == nil)
    #expect(ja.connectError(.invalidToken) != en.connectError(.invalidToken))
    #expect(en.connectError(.invalidToken) == "Invalid token. Check your User OAuth token.")

    let notRunning = BridgeError(message: "T3 Code が起動していません。アプリを開いてからやり直してください。")
    #expect(ja.bridgeError(notRunning) == notRunning.message)
    #expect(en.bridgeError(notRunning) == "T3 Code is not running. Open the app and try again.")
    let httpErr = BridgeError(message: "T3 Code が HTTP 502 を返しました")
    #expect(en.bridgeError(httpErr) == "T3 Code returned HTTP 502.")

    #expect(ja.taskboardError(.titleEmpty) == "タイトルを入力してください。")
    #expect(en.taskboardError(.titleEmpty) == "Title must not be empty.")
    #expect(ja.taskboardError(.fileSystem("EACCES: permission denied")) == "ファイルにアクセスできません: EACCES: permission denied")
    #expect(
      en.taskboardError(.fileSystem("EACCES: permission denied")) == "Unable to access files: EACCES: permission denied"
    )
    #expect(TaskboardError.titleEmpty.message == "title must not be empty")
  }

  @Test func bilingualStringsAreDistinctAndConsistent() {
    let ja = L10n(.ja)
    let en = L10n(.en)

    #expect(
      StatusID.allCases.map(en.status)
        == ["Backlog", "Todo", "In Progress", "In Review", "Done", "Canceled", "Duplicate"])
    #expect(
      StatusID.allCases.map(ja.status) == ["バックログ", "未着手", "進行中", "レビュー中", "完了", "キャンセル", "重複"])

    #expect(en.quitApp == "Quit Gnome")
    #expect(ja.quitApp == "Gnome を終了")
    #expect(en.newIssue == "New issue")
    #expect(ja.newIssue == "新しいイシュー")
    #expect(en.createIssue == "Create issue")
    #expect(ja.createIssue == "イシューを作成")
    #expect(en.addToColumn(.todo) == "Add issue to Todo")
    #expect(ja.addToColumn(.todo) == "未着手にイシューを追加")
    #expect(en.moveTo(.inProgress) == "Move to In Progress")
    #expect(ja.moveTo(.inProgress) == "進行中に移動")
    #expect(en.agentRuns(1) == "1 agent run")
    #expect(en.agentRuns(3) == "3 agent runs")
    #expect(ja.agentRuns(3) == "エージェント実行 3件")
    #expect(AppLanguage.en.locale.identifier == "en_US")
    #expect(AppLanguage.ja.locale.identifier == "ja_JP")
  }

  @MainActor
  @Test func languagePreferencePersistsAndUpdatesModelDerivationsImmediately() {
    let defaults = freshDefaults()
    let prefs = Preferences(defaults: defaults, preferredLanguages: { ["en-US"] })
    #expect(prefs.language == .system)
    #expect(prefs.resolvedLanguage == .en)

    prefs.language = .ja
    #expect(defaults.string(forKey: Preferences.languageKey) == "ja")
    #expect(prefs.resolvedLanguage == .ja)

    // Reloading from the same defaults restores the saved language.
    let reloaded = Preferences(defaults: defaults, preferredLanguages: { ["en-US"] })
    #expect(reloaded.language == .ja)
    #expect(reloaded.resolvedLanguage == .ja)

    // Invalid stored values fall back to `.system`.
    defaults.set("fr", forKey: Preferences.languageKey)
    let fallback = Preferences(defaults: defaults, preferredLanguages: { ["ja-JP"] })
    #expect(fallback.language == .system)
    #expect(fallback.resolvedLanguage == .ja)

    // Switching language on a live Gnome updates derived presentation values immediately.
    let gnome = Gnome(
      services: nil, clock: LocalClock(fixed: noon),
      preferences: Preferences(defaults: freshDefaults(), preferredLanguages: { ["ja-JP"] }))
    var builder = TestBoard()
    let id = builder.add("Test issue", links: ["http://plain.example/"])
    builder.apply(
      .setLinkMeta(id.raw, url: "http://plain.example/", LinkMeta(title: nil, state: .error(code: "fetch_failed"))))
    deliver(gnome, builder.board)
    gnome.open(IssueID(id))

    #expect(gnome.l10n.newIssue == "新しいイシュー")
    #expect(gnome.updateFacts.status == L10n(.ja).updateNotChecked)
    #expect(gnome.integrations.github.status == L10n(.ja).checking)
    #expect(gnome.inspector?.links.first?.errorHelp == L10n(.ja).linkErrorHelp("fetch_failed"))

    gnome.preferences.language = .en
    #expect(gnome.l10n.newIssue == "New issue")
    #expect(gnome.updateFacts.status == L10n(.en).updateNotChecked)
    #expect(gnome.integrations.github.status == L10n(.en).checking)
    #expect(gnome.inspector?.links.first?.errorHelp == L10n(.en).linkErrorHelp("fetch_failed"))

    // Switching back to `.system` restores the system-resolved language and regional locale.
    let ukPrefs = Preferences(
      defaults: freshDefaults(), preferredLanguages: { ["en-US"] }, currentLocale: { Locale(identifier: "en_GB") })
    #expect(ukPrefs.resolvedLanguage == .en)
    #expect(ukPrefs.resolvedLocale.identifier == "en_GB")
    ukPrefs.language = .ja
    #expect(ukPrefs.resolvedLocale.identifier == "ja_JP")
    ukPrefs.language = .system
    #expect(ukPrefs.resolvedLocale.identifier == "en_GB")
  }

  @MainActor
  @Test func openRunSheetAndIntegrationErrorsUpdateLiveOnLanguageSwitch() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    var builder = TestBoard()
    builder.add("Ship localization")
    deliver(harness.gnome, builder.board)

    // Open a run sheet with a validation failure and mixed-value options, then switch languages live.
    harness.gnome.presentRun(issue(1))
    guard case .run(let session)? = harness.gnome.sheet else {
      Issue.record("expected run sheet")
      return
    }
    #expect(await eventually { if case .ready = session.phase { true } else { false } })
    session.message = "   "
    session.start()
    guard case .failed(let jaMsg, let jaForm) = session.phase else {
      Issue.record("expected failed phase with form")
      return
    }
    #expect(jaMsg == L10n(.ja).instructionRequired)
    #expect(jaForm?.options.first?.id == "effort")
    guard case .menu(_, let jaLabel, _, _) = jaForm?.options.first else {
      Issue.record("expected effort menu in ja form")
      return
    }
    #expect(jaLabel == L10n(.ja).effort)

    harness.gnome.preferences.language = .en
    guard case .failed(let enMsg, let enForm) = session.phase else {
      Issue.record("expected failed phase after switching to en")
      return
    }
    #expect(enMsg == L10n(.en).instructionRequired)
    guard case .menu(_, let enLabel, _, _) = enForm?.options.first else {
      Issue.record("expected effort menu in en form")
      return
    }
    #expect(enLabel == L10n(.en).effort)

    // Trigger a Slack token error (DeadNetwork -> network error) and verify live language switch updates detail.
    var saved = true
    harness.gnome.integrations.saveSlackToken("xoxp-bad") { saved = $0 }
    #expect(await eventually { !saved && harness.gnome.integrations.slack.detail != nil })
    let enDetail = harness.gnome.integrations.slack.detail ?? ""
    #expect(enDetail.hasPrefix("Network error:"))

    harness.gnome.preferences.language = .ja
    let jaDetail = harness.gnome.integrations.slack.detail ?? ""
    #expect(jaDetail.hasPrefix("ネットワークエラー:"))

    harness.gnome.preferences.language = .system
    #expect(harness.gnome.language == .ja)
  }
}
