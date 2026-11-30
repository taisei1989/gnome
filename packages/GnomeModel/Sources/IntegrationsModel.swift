// Settings > 連携 / 一般 (notifications) state. The model is app-owned (not created by the Settings view), so an OAuth
// round-trip survives switching Settings tabs or closing the Settings window mid-flow.
//
// MARK: Usage
//
//   // IntegrationsPane (the only GnomeUI file that may `await`: it lends the browser)
//   IntegrationRowView(row: gnome.integrations.notion) {
//     gnome.integrations.connectNotion { url, scheme in
//       try await webAuth.authenticate(using: url, callback: .customScheme(scheme),
//                                      preferredBrowserSession: .shared, additionalHeaderFields: [:]) }
//   }
//   SecureField(L10n.slackToken, text: $token).onSubmit { integrations.saveSlackToken(token) { ok in if ok { token = "" } } }

public import Foundation
internal import GnomeIntegrations
public import Observation
internal import TaskboardCore

/// Same shape as `GnomeIntegrations.WebAuthorizer`, restated so GnomeUI never imports GnomeIntegrations.
public typealias BrowserAuthorizer = @MainActor @Sendable (_ url: URL, _ callbackScheme: String) async throws -> URL

@MainActor @Observable
public final class IntegrationsModel {
  public enum Service: Sendable, Hashable, CaseIterable { case github, notion, slack, google }

  /// One row of the 連携 list: name, tone dot + status label, optional action, optional detail line.
  public struct Row: Equatable, Sendable {
    public enum Tone: Sendable { case neutral, ok, warn, bad }

    public enum Action: Equatable, Sendable {
      case none
      /// GitHub: `gh auth login` / `brew install gh` pill + コピー.
      case copyCommand(String)
      /// Notion: OAuth (primary).
      case connect
      /// Notion: needs_reauth.
      case reconnect
      /// Slack: SecureField + 保存 + "Slack アプリを作成".
      case enterToken
      /// Google, no built-in client: client id + client secret fields + 接続 + "Google Cloud で OAuth クライアントを作成".
      case enterClient
      /// Google with the app's built-in client: one "Google でログイン" button (未接続 and 再接続が必要), no fields.
      case signIn
      /// Notion/Slack/Google connected.
      case disconnect
    }

    public let service: Service
    /// GitHub / Notion / Slack / Google
    public let name: String
    /// 確認中… / 接続済み (acct) / 未接続 / 再接続が必要です / ...
    public let status: String
    public let tone: Tone
    public let action: Action
    public let detail: String?
    /// A connect is in flight (the button shows a ProgressView).
    public let isBusy: Bool
    /// The connector reports 再接続が必要です (a rejected refresh, or a token without the scope previews need). The action
    /// alone cannot say so: with a built-in Google client it is `.signIn` for 未接続 and 再接続が必要です alike.
    public let needsReconnect: Bool

    nonisolated public init(
      service: Service, name: String, status: String, tone: Tone, action: Action, detail: String? = nil,
      isBusy: Bool = false, needsReconnect: Bool = false
    ) {
      self.service = service
      self.name = name
      self.status = status
      self.tone = tone
      self.action = action
      self.detail = detail
      self.isBusy = isBusy
      self.needsReconnect = needsReconnect
    }

    /// Google without a built-in client shows the client ID / secret fields to connect (未接続) and also when the stored
    /// client is dead (再接続が必要): a new client can be pasted there, while the row's own 接続 reuses the stored one.
    public var offersGoogleClientFields: Bool { service == .google && (action == .enterClient || action == .reconnect) }

    /// 切断 is the row's action when connected; a Google row that needs reconnecting offers it too, with or without a
    /// built-in client, as the way out of a client that no longer works.
    public var offersGoogleDisconnect: Bool { service == .google && needsReconnect }

    /// The same row with a connect in flight (or not) and a detail line (the last failure's message, or none).
    func updating(isBusy: Bool, detail: String?) -> Row {
      Row(
        service: service, name: name, status: status, tone: tone, action: action, detail: detail, isBusy: isBusy,
        needsReconnect: needsReconnect)
    }

    static func checking(_ service: Service, name: String, language: AppLanguage = .ja) -> Row {
      Row(
        service: service, name: name, status: L10n(language).checking, tone: .neutral, action: .none, detail: nil,
        isBusy: false)
    }
  }

  private enum RowState: Equatable {
    case checking
    case githubConnected(account: String)
    case githubDisconnected(command: String)
    case connector(ConnectorStatus)
  }

  private struct StoredRow: Equatable {
    var state: RowState = .checking
    var isBusy = false
    var error: ConnectError?

    func updating(isBusy: Bool, error: ConnectError?) -> StoredRow {
      StoredRow(state: state, isBusy: isBusy, error: error)
    }
  }

  private struct PreviewRows {
    let github: Row
    let notion: Row
    let slack: Row
    let google: Row
  }

  /// Fixture model only (Fixtures.swift): keep both row projections so Settings follows the language preference.
  func applyPreview(_ boards: [AppLanguage: PreviewBoard], notifications: NotificationAuthorization) {
    previewRowsByLanguage = boards.mapValues {
      PreviewRows(github: $0.github, notion: $0.notion, slack: $0.slack, google: $0.google)
    }
    self.notifications = notifications
  }

  private var githubState = StoredRow()
  private var notionState = StoredRow()
  private var slackState = StoredRow()
  private var googleState = StoredRow()
  private var previewRowsByLanguage: [AppLanguage: PreviewRows]?
  private var previewRows: PreviewRows? { previewRowsByLanguage?[preferences.resolvedLanguage] }

  public var github: Row { previewRows?.github ?? makeRow(.github, stored: githubState) }
  public var notion: Row { previewRows?.notion ?? makeRow(.notion, stored: notionState) }
  public var slack: Row { previewRows?.slack ?? makeRow(.slack, stored: slackState) }
  public var google: Row { previewRows?.google ?? makeRow(.google, stored: googleState) }
  public private(set) var notifications: NotificationAuthorization = .unavailable
  public var slackCreateAppURL: URL { SlackConnector.createAppURL }
  /// Where the user creates the OAuth client (type "Desktop app") whose id and secret Google needs.
  // SAFETY: a constant, valid URL
  public let googleCreateClientURL = URL(string: "https://console.cloud.google.com/auth/clients/create")!
  /// x-apple.systempreferences:com.apple.Notifications-Settings.extension (opened by the view via openURL).
  public let notificationSettingsURL = URL(
    string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!  // SAFETY: a constant, valid URL

  let services: AppServices?
  private let preferences: Preferences
  @ObservationIgnored private let spawn: Spawn
  /// Told after the Google connection changed (a connect that succeeded, a disconnect): `Gnome` drops its link previews and
  /// loads the open issue's again.
  @ObservationIgnored var googleChanged: (@MainActor () -> Void)?
  /// Told when the user asks to disconnect Google, before the Keychain item and Google's revocation are done: `Gnome` drops
  /// its link previews at once (without loading any), so none stay visible while the revoke is out.
  @ObservationIgnored var googleDisconnecting: (@MainActor () -> Void)?

  /// `Gnome.spawn`, result ignored: nothing here cancels its work.
  private func later(_ work: @escaping @MainActor () async -> Void) { _ = spawn(work) }

  init(services: AppServices?, preferences: Preferences, spawn: @escaping Spawn) {
    self.services = services
    self.preferences = preferences
    self.spawn = spawn
  }

  /// Launch: read the notification permission and, while it was never asked (`.prompt`), ask once. The reference asked at
  /// its first-run gate; the native app has no gate, so the system prompt appears on the first launch instead (and never
  /// again: the answer is remembered by the system, and Settings > 一般 > 通知 shows it).
  func launch() {
    guard let services else { return }
    later {
      var state = await services.notifier.authorization()
      if state == .prompt { state = await services.notifier.requestAuthorization() }
      self.notifications = state
    }
  }

  /// On Settings open (reference `refreshIntegrations`): notification permission, then the four checks in parallel, each
  /// showing 確認中… until its result lands. A row with a connect in flight is left alone.
  public func refresh() {
    guard let services else { return }  // a fixture model keeps the fixture's rows
    later { self.notifications = await services.notifier.authorization() }
    if !githubState.isBusy {
      githubState = StoredRow()
      later {
        self.githubState = StoredRow(
          state: Self.githubState(await services.processes.run("gh", ["auth", "status"], timeout: .seconds(15))))
      }
    }
    if !notionState.isBusy {
      notionState = StoredRow()
      later {
        let status = await services.notion.status()
        if !self.notionState.isBusy { self.notionState = StoredRow(state: .connector(status)) }
      }
    }
    if !slackState.isBusy {
      slackState = StoredRow()
      later {
        let status = await services.slack.status()
        if !self.slackState.isBusy { self.slackState = StoredRow(state: .connector(status)) }
      }
    }
    if !googleState.isBusy {
      googleState = StoredRow()
      later {
        let status = await services.google.status()
        if !self.googleState.isBusy { self.googleState = StoredRow(state: .connector(status)) }
      }
    }
  }

  /// One click: discovery, DCR, PKCE, the browser sheet, tokens into the Keychain, then retry Notion links. Closing the
  /// sheet changes nothing; any other failure shows its message under the row. Connecting while connected re-authorizes.
  public func connectNotion(using authorize: @escaping BrowserAuthorizer) {
    guard let services, !notionState.isBusy else { return }
    let before = notionState
    notionState = before.updating(isBusy: true, error: nil)
    later {
      do throws(ConnectError) {
        let status = try await services.notion.connect(authorize: authorize)
        self.notionState = StoredRow(state: .connector(status))
        await services.enricher.retry(.notion)
      } catch {
        // `.cancelled` renders no detail: unchanged
        self.notionState = before.updating(isBusy: false, error: error)
      }
    }
  }

  /// Validates with auth.test, stores in the Keychain, retries Slack links. `then(false)` keeps the field text.
  public func saveSlackToken(_ token: String, then: @escaping Completion) {
    let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let services, !trimmed.isEmpty, !slackState.isBusy else { return then(false) }  // fixture: no Keychain
    let before = slackState
    slackState = before.updating(isBusy: true, error: nil)
    later {
      do throws(ConnectError) {
        let status = try await services.slack.connect(userToken: trimmed)
        self.slackState = StoredRow(state: .connector(status))
        await services.enricher.retry(.slack)
        then(true)
      } catch {
        self.slackState = before.updating(isBusy: false, error: error)
        then(false)
      }
    }
  }

  /// The pasted OAuth client, the browser sheet, tokens into the Keychain, then retry Google links. With nil fields the model
  /// picks the client: the build's own (`GoogleClient`, the "Google でログイン" button) when it has one, else the stored one
  /// (再接続). `then(true)` lets the pane clear the fields; any failure keeps them and shows its message.
  public func connectGoogle(
    clientID: String?, clientSecret: String?, using authorize: @escaping BrowserAuthorizer, then: Completion? = nil
  ) {
    guard let services, !googleState.isBusy else {  // fixture model, or a connect in flight
      then?(false)
      return
    }
    var (clientID, clientSecret) = (clientID, clientSecret)
    if clientID == nil, clientSecret == nil, let builtIn = services.googleClient {
      (clientID, clientSecret) = (builtIn.id, builtIn.secret)
    }
    let before = googleState
    googleState = before.updating(isBusy: true, error: nil)
    later {
      do throws(ConnectError) {
        let status = try await services.google.connect(
          clientID: clientID, clientSecret: clientSecret, authorize: authorize)
        self.googleState = StoredRow(state: .connector(status))
        self.googleChanged?()
        await services.enricher.retry(.google)
        then?(true)
      } catch {
        self.googleState = before.updating(isBusy: false, error: error)
        then?(false)
      }
    }
  }

  /// Notion, Slack and Google: forget the credential (a missing one is not an error). GitHub has nothing to disconnect.
  public func disconnect(_ service: Service) {
    guard let services else { return }  // fixture model
    switch service {
    case .github: return
    case .notion:
      later {
        await services.notion.disconnect()
        self.notionState = StoredRow(state: .connector(.notConnected))
      }
    case .slack:
      later {
        await services.slack.disconnect()
        self.slackState = StoredRow(state: .connector(.notConnected))
      }
    case .google:
      googleDisconnecting?()  // harmless if the Keychain refuses: `googleChanged` below loads them again
      later {
        // The status afterwards: a Keychain that refused the delete leaves the connection (and its row) in place.
        self.googleState = StoredRow(state: .connector(await services.google.disconnect()))
        self.googleChanged?()
      }
    }
  }

  /// Settings > 一般 > 通知 > 許可 (`permissions.request(['notifications'])`), then the resulting state.
  public func requestNotificationPermission() {
    guard let services else { return }  // fixture model
    later { self.notifications = await services.notifier.requestAuthorization() }
  }

  // MARK: Rows (pure)

  private func makeRow(_ service: Service, stored: StoredRow) -> Row {
    let language = preferences.resolvedLanguage
    let l10n = L10n(language)
    let base: Row
    switch stored.state {
    case .checking:
      let name =
        switch service {
        case .github: "GitHub"
        case .notion: "Notion"
        case .slack: "Slack"
        case .google: "Google"
        }
      base = .checking(service, name: name, language: language)
    case .githubConnected(let account):
      base = Row(
        service: .github, name: "GitHub", status: l10n.connectedAs(account), tone: .ok, action: .none)
    case .githubDisconnected(let command):
      base = Row(
        service: .github, name: "GitHub", status: l10n.notConnected, tone: .warn, action: .copyCommand(command))
    case .connector(let status):
      base = Self.connectorRow(
        service, status, language: language, hasBuiltInGoogleClient: services?.googleClient != nil)
    }
    return base.updating(isBusy: stored.isBusy, detail: stored.error.flatMap(l10n.connectError))
  }

  private static func githubState(_ outcome: ProcessRunner.Outcome) -> RowState {
    let output = outcome.stdout + "\n" + outcome.stderr
    if outcome.code == 0, let account = output.firstMatch(of: #/Logged in to \S+ (?:account|as) (\S+)/#)?.1 {
      return .githubConnected(account: String(account))
    }
    let command = output.range(of: "not found", options: .caseInsensitive) != nil ? "brew install gh" : "gh auth login"
    return .githubDisconnected(command: command)
  }

  /// `checkGithub`: `gh auth status` output (stdout + stderr) names the account when logged in; otherwise the command
  /// that fixes it: `brew install gh` when the output says "not found" (a missing `gh` does), else `gh auth login`.
  static func githubRow(_ outcome: ProcessRunner.Outcome, language: AppLanguage = .ja) -> Row {
    let l10n = L10n(language)
    switch githubState(outcome) {
    case .githubConnected(let account):
      return Row(service: .github, name: "GitHub", status: l10n.connectedAs(account), tone: .ok, action: .none)
    case .githubDisconnected(let command):
      return Row(
        service: .github, name: "GitHub", status: l10n.notConnected, tone: .warn, action: .copyCommand(command))
    case .checking, .connector:
      return .checking(.github, name: "GitHub", language: language)
    }
  }

  /// Connector status, localized for display with the actions appropriate to each service. Google offers "Google でログイン"
  /// with a built-in client (and signs in again with it when the credential needs reconnecting), else the client fields.
  static func connectorRow(
    _ service: Service, _ status: ConnectorStatus, language: AppLanguage = .ja, hasBuiltInGoogleClient: Bool = false
  ) -> Row {
    let l10n = L10n(language)
    let name: String
    let connect: Row.Action
    let reconnect: Row.Action
    switch service {
    case .notion: (name, connect, reconnect) = ("Notion", .connect, .reconnect)
    case .google:
      (name, connect, reconnect) =
        hasBuiltInGoogleClient ? ("Google", .signIn, .signIn) : ("Google", .enterClient, .reconnect)
    case .slack: (name, connect, reconnect) = ("Slack", .enterToken, .enterToken)
    case .github: (name, connect, reconnect) = ("GitHub", .none, .none)  // GitHub uses the CLI.
    }
    switch status {
    case .notConnected:
      return Row(service: service, name: name, status: l10n.notConnected, tone: .warn, action: connect)
    case .connected(let account):
      return Row(
        service: service, name: name, status: account.map(l10n.connectedAs) ?? l10n.connected, tone: .ok,
        action: .disconnect)
    case .needsReauth:
      return Row(
        service: service, name: name, status: l10n.reconnectNeeded, tone: .bad, action: reconnect, needsReconnect: true)
    }
  }
}
