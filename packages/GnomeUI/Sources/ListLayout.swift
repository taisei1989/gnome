// The List layout (docs/adr/0002-ui-map.md row 14c): one vertical scroll of status groups in column order (the visible
// statuses, then the hidden ones collapsed), each under a header with the status glyph, name, count and the table's "+". A
// row is one compact line: priority glyph (the no-priority dashes dimmed), status glyph, title, label chips (a few, then
// +N), due mark and created date. Everything comes from `Gnome.listGroups` (presentation values); a click is the same
// `open` as a card's, the context menu is the card's (`IssueMenuItems`), and VoiceOver gets one element per row with the
// card's label and move-to actions (`issueAccessibility`).

import GnomeDesign
import GnomeModel
import SwiftUI

struct ListView: View {
  @Environment(Gnome.self) private var gnome

  var body: some View {
    let groups = gnome.listGroups
    ScrollView(.vertical) {
      LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
        ForEach(groups) { group in
          Section {
            if !group.isCollapsed {
              ForEach(group.cards) { ListRowView(card: $0) }
              if let footer = group.footer { ColumnFooterRow(footer: footer) }
            }
          } header: {
            ListGroupHeader(group: group)
          }
        }
      }
      .padding(.horizontal, Metric.boardPadding.leading)
      .padding(.top, Metric.boardPadding.top).padding(.bottom, Metric.boardPadding.bottom)
    }
    // Blank space closes the inspector, like the board's (rows are Buttons, so their clicks stay on the row).
    .background { Color.clear.contentShape(.rect).onTapGesture { gnome.perform(.closeInspector) } }
  }
}

/// A status group's header: the disclosure (the whole left part is its button), the count and the "+". A hidden status also
/// offers the table's `.showColumn`.
struct ListGroupHeader: View {
  @Environment(Gnome.self) private var gnome
  let group: ListGroupFacts

  var body: some View {
    let l10n = gnome.l10n
    HStack(spacing: 0) {
      Button {
        gnome.setListGroupCollapsed(group.status, !group.isCollapsed)
      } label: {
        HStack(spacing: 8) {
          SymbolGlyph(
            group.isCollapsed ? "chevron.right" : "chevron.down", size: Metric.disclosureGlyph, weight: .semibold
          )
          .foregroundStyle(GnomeColor.tertiary.color)
          .frame(width: Metric.disclosureGlyph)
          group.status.glyphView.accessibilityHidden(true)
          Text(verbatim: l10n.status(group.status)).textRole(.bodyMedium).foregroundStyle(GnomeColor.text.color)
          Text(group.count, format: .number).textRole(.meta).foregroundStyle(GnomeColor.secondary.color)
          Spacer(minLength: 0)
        }
      }
      .buttonStyle(.row(minHeight: Metric.listGroupHeaderHeight))
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text(verbatim: l10n.listGroup(group.status, count: group.count)))
      .accessibilityValue(
        Text(verbatim: group.isCollapsed ? l10n.expandGroup(group.status) : l10n.collapseGroup(group.status))
      )
      .accessibilityAddTraits(.isButton)
      if group.isHidden {
        headerButton(.showColumn(group.status))
      }
      headerButton(.addIssue(in: group.status))
    }
    .frame(height: Metric.listGroupHeaderHeight)
    // Pinned over the rows scrolling beneath it.
    .background(GnomeColor.bg.color)
  }

  private func headerButton(_ command: AppCommand) -> some View {
    CommandButton(gnome: gnome, command: command)
      .labelStyle(.iconOnly).buttonStyle(.icon).help(command.spec(in: gnome.language).title)
  }
}

/// A row, with the two flags that change without the card changing handed down as plain values (like `CardView`).
struct ListRowView: View {
  @Environment(Gnome.self) private var gnome
  let card: CardFacts

  var body: some View {
    ListRow(card: card, selected: gnome.selection == card.id)
  }
}

struct ListRow: View {
  @Environment(Gnome.self) private var gnome
  let card: CardFacts
  let selected: Bool

  var body: some View {
    Button {
      gnome.open(card.id)
    } label: {
      // The chips give way before the title is cut: all of them, then the first and "+N", then none.
      ViewThatFits(in: .horizontal) {
        ListRowContent(card: card, chipLimit: Metric.listMaxChips)
        ListRowContent(card: card, chipLimit: 1)
        ListRowContent(card: card, chipLimit: 0)
      }
    }
    .buttonStyle(.listRow(selected: selected))
    .contextMenu { IssueMenuItems(gnome: gnome, target: card.id, surface: .contextMenu) }
    .issueAccessibility(card: card, gnome: gnome)
  }
}

struct ListRowContent: View {
  @Environment(Gnome.self) private var gnome
  let card: CardFacts
  /// How many label chips the row draws before "+N"; 0 draws none.
  let chipLimit: Int

  var body: some View {
    HStack(spacing: Metric.listRowSpacing) {
      PriorityID.glyph(of: card.priority).image(size: Metric.glyphPriority)
        .opacity(card.priority == nil ? Metric.listNoPriorityOpacity : 1)
        .accessibilityHidden(true)
      card.status.glyphView.accessibilityHidden(true)
      Text(verbatim: card.title).textRole(.body).foregroundStyle(GnomeColor.text.color)
        .lineLimit(1).truncationMode(.tail).help(card.title)
      Spacer(minLength: 0)
      if chipLimit > 0 && !card.tags.isEmpty { ListChips(tags: card.tags, limit: chipLimit) }
      if card.due != nil { ListDueMark(card: card) }
      Text(verbatim: createdText).textRole(.meta).foregroundStyle(GnomeColor.tertiary.color)
        .lineLimit(1)
        .frame(width: Metric.listCreatedWidth, alignment: .trailing)
    }
  }

  private var createdText: String {
    card.createdDay.map { gnome.l10n.createdShort($0, today: gnome.clock.today) } ?? ""
  }
}

/// At most `limit` label chips, then `+N` for the rest.
struct ListChips: View {
  let tags: [TagChip]
  let limit: Int

  var body: some View {
    HStack(spacing: Metric.chipGap) {
      ForEach(tags.prefix(limit), id: \.self) { tag in
        Chip {
          TagDot(index: tag.paletteIndex)
          Text(verbatim: tag.label).textRole(.chip)
        }
      }
      if tags.count > limit {
        Chip { Text(verbatim: "+\(tags.count - limit)").textRole(.chip) }
      }
    }
  }
}

/// The due mark of a row: the calendar glyph and `Presentation.dueMark`, danger when overdue. Only this view reads
/// `clock.now`, so a minute tick re-renders only the rows that HAVE a due.
struct ListDueMark: View {
  @Environment(Gnome.self) private var gnome
  let card: CardFacts

  var body: some View {
    if let due = card.due {
      let mark = Presentation.dueMark(due, status: card.status, now: gnome.clock.now, language: gnome.language)
      HStack(spacing: 4) {
        GnomeGlyph.calendar.image(size: Metric.glyphCardMeta)
        Text(verbatim: mark.text).lineLimit(1)
      }
      .textRole(.meta)
      .foregroundStyle((mark.isOverdue ? GnomeColor.danger : GnomeColor.secondary).color)
    }
  }
}
