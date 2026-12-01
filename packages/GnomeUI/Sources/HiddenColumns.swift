// The "Hidden columns" panel at the right end of the board (docs/adr/0002-ui-map.md row 14b), replacing the fold-to-strip
// of a column. One row per hidden status (`Gnome.hiddenPanel`): glyph, name, count and the table's `.showColumn` button. A
// row (with the issues listed under it) is a drop target like a column, so a card dropped on a hidden Done still completes;
// a click expands it in place to the status's issues as one-line rows (a click opens the inspector) and a second click
// collapses it. Expansion is the model's transient state (`setHiddenRowExpanded`).

import GnomeDesign
import GnomeModel
import SwiftUI

struct HiddenColumnsPanel: View {
  @Environment(Gnome.self) private var gnome
  let panel: HiddenPanelFacts

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(verbatim: gnome.l10n.hiddenColumns).textRole(.bodyMedium).foregroundStyle(GnomeColor.secondary.color)
        .padding(.leading, 8)
        .frame(height: Metric.columnHeaderHeight)
        .accessibilityAddTraits(.isHeader)
      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 2) {
          ForEach(panel.rows) { HiddenStatusRow(row: $0) }
        }
        .padding(Metric.columnBodyPadding)
      }
    }
    .frame(width: Metric.hiddenPanelWidth)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text(verbatim: gnome.l10n.hiddenColumns))
  }
}

/// A hidden status: its row and, while expanded, its issues. The whole block is the drop target.
struct HiddenStatusRow: View {
  @Environment(Gnome.self) private var gnome
  let row: HiddenPanelFacts.Row
  @State private var isDropTarget = false

  var body: some View {
    let l10n = gnome.l10n
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 0) {
        Button {
          gnome.setHiddenRowExpanded(row.status, !row.isExpanded)
        } label: {
          HStack(spacing: 8) {
            SymbolGlyph(
              row.isExpanded ? "chevron.down" : "chevron.right", size: Metric.disclosureGlyph, weight: .semibold
            )
            .foregroundStyle(GnomeColor.tertiary.color)
            .frame(width: Metric.disclosureGlyph)
            row.status.glyphView.accessibilityHidden(true)
            Text(verbatim: l10n.status(row.status)).textRole(.bodyMedium).foregroundStyle(GnomeColor.text.color)
              .lineLimit(1)
            Text(row.count, format: .number).textRole(.meta).foregroundStyle(GnomeColor.secondary.color)
            Spacer(minLength: 0)
          }
        }
        .buttonStyle(.row(minHeight: Metric.hiddenRowHeight))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
          Text(verbatim: l10n.hiddenColumnRow(row.status, count: row.count, isExpanded: row.isExpanded))
        )
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { gnome.setHiddenRowExpanded(row.status, !row.isExpanded) }
        .accessibilityActions {
          Button(l10n.showColumn(row.status)) { gnome.perform(.showColumn(row.status)) }
        }
        CommandButton(gnome: gnome, command: .showColumn(row.status))
          .labelStyle(.iconOnly).buttonStyle(.icon).help(
            AppCommand.showColumn(row.status).spec(in: gnome.language).title)
      }
      if row.isExpanded {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(row.cards) { HiddenIssueRow(card: $0) }
          if let footer = row.footer { ColumnFooterRow(footer: footer) }
        }
        .padding(.bottom, 4)
      }
    }
    .columnSurface(isDropTarget: isDropTarget)
    .contentShape(.rect)
    .dropDestination(for: CardDragItem.self) { items, _ in
      BoardDragRouting.drop(items, on: row.status, gnome: gnome)
    } isTargeted: {
      isDropTarget = $0
    }
  }
}

/// An issue of an expanded hidden status: its title on one line. A click opens the inspector; it drags like a card, so a
/// hidden status can be emptied onto a column.
struct HiddenIssueRow: View {
  @Environment(Gnome.self) private var gnome
  let card: CardFacts

  var body: some View {
    Button {
      gnome.open(card.id)
    } label: {
      Text(verbatim: card.title).textRole(.body).foregroundStyle(GnomeColor.muted.color)
        .lineLimit(1).truncationMode(.tail)
        .padding(.leading, Metric.hiddenIssueIndent)
    }
    .buttonStyle(.row(minHeight: Metric.hiddenIssueRowHeight))
    .help(card.title)
    .draggable(containerItemID: card.id)
    .contextMenu { IssueMenuItems(gnome: gnome, target: card.id, surface: .contextMenu) }
    .issueAccessibility(card: card, gnome: gnome)
  }
}
