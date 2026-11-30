// The Settings scene (CHANGE: a native Settings window with toolbar tabs replaces the 880x620 modal): 一般, 連携, MCP.
// 一般 ends with the アップデート section (ADR 0003). 連携 lives in IntegrationsPane.swift (the only GnomeUI file that may
// `await`).

import AppKit
import GnomeDesign
import GnomeModel
import SwiftUI

struct SettingsWindow: View {
  @Environment(Gnome.self) private var gnome

  var body: some View {
    TabView {
      Tab(L10n.general, systemImage: "gearshape") { GeneralPane() }
      Tab(L10n.integrations, systemImage: "link") { IntegrationsPane() }
      Tab(L10n.mcp, systemImage: "server.rack") { MCPPane() }
    }
    .frame(width: Metric.settingsWidth)
    .frame(minHeight: Metric.settingsMinHeight)  // reserve rows while 確認中… so the window does not jump (pitfall 18)
    .tint(GnomeColor.accent.color)
    .onAppear {
      gnome.integrations.refresh()
      gnome.refreshConfig()
    }
  }
}

struct GeneralPane: View {
  @Environment(Gnome.self) private var gnome
  @Environment(\.openURL) private var openURL

  var body: some View {
    @Bindable var prefs = gnome.preferences
    Form {
      Picker(L10n.theme, selection: $prefs.theme) {
        Text(verbatim: L10n.system).tag(Preferences.Theme.system)
        Text(verbatim: L10n.dark).tag(Preferences.Theme.dark)
        Text(verbatim: L10n.light).tag(Preferences.Theme.light)
      }
      .pickerStyle(.segmented)
      LabeledContent(L10n.appIcon) { AppIconTiles(selection: $prefs.iconVariant) }
      if gnome.integrations.notifications != .unavailable {
        LabeledContent(L10n.notifications) {
          switch gnome.integrations.notifications {
          case .granted:
            StatusText(L10n.granted, tone: .ok)
          case .prompt:
            HStack {
              StatusText(L10n.notGranted, tone: .warn)
              Button(L10n.allow) { gnome.integrations.requestNotificationPermission() }
            }
          case .denied:
            HStack {
              StatusText(L10n.denied, tone: .bad)
              Button(L10n.managePermissions) { openURL(gnome.integrations.notificationSettingsURL) }
            }
          case .unavailable:
            EmptyView()
          }
        }
      }
      UpdateSection()
    }
    .formStyle(.grouped)
  }
}

/// Settings > 一般 > アップデート (ADR 0003): the running version, the status line, 「アップデートを確認」, the release notes of an
/// offer with 「アップデートして再起動」 (or why it cannot install here), and 「自動的に確認する」.
struct UpdateSection: View {
  @Environment(Gnome.self) private var gnome

  var body: some View {
    @Bindable var prefs = gnome.preferences
    let facts = gnome.updateFacts
    Section(L10n.updates) {
      LabeledContent(L10n.currentVersion) {
        Text(verbatim: facts.currentVersion).textRole(.body).foregroundStyle(GnomeColor.muted.color)
      }
      HStack(spacing: 8) {
        if facts.isBusy { ProgressView().controlSize(.small) }
        StatusText(facts.status, tone: facts.tone.rowTone)
        Spacer(minLength: 0)
        CommandButton(gnome: gnome, command: .checkForUpdates, title: L10n.checkForUpdates).labelStyle(.titleOnly)
      }
      if let offer = facts.offer {
        VStack(alignment: .leading, spacing: 8) {
          Text(verbatim: L10n.updateReleaseNotes).textRole(.bodyMedium)
          ReleaseNotesBox(notes: offer.notes)
          HStack(spacing: 8) {
            if let reason = facts.installBlockedReason {
              Text(verbatim: reason).textRole(.meta).foregroundStyle(GnomeColor.warn.color)
                .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            CommandButton(gnome: gnome, command: .installUpdate).labelStyle(.titleOnly)
              .buttonStyle(.borderedProminent)
          }
        }
      }
      Toggle(L10n.autoCheckForUpdates, isOn: $prefs.autoCheckForUpdates).toggleStyle(.switch)
    }
  }
}

extension UpdateFacts.Tone {
  /// The integration rows' tones draw the same dots.
  var rowTone: IntegrationsModel.Row.Tone {
    switch self {
    case .neutral: .neutral
    case .ok: .ok
    case .warn: .warn
    case .bad: .bad
    }
  }
}

/// Kept for parity (dark/light Dock override): 40 pt previews rendered by `AppIconArtwork`, the selected tile has an
/// accent border plus a 1 pt accent halo (reference `.tile[aria-checked=true]`). A radio group: each tile is a button
/// that reports `isSelected`.
struct AppIconTiles: View {
  @Binding var selection: Preferences.IconVariant

  var body: some View {
    HStack(spacing: 8) {
      ForEach(Preferences.IconVariant.allCases, id: \.self) { variant in
        let selected = selection == variant
        Button {
          selection = variant
        } label: {
          VStack(spacing: 4) {
            Image(nsImage: AppIconArtwork.image(artwork(variant), pixels: Int(Metric.appIconTile) * 2))
              .resizable().frame(width: Metric.appIconTile, height: Metric.appIconTile)
              .accessibilityHidden(true)
            Text(verbatim: label(variant)).textRole(.body)
          }
          .foregroundStyle((selected ? GnomeColor.text : GnomeColor.muted).color)
          .padding(.horizontal, 12).padding(.vertical, 8)
          .background(GnomeColor.bg.color, in: .rect(cornerRadius: Radius.column))
          .overlay {
            RoundedRectangle(cornerRadius: Radius.column)
              .strokeBorder(selected ? GnomeColor.accent.color : GnomeColor.border.color)
          }
          .overlay {
            if selected {
              RoundedRectangle(cornerRadius: Radius.column).inset(by: 1).strokeBorder(GnomeColor.accent.color)
            }
          }
          .contentShape(.rect(cornerRadius: Radius.column))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: label(variant)))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
      }
    }
  }

  private func artwork(_ variant: Preferences.IconVariant) -> AppIconArtwork.Variant {
    switch variant {
    case .dark: .dark
    case .light: .light
    }
  }

  private func label(_ variant: Preferences.IconVariant) -> String {
    switch variant {
    case .dark: L10n.dark
    case .light: L10n.light
    }
  }
}

struct MCPPane: View {
  @Environment(Gnome.self) private var gnome

  var body: some View {
    Form {
      if let enabled = gnome.mcpEnabled {
        Toggle(L10n.mcp, isOn: Binding(get: { enabled }, set: { gnome.setMCPEnabled($0) })).toggleStyle(.switch)
      }
      let setup = gnome.mcpSetup
      Section {
        VStack(alignment: .leading, spacing: 4) {
          Text(verbatim: setup.boardPath)
          Text(verbatim: setup.serverPath)
        }
        .textRole(.mono).foregroundStyle(GnomeColor.muted.color).textSelection(.enabled)
        ForEach(setup.commands) { command in
          LabeledContent {
            CopyBox(text: command.text)
          } label: {
            Text(verbatim: command.label)
          }
        }
      }
    }
    .formStyle(.grouped)
  }
}

/// Monospaced, selectable command + コピー. The button reads コピーしました (or コピーできません) for 1.5 s: the timer
/// is a SwiftUI `TimelineView` on an explicit two-date schedule (the copy instant and 1.5 s later), so the view creates
/// no task and sleeps nowhere (rule A2). The pasteboard write is one AppKit call in the button's action.
struct CopyBox: View {
  let text: String
  @State private var feedback: CopyFeedback?

  /// How long the button label stays changed (reference: 1500 ms).
  static let feedbackDuration: TimeInterval = 1.5

  struct CopyFeedback: Equatable {
    let at: Date
    let succeeded: Bool
  }

  var body: some View {
    HStack(alignment: .top, spacing: 8) {
      Text(verbatim: text).textRole(.mono).foregroundStyle(GnomeColor.muted.color)
        .textSelection(.enabled)
        .multilineTextAlignment(.leading)  // a LabeledContent trailing-aligns its content's wrapped lines
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .contentBox(radius: Radius.control)
      TimelineView(.explicit(schedule)) { context in
        Button {
          copy()
        } label: {
          Text(verbatim: label(at: context.date)).frame(minWidth: Metric.copyButtonLabelMinWidth)
        }
      }
    }
  }

  /// The two instants at which the label changes: the copy, and the copy plus the feedback duration.
  private var schedule: [Date] {
    guard let feedback else { return [] }
    return [feedback.at, feedback.at.addingTimeInterval(Self.feedbackDuration)]
  }

  /// The label at `date`: feedback while it is within the window, `コピー` otherwise.
  func label(at date: Date) -> String {
    guard let feedback, date >= feedback.at, date < feedback.at.addingTimeInterval(Self.feedbackDuration) else {
      return L10n.copy
    }
    return feedback.succeeded ? L10n.copied : L10n.copyFailed
  }

  private func copy() {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    feedback = CopyFeedback(at: Date(), succeeded: pasteboard.setString(text, forType: .string))
  }
}

struct StatusText: View {
  let text: String
  let tone: IntegrationsModel.Row.Tone

  init(_ text: String, tone: IntegrationsModel.Row.Tone) {
    self.text = text
    self.tone = tone
  }

  /// `.int-status` dot colours: default tertiary, `tone-ok` green, `tone-warn` yellow, `tone-bad` red.
  var dot: GnomeColor {
    switch tone {
    case .neutral: .tertiary
    case .ok: .ok
    case .warn: .warn
    case .bad: .danger
    }
  }

  var body: some View {
    HStack(spacing: 8) {
      Circle().fill(dot.color).frame(width: Metric.statusDot, height: Metric.statusDot).accessibilityHidden(true)
      Text(verbatim: text).textRole(.body).foregroundStyle(GnomeColor.muted.color)
    }
  }
}
