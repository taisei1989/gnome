// 定期実行 (Automations): the owner's schedulers (docs/AUTOMATIONS.md). `AutomationsSheetView` is the sheet's frame (title,
// close, toast); `AutomationsView` is the content, standalone so it can move into the detail pane later. The left column
// lists the schedulers; the right shows the selected one in three tabs (実行履歴, プロンプト, ログ). Views read ONE
// Equatable value (`gnome.automationsFacts`) and forward verbs to `gnome.automations` and `gnome.openFromAutomations`;
// they read no file (rules A1, A20) and create no task (A2). Prompt, log and summary text is the owner's own and is shown
// as `Text(verbatim:)`, never as Markdown.

import AppKit
import GnomeDesign
import GnomeModel
import SwiftUI

/// The sheet: a title and 閉じる above the content, the sheet's own toast below.
struct AutomationsSheetView: View {
  @Environment(Gnome.self) private var gnome

  var body: some View {
    let l10n = gnome.l10n
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Text(verbatim: l10n.automations).textRole(.sheetTitle)
        Spacer(minLength: 0)
        Button(l10n.close, role: .cancel) { gnome.dismissSheet() }.keyboardShortcut(.cancelAction)
      }
      .padding(Metric.sheetHeaderInsets)
      Divider()
      AutomationsView()
    }
    .frame(width: Metric.automationsSheet.width, height: Metric.automationsSheet.height)
    .presentationSizing(.fitted)
    .overlay(alignment: .bottom) { ToastHost() }
  }
}

struct AutomationsView: View {
  @Environment(Gnome.self) private var gnome

  var body: some View {
    let facts = gnome.automationsFacts
    Group {
      if facts.load == .loading {
        ProgressView { Text(verbatim: gnome.l10n.automationsLoading) }.frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if facts.schedulers.isEmpty {
        AutomationsEmpty(facts: facts)
      } else {
        HStack(spacing: 0) {
          SchedulerList(facts: facts).frame(width: Metric.automationsListWidth)
          Divider()
          if let detail = facts.detail {
            SchedulerDetail(detail: detail, tab: facts.tab).frame(maxWidth: .infinity, maxHeight: .infinity)
          }
        }
      }
    }
    .background(GnomeColor.bg.color)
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
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        Text(verbatim: l10n.automationsEmptyTitle).textRole(.bodySemibold)
        Text(verbatim: l10n.automationsEmptyBody).textRole(.body).foregroundStyle(GnomeColor.muted.color)
        CopyBox(text: facts.directory, l10n: l10n)
        Text(verbatim: l10n.automationsEmptyDocs).textRole(.meta).foregroundStyle(GnomeColor.secondary.color)
        BrokenList(facts: facts)
      }
      .padding(Metric.sheetHeaderInsets)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

/// Manifests that could not be used: path and reason, so a typo is found without opening a log.
private struct BrokenList: View {
  @Environment(Gnome.self) private var gnome
  let facts: AutomationsFacts

  var body: some View {
    if !facts.broken.isEmpty {
      VStack(alignment: .leading, spacing: 6) {
        Text(verbatim: gnome.l10n.automationsBrokenTitle).textRole(.bodyMedium).foregroundStyle(GnomeColor.warn.color)
        ForEach(facts.broken) { row in
          VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: row.path).textRole(.mono).foregroundStyle(GnomeColor.muted.color).textSelection(.enabled)
            Text(verbatim: row.reason).textRole(.meta).foregroundStyle(GnomeColor.secondary.color)
          }
          .accessibilityElement(children: .combine)
        }
      }
    }
  }
}

// MARK: - The list

private struct SchedulerList: View {
  @Environment(Gnome.self) private var gnome
  let facts: AutomationsFacts

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 2) {
        ForEach(facts.schedulers) { row in
          Button {
            gnome.automations.select(row.id)
          } label: {
            SchedulerRowView(row: row)
          }
          .buttonStyle(.row)
          .background(row.isSelected ? GnomeColor.cardHover.color : Color.clear, in: .rect(cornerRadius: Radius.row))
          .accessibilityAddTraits(row.isSelected ? .isSelected : [])
        }
        BrokenList(facts: facts).padding(8)
      }
      .padding(8)
    }
  }
}

private struct SchedulerRowView: View {
  let row: AutomationsFacts.SchedulerRow

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 8) {
        ToneDot(tone: row.tone)
        Text(verbatim: row.name).textRole(.bodyMedium).foregroundStyle(GnomeColor.text.color).lineLimit(1)
        Spacer(minLength: 0)
      }
      Text(verbatim: row.lastActivity).textRole(.meta).foregroundStyle(GnomeColor.secondary.color)
        .padding(.leading, Metric.statusDot + 8)
      if !row.schedule.isEmpty {
        Text(verbatim: row.schedule).textRole(.meta).foregroundStyle(GnomeColor.tertiary.color).lineLimit(2)
          .multilineTextAlignment(.leading).padding(.leading, Metric.statusDot + 8)
      }
    }
    .padding(.vertical, 4)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: "\(row.name), \(row.statusLabel), \(row.lastActivity)"))
  }
}

// MARK: - The selected scheduler

private struct SchedulerDetail: View {
  @Environment(Gnome.self) private var gnome
  let detail: AutomationsFacts.Detail
  let tab: AutomationsTab

  var body: some View {
    let l10n = gnome.l10n
    VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: 6) {
        Text(verbatim: detail.name).textRole(.panelTitle)
        if !detail.description.isEmpty {
          Text(verbatim: detail.description).textRole(.body).foregroundStyle(GnomeColor.muted.color)
            .fixedSize(horizontal: false, vertical: true)
        }
        HStack(spacing: 8) {
          ToneDot(tone: detail.launchdTone)
          Text(verbatim: detail.launchdLine).textRole(.meta).foregroundStyle(GnomeColor.muted.color)
          if let heartbeat = detail.heartbeatLine {
            Text(verbatim: "·").textRole(.meta).foregroundStyle(GnomeColor.tertiary.color).accessibilityHidden(true)
            Text(verbatim: heartbeat).textRole(.meta).foregroundStyle(GnomeColor.muted.color)
          }
        }
        .accessibilityElement(children: .combine)
        Picker(selection: tabBinding) {
          Text(verbatim: l10n.automationsTabRuns).tag(AutomationsTab.runs)
          Text(verbatim: l10n.automationsTabPrompts).tag(AutomationsTab.prompts)
          Text(verbatim: l10n.automationsTabLog).tag(AutomationsTab.log)
        } label: {
          Text(verbatim: l10n.automationsTabs)
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize().padding(.top, 6)
      }
      .padding(Metric.sheetHeaderInsets)
      Divider()
      switch tab {
      case .runs: RunsTab(detail: detail)
      case .prompts: PromptsTab(detail: detail)
      case .log: TextPaneView(pane: detail.log, emptyHint: nil)
      }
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
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          if let note = detail.unreadableNote {
            Text(verbatim: note).textRole(.meta).foregroundStyle(GnomeColor.warn.color).padding(.bottom, 8)
          }
          if detail.days.isEmpty {
            Text(verbatim: l10n.automationsNoRuns).textRole(.body).foregroundStyle(GnomeColor.secondary.color)
          }
          ForEach(detail.days) { day in
            Text(verbatim: day.title).textRole(.bodySemibold).foregroundStyle(GnomeColor.text.color)
              .padding(.top, 12).padding(.bottom, 4)
              .accessibilityAddTraits(.isHeader)
            ForEach(day.runs) { run in
              RunRowView(run: run).id(run.id)
            }
          }
        }
        .padding(Metric.sheetHeaderInsets)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .onAppear { reveal(proxy) }
      .onChange(of: highlightedID) { reveal(proxy) }
    }
  }

  private var highlightedID: String? { detail.days.flatMap(\.runs).first { $0.isHighlighted }?.id }

  private func reveal(_ proxy: ScrollViewProxy) {
    if let id = highlightedID { proxy.scrollTo(id, anchor: .center) }
  }
}

private struct RunRowView: View {
  @Environment(Gnome.self) private var gnome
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
                if let issue = chip.issue { gnome.openFromAutomations(issue) }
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
      Text(verbatim: l10n.automationsNoPrompts).textRole(.body).foregroundStyle(GnomeColor.secondary.color)
        .padding(Metric.sheetHeaderInsets).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    } else {
      HStack(spacing: 0) {
        ScrollView {
          VStack(alignment: .leading, spacing: 12) {
            ForEach(detail.promptGroups) { group in
              VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: group.title).textRole(.bodySemibold).foregroundStyle(GnomeColor.text.color)
                  .accessibilityAddTraits(.isHeader)
                ForEach(group.entries) { entry in PromptEntryView(entry: entry) }
              }
            }
          }
          .padding(8)
        }
        .frame(width: Metric.automationsPromptListWidth)
        Divider()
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
    VStack(alignment: .leading, spacing: 4) {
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
      }
      .buttonStyle(.row)
      .background(entry.isSelected ? GnomeColor.cardHover.color : Color.clear, in: .rect(cornerRadius: Radius.row))
      .accessibilityAddTraits(entry.isSelected ? .isSelected : [])
      HStack(spacing: 4) {
        Button(l10n.automationsCopyPath, systemImage: "doc.on.doc") { copy(entry.path) }
          .labelStyle(.iconOnly).buttonStyle(.icon).help(l10n.automationsCopyPath)
        Button(l10n.automationsReveal, systemImage: "folder") { gnome.automations.reveal(path: entry.path) }
          .labelStyle(.iconOnly).buttonStyle(.icon).help(l10n.automationsReveal).disabled(entry.isMissing)
      }
      .padding(.leading, 8)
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
            .padding(Metric.timelineCardPadding)
        }
        .contentBox(radius: Radius.control)
      } else {
        Spacer(minLength: 0)
      }
    }
    .padding(Metric.sheetHeaderInsets)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }
}
