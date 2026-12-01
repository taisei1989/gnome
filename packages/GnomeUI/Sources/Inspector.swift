// Issue inspector: Linear's issue-view order (header with parent crumb and id, title, description, properties
// [status, due, tags, links], sub-issues, activity + composer, footer [run / Delete]). It renders ONE `InspectorFacts`
// presentation value (GnomeModel), never a domain task.
//
// Draft lifetime = the reference's semantics for free: `.id(issue.id)` on the scroll content gives everything that can
// hold a draft a fresh identity per issue, so view @State (description edit mode, sub-issue add row, comment draft,
// tag/link drafts) survives board polls of the SAME issue and is discarded when switching or closing: exactly the
// reference's "panel DOM built once per task id". The scroll view, the header and the footer hold no draft and are not
// keyed: a switch updates them in place instead of rebuilding them and the safe-area machinery around them (about a
// fifth of the cost of a switch), and the scroll position is reset to the top explicitly, as a fresh scroll view did.
// No draft lives in the model (rule U1). `.onKeyPress` is allowed in this file only, for the description read view.

import GnomeDesign
import GnomeModel
import SwiftUI

struct InspectorHost: View {
  @Environment(Gnome.self) private var gnome

  var body: some View {
    if let issue = gnome.inspector {
      IssueInspector(issue: issue)
    }
  }
}

struct IssueInspector: View {
  @Environment(Gnome.self) private var gnome
  let issue: InspectorFacts  // a fresh value from the model on every snapshot

  @State private var scroll = ScrollPosition(edge: .top)

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        TitleField(issue: issue)
        DescriptionSection(issue: issue).padding(.top, Metric.descriptionTopSpacing)
        PropertiesSection(issue: issue).padding(.top, Metric.sectionSpacing)
        SubIssuesSection(issue: issue).padding(.top, Metric.sectionSpacing)
        ActivitySection(issue: issue).padding(.top, Metric.sectionSpacing)
      }
      // Rule U1: everything that can hold a draft is keyed by the issue; the scroll view and the bars hold none.
      .id(issue.id)
      .padding(Metric.inspectorPadding)
    }
    .scrollPosition($scroll)
    // The scroll view itself persists across issues, so the new one is scrolled to the top by hand.
    .onChange(of: issue.id) { scroll.scrollTo(edge: .top) }
    // Head and foot are bars, so they get the system scroll-edge treatment instead of hairlines.
    .safeAreaBar(edge: .top) { InspectorHeader(issue: issue) }
    .safeAreaBar(edge: .bottom) { InspectorFooter(issue: issue) }
    .background(GnomeColor.bg.color)
    // Panel layer of the Esc chain when focus is INSIDE the inspector: text layers (description edit, non-blank
    // composer, the sub-issue add row's own onExitCommand) consume Esc first; anything they pass through arrives here
    // as `cancelOperation:` up the responder chain. Closing tears the title editor down, which resigns first responder
    // and commits (reference: blur before close). With focus OUTSIDE a text view (after clicking a card) the
    // KeyboardRouter routes the same command.
    .onExitCommand { gnome.perform(.closeInspector) }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text(verbatim: issue.idText))
  }
}

struct InspectorHeader: View {
  @Environment(Gnome.self) private var gnome
  let issue: InspectorFacts

  var body: some View {
    let l10n = gnome.l10n
    HStack(spacing: 6) {
      if let parent = issue.parent {
        Button {
          gnome.open(parent.id)
        } label: {
          Text(verbatim: parent.idText + " " + parent.title).lineLimit(1)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(GnomeColor.secondary.color)  // 12 pt secondary, text on hover is the system's
        .accessibilityLabel(Text(verbatim: l10n.parentCrumb(parent.idText, parent.title)))
        Text(verbatim: L10n.parentSeparator).foregroundStyle(GnomeColor.tertiary.color)
      }
      Text(verbatim: issue.idText).fixedSize()
      Spacer(minLength: 0)
      CommandButton(gnome: gnome, command: .closeInspector).labelStyle(.iconOnly).buttonStyle(.icon)
        .help(AppCommand.closeInspector.spec(in: gnome.language).title)
    }
    .textRole(.meta).foregroundStyle(GnomeColor.secondary.color)
    .padding(Metric.inspectorHeaderInsets)
  }
}

struct TitleField: View {
  @Environment(Gnome.self) private var gnome
  let issue: InspectorFacts

  var body: some View {
    let l10n = gnome.l10n
    GrowingTextView(
      .committed(value: issue.title) { gnome.rename(issue.id, to: $0) }, placeholder: l10n.issueTitle,
      returnKey: .commit
    )
    .textRole(.panelTitle)
    .accessibilityLabel(Text(verbatim: l10n.titleLabel))
  }
}

// MARK: - Description: read view with live checkboxes, or edit mode

struct DescriptionSection: View {
  @Environment(Gnome.self) private var gnome
  let issue: InspectorFacts
  /// non-nil = edit mode, with the caret request that opened it.
  @State private var editing: GrowingTextView.FocusRequest?
  /// Optimistic checkbox state until the snapshot with the toggled description arrives (no flicker during lock
  /// latency). Cleared when the description changes or the write fails.
  @State private var pending: [Int: Bool] = [:]

  /// `editing` is the initial edit-mode request (nil = the read view); the tests open the edit mode with it.
  init(issue: InspectorFacts, editing: GrowingTextView.FocusRequest? = nil) {
    self.issue = issue
    _editing = State(initialValue: editing)
  }

  var body: some View {
    if let request = editing {
      GrowingTextView(
        .committed(value: issue.description) { gnome.setDescription(issue.id, $0) },
        placeholder: gnome.l10n.addDescription, returnKey: .newline, escapeKey: .endEditing,
        minHeight: Metric.descriptionEditorMinHeight, textColor: .muted
      )
      .focus(request)
      .onEndEditing { editing = nil }
      .textRole(.description)
    } else {
      DescriptionReadView(issue: issue, pending: $pending) { caret in
        editing = .init(token: (editing?.token ?? 0) + 1, caret: caret)
      }
      .onChange(of: issue.description) { pending = [:] }
    }
  }
}

struct DescriptionReadView: View {
  @Environment(Gnome.self) private var gnome
  let issue: InspectorFacts
  @Binding var pending: [Int: Bool]
  let edit: (_ caret: Int?) -> Void

  var body: some View {
    let l10n = gnome.l10n
    VStack(alignment: .leading, spacing: TextRole.description.paragraphSpacing) {
      if issue.descriptionIsBlank {
        Text(verbatim: l10n.addDescription).foregroundStyle(GnomeColor.tertiary.color)
          .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
          .onTapGesture { edit(nil) }
      } else {
        ForEach(issue.descriptionRows) { row in
          switch row {
          case .text(_, let text, let caretOffset):
            Text(verbatim: text.isEmpty ? " " : text)
              .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
              .onTapGesture { edit(caretOffset) }
          case .checkbox(let line, let indent, let checked, let text):
            // CHANGE: the native checkbox (accent via .tint) replaces the 14 pt custom box.
            Toggle(isOn: checkbox(line: line, checked: checked, text: text)) {
              Text(verbatim: text)
                .foregroundStyle((pending[line] ?? checked ? GnomeColor.secondary : GnomeColor.muted).color)
            }
            .toggleStyle(.checkbox)
            .padding(.leading, Presentation.checklistIndent(indent))
            .accessibilityLabel(Text(verbatim: text.isEmpty ? l10n.checklistItemFallback : text))
          }
        }
      }
    }
    .textRole(.description).foregroundStyle(GnomeColor.muted.color)
    .focusable()
    .onKeyPress(.return) {  // reference: Enter on the focused view edits at the end
      edit(nil)
      return .handled
    }
    .accessibilityLabel(Text(verbatim: l10n.descriptionLabel))
  }

  private func checkbox(line: Int, checked: Bool, text: String) -> Binding<Bool> {
    Binding(
      get: { pending[line] ?? checked },
      set: { value in
        pending[line] = value
        gnome.toggleChecklistItem(issue.id, line: line, text: text) { ok in if !ok { pending[line] = nil } }
      })
  }
}

// MARK: - Properties

struct PropertiesSection: View {
  @Environment(Gnome.self) private var gnome
  let issue: InspectorFacts

  var body: some View {
    let l10n = gnome.l10n
    VStack(alignment: .leading, spacing: 10) {
      // CHANGE: a native pop-up menu with icons + checkmark replaces <select> + an absolutely placed icon. The write
      // goes through the command table, like the Issue menu's status rows.
      Picker(
        selection: Binding(get: { issue.status }, set: { gnome.perform(.setStatus($0), on: issue.id) })
      ) {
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
      // The priority row under the status row: the same native pop-up with glyphs, written through the table's
      // `.setPriority` like the Issue menu's rows.
      Picker(
        selection: Binding(get: { issue.priority }, set: { gnome.perform(.setPriority($0), on: issue.id) })
      ) {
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
      DueRow(issue: issue)
      TagEditor(issue: issue)
      LinkList(issue: issue)
    }
    .padding(.top, 12)
    .overlay(alignment: .top) { Rectangle().fill(GnomeColor.border.color).frame(height: 1) }
  }
}

/// CHANGE (docs/adr/0002-ui-map.md row 29): one chip that opens a popover editor instead of two inline inputs. The
/// semantics are kept exactly: picking a date sets a date-only due; "時刻を指定" / "Include time" reveals a time picker
/// and the due becomes date+time only once a time is chosen; turning it off returns to date-only; removing clears.
struct DueRow: View {
  @Environment(Gnome.self) private var gnome
  let issue: InspectorFacts
  @State private var editing = false

  var body: some View {
    let l10n = gnome.l10n
    HStack(spacing: 4) {
      GnomeGlyph.calendar.image(size: Metric.glyphAgent).foregroundStyle(GnomeColor.tertiary.color)
        .frame(width: Metric.propertyIconColumn).accessibilityHidden(true)
      Button {
        editing = true
      } label: {
        if let due = issue.due {
          let overdue = Presentation.dueMark(
            due, status: issue.status, now: gnome.clock.now, language: gnome.language
          ).isOverdue
          Text(verbatim: Presentation.dueFull(due))
            .foregroundStyle((overdue ? GnomeColor.danger : GnomeColor.text).color)
        } else {
          Text(verbatim: l10n.addDue).foregroundStyle(GnomeColor.tertiary.color)
        }
      }
      .buttonStyle(.row).fixedSize().accessibilityLabel(Text(verbatim: l10n.due))
      .popover(isPresented: $editing, arrowEdge: .bottom) { DueEditor(issue: issue) }
      if issue.due != nil {
        Button(l10n.removeDue, systemImage: "xmark") { gnome.setDue(issue.id, nil) }
          .labelStyle(.iconOnly).buttonStyle(.icon).help(l10n.removeDue)
      }
    }
    .frame(minHeight: Metric.controlHeight)
  }
}

struct DueEditor: View {
  @Environment(Gnome.self) private var gnome
  let issue: InspectorFacts
  /// "時刻を指定" turned on without a time chosen yet: the picker shows, the stored due stays date-only.
  @State private var timeShown = false

  private var hasTime: Bool { issue.due?.time != nil }

  var body: some View {
    let l10n = gnome.l10n
    VStack(alignment: .leading, spacing: 12) {
      DatePicker(l10n.due, selection: dayBinding, displayedComponents: .date).datePickerStyle(.graphical).labelsHidden()
      // A closure, never a method reference (rule A14).
      Toggle(
        l10n.specifyTime,
        isOn: Binding(get: { timeShown || hasTime }, set: { setTimeShown($0) }))
      if timeShown || hasTime {
        DatePicker(l10n.dueTime, selection: timeBinding, displayedComponents: .hourAndMinute)
      }
      Button(l10n.removeDue, role: .destructive) { gnome.setDue(issue.id, nil) }.disabled(issue.due == nil)
    }
    .padding(16)
    .environment(\.locale, gnome.locale)
  }

  /// The day the pickers edit: the stored due's, else today (the due is not written until a day is picked).
  private var dayDate: Date {
    if let due = issue.due { return gnome.clock.date(due) }
    let now = gnome.clock.now
    return DueValue(year: now.year, month: now.month, day: now.day).map { gnome.clock.date($0) } ?? Date()
  }

  /// The time-of-day the picker shows when no time is stored yet: the current minute (not written until chosen).
  private var defaultTimeDate: Date {
    let now = gnome.clock.now
    return DueValue(year: now.year, month: now.month, day: now.day, hour: now.hour, minute: now.minute)
      .map { gnome.clock.date($0) } ?? Date()
  }

  /// get: the stored day. set: `gnome.setDue(day, keeping the time)`.
  private var dayBinding: Binding<Date> {
    Binding(
      get: { dayDate },
      set: { day in
        let keptTime: Date? = hasTime ? dayDate : nil
        gnome.setDue(issue.id, gnome.clock.due(day: day, time: keptTime))
      })
  }

  /// get: the stored time, else the current minute. set: `gnome.setDue(day + time)`: the first time that is CHOSEN.
  private var timeBinding: Binding<Date> {
    Binding(
      get: { hasTime ? dayDate : defaultTimeDate },
      set: { time in gnome.setDue(issue.id, gnome.clock.due(day: dayDate, time: time)) })
  }

  /// off: `gnome.setDue(date-only)` if it had a time. on: only shows the picker.
  private func setTimeShown(_ on: Bool) {
    timeShown = on
    if !on, hasTime { gnome.setDue(issue.id, gnome.clock.due(day: dayDate, time: nil)) }
  }
}

/// Chips + inline input. Enter or "," commits; split on [,、] (model). Full-width "、" never triggers while typing (it
/// only splits at commit), so IME composition is safe without a composition check.
struct TagEditor: View {
  @Environment(Gnome.self) private var gnome
  let issue: InspectorFacts
  @State private var draft = ""

  var body: some View {
    let l10n = gnome.l10n
    HStack(alignment: .firstTextBaseline, spacing: 4) {
      GnomeGlyph.tag.image(size: Metric.glyphAgent).foregroundStyle(GnomeColor.tertiary.color)
        .frame(width: Metric.propertyIconColumn).accessibilityHidden(true)
      FlowLayout {
        ForEach(issue.tags, id: \.self) { tag in
          Chip(removeLabel: l10n.removeLabel(tag.label)) {
            TagDot(index: tag.paletteIndex)
            Text(verbatim: tag.label).textRole(.chip)
          } remove: {
            gnome.removeTag(issue.id, tag.label)
          }
        }
        TextField(l10n.addLabel, text: $draft)
          .textFieldStyle(.plain).frame(minWidth: Metric.tagInputMinWidth)
          .onSubmit { commit() }
          .onChange(of: draft) { if draft.hasSuffix(",") { commit() } }
          .accessibilityLabel(Text(verbatim: l10n.labelName))
      }
    }
  }

  private func commit() {
    gnome.addTags(issue.id, typed: draft)
    draft = ""
  }
}

struct LinkList: View {
  @Environment(Gnome.self) private var gnome
  let issue: InspectorFacts
  @State private var draft = ""

  var body: some View {
    let l10n = gnome.l10n
    VStack(alignment: .leading, spacing: 2) {
      ForEach(issue.links) { row in LinkRowView(issueID: issue.id, row: row) }
      HStack(spacing: 4) {
        GnomeGlyph.link.image(size: Metric.glyphAgent).foregroundStyle(GnomeColor.tertiary.color)
          .frame(width: Metric.propertyIconColumn).accessibilityHidden(true)
        TextField(l10n.addURL, text: $draft)
          .textFieldStyle(.plain)
          // Cleared ONLY on success (reference): an invalid URL keeps the text and toasts the core message.
          .onSubmit { gnome.addLink(issue.id, typed: draft) { ok in if ok { draft = "" } } }
          .accessibilityLabel(Text(verbatim: l10n.linkLabel))
      }
    }
  }
}

struct LinkRowView: View {
  @Environment(Gnome.self) private var gnome
  let issueID: IssueID
  let row: LinkRow

  var body: some View {
    let l10n = gnome.l10n
    HStack(spacing: 8) {
      FaviconTile(png: gnome.favicons[row.faviconKey], host: row.faviconKey, size: Metric.faviconRow)
      // Only https is clickable (reference); SwiftUI's Link opens the default browser.
      if row.isClickable, let url = URL(string: row.url) {
        // The reference's link title is --text (underlined on hover), not the system link blue.
        Link(destination: url) { Text(verbatim: row.label).lineLimit(1).foregroundStyle(GnomeColor.text.color) }
          .help(row.url)
      } else {
        Text(verbatim: row.label).lineLimit(1).help(row.url)
      }
      if let help = row.errorHelp {
        Text(verbatim: l10n.fetchFailed).textRole(.meta).foregroundStyle(GnomeColor.warn.color).help(help)
          .accessibilityHint(Text(verbatim: help))
      }
      Spacer(minLength: 0)
      Button(l10n.removeLink, systemImage: "xmark") { gnome.removeLink(issueID, url: row.url) }
        .labelStyle(.iconOnly).buttonStyle(.icon).help(l10n.removeLink)
    }
    .frame(minHeight: Metric.linkRowHeight)
    .padding(.leading, 10).padding(.trailing, 4)
  }
}

// MARK: - Sub-issues

struct SubIssuesSection: View {
  @Environment(Gnome.self) private var gnome
  let issue: InspectorFacts
  @State private var adding: Bool

  /// `adding` is the initial state of the inline add row (the tests show it open).
  init(issue: InspectorFacts, adding: Bool = false) {
    self.issue = issue
    _adding = State(initialValue: adding)
  }

  var body: some View {
    let l10n = gnome.l10n
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 8) {
        Text(verbatim: l10n.subIssues).textRole(.bodySemibold)
        if let progress = issue.subIssueProgress {
          Text(verbatim: L10n.fraction(progress.done, progress.total)).textRole(.meta)
            .foregroundStyle(GnomeColor.secondary.color)
            .accessibilityLabel(Text(verbatim: l10n.subIssueProgress(progress.done, progress.total)))
        }
        Spacer(minLength: 0)
        Button(l10n.addSubIssue, systemImage: "plus") { adding = true }
          .labelStyle(.iconOnly).buttonStyle(.icon).help(l10n.addSubIssue)
      }
      ForEach(issue.subIssues) { sub in
        Button {
          gnome.open(sub.id)
        } label: {
          HStack(spacing: 10) {
            sub.status.glyphView.accessibilityHidden(true)
            Text(verbatim: sub.title).lineLimit(1)
            Spacer(minLength: 0)
            Text(verbatim: sub.idText).textRole(.meta).foregroundStyle(GnomeColor.tertiary.color)
          }
        }
        .buttonStyle(.row)
        .accessibilityLabel(Text(verbatim: sub.accessibilityLabel))
      }
      if adding { SubIssueAddRow(parent: issue.id) { adding = false } }
    }
  }
}

/// Enter adds a Todo child and KEEPS the row open for the next title (reference). Esc, or blur with blank text, closes
/// it; blur with text keeps it. Window deactivation does not blur (AppKit first responder).
struct SubIssueAddRow: View {
  @Environment(Gnome.self) private var gnome
  let parent: IssueID
  let close: () -> Void
  @State private var draft = ""
  @FocusState private var focused: Bool

  var body: some View {
    let l10n = gnome.l10n
    HStack(spacing: 10) {
      StatusID.todo.glyphView.accessibilityHidden(true)
      TextField(l10n.subIssuePlaceholder, text: $draft)
        .textFieldStyle(.plain).focused($focused)
        .onSubmit {
          let typed = draft
          draft = ""
          gnome.addSubIssue(under: parent, title: typed) { ok in if !ok && draft.isEmpty { draft = typed } }
        }
        .onExitCommand(perform: close)
        .accessibilityLabel(Text(verbatim: l10n.subIssueTitle))
    }
    .padding(.horizontal, 8).frame(minHeight: Metric.subRowHeight)
    .contentBox(radius: Radius.row, focused: focused)
    .onAppear { focused = true }
    .onChange(of: focused) { if !focused && Gnome.isBlank(draft) { close() } }
  }
}

// MARK: - Activity + composer

struct ActivitySection: View {
  @Environment(Gnome.self) private var gnome
  let issue: InspectorFacts

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(verbatim: gnome.l10n.activity).textRole(.bodySemibold).padding(.bottom, 4)
      // Lazy: switching issues builds and measures only the rows near the viewport (a timeline has no upper bound, and
      // the inspector's width is probed more than once). The composer stays eager: it holds the draft (rule U1), which a
      // row that scrolled out of a lazy stack would lose.
      LazyVStack(alignment: .leading, spacing: 2) {
        ForEach(issue.timeline) { ActivityRow(row: $0) }
      }
      Composer(issueID: issue.id).padding(.top, 12)
    }
  }
}

struct ActivityRow: View {
  @Environment(\.openURL) private var openURL
  @Environment(Gnome.self) private var gnome
  let row: TimelineRow

  var body: some View {
    let l10n = gnome.l10n
    switch row {
    case .created(_, let time):
      simple(label: l10n.created, time: time) {
        Circle().fill(GnomeColor.tertiary.color).frame(width: Metric.timelineDot, height: Metric.timelineDot)
      }
    case .reopened(_, let time):
      simple(label: l10n.reopened, time: time) { StatusID.todo.glyphView }
    case .completed(_, let time, let report):
      VStack(alignment: .leading, spacing: 0) {
        simple(label: l10n.completed, time: time) { StatusID.done.glyphView }
        if !report.isEmpty {
          ReadOnlyLines(rows: report)
            .padding(Metric.timelineCardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentBox(radius: Radius.timelineCard)
            .padding(.top, 4).padding(.bottom, 8)
        }
      }
    case .run(_, let time, let label, let providerKey, let providerName, let threadURL):
      HStack(spacing: 8) {
        ProviderLogo(key: providerKey, name: providerName)
          .frame(width: Metric.logoProvider, height: Metric.logoProvider)
          .foregroundStyle(GnomeColor.text.color)
          .accessibilityHidden(true)
        Text(verbatim: label).lineLimit(1).help(label)
        Spacer(minLength: 0)
        if let threadURL, let url = URL(string: threadURL) {
          Button(l10n.openInT3) {
            openURL(url) { accepted in if !accepted { gnome.attention.show(l10n.couldNotOpenT3) } }
          }
          .buttonStyle(.inlineLink)
        }
        Text(verbatim: time).foregroundStyle(GnomeColor.tertiary.color)
      }
      .textRole(.meta).foregroundStyle(GnomeColor.secondary.color).frame(minHeight: Metric.timelineRowHeight)
    case .automation(_, let time, let label, let source, let schedulerID, let runID):
      Button {
        gnome.showAutomations(scheduler: schedulerID, run: runID)
      } label: {
        HStack(spacing: 8) {
          Image(systemName: "clock.arrow.2.circlepath").foregroundStyle(GnomeColor.secondary.color)
            .frame(width: Metric.timelineIconCell.width, height: Metric.timelineIconCell.height)
            .accessibilityHidden(true)
          Text(verbatim: label).lineLimit(1)
          if !source.isEmpty {
            Text(verbatim: source).lineLimit(1).truncationMode(.tail).foregroundStyle(GnomeColor.tertiary.color)
          }
          Spacer(minLength: 0)
          Text(verbatim: time).foregroundStyle(GnomeColor.tertiary.color)
        }
        .textRole(.meta).foregroundStyle(GnomeColor.secondary.color).frame(minHeight: Metric.timelineRowHeight)
        .contentShape(.rect)
      }
      .buttonStyle(.plain).help(l10n.automationsTimelineHelp)
    case .comment(_, let time, let body):
      VStack(alignment: .leading, spacing: 4) {
        Text(verbatim: time).textRole(.meta).foregroundStyle(GnomeColor.tertiary.color)
        ReadOnlyLines(rows: body)
      }
      .padding(Metric.timelineCardPadding)
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentBox(radius: Radius.timelineCard)
      .padding(.top, 4).padding(.bottom, 8)
    }
  }

  /// A timeline row: a 16 x 20 icon cell, the label, the time (`.tl-row`).
  private func simple<Icon: View>(label: String, time: String, @ViewBuilder icon: () -> Icon) -> some View {
    HStack(spacing: 8) {
      icon().frame(width: Metric.timelineIconCell.width, height: Metric.timelineIconCell.height)
        .accessibilityHidden(true)
      Text(verbatim: label)
      Spacer(minLength: 0)
      Text(verbatim: time).foregroundStyle(GnomeColor.tertiary.color)
    }
    .textRole(.meta).foregroundStyle(GnomeColor.secondary.color).frame(minHeight: Metric.timelineRowHeight)
  }
}

/// Reports and comments: literal lines, checklist lines as DISABLED native checkboxes (CHANGE: the system disabled
/// look replaces the 60 % accent mix). No other Markdown, as in the reference.
struct ReadOnlyLines: View {
  let rows: [DescriptionRow]

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(rows) { row in
        switch row {
        case .text(_, let text, _):
          Text(verbatim: text.isEmpty ? " " : text)
        case .checkbox(_, let indent, let checked, let text):
          Toggle(isOn: .constant(checked)) { Text(verbatim: text) }
            .toggleStyle(.checkbox).disabled(true)
            .padding(.leading, Presentation.checklistIndent(indent))
        }
      }
    }
    .textRole(.prose).foregroundStyle(GnomeColor.muted.color)
  }
}

/// Composer: Cmd Return belongs to the send button and is live only while the editor is focused and NOT composing (the
/// editor reports both). Plain Return / Shift Return are newlines. The field clears before the write and is restored
/// only if the write fails and the box is still empty (reference `sendComment`).
struct Composer: View {
  @Environment(Gnome.self) private var gnome
  let issueID: IssueID
  @State private var draft = ""
  @State private var activity = GrowingTextView.Activity()

  var body: some View {
    let l10n = gnome.l10n
    HStack(alignment: .bottom, spacing: 8) {
      GrowingTextView(
        .draft($draft), placeholder: l10n.commentPlaceholder, returnKey: .newline, escapeKey: .blurIfNotBlank,
        maxHeight: Metric.composerMaxTextHeight
      )
      .activity($activity)
      .textRole(.prose)
      .frame(maxWidth: .infinity)
      .accessibilityLabel(Text(verbatim: l10n.commentLabel))
      Button(l10n.sendComment, systemImage: "arrow.up", action: send)
        .labelStyle(.iconOnly).buttonStyle(.send).help(l10n.sendComment)
        .disabled(Gnome.isBlank(draft))
        .keyboardShortcut(
          activity.isFocused && !activity.isComposing ? KeyboardShortcut(.return, modifiers: .command) : nil)
    }
    .padding(Metric.composerPadding)
    .contentBox(radius: Radius.composer, focused: activity.isFocused)
  }

  private func send() {
    let body = draft
    draft = ""
    gnome.addComment(issueID, body) { ok in if !ok && draft.isEmpty { draft = body } }
  }
}

struct InspectorFooter: View {
  @Environment(Gnome.self) private var gnome
  let issue: InspectorFacts

  var body: some View {
    let l10n = gnome.l10n
    HStack(spacing: 12) {
      // Both come from the command table; the footer wears the surface labels (no menu ellipsis).
      CommandButton(gnome: gnome, command: .runWithAgent, target: issue.id, title: l10n.runWithAgent, glyph: .agent)
        .buttonStyle(.bordered)
      Spacer(minLength: 0)
      // CHANGE: confirmation is the window's system dialog (one dialog for every delete entry point).
      CommandButton(gnome: gnome, command: .deleteIssue, target: issue.id, title: l10n.delete)
        .buttonStyle(.bordered)
        .foregroundStyle(GnomeColor.danger.color)  // `.btn.danger`
    }
    .padding(Metric.inspectorFooterInsets)
  }
}
