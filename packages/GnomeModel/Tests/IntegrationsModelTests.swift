// Settings: the integration rows (pure mappings and the connect flows that stay offline), the notification permission, and
// the preferences' reference key names.

import Foundation
import GnomeIntegrations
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
  }

  @Test func refreshChecksEveryRowOnceSettingsOpens() async throws {
    let harness = try Harness(notifier: FakeNotifier(.denied))
    defer { harness.finish() }
    let integrations = harness.gnome.integrations
    integrations.refresh()
    #expect(integrations.github.status == L10n(.ja).checking)
    #expect(await eventually { integrations.github.action != .none })
    #expect(await eventually { integrations.notion.action == .connect && integrations.slack.action == .enterToken })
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
