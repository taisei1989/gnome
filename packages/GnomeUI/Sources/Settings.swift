// The Settings scene (CHANGE: a native Settings window with toolbar tabs replaces the 880x620 modal): 一般, 連携, コンテキスト, MCP, 定期実行,
// エージェント (AgentSkillsPane.swift: the skills a hand-off requires, per T3 Code project).
// 一般 ends with the アップデート section (ADR 0003). 連携 lives in IntegrationsPane.swift (the only GnomeUI file that may
// `await`). 定期実行 (Automations.swift) is the fifth tab: `Gnome.settingsTab` selects it from the View menu and from a card's
// timeline row, and the window takes that tab's own minimum height.

import AppKit
import GnomeDesign
import GnomeModel
import SwiftUI

struct SettingsWindow: View {
  @Environment(Gnome.self) private var gnome

  var body: some View {
    let l10n = gnome.l10n
    TabView(selection: tabBinding) {
      Tab(l10n.general, systemImage: "gearshape", value: SettingsTab.general) { GeneralPane() }
      Tab(l10n.integrations, systemImage: "link", value: SettingsTab.integrations) { IntegrationsPane() }
      Tab(l10n.context, systemImage: "person.text.rectangle", value: SettingsTab.context) { ContextPane() }
      Tab(l10n.mcp, systemImage: "server.rack", value: SettingsTab.mcp) { MCPPane() }
      Tab(l10n.automations, systemImage: "clock.arrow.2.circlepath", value: SettingsTab.automations) {
        AutomationsPane()
      }
      Tab(l10n.agents, systemImage: "wand.and.stars", value: SettingsTab.agents) { AgentSkillsPane() }
    }
    .frame(width: Metric.settingsWidth)
    // reserve rows while 確認中… so the window does not jump (pitfall 18); the window resizes per tab
    .frame(
      minHeight: gnome.settingsTab == .automations ? Metric.settingsAutomationsMinHeight : Metric.settingsMinHeight
    )
    .tint(GnomeColor.accent.color)
    .environment(\.locale, gnome.locale)
    .onAppear {
      gnome.integrations.refresh()
      gnome.context.refresh()
      gnome.refreshConfig()
      gnome.refreshAutomations()
      gnome.refreshAgentSkills()
    }
  }

  private var tabBinding: Binding<SettingsTab> {
    Binding(get: { gnome.settingsTab }, set: { gnome.selectSettingsTab($0) })
  }
}

struct GeneralPane: View {
  @Environment(Gnome.self) private var gnome
  @Environment(\.openURL) private var openURL

  var body: some View {
    @Bindable var prefs = gnome.preferences
    let l10n = gnome.l10n
    Form {
      Picker(l10n.theme, selection: $prefs.theme) {
        Text(verbatim: l10n.system).tag(Preferences.Theme.system)
        Text(verbatim: l10n.dark).tag(Preferences.Theme.dark)
        Text(verbatim: l10n.light).tag(Preferences.Theme.light)
      }
      .pickerStyle(.segmented)
      Picker(l10n.languageLabel, selection: $prefs.language) {
        Text(verbatim: l10n.system).tag(Preferences.Language.system)
        Text(verbatim: L10n.languageJapanese).tag(Preferences.Language.ja)
        Text(verbatim: L10n.languageEnglish).tag(Preferences.Language.en)
      }
      .pickerStyle(.segmented)
      LabeledContent(l10n.appIcon) { AppIconTiles(selection: $prefs.iconVariant, l10n: l10n) }
      if gnome.integrations.notifications != .unavailable {
        LabeledContent(l10n.notifications) {
          switch gnome.integrations.notifications {
          case .granted:
            StatusText(l10n.granted, tone: .ok)
          case .prompt:
            HStack {
              StatusText(l10n.notGranted, tone: .warn)
              Button(l10n.allow) { gnome.integrations.requestNotificationPermission() }
            }
          case .denied:
            HStack {
              StatusText(l10n.denied, tone: .bad)
              Button(l10n.managePermissions) { openURL(gnome.integrations.notificationSettingsURL) }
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
    let l10n = gnome.l10n
    let facts = gnome.updateFacts
    Section(l10n.updates) {
      LabeledContent(l10n.currentVersion) {
        Text(verbatim: facts.currentVersion).textRole(.body).foregroundStyle(GnomeColor.muted.color)
      }
      HStack(spacing: 8) {
        if facts.isBusy { ProgressView().controlSize(.small) }
        StatusText(facts.status, tone: facts.tone.rowTone)
        Spacer(minLength: 0)
        CommandButton(gnome: gnome, command: .checkForUpdates, title: l10n.checkForUpdates).labelStyle(.titleOnly)
      }
      if let offer = facts.offer {
        VStack(alignment: .leading, spacing: 8) {
          Text(verbatim: l10n.updateReleaseNotes).textRole(.bodyMedium)
          ReleaseNotesBox(notes: offer.notes, l10n: l10n)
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
      Toggle(l10n.autoCheckForUpdates, isOn: $prefs.autoCheckForUpdates).toggleStyle(.switch)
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
  var l10n = L10n(.ja)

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
    case .dark: l10n.dark
    case .light: l10n.light
    }
  }
}

struct MCPPane: View {
  @Environment(Gnome.self) private var gnome

  var body: some View {
    let l10n = gnome.l10n
    Form {
      if let enabled = gnome.mcpEnabled {
        Toggle(l10n.mcp, isOn: Binding(get: { enabled }, set: { gnome.setMCPEnabled($0) })).toggleStyle(.switch)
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
            CopyBox(text: command.text, l10n: l10n)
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
  var l10n = L10n(.ja)
  /// A long text (a prompt) scrolls inside a box of this height instead of growing the form.
  var scrollHeight: CGFloat?
  @State private var feedback: CopyFeedback?

  /// How long the button label stays changed (reference: 1500 ms).
  static let feedbackDuration: TimeInterval = 1.5

  struct CopyFeedback: Equatable {
    let at: Date
    let succeeded: Bool
  }

  var body: some View {
    HStack(alignment: .top, spacing: 8) {
      textBox
      TimelineView(.explicit(schedule)) { context in
        Button {
          copy()
        } label: {
          Text(verbatim: label(at: context.date)).frame(minWidth: Metric.copyButtonLabelMinWidth)
        }
      }
    }
  }

  @ViewBuilder private var textBox: some View {
    let content = Text(verbatim: text).textRole(.mono).foregroundStyle(GnomeColor.muted.color)
      .textSelection(.enabled)
      .multilineTextAlignment(.leading)  // a LabeledContent trailing-aligns its content's wrapped lines
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 10).padding(.vertical, 6)
    if let scrollHeight {
      ScrollView { content }.frame(height: scrollHeight).contentBox(radius: Radius.control)
    } else {
      content.contentBox(radius: Radius.control)
    }
  }

  /// The two instants at which the label changes: the copy, and the copy plus the feedback duration.
  private var schedule: [Date] {
    guard let feedback else { return [] }
    return [feedback.at, feedback.at.addingTimeInterval(Self.feedbackDuration)]
  }

  /// The label at `date`: feedback while it is within the window, `コピー` / `Copy` otherwise.
  func label(at date: Date) -> String {
    guard let feedback, date >= feedback.at, date < feedback.at.addingTimeInterval(Self.feedbackDuration) else {
      return l10n.copy
    }
    return feedback.succeeded ? l10n.copied : l10n.copyFailed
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
