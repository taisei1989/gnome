// 定期実行 (Automations): the owner's schedulers (docs/AUTOMATIONS.md), the fifth tab of the Settings window. The tab keeps
// the Settings width, so it is ONE column: a scheduler selector (a menu `Picker`), the selected scheduler's header, the
// segmented 実行履歴 / プロンプト / ログ, then the tab's content. Views read ONE Equatable value (`gnome.automationsFacts`) and
// forward verbs to `gnome.automations` and `gnome.openFromAutomations`; they read no file (rules A1, A20) and create no task
// (A2). Prompt, log and summary text is the owner's own and is shown as `Text(verbatim:)`, never as Markdown.

import AppKit
import GnomeDesign
import GnomeModel
import SwiftUI

/// Settings > 定期実行.
struct AutomationsPane: View {
  @Environment(Gnome.self) private var gnome

  var body: some View {
    let facts = gnome.automationsFacts
    if facts.load == .loading {
      ProgressView { Text(verbatim: gnome.l10n.automationsLoading) }.frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if facts.schedulers.isEmpty {
      Form { AutomationsEmpty(facts: facts) }.formStyle(.grouped)
    } else if let detail = facts.detail {
      ScrollViewReader { proxy in
        Form {
          SchedulerSelector(facts: facts, detail: detail)
          SchedulerTabs(tab: facts.tab)
          switch facts.tab {
          case .runs: RunsTab(detail: detail)
          case .prompts: PromptsTab(detail: detail)
          case .log: Section { TextPaneView(pane: detail.log, emptyHint: nil) }
          }
          BrokenList(facts: facts)
        }
        .formStyle(.grouped)
        .onAppear { reveal(proxy, detail) }
        .onChange(of: highlightedID(detail)) { reveal(proxy, detail) }
      }
    }
  }

  private func highlightedID(_ detail: AutomationsFacts.Detail) -> String? {
    detail.days.flatMap(\.runs).first { $0.isHighlighted }?.id
  }

  private func reveal(_ proxy: ScrollViewProxy, _ detail: AutomationsFacts.Detail) {
    if let id = highlightedID(detail) { proxy.scrollTo(id, anchor: .center) }
  }
}

extension AutomationsFacts.Tone {
  fileprivate var color: GnomeColor {
    switch self {
    case .ok: .ok
    case .warn: .warn
    case .bad: .danger
    case .neutral: .tertiary
    }
  }
}

private struct ToneDot: View {
  let tone: AutomationsFacts.Tone
  var body: some View {
    Circle().fill(tone.color.color).frame(width: Metric.statusDot, height: Metric.statusDot).accessibilityHidden(true)
  }
}

// MARK: - Empty

private struct AutomationsEmpty: View {
  @Environment(Gnome.self) private var gnome
  let facts: AutomationsFacts

  var body: some View {
    let l10n = gnome.l10n
    Section {
      Text(verbatim: l10n.automationsEmptyTitle).textRole(.bodySemibold)
      Text(verbatim: l10n.automationsEmptyBody).textRole(.body).foregroundStyle(GnomeColor.muted.color)
      CopyBox(text: facts.directory, l10n: l10n)
      Text(verbatim: l10n.automationsEmptyDocs).textRole(.meta).foregroundStyle(GnomeColor.secondary.color)
    }
    BrokenList(facts: facts)
  }
}

/// Manifests that could not be used: path and reason, so a typo is found without opening a log.
private struct BrokenList: View {
  @Environment(Gnome.self) private var gnome
  let facts: AutomationsFacts

  var body: some View {
    if !facts.broken.isEmpty {
      Section {
        ForEach(facts.broken) { row in
          VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: row.path).textRole(.mono).foregroundStyle(GnomeColor.muted.color).textSelection(.enabled)
            Text(verbatim: row.reason).textRole(.meta).foregroundStyle(GnomeColor.secondary.color)
          }
          .accessibilityElement(children: .combine)
        }
      } header: {
        Text(verbatim: gnome.l10n.automationsBrokenTitle).foregroundStyle(GnomeColor.warn.color)
      }
    }
  }
}

// MARK: - The selector

/// The scheduler picker, then the selected scheduler's header: each option names the scheduler with its status and
/// its last activity.
private struct SchedulerSelector: View {
  @Environment(Gnome.self) private var gnome
  let facts: AutomationsFacts
  let detail: AutomationsFacts.Detail

  var body: some View {
    let l10n = gnome.l10n
    Section {
      HStack(spacing: 8) {
        if let row = facts.schedulers.first(where: \.isSelected) { ToneDot(tone: row.tone) }
        Picker(selection: selection) {
          ForEach(facts.schedulers) { row in
            Text(verbatim: "\(row.name)  ·  \(row.statusLabel)  ·  \(row.lastActivity)").tag(row.id)
          }
        } label: {
          Text(verbatim: l10n.automationsSchedulers)
        }
        .pickerStyle(.menu)
      }
      if !detail.description.isEmpty {
        Text(verbatim: detail.description).textRole(.body).foregroundStyle(GnomeColor.muted.color)
          .fixedSize(horizontal: false, vertical: true)
      }
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 8) {
          ToneDot(tone: detail.launchdTone)
          Text(verbatim: detail.launchdLine).textRole(.meta).foregroundStyle(GnomeColor.muted.color)
        }
        if let heartbeat = detail.heartbeatLine {
          Text(verbatim: heartbeat).textRole(.meta).foregroundStyle(GnomeColor.muted.color)
            .padding(.leading, Metric.statusDot + 8)
        }
        if !detail.schedule.isEmpty {
          Text(verbatim: detail.schedule).textRole(.meta).foregroundStyle(GnomeColor.tertiary.color)
            .fixedSize(horizontal: false, vertical: true).padding(.leading, Metric.statusDot + 8)
        }
      }
      .accessibilityElement(children: .combine)
    }
  }

  private var selection: Binding<String> {
    Binding(
      get: { facts.schedulers.first(where: \.isSelected)?.id ?? "" },
      set: { gnome.automations.select($0) })
  }
}

/// The segmented 実行履歴 / プロンプト / ログ, in a section of its own.
private struct SchedulerTabs: View {
  @Environment(Gnome.self) private var gnome
  let tab: AutomationsTab

  var body: some View {
    Section {
      Picker(selection: tabBinding) {
        Text(verbatim: gnome.l10n.automationsTabRuns).tag(AutomationsTab.runs)
        Text(verbatim: gnome.l10n.automationsTabPrompts).tag(AutomationsTab.prompts)
        Text(verbatim: gnome.l10n.automationsTabLog).tag(AutomationsTab.log)
      } label: {
        Text(verbatim: gnome.l10n.automationsTabs)
      }
      .pickerStyle(.segmented).labelsHidden()
    }
  }

  private var tabBinding: Binding<AutomationsTab> {
    Binding(get: { tab }, set: { gnome.automations.selectTab($0) })
  }
}

// MARK: Runs

private struct RunsTab: View {
  @Environment(Gnome.self) private var gnome
  let detail: AutomationsFacts.Detail

  var body: some View {
    let l10n = gnome.l10n
    if detail.unreadableNote != nil || detail.days.isEmpty {
      Section {
        if let note = detail.unreadableNote {
          Text(verbatim: note).textRole(.meta).foregroundStyle(GnomeColor.warn.color)
        }
        if detail.days.isEmpty {
          Text(verbatim: l10n.automationsNoRuns).textRole(.body).foregroundStyle(GnomeColor.secondary.color)
        }
      }
    }
    ForEach(detail.days) { day in
      Section {
        ForEach(day.runs) { run in
          RunRowView(run: run).id(run.id)
        }
      } header: {
        Text(verbatim: day.title).accessibilityAddTraits(.isHeader)
      }
    }
  }
}

private struct RunRowView: View {
  @Environment(Gnome.self) private var gnome
  @Environment(\.openWindow) private var openWindow
  let run: AutomationsFacts.RunRow
  @State private var showsSkipped = false

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 12) {
      Text(verbatim: run.time).textRole(.meta).foregroundStyle(GnomeColor.secondary.color)
        .frame(width: Metric.automationsTimeColumn, alignment: .leading)
      VStack(alignment: .leading, spacing: 6) {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Chip {
            Text(verbatim: run.badge).foregroundStyle((run.isFailure ? GnomeColor.danger : GnomeColor.muted).color)
          }
          Text(verbatim: run.summary).textRole(.body).foregroundStyle(GnomeColor.text.color)
            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        if !run.tasks.isEmpty {
          FlowLayout {
            ForEach(run.tasks) { chip in
              Button {
                if let issue = chip.issue {
                  gnome.openFromAutomations(issue)
                  openWindow(id: WindowID.main)  // the Settings window stays open; the board comes forward
                }
              } label: {
                Chip { Text(verbatim: chip.label) }
              }
              .buttonStyle(.plain).disabled(chip.issue == nil).opacity(chip.issue == nil ? 0.5 : 1)
              .help(chip.help)
              .accessibilityLabel(Text(verbatim: chip.label))
            }
          }
        }
        if let error = run.error {
          Text(verbatim: error).textRole(.runError).foregroundStyle(GnomeColor.danger.color).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        }
        if let label = run.skippedLabel {
          DisclosureGroup(isExpanded: $showsSkipped) {
            VStack(alignment: .leading, spacing: 2) {
              ForEach(Array(run.skipped.enumerated()), id: \.offset) { _, line in
                Text(verbatim: line).textRole(.meta).foregroundStyle(GnomeColor.secondary.color)
                  .textSelection(.enabled)
              }
            }
          } label: {
            Text(verbatim: label).textRole(.meta).foregroundStyle(GnomeColor.secondary.color)
          }
        }
        let extra = [run.trigger, run.cost ?? ""].filter { !$0.isEmpty }
        if !extra.isEmpty {
          Text(verbatim: extra.joined(separator: " · ")).textRole(.meta).foregroundStyle(GnomeColor.tertiary.color)
        }
      }
      Spacer(minLength: 0)
    }
    .padding(.vertical, 8).padding(.horizontal, 8)
    .background(run.isHighlighted ? GnomeColor.cardHover.color : Color.clear, in: .rect(cornerRadius: Radius.row))
    .overlay {
      if run.isHighlighted {
        RoundedRectangle(cornerRadius: Radius.row)
          .strokeBorder(GnomeColor.accent.color, lineWidth: Metric.automationsHighlightRing)
      }
    }
    .accessibilityElement(children: .contain)
  }
}

// MARK: Prompts

private struct PromptsTab: View {
  @Environment(Gnome.self) private var gnome
  let detail: AutomationsFacts.Detail

  var body: some View {
    let l10n = gnome.l10n
    if detail.promptGroups.isEmpty {
      Section {
        Text(verbatim: l10n.automationsNoPrompts).textRole(.body).foregroundStyle(GnomeColor.secondary.color)
      }
    } else {
      ForEach(detail.promptGroups) { group in
        Section {
          ForEach(group.entries) { entry in PromptEntryView(entry: entry) }
        } header: {
          Text(verbatim: group.title).accessibilityAddTraits(.isHeader)
        }
      }
      Section {
        TextPaneView(
          pane: detail.promptText, emptyHint: detail.selectedPrompt == nil ? l10n.automationsPickPrompt : nil)
      }
    }
  }
}

private struct PromptEntryView: View {
  @Environment(Gnome.self) private var gnome
  let entry: AutomationsFacts.PromptEntry

  var body: some View {
    let l10n = gnome.l10n
    HStack(alignment: .top, spacing: 4) {
      Button {
        gnome.automations.selectPrompt(path: entry.path)
      } label: {
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: entry.label).textRole(.bodyMedium).foregroundStyle(GnomeColor.text.color).lineLimit(1)
          Text(verbatim: entry.path).textRole(.mono).foregroundStyle(GnomeColor.secondary.color)
            .lineLimit(2).truncationMode(.middle).multilineTextAlignment(.leading)
          Text(verbatim: entry.isMissing ? l10n.automationsFileMissing : entry.sizeLabel + " · " + entry.modifiedLabel)
            .textRole(.meta).foregroundStyle((entry.isMissing ? GnomeColor.warn : GnomeColor.tertiary).color)
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .buttonStyle(.row)
      .background(entry.isSelected ? GnomeColor.cardHover.color : Color.clear, in: .rect(cornerRadius: Radius.row))
      .accessibilityAddTraits(entry.isSelected ? .isSelected : [])
      Button(l10n.automationsCopyPath, systemImage: "doc.on.doc") { copy(entry.path) }
        .labelStyle(.iconOnly).buttonStyle(.icon).help(l10n.automationsCopyPath)
      Button(l10n.automationsReveal, systemImage: "folder") { gnome.automations.reveal(path: entry.path) }
        .labelStyle(.iconOnly).buttonStyle(.icon).help(l10n.automationsReveal).disabled(entry.isMissing)
    }
  }

  private func copy(_ text: String) {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
  }
}

// MARK: Text

/// A file's text, read-only, monospaced and selectable. `Text(verbatim:)`: a prompt is Markdown SOURCE and shows as such.
private struct TextPaneView: View {
  let pane: AutomationsFacts.TextPane
  let emptyHint: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let message = pane.message ?? emptyHint {
        Text(verbatim: message).textRole(.meta).foregroundStyle(GnomeColor.secondary.color)
      }
      if pane.isLoading {
        ProgressView().controlSize(.small)
      }
      if !pane.text.isEmpty {
        ScrollView {
          Text(verbatim: pane.text).textRole(.mono).foregroundStyle(GnomeColor.muted.color)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.vertical, 6)
        }
        .frame(height: Metric.automationsTextHeight)
        .contentBox(radius: Radius.control)
      }
    }
    .frame(maxWidth: .infinity, alignment: .topLeading)
  }
}
