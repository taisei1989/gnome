// Settings: the integration rows (pure mappings and the connect flows that stay offline), the notification permission, and
// the preferences' reference key names.

import Foundation
import GnomeIntegrations
import Synchronization
import Testing

@testable import GnomeModel

@MainActor
@Suite("Integrations")
struct IntegrationsModelTests {
  private func outcome(_ code: Int32, stdout: String = "", stderr: String = "") -> ProcessRunner.Outcome {
    ProcessRunner.Outcome(code: code, stdout: stdout, stderr: stderr, timedOut: false)
  }

  @Test func theGitHubRowNamesTheAccountOrTheCommandThatFixesIt() {
    let loggedIn = IntegrationsModel.githubRow(
      outcome(0, stderr: "github.com\n  ✓ Logged in to github.com account octocat (keyring)\n"))
    #expect(loggedIn.status == "接続済み (octocat)" && loggedIn.tone == .ok && loggedIn.action == .none)

    let older = IntegrationsModel.githubRow(outcome(0, stdout: "✓ Logged in to github.com as hubot (oauth_token)"))
    #expect(older.status == "接続済み (hubot)")

    let loggedOut = IntegrationsModel.githubRow(
      outcome(1, stderr: "You are not logged in to any GitHub hosts. To log in, run: gh auth login"))
    #expect(loggedOut.status == L10n(.ja).notConnected && loggedOut.tone == .warn)
    #expect(loggedOut.action == .copyCommand("gh auth login"))

    // a missing `gh` says "not found": the suggestion is to install it
    let missing = IntegrationsModel.githubRow(outcome(127, stderr: "gh: command not found"))
    #expect(missing.action == .copyCommand("brew install gh"))
  }

  @Test func connectorRowsOfferTheRightActionPerState() {
    typealias Model = IntegrationsModel
    let ja = L10n(.ja)
    #expect(Model.connectorRow(.notion, .notConnected).action == .connect)
    #expect(Model.connectorRow(.slack, .notConnected).action == .enterToken)
    let connected = Model.connectorRow(.notion, .connected(account: "Acme"))
    #expect(connected.status == "接続済み (Acme)" && connected.tone == .ok && connected.action == .disconnect)
    #expect(Model.connectorRow(.slack, .connected(account: nil)).status == ja.connected)
    let reauth = Model.connectorRow(.notion, .needsReauth)
    #expect(reauth.status == ja.reconnectNeeded && reauth.tone == .bad && reauth.action == .reconnect)
    #expect(Model.connectorRow(.slack, .needsReauth).action == .enterToken)  // a new token is pasted
    #expect(Model.connectorRow(.google, .notConnected).action == .enterClient)
    #expect(Model.connectorRow(.google, .notConnected).name == "Google")
    #expect(Model.connectorRow(.google, .connected(account: "me@example.com")).status == "接続済み (me@example.com)")
    #expect(Model.connectorRow(.google, .needsReauth).action == .reconnect)  // the stored client is reused
    #expect(Model.connectorRow(.github, .notConnected).name == "GitHub")
  }

  @Test func theGoogleRowOffersClientFieldsAndDisconnectWhenTheStoredClientIsDead() {
    typealias Model = IntegrationsModel
    let fresh = Model.connectorRow(.google, .notConnected)
    #expect(fresh.offersGoogleClientFields && !fresh.offersGoogleDisconnect)
    let dead = Model.connectorRow(.google, .needsReauth)
    #expect(dead.offersGoogleClientFields && dead.offersGoogleDisconnect)  // the row's own 接続 stays "reuse the client"
    let connected = Model.connectorRow(.google, .connected(account: nil))
    #expect(!connected.offersGoogleClientFields && !connected.offersGoogleDisconnect)
    #expect(!Model.connectorRow(.notion, .needsReauth).offersGoogleClientFields)
  }

  @Test func withABuiltInClientTheGoogleRowIsOneClickWithoutClientFields() {
    typealias Model = IntegrationsModel
    let fresh = Model.connectorRow(.google, .notConnected, hasBuiltInGoogleClient: true)
    #expect(fresh.action == .signIn && !fresh.offersGoogleClientFields && !fresh.offersGoogleDisconnect)
    #expect(fresh.status == L10n(.ja).notConnected)
    // 再接続が必要です signs in again with the built-in client: no fields, but 切断 stays the way out
    let dead = Model.connectorRow(.google, .needsReauth, hasBuiltInGoogleClient: true)
    #expect(dead.action == .signIn && dead.status == L10n(.ja).reconnectNeeded && dead.tone == .bad)
    #expect(!dead.offersGoogleClientFields && dead.offersGoogleDisconnect)
    let connected = Model.connectorRow(.google, .connected(account: "me@example.com"), hasBuiltInGoogleClient: true)
    #expect(connected.action == .disconnect && connected.status == "接続済み (me@example.com)")
    #expect(L10n(.ja).googleSignIn == "Google でログイン")
  }

  @Test(arguments: [false, true])
  func aGoogleCredentialWithoutARecordedScopeShowsReconnectAndOffersDisconnectInBothBuilds(builtIn: Bool) async throws {
    // Written by a version that did not record the granted scopes: its token may hold only drive.metadata.readonly.
    let secrets = InMemorySecretStore()
    let legacy = """
      {"clientID":"c","clientSecret":"s","tokens":{"accessToken":"a","refreshToken":"r"},\
      "redirectURI":"http://127.0.0.1:1/","account":"me@example.com","needsReauth":false}
      """
    try secrets.write(Data(legacy.utf8), for: .googleCredential)
    let client = builtIn ? GoogleClient(id: "built-in.apps.googleusercontent.com", secret: "GOCSPX-b") : nil
    let harness = try Harness(secrets: secrets, googleClient: client)
    defer { harness.finish() }
    let integrations = harness.gnome.integrations
    integrations.refresh()
    #expect(await eventually { integrations.google.status == L10n(.ja).reconnectNeeded })
    #expect(integrations.google.tone == .bad)
    #expect(
      integrations.google.action == (builtIn ? .signIn : .reconnect), "one click reuses the client: nothing to paste")
    #expect(integrations.google.offersGoogleClientFields == !builtIn)
    #expect(integrations.google.offersGoogleDisconnect, "切断 is offered either way")
    integrations.disconnect(.google)
    #expect(await eventually { integrations.google.status == L10n(.ja).notConnected })
  }

  @Test func theBuiltInClientIsReadFromTheBundleKeysAndNeedsBothParts() {
    #expect(
      GoogleClient(id: " id.apps.googleusercontent.com\n", secret: " GOCSPX-x ")
        == GoogleClient(id: "id.apps.googleusercontent.com", secret: "GOCSPX-x"))
    #expect(GoogleClient(id: "id", secret: "") == nil)
    #expect(GoogleClient(id: "  ", secret: "secret") == nil)
    #expect(GoogleClient(id: nil, secret: "secret") == nil)
    #expect(GoogleClient(bundle: Bundle.main) == nil)  // the test host's bundle has neither key
  }

  @Test func withABuiltInClientRefreshShowsTheSignInRowAndNoClientFields() async throws {
    let harness = try Harness(googleClient: GoogleClient(id: "built-in.apps.googleusercontent.com", secret: "GOCSPX-b"))
    defer { harness.finish() }
    let integrations = harness.gnome.integrations
    integrations.refresh()
    #expect(await eventually { integrations.google.action == .signIn })
    #expect(!integrations.google.offersGoogleClientFields)
  }

  @Test func theSignInButtonUsesTheBuiltInClientAndPastedFieldsStillWin() async throws {
    let harness = try Harness(googleClient: GoogleClient(id: "built-in.apps.googleusercontent.com", secret: "GOCSPX-b"))
    defer { harness.finish() }
    let integrations = harness.gnome.integrations
    integrations.refresh()
    #expect(await eventually { integrations.google.action == .signIn })
    let seen = Mutex<[String]>([])
    let capture: BrowserAuthorizer = { url, _ in
      let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "client_id" }?
        .value
      seen.withLock { $0.append(id ?? "") }
      throw CancellationError()  // the user closes the sheet
    }
    let first = await harness.completion {
      integrations.connectGoogle(clientID: nil, clientSecret: nil, using: capture, then: $0)
    }
    #expect(first == false)
    #expect(integrations.google.action == .signIn && integrations.google.isBusy == false)
    #expect(integrations.google.detail == nil)  // closing the sheet is not an error
    let second = await harness.completion {
      integrations.connectGoogle(
        clientID: "mine.apps.googleusercontent.com", clientSecret: "s", using: capture, then: $0)
    }
    #expect(second == false)
    #expect(seen.withLock { $0 } == ["built-in.apps.googleusercontent.com", "mine.apps.googleusercontent.com"])
  }

  @Test func refreshChecksEveryRowOnceSettingsOpens() async throws {
    let harness = try Harness(notifier: FakeNotifier(.denied))
    defer { harness.finish() }
    let integrations = harness.gnome.integrations
    integrations.refresh()
    #expect(integrations.github.status == L10n(.ja).checking)
    #expect(await eventually { integrations.github.action != .none })
    #expect(await eventually { integrations.notion.action == .connect && integrations.slack.action == .enterToken })
    #expect(await eventually { integrations.google.action == .enterClient })
    #expect(integrations.github.action == .copyCommand("brew install gh"))  // the sandbox has no `gh` on its PATH
    #expect(integrations.notifications == .denied)
  }

  @Test func launchAsksForNotificationPermissionOnlyWhileItWasNeverAsked() async throws {
    let prompt = try Harness(notifier: FakeNotifier(.prompt))
    defer { prompt.finish() }
    prompt.gnome.integrations.launch()
    #expect(await eventually { prompt.gnome.integrations.notifications == .granted })
    #expect(prompt.notifier.requests == 1)

    let denied = try Harness(notifier: FakeNotifier(.denied))
    defer { denied.finish() }
    denied.gnome.integrations.launch()
    #expect(await eventually { denied.gnome.integrations.notifications == .denied })
    #expect(denied.notifier.requests == 0)
  }

  @Test func theSettingsButtonRequestsPermission() async throws {
    let harness = try Harness(notifier: FakeNotifier(.prompt))
    defer { harness.finish() }
    harness.gnome.integrations.requestNotificationPermission()
    #expect(await eventually { harness.gnome.integrations.notifications == .granted })
  }

  @Test func aBlankSlackTokenIsRejectedWithoutTouchingTheNetwork() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    let saved = await harness.completion { harness.gnome.integrations.saveSlackToken("   ", then: $0) }
    #expect(saved == false)
    #expect(harness.gnome.integrations.slack.isBusy == false)
  }

  @Test func aFailedConnectLeavesTheRowReadyAgainWithItsMessage() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    let integrations = harness.gnome.integrations
    integrations.refresh()
    #expect(await eventually { integrations.notion.action == .connect })
    // no network in the test: discovery fails before the browser is ever asked
    integrations.connectNotion { _, _ in throw CancellationError() }
    #expect(integrations.notion.isBusy)
    integrations.connectNotion { _, _ in throw CancellationError() }  // a second click while busy is ignored
    #expect(await eventually { !integrations.notion.isBusy })
    #expect(integrations.notion.action == .connect)
    #expect(integrations.notion.detail != nil)
  }

  @Test func aGoogleConnectWithoutAStoredClientReportsFalseAndLocalizesTheFailure() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    let integrations = harness.gnome.integrations
    integrations.refresh()
    #expect(await eventually { integrations.google.action == .enterClient })
    let succeeded = await harness.completion {
      integrations.connectGoogle(
        clientID: nil, clientSecret: nil, using: { _, _ in throw CancellationError() }, then: $0)
    }
    #expect(succeeded == false)
    #expect(integrations.google.isBusy == false && integrations.google.action == .enterClient)
    #expect(integrations.google.detail == "クライアント ID またはクライアント シークレットを確認してください。")

    harness.gnome.preferences.language = .en
    #expect(integrations.google.status == "Not connected")
    #expect(integrations.google.detail == "Check your client ID and client secret.")
  }

  @Test func aGoogleDisconnectThatTheKeychainRefusesLeavesTheRowConnected() async throws {
    let secrets = FailingDeleteStore()
    let credential = """
      {"clientID":"c","clientSecret":"s","tokens":{"accessToken":"a","refreshToken":"r"},\
      "redirectURI":"http://127.0.0.1:1/","account":"me@example.com","needsReauth":false,\
      "grantedScopes":["https://www.googleapis.com/auth/drive.readonly"]}
      """
    try secrets.write(Data(credential.utf8), for: .googleCredential)
    let harness = try Harness(secrets: secrets)
    defer { harness.finish() }
    let integrations = harness.gnome.integrations
    integrations.refresh()
    #expect(await eventually { integrations.google.action == .disconnect })
    integrations.disconnect(.google)
    #expect(await eventually { secrets.deleteAttempts == 1 })
    #expect(await settles { integrations.google.action == .disconnect })
    #expect(integrations.google.status == "接続済み (me@example.com)")
    secrets.allowDeletes()
    integrations.disconnect(.google)
    #expect(await eventually { integrations.google.action == .enterClient })
  }

  @Test func disconnectingTwiceIsHarmless() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    let integrations = harness.gnome.integrations
    integrations.disconnect(.github)  // nothing to disconnect
    integrations.disconnect(.notion)
    #expect(await eventually { integrations.notion.action == .connect })
    integrations.disconnect(.notion)
    integrations.disconnect(.slack)
    #expect(await eventually { integrations.slack.action == .enterToken })
    integrations.disconnect(.google)
    integrations.disconnect(.google)
    #expect(await eventually { integrations.google.action == .enterClient })
  }
}

@MainActor
@Suite("Preferences")
struct PreferencesTests {
  @Test func valuesAreStoredUnderTheReferenceKeys() {
    let defaults = freshDefaults()
    let preferences = Preferences(defaults: defaults)
    #expect(preferences.theme == .system && preferences.iconVariant == .dark)  // the defaults
    preferences.theme = .light
    preferences.iconVariant = .light
    #expect(defaults.string(forKey: "gnome-theme") == "light")
    #expect(defaults.string(forKey: "gnome-icon") == "light")
    let again = Preferences(defaults: defaults)
    #expect(again.theme == .light && again.iconVariant == .light)
  }

  @Test func unknownValuesReadAsTheDefaults() {
    let defaults = freshDefaults()
    defaults.set("banana", forKey: "gnome-theme")
    defaults.set("banana", forKey: "gnome-icon")
    let preferences = Preferences(defaults: defaults)
    #expect(preferences.theme == .system && preferences.iconVariant == .dark)
  }

  @Test func theRunSelectionRoundTripsAndUnreadableJSONIsNil() {
    let defaults = freshDefaults()
    #expect(Preferences(defaults: defaults).savedRunSelection == nil)
    let preferences = Preferences(defaults: defaults)
    let selection = RunSelection(
      projectId: "p1", providerId: "codex", modelId: "gpt-5",
      options: ["effort": .string("high"), "fast": .bool(true)],
      optionOrder: ["effort", "fast"])
    preferences.saveRunSelection(selection)
    let back = Preferences(defaults: defaults).savedRunSelection
    #expect(back?.options == selection.options && back?.modelId == "gpt-5")
    #expect(back?.optionOrder == [])  // not persisted: `reconcileRun` fills it from the catalog
    defaults.set("{not json", forKey: "gnome-agent-run")
    #expect(Preferences(defaults: defaults).savedRunSelection == nil)
  }
}

/// A store whose deletes fail until allowed, like a locked Keychain.
final class FailingDeleteStore: SecretStore {
  private struct State {
    var failing = true
    var attempts = 0
  }
  private let base = InMemorySecretStore()
  private let state = Mutex(State())

  var deleteAttempts: Int { state.withLock { $0.attempts } }
  func allowDeletes() { state.withLock { $0.failing = false } }
  func read(_ key: SecretKey) throws(SecretStoreError) -> Data? { try base.read(key) }
  func write(_ data: Data, for key: SecretKey) throws(SecretStoreError) { try base.write(data, for: key) }
  func delete(_ key: SecretKey) throws(SecretStoreError) {
    let fail = state.withLock { state -> Bool in
      state.attempts += 1
      return state.failing
    }
    if fail { throw SecretStoreError(status: -25308) }
    try base.delete(key)
  }
}
