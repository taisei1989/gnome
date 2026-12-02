// Sheets (New issue, Run with agent). CHANGE from in-window scrim modals to attached `.sheet`s with system glass and
// dimming (no `presentationBackground`, rule A4). Esc = the `.cancelAction` button; Cmd Return = the default button,
// disabled while any field is composing (the editors report it). Errors raised inside a sheet show in the sheet's own
// ToastHost (the window's is dimmed behind it).

import GnomeDesign
import GnomeModel
import SwiftUI

struct SheetHost: View {
  let sheet: Sheet

  var body: some View {
    switch sheet {
    case .newIssue(let state): NewIssueSheetView(state: state)
    case .run(let session): RunSheetView(session: session)
    case .update: UpdatePromptView()
    }
  }
}

/// The release notes of the offered update and 「アップデートして再起動」 (ADR 0003). The sidebar row opens it; the content is
/// derived from `gnome.update`, so it empties (and the model closes it) when the offer goes away.
struct UpdatePromptView: View {
  @Environment(Gnome.self) private var gnome

  var body: some View {
    let l10n = gnome.l10n
    let facts = gnome.updateFacts
    VStack(alignment: .leading, spacing: 0) {
      if let offer = facts.offer {
        VStack(alignment: .leading, spacing: 8) {
          Text(verbatim: l10n.updatePromptTitle(offer.version)).textRole(.sheetTitle)
          if let published = offer.published {
            Text(verbatim: l10n.updatePublished(published)).textRole(.meta).foregroundStyle(GnomeColor.secondary.color)
          }
          Text(verbatim: l10n.updateReleaseNotes).textRole(.bodyMedium).padding(.top, 4)
          ReleaseNotesBox(notes: offer.notes, l10n: l10n)
          Text(verbatim: facts.installBlockedReason ?? l10n.updatePromptMessage).textRole(.meta)
            .foregroundStyle((facts.installBlockedReason == nil ? GnomeColor.secondary : GnomeColor.warn).color)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Metric.sheetHeaderInsets)
        HStack(spacing: 8) {
          Spacer(minLength: 0)
          Button(l10n.cancel, role: .cancel) { gnome.dismissSheet() }.keyboardShortcut(.cancelAction)
          CommandButton(gnome: gnome, command: .installUpdate, isDefaultAction: true)
            .labelStyle(.titleOnly).buttonStyle(.glassProminent)
        }
        .padding(Metric.sheetFooterInsets)
      }
    }
    .frame(width: Metric.updateSheetWidth)
    .presentationSizing(.fitted)
    .overlay(alignment: .bottom) { ToastHost() }
  }
}

/// The release body as plain text (Markdown source, selectable) in a scrolling content box.
struct ReleaseNotesBox: View {
  let notes: String
  var l10n = L10n(.ja)

  var body: some View {
    ScrollView {
      Text(verbatim: notes.isEmpty ? l10n.updateNoNotes : notes).textRole(.body)
        .foregroundStyle((notes.isEmpty ? GnomeColor.secondary : GnomeColor.muted).color)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Metric.timelineCardPadding)
    }
    .frame(height: Metric.updateNotesHeight)
    .contentBox(radius: Radius.control)
  }
}

struct NewIssueSheetView: View {
  @Environment(Gnome.self) private var gnome
  @Bindable var state: NewIssueSheet
  @State private var title = ""
  @State private var description = ""
  @State private var titleActivity = GrowingTextView.Activity()
  @State private var descriptionActivity = GrowingTextView.Activity()
  @State private var descriptionFocus: GrowingTextView.FocusRequest?

  var body: some View {
    let l10n = gnome.l10n
    let composing = titleActivity.isComposing || descriptionActivity.isComposing
    VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: 8) {
        GrowingTextView(
          .draft($title), placeholder: l10n.issueTitle, returnKey: .focusNext, maxHeight: Metric.newIssueTitleMaxHeight
        )
        .focus(.init(token: 1))  // the title is focused on open (reference: blur everything, then focus `#n-title`)
        .onFocusNext { descriptionFocus = .init(token: (descriptionFocus?.token ?? 0) + 1) }
        .activity($titleActivity)
        .textRole(.newIssueTitle)
        GrowingTextView(
          .draft($description), placeholder: l10n.addDescription, returnKey: .newline,
          minHeight: Metric.newIssueDescriptionMinHeight, maxHeight: Metric.newIssueDescriptionMaxHeight,
          textColor: .muted
        )
        .focus(descriptionFocus)
        .activity($descriptionActivity)
        .textRole(.prose)
      }
      .padding(Metric.sheetFieldInsets)
      Spacer(minLength: 0)
      HStack(spacing: 8) {
        StatusPicker(selection: $state.status, l10n: l10n)
        PriorityPicker(selection: $state.priority, l10n: l10n)
        Spacer(minLength: 0)
        Button(l10n.cancel, role: .cancel) { gnome.dismissSheet() }.keyboardShortcut(.cancelAction)
        Button(l10n.createIssue) {
          gnome.createIssue(title: title, description: description, status: state.status, priority: state.priority)
        }
        .buttonStyle(.glassProminent)
        .keyboardShortcut(composing ? nil : KeyboardShortcut(.return, modifiers: .command))
      }
      .padding(Metric.sheetFooterInsets)
    }
    .frame(width: Metric.sheetWidth.newIssue)
    .frame(idealHeight: Metric.newIssueSheetIdealHeight)
    .presentationSizing(.fitted)
    .overlay(alignment: .bottom) { ToastHost() }
  }
}

struct StatusPicker: View {
  @Binding var selection: StatusID
  var l10n = L10n(.ja)

  var body: some View {
    Picker(selection: $selection) {
      ForEach(StatusID.allCases) { status in
        Label {
          Text(verbatim: l10n.status(status))
        } icon: {
          status.glyph.menuImage
        }
        .tag(status)
      }
    } label: {
      Text(verbatim: l10n.statusLabel)
    }
    .pickerStyle(.menu).labelsHidden().fixedSize()
  }
}

/// A priority menu with glyphs and a checkmark, next to the status one: No priority and the four priorities, the same rows as
/// the palette and the Issue menu (`nil` is "No priority").
struct PriorityPicker: View {
  @Binding var selection: PriorityID?
  var l10n = L10n(.ja)

  var body: some View {
    Picker(selection: $selection) {
      ForEach(PriorityID.menuChoices, id: \.self) { priority in
        Label {
          Text(verbatim: l10n.priority(priority))
        } icon: {
          PriorityID.glyph(of: priority).menuImage
        }
        .tag(priority)
      }
    } label: {
      Text(verbatim: l10n.priorityLabel)
    }
    .pickerStyle(.menu).labelsHidden().fixedSize()
  }
}

/// Phases are the session's type (loading / ready / starting / failed). The provider picker is a native menu with logos
/// (CHANGE: the custom listbox existed only because an HTML <select> has no icons).
struct RunSheetView: View {
  @Environment(Gnome.self) private var gnome
  @Bindable var session: RunSession
  @State private var messageActivity = GrowingTextView.Activity()

  var body: some View {
    let l10n = gnome.l10n
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        Text(verbatim: l10n.runWithAgent).textRole(.sheetTitle)
        Text(verbatim: session.taskIDText).textRole(.metaMedium).foregroundStyle(GnomeColor.secondary.color)
      }
      .padding(Metric.sheetHeaderInsets)
      content
      footer
    }
    .frame(width: Metric.sheetWidth.run)
    .frame(idealHeight: Metric.runSheetIdealHeight)
    .presentationSizing(.fitted)
    .overlay(alignment: .bottom) { ToastHost() }
  }

  @ViewBuilder private var content: some View {
    let l10n = gnome.l10n
    switch session.phase {
    case .loading:
      VStack {
        Spacer(minLength: 0)
        ProgressView { Text(verbatim: l10n.connectingT3) }.frame(maxWidth: .infinity).padding(32)
        Spacer(minLength: 0)
      }
    case .ready(let form), .starting(let form):
      ScrollView {
        RunFormView(session: session, form: form, activity: $messageActivity, l10n: l10n)
          .disabled(session.phase == .starting(form))
      }
    case .failed(let message, let form):
      if let form {
        ScrollView {
          VStack(alignment: .leading, spacing: 0) {
            RunFormView(session: session, form: form, activity: $messageActivity, l10n: l10n)
            RunErrorBox(message: message)
          }
        }
      } else {
        VStack {
          Spacer(minLength: 0)
          RunErrorBox(message: message)
          Spacer(minLength: 0)
        }
      }
    }
  }

  @ViewBuilder private var footer: some View {
    let l10n = gnome.l10n
    HStack(spacing: 8) {
      Spacer(minLength: 0)
      Button(l10n.cancel, role: .cancel) { gnome.dismissSheet() }.keyboardShortcut(.cancelAction)
      switch session.phase {
      case .failed(_, nil):
        Button(l10n.reload) { session.reload() }.buttonStyle(.glassProminent)
      case .loading:
        EmptyView()
      case .ready, .starting, .failed:
        let starting = if case .starting = session.phase { true } else { false }
        Button(starting ? l10n.starting : l10n.run) { session.start() }
          .buttonStyle(.glassProminent)
          .disabled(starting)
          .keyboardShortcut(messageActivity.isComposing ? nil : KeyboardShortcut(.return, modifiers: .command))
      }
    }
    .padding(Metric.sheetFooterInsets)
  }
}

struct RunFormView: View {
  @Bindable var session: RunSession
  let form: RunForm
  @Binding var activity: GrowingTextView.Activity
  var l10n = L10n(.ja)

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      VStack(alignment: .leading, spacing: 8) {
        // Spellcheck is off (reference).
        GrowingTextView(
          .draft($session.message), placeholder: "", returnKey: .newline,
          minHeight: Metric.runMessageHeight.min, maxHeight: Metric.runMessageHeight.max, spellcheck: false
        )
        .activity($activity)
        .textRole(.prose)
        .padding(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
        .contentBox(radius: Radius.control, focused: activity.isFocused)
        .accessibilityLabel(Text(verbatim: l10n.agentInstruction))
        // Directly under the message: the skills the selected project requires. They are appended to the message as a
        // directive when the run starts; the editor above never holds them.
        RunSkillsRow(skills: form.skills, l10n: l10n)
      }
      Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 12) {
        GridRow {
          field(l10n.project) {
            Picker(l10n.project, selection: Binding(get: { form.projectID }, set: { session.chooseProject($0) })) {
              ForEach(form.projects) { Text(verbatim: $0.label).tag($0.id) }
            }
            Text(verbatim: form.projectRoot).textRole(.monoHint).foregroundStyle(GnomeColor.tertiary.color)
              .textSelection(.enabled)
          }
          .gridCellColumns(2)
        }
        GridRow {
          field(l10n.provider) {
            Picker(l10n.provider, selection: Binding(get: { form.providerID }, set: { session.chooseProvider($0) })) {
              ForEach(form.providers) { provider in
                Label {
                  Text(verbatim: provider.name)
                } icon: {
                  ProviderLogo.menuImage(key: provider.logoKey, name: provider.name)
                }
                .tag(provider.id)
              }
            }
          }
          field(l10n.model) {
            Picker(l10n.model, selection: Binding(get: { form.modelID }, set: { session.chooseModel($0) })) {
              ForEach(form.models) { Text(verbatim: $0.label).tag($0.id) }
            }
          }
        }
        // The per-model options, two to a row.
        ForEach(Array(stride(from: 0, to: form.options.count, by: 2)), id: \.self) { start in
          GridRow {
            optionField(form.options[start])
            if start + 1 < form.options.count { optionField(form.options[start + 1]) }
          }
        }
      }
    }
    .padding(Metric.sheetBodyInsets)
  }

  /// A labelled cell: the label above the control (the reference's `.field` label), full width.
  private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(verbatim: label).textRole(.meta).foregroundStyle(GnomeColor.secondary.color)
      content().labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  @ViewBuilder private func optionField(_ option: RunForm.OptionControl) -> some View {
    switch option {
    case .toggle(let id, let label, let isOn):  // CHANGE: boolean options are a Toggle, not an オン/オフ select
      Toggle(label, isOn: Binding(get: { isOn }, set: { session.setOption(id, to: .bool($0)) }))
    case .menu(let id, let label, let values, let selected):
      field(label) {
        Picker(label, selection: Binding(get: { selected }, set: { session.setOption(id, to: .string($0)) })) {
          ForEach(values) { Text(verbatim: $0.label).tag($0.id) }
        }
      }
    }
  }
}

/// 「適用されるスキル」: the skills the selected project requires, as chips, or 「なし」. Read-only here: Settings > エージェント
/// chooses them.
struct RunSkillsRow: View {
  let skills: [String]
  var l10n = L10n(.ja)

  var body: some View {
    HStack(alignment: .top, spacing: 8) {
      Text(verbatim: l10n.skillsApplied).textRole(.meta).foregroundStyle(GnomeColor.secondary.color)
        .frame(height: Metric.chipHeight)
      if skills.isEmpty {
        Text(verbatim: l10n.skillsNone).textRole(.meta).foregroundStyle(GnomeColor.tertiary.color)
          .frame(height: Metric.chipHeight)
      } else {
        FlowLayout {
          ForEach(skills, id: \.self) { name in Chip { Text(verbatim: name) } }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .combine)
  }
}

struct RunErrorBox: View {
  let message: String

  var body: some View {
    Text(verbatim: message).textRole(.runError).foregroundStyle(GnomeColor.danger.color)
      .textSelection(.enabled)
      .padding(10).frame(maxWidth: .infinity, alignment: .leading)
      .overlay { RoundedRectangle(cornerRadius: Radius.control).strokeBorder(GnomeColor.danger.color) }
      .padding(.horizontal, 20)
      .accessibilityAddTraits(.isStaticText)
  }
}
