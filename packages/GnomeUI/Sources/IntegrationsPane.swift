// Settings > 連携. The ONLY GnomeUI file that may `await` (rule A2): it lends the system web-authentication session as
// the injected browser (`BrowserAuthorizer`); the model owns the whole OAuth flow, the Keychain and link resolution.

import AuthenticationServices
import GnomeDesign
import GnomeModel
import SwiftUI

struct IntegrationsPane: View {
  @Environment(Gnome.self) private var gnome
  @Environment(\.webAuthenticationSession) private var webAuth
  @Environment(\.openURL) private var openURL
  @State private var slackToken = ""
  @State private var googleClientID = ""
  @State private var googleClientSecret = ""

  var body: some View {
    let integrations = gnome.integrations
    Form {
      Section {
        IntegrationRowView(row: integrations.github)
        IntegrationRowView(row: integrations.notion) {
          // One click: the system web-auth sheet; tokens go to the Keychain inside the model.
          integrations.connectNotion { url, scheme in
            try await webAuth.authenticate(
              using: url, callback: .customScheme(scheme), preferredBrowserSession: .shared,
              additionalHeaderFields: [:])
          }
        }
        IntegrationRowView(row: integrations.slack)
        if integrations.slack.action == .enterToken {
          HStack {
            SecureField(L10n.slackToken, text: $slackToken)
              .onSubmit { integrations.saveSlackToken(slackToken) { ok in if ok { slackToken = "" } } }
            Button(L10n.saveToken) { integrations.saveSlackToken(slackToken) { ok in if ok { slackToken = "" } } }
              .disabled(slackToken.isEmpty)
          }
          Button(L10n.createSlackApp) { openURL(integrations.slackCreateAppURL) }.buttonStyle(.link)
        }
        IntegrationRowView(row: integrations.google) {
          // 再接続: the stored client is reused.
          integrations.connectGoogle(clientID: nil, clientSecret: nil) { url, scheme in
            try await webAuth.authenticate(
              using: url, callback: .customScheme(scheme), preferredBrowserSession: .shared,
              additionalHeaderFields: [:])
          }
        }
        if integrations.google.action == .enterClient {
          TextField(L10n.googleClientID, text: $googleClientID)
          SecureField(L10n.googleClientSecret, text: $googleClientSecret)
          HStack {
            Button(L10n.connect) {
              integrations.connectGoogle(
                clientID: googleClientID, clientSecret: googleClientSecret,
                using: { url, scheme in
                  try await webAuth.authenticate(
                    using: url, callback: .customScheme(scheme), preferredBrowserSession: .shared,
                    additionalHeaderFields: [:])
                },
                then: { ok in
                  if ok {
                    googleClientID = ""
                    googleClientSecret = ""
                  }
                })
            }
            .disabled(googleClientID.isEmpty || googleClientSecret.isEmpty || integrations.google.isBusy)
            Button(L10n.createGoogleClient) { openURL(integrations.googleCreateClientURL) }.buttonStyle(.link)
          }
        }
      }
      Section {
        Button(L10n.refetchLinks) { gnome.refetchLinkTitles() }
        // Live (CHANGE): recomputed from the index, not only on re-render.
        ForEach(gnome.index.linkErrorCounts, id: \.code) { entry in
          Text(verbatim: L10n.linkErrorSummaryLine(entry.code, entry.count))
            .textRole(.meta).foregroundStyle(GnomeColor.secondary.color)
        }
      }
    }
    .formStyle(.grouped)
  }
}

/// One row of the 連携 list: name | tone dot + status | the action for the row's `Action` (`.int-row`); the optional
/// `detail` line and a GitHub `CopyBox` sit under it. `.enterToken` and `.enterClient` draw nothing here: the pane adds the token and client fields.
struct IntegrationRowView: View {
  @Environment(Gnome.self) private var gnome
  let row: IntegrationsModel.Row
  var connect: (() -> Void)?

  var body: some View {
    LabeledContent {
      HStack(spacing: 12) {
        StatusText(row.status, tone: row.tone)
        if row.isBusy { ProgressView().controlSize(.small) }
        action
      }
    } label: {
      Text(verbatim: row.name).textRole(.bodyMedium)
    }
    if case .copyCommand(let command) = row.action { CopyBox(text: command) }
    if let detail = row.detail {
      Text(verbatim: detail).textRole(.meta).foregroundStyle(GnomeColor.secondary.color)
    }
  }

  @ViewBuilder private var action: some View {
    switch row.action {
    case .none, .copyCommand, .enterToken, .enterClient:
      EmptyView()
    case .connect, .reconnect:  // the status line already says 再接続が必要です; both run the same one-click flow
      Button(L10n.connect) { connect?() }.disabled(row.isBusy)
    case .disconnect:
      Button(L10n.disconnect) { gnome.integrations.disconnect(row.service) }.disabled(row.isBusy)
    }
  }
}
