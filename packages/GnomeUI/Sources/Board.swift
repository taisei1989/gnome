// The detail column: toolbar + search (attached HERE, rule U2: never to the split view or the inspector) and the board
// (status columns of cards, the "Hidden columns" panel at their right end) or the List (`ListLayout.swift`), under the
// active-filter bar (`Filters.swift`).
//
// Drag and drop: end detection is the hard part (docs/spec/05 pitfall 7). The drag SOURCE is the board container
// (`dragContainer` + `draggable(containerItemID:)`, macOS 26) and `onDragSessionUpdated` is attached to that container,
// which outlives every card, so `.ended` / `.dataTransferCompleted` is delivered even when the source card's view is
// gone (a snapshot moved it, the column re-filtered). Gnome holds snapshots while `draggedIDs` is non-empty and has a
// 10 s watchdog as the last resort.

import GnomeDesign
import GnomeModel
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Screen (toolbar, search)

/// The detail column: the board (or the file-access error state), with the window toolbar and search attached HERE.
struct BoardScreen: View {
  @Environment(Gnome.self) private var gnome
  @FocusState private var searchFocused: Bool

  var body: some View {
    @Bindable var gnome = gnome
    let l10n = gnome.l10n
    Group {
      switch gnome.connection {
      case .failed(let reason):
        BoardUnavailable(reason: reason, l10n: l10n) { gnome.retryConnection() }
      case .connecting, .ready:
        BoardContent()
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(GnomeColor.bg.color)
    .searchable(text: $gnome.query, placement: .toolbar, prompt: Text(verbatim: l10n.searchPrompt))
    .searchFocused($searchFocused)
    // `AppCommand.focusSearch` bumps the token (menu, `/`); the view owns the @FocusState.
    .onChange(of: gnome.searchFocusRequest) { searchFocused = true }
    .toolbar(removing: .title)
    .toolbar {
      // Board | List and Filter at the leading edge (Linear's header), search and New issue at the trailing one. Both are
      // derived: the switch from the table's `.setLayout` rows, the menu from `gnome.filterFacts`.
      ToolbarItem(placement: .navigation) { LayoutSwitch() }
      ToolbarItem(placement: .navigation) { FilterMenuButton() }
      ToolbarSpacer(.flexible)
      DefaultToolbarItem(kind: .search, placement: .primaryAction)
      ToolbarItem(placement: .primaryAction) {
        // The one tinted control in the toolbar (docs/spec/05 section 1.1: tint only the primary action). Derived from
        // the command table; the menu already binds Cmd N, so the toolbar button does not.
        CommandButton(gnome: gnome, command: .newIssue, bindsShortcut: false)
          .labelStyle(.titleAndIcon)
          .buttonStyle(.glassProminent)
      }
    }
  }
}

/// The one surviving gate state (docs/spec/03 Non-Obvious 12): `ファイルにアクセスできません: <reason>` and 再試行.
struct BoardUnavailable: View {
  let reason: String
  var l10n = L10n(.ja)
  let retry: () -> Void

  var body: some View {
    ContentUnavailableView {
      Label {
        Text(verbatim: l10n.cannotAccessFiles(reason))
      } icon: {
        Image(systemName: "exclamationmark.triangle")
      }
    } actions: {
      Button(l10n.retry, action: retry)
    }
  }
}

/// The toolbar's Board | List switch: a native segmented control over the table's `.setLayout` rows (the same two commands
/// as the View menu, ⌘1 and ⌘2), so its titles, symbols and the write all come from `AppCommand`.
struct LayoutSwitch: View {
  @Environment(Gnome.self) private var gnome

  var body: some View {
    let l10n = gnome.l10n
    let layouts = AppCommand.items(on: .toolbar).compactMap { command -> BoardLayout? in
      if case .setLayout(let layout) = command { layout } else { nil }
    }
    Picker(selection: Binding(get: { gnome.layout }, set: { gnome.perform(.setLayout($0)) })) {
      ForEach(layouts) { layout in
        let spec = AppCommand.setLayout(layout).spec(in: gnome.language)
        Label {
          Text(verbatim: spec.title)
        } icon: {
          Image(systemName: spec.systemImage ?? "")
        }
        .tag(layout)
      }
    } label: {
      Text(verbatim: l10n.layoutLabel)
    }
    .pickerStyle(.segmented).labelsHidden()
    .help(l10n.layoutLabel)
  }
}

/// What is under the toolbar: the active-filter bar (only while a facet is set) over the Board or the List.
struct BoardContent: View {
  @Environment(Gnome.self) private var gnome

  var body: some View {
    VStack(spacing: 0) {
      if gnome.filterSelection.isActive { FilterBar() }
      switch gnome.layout {
      case .board: BoardView()
      case .list: ListView()
      }
    }
  }
}

// MARK: - Board

/// Drag payload: the issue id only, an exported type so the drag stays inside the app (docs/spec/05 pitfall 9).
nonisolated struct CardDragItem: Transferable, Identifiable, Sendable {
  let id: IssueID

  static var transferRepresentation: some TransferRepresentation {
    DataRepresentation(contentType: .gnomeTaskReference) { item in
      Data(item.id.text.utf8)
    } importing: { data in
      CardDragItem(id: IssueID(text: String(decoding: data, as: UTF8.self)))
    }
  }
}

nonisolated extension UTType {
  /// Declared in Info.plist UTExportedTypeDeclarations (dev.gnome.task-reference, conforms to public.data).
  static let gnomeTaskReference = UTType(exportedAs: "dev.gnome.task-reference")
}

struct BoardView: View {
  @Environment(Gnome.self) private var gnome

  var body: some View {
    let statuses = gnome.visibleStatuses
    let panel = gnome.hiddenPanel
    ScrollView(.horizontal) {
      HStack(alignment: .top, spacing: Metric.columnGap) {
        ForEach(statuses) { status in
          // The visible columns share the viewport minus the hidden panel, never below 232: below about 990 pt the board
          // scrolls.
          ColumnView(status: status)
            .containerRelativeFrame(.horizontal) { viewport, _ in
              Metric.visibleColumnWidth(viewport: viewport, columns: statuses.count, hiddenPanel: panel != nil)
            }
        }
        if let panel { HiddenColumnsPanel(panel: panel) }
      }
      .padding(.top, Metric.boardPadding.top).padding(.bottom, Metric.boardPadding.bottom)
      .frame(maxHeight: .infinity, alignment: .top)
      .gnomeAnimation(Motion.columnFold, value: statuses)
    }
    .contentMargins(.horizontal, Metric.boardPadding.leading, for: .scrollContent)
    .scrollBounceBehavior(.basedOnSize)
    // Blank-board click closes the inspector (reference); cards are Buttons, so their clicks never get here.
    .background { Color.clear.contentShape(.rect).onTapGesture { gnome.perform(.closeInspector) } }
    .dragContainer(for: CardDragItem.self, itemID: \.id) { id in [CardDragItem(id: id)] }
    .dragConfiguration(
      DragConfiguration(operationsWithinApp: .init(allowMove: true), operationsOutsideApp: .init(allowCopy: false))
    )
    .onDragSessionUpdated { session in
      BoardDragRouting.route(session.phase, gnome: gnome) { session.draggedItemIDs(for: IssueID.self) }
    }
  }
}

/// The two drag hooks of the board, as plain functions so the wiring is testable without a live drag session.
@MainActor
enum BoardDragRouting {
  /// `.initial` / `.active` begin (the model mutates only on a real change); `.ended` / `.dataTransferCompleted` end.
  /// `ids` is read lazily: only the phases that need it ask the session.
  static func route(_ phase: DragSession.Phase, gnome: Gnome, ids: () -> [IssueID]) {
    switch phase {
    case .initial, .active: gnome.dragBegan(ids())
    case .ended, .dataTransferCompleted: gnome.dragEnded()
    default: break
    }
  }

  /// A drop on a column (the whole column, header and empty area included) moves every dropped issue to `status`.
  static func drop(_ items: [CardDragItem], on status: StatusID, gnome: Gnome) -> Bool {
    gnome.drop(items.map(\.id), on: status)
  }
}

struct ColumnView: View {
  @Environment(Gnome.self) private var gnome
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let status: StatusID
  @State private var isDropTarget = false

  var body: some View {
    let column = gnome.index.column(status, matching: gnome.filter)
    openColumn(column)
      .columnSurface(isDropTarget: isDropTarget)
      .contentShape(.rect)  // header + empty area receive drops (docs/spec/05 pitfall 8)
      .dropDestination(for: CardDragItem.self) { items, _ in
        BoardDragRouting.drop(items, on: status, gnome: gnome)
      } isTargeted: {
        isDropTarget = $0
      }
      .accessibilityElement(children: .contain)
      .accessibilityLabel(Text(verbatim: gnome.l10n.status(status)))
  }

  private func openColumn(_ column: ColumnFacts) -> some View {
    VStack(spacing: 0) {
      ColumnHeader(status: status, count: column.count)
      ScrollView(.vertical) {
        // The Backlog packs its (title and labels only) cards tighter than the other columns.
        LazyVStack(spacing: status == .backlog ? Metric.backlogCardSpacing : Metric.cardSpacing) {
          ForEach(column.cards) { CardView(card: $0) }
          if let footer = gnome.footer(of: column) { ColumnFooterRow(footer: footer) }
        }
        .padding(Metric.columnBodyPadding)
        // Only changes another writer made animate; the user's own move snaps (`Gnome.indexOrigin`).
        .animation(
          Motion.cardMove(reduceMotion: reduceMotion, animated: gnome.indexOrigin == .external),
          value: column.cards.map(\.id))
      }
      // Blank space inside a column also closes the inspector (cards are Buttons, so their clicks stay on the card).
      .background { Color.clear.contentShape(.rect).onTapGesture { gnome.perform(.closeInspector) } }
    }
  }
}

/// A column header: status glyph, name, the count of every issue that matches (hidden ones included), the hide button
/// and the "+".
struct ColumnHeader: View {
  @Environment(Gnome.self) private var gnome
  let status: StatusID
  let count: Int

  var body: some View {
    let l10n = gnome.l10n
    HStack(spacing: 8) {
      status.glyphView.accessibilityHidden(true)
      Text(verbatim: l10n.status(status)).textRole(.bodyMedium)
      Text(count, format: .number).textRole(.meta).foregroundStyle(GnomeColor.secondary.color)
      Spacer(minLength: 0)
      HStack(spacing: 0) {
        headerButton(.hideColumn(status))
        headerButton(.addIssue(in: status))
      }
    }
    .padding(.leading, 8).padding(.trailing, 4)
    .frame(height: Metric.columnHeaderHeight)
  }

  private func headerButton(_ command: AppCommand) -> some View {
    CommandButton(gnome: gnome, command: command)
      .labelStyle(.iconOnly).buttonStyle(.icon).help(command.spec(in: gnome.language).title)
  }
}

/// The row at the end of the Done column: what the 7-day window hides with the way to list it, or the way back.
struct ColumnFooterRow: View {
  @Environment(Gnome.self) private var gnome
  let footer: ColumnFooter

  var body: some View {
    VStack(spacing: 2) {
      switch footer {
      case .hidden(let count):
        Text(verbatim: gnome.l10n.completedHidden(count))
          .textRole(.meta).foregroundStyle(GnomeColor.secondary.color).multilineTextAlignment(.center)
        footerButton(.showAllCompleted)
      case .showingAll:
        footerButton(.showRecentCompleted)
      }
    }
    .padding(Metric.columnFooterInsets)
    .frame(maxWidth: .infinity)
  }

  private func footerButton(_ command: AppCommand) -> some View {
    CommandButton(gnome: gnome, command: command).buttonStyle(.inlineLink)
  }
}

/// A card in its column. This view alone reads the three flags that change without the card changing (selected, the
/// fresh halo, drag source) and hands them to `CardBody` as plain values, so a selection change, a drag start or a halo
/// expiring evaluates one tiny body per realized card instead of every card's modifiers: SwiftUI skips a `CardBody`
/// whose inputs are equal.
struct CardView: View {
  @Environment(Gnome.self) private var gnome
  let card: CardFacts

  var body: some View {
    CardBody(
      card: card, selected: gnome.selection == card.id, fresh: gnome.attention.fresh.contains(card.id),
      lifted: gnome.draggedIDs.contains(card.id))
  }
}

struct CardBody: View {
  @Environment(Gnome.self) private var gnome
  let card: CardFacts
  let selected: Bool
  let fresh: Bool
  let lifted: Bool

  /// A Backlog card draws only its title and its labels: no id row, no meta, no links, no hand-off button.
  private var isCompact: Bool { card.status == .backlog }

  var body: some View {
    // The hand-off button belongs to a Todo card; a Backlog card is the compact one and has none (the context menu and
    // VoiceOver still offer the verb).
    let hasRunButton = card.status.isUnstarted && !isCompact
    Button {
      gnome.open(card.id)
    } label: {
      if isCompact {
        CompactCardContent(card: card)
      } else {
        VStack(alignment: .leading, spacing: Metric.cardInnerSpacing) {
          CardContent(card: card)
          // Reserves the row the live button is drawn in below; hidden, so it neither hit-tests nor is announced.
          if hasRunButton { runButton.hidden() }
        }
      }
    }
    .buttonStyle(.card(selected: selected, fresh: fresh, lifted: lifted, compact: isCompact))
    // A sibling overlay, not a Button nested in the card's label: a click lands on the overlay's own Button and never
    // reaches the card's open action.
    .overlay(alignment: .bottomLeading) {
      if hasRunButton { runButton.padding(Metric.cardPadding) }
    }
    // The halo is held for 6 s by the model; `.card` fades its removal over 0.4 s (`Motion.freshFade`, Reduce Motion:
    // instant).
    .draggable(containerItemID: card.id)
    // Re-exposes existing actions only (docs/adr/0002-ui-map.md row 20); the rows come from the command table.
    .contextMenu { IssueMenuItems(gnome: gnome, target: card.id, surface: .contextMenu) }
    .issueAccessibility(card: card, gnome: gnome)
  }
}

extension View {
  /// One element per issue for VoiceOver, wherever the issue is drawn (a card, a list row, a hidden-panel row): the combined
  /// `Presentation` label, "open", and the verbs a drag would otherwise be the only way to reach: every other status, and the
  /// hand-off of an unstarted one (docs/spec/05 section 5.3, rule U4).
  func issueAccessibility(card: CardFacts, gnome: Gnome) -> some View {
    let l10n = gnome.l10n
    return
      accessibilityElement(children: .ignore)
      .accessibilityLabel(
        Text(verbatim: Presentation.cardAccessibilityLabel(card, now: gnome.clock.now, language: gnome.language))
      )
      .accessibilityAddTraits(.isButton)
      .accessibilityAction { gnome.open(card.id) }
      .accessibilityActions {
        if card.status.isUnstarted {
          Button(l10n.runWithAgent) { gnome.perform(.runWithAgent, on: card.id) }
        }
        ForEach(StatusID.allCases.filter { $0 != card.status }) { status in
          Button(l10n.moveTo(status)) { gnome.perform(.setStatus(status), on: card.id) }
        }
      }
  }
}

extension CardBody {
  /// The hand-off button of a Todo card: the table's `.runWithAgent`, small and prominent. System
  /// `.borderedProminent`, because glass is banned on cards (A4, A11).
  fileprivate var runButton: some View {
    CommandButton(
      gnome: gnome, command: .runWithAgent, target: card.id, title: gnome.l10n.runWithAgent, bindsShortcut: false
    )
    .buttonStyle(.borderedProminent).controlSize(.small)
  }
}

/// The Backlog card: the title and the label chips and nothing else, packed with `Metric.backlogCard*` (owner request
/// 2026-12-01). The accessibility label stays the complete one (`issueAccessibility`).
struct CompactCardContent: View {
  let card: CardFacts

  var body: some View {
    VStack(alignment: .leading, spacing: Metric.backlogCardInnerSpacing) {
      Text(verbatim: card.title).textRole(.cardTitle).foregroundStyle(GnomeColor.text.color)
        .fixedSize(horizontal: false, vertical: true)
      if !card.tags.isEmpty { CardChips(tags: card.tags) }
    }
  }
}

/// The label chips of a card: dot and name, wrapping.
struct CardChips: View {
  let tags: [TagChip]

  var body: some View {
    FlowLayout {
      ForEach(tags, id: \.self) { tag in
        Chip {
          TagDot(index: tag.paletteIndex)
          Text(verbatim: tag.label).textRole(.chip)
        }
      }
    }
  }
}

/// Card body (02 `.card`): id row (priority glyph, id, agent glyph, meta), title, chips. Equatable input: SwiftUI skips
/// unchanged cards on a poll.
struct CardContent: View {
  @Environment(Gnome.self) private var gnome
  let card: CardFacts

  var body: some View {
    VStack(alignment: .leading, spacing: Metric.cardInnerSpacing) {
      HStack(spacing: 6) {
        // The priority glyph leads the id row; no priority draws nothing here (the List shows its dashes).
        if let priority = card.priority {
          PriorityID.glyph(of: priority).image(size: Metric.glyphPriority).accessibilityHidden(true)
        }
        Text(verbatim: card.idText).textRole(.meta).foregroundStyle(GnomeColor.tertiary.color)
        if card.runCount > 0 {
          GnomeGlyph.agent.image(size: Metric.glyphAgent).foregroundStyle(GnomeColor.secondary.color)
            .help(gnome.l10n.agentRuns(card.runCount))
            .accessibilityHidden(true)
        }
        Spacer(minLength: 0)
        CardMeta(card: card)
      }
      Text(verbatim: card.title).textRole(.cardTitle).foregroundStyle(GnomeColor.text.color)
        .fixedSize(horizontal: false, vertical: true)  // wraps, no line clamp (reference)
      if !card.tags.isEmpty { CardChips(tags: card.tags) }
      if !card.links.isEmpty {
        VStack(alignment: .leading, spacing: 2) {
          ForEach(card.links, id: \.self) { link in CardLinkRow(link: link) }
        }
      }
    }
  }
}

/// Right-aligned meta: checklist progress (tertiary) and due (secondary, danger when overdue). Only this view reads
/// `clock.now`, so a minute tick re-renders only the cards that HAVE a due.
struct CardMeta: View {
  @Environment(Gnome.self) private var gnome
  let card: CardFacts

  var body: some View {
    let l10n = gnome.l10n
    HStack(spacing: 10) {
      if let progress = card.checklist {
        HStack(spacing: 4) {
          (progress.isComplete ? GnomeGlyph.checklistDone : GnomeGlyph.checklist).image(size: Metric.glyphCardMeta)
          Text(verbatim: L10n.fraction(progress.done, progress.total))
        }
        .foregroundStyle(GnomeColor.tertiary.color)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: l10n.checklistProgress(progress.done, progress.total)))
      }
      if let due = card.due {
        let mark = Presentation.dueMark(due, status: card.status, now: gnome.clock.now, language: gnome.language)
        HStack(spacing: 4) {
          GnomeGlyph.calendar.image(size: Metric.glyphCardMeta)
          Text(verbatim: mark.text)
        }
        .foregroundStyle((mark.isOverdue ? GnomeColor.danger : GnomeColor.secondary).color)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: mark.accessibilityLabel))
      }
    }
    .textRole(.meta)
  }
}

/// A card's link: one unboxed line as wide as the card, inset like a chip's content so its favicon sits under the tag dots.
struct CardLinkRow: View {
  @Environment(Gnome.self) private var gnome
  let link: LinkChip

  var body: some View {
    HStack(spacing: Metric.chipGap) {
      FaviconTile(png: gnome.favicons[link.faviconKey], host: link.faviconKey, size: Metric.faviconChip)
      Text(verbatim: link.label).lineLimit(1).truncationMode(.tail)
    }
    .textRole(.chip)
    .foregroundStyle(GnomeColor.muted.color)
    .padding(.horizontal, 8)
    .frame(maxWidth: .infinity, alignment: .leading)
    .help(link.label + "\n" + link.url)
  }
}
