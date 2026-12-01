// The Filter menu and the active-filter bar (docs/adr/0002-ui-map.md rows 9a and 9b). Four facets (Status, Priority,
// Labels, Created date), values inside a facet ORed, facets ANDed; everything the views draw is `Gnome.filterFacts` and every
// write is a `Gnome` intent (`set...Filter`, `setCreatedPreset`, `setCreatedRange`) or a table command (`.clearFilter`,
// `.clearFilters`). The state is the model's and transient, like the search query.
//
//   toolbar:  [Filter v]  ->  Status > / Priority > / Labels > / Created > (Custom range... opens a popover)
//   bar:      [ステータス: Todo, In Progress x] [優先度: Urgent x] [作成日: 過去1週間 x]            クリア
//
// A chip's body is a `Menu` with the same items as its facet's submenu (`FacetItems`), so a click reopens that facet; its x
// clears it. The Created facet's "Custom range..." is a `.popover` bound to view-local `@State` that holds no domain data
// (rule U3): the toolbar button and the Created chip each own one, so it opens under whichever asked.
//
// MARK: Usage
//
//   ToolbarItem(placement: .navigation) { FilterMenuButton() }     // Board.swift
//   if gnome.filterSelection.isActive { FilterBar() }              // BoardContent

import GnomeDesign
import GnomeModel
import SwiftUI

// MARK: - Toolbar menu

/// The toolbar's Filter control: a `Menu` of the four facets, filled when any facet is set.
struct FilterMenuButton: View {
  @Environment(Gnome.self) private var gnome
  @State private var editingRange = false

  var body: some View {
    let l10n = gnome.l10n
    let facts = gnome.filterFacts
    Menu {
      ForEach(FilterFacet.allCases) { facet in
        Menu(l10n.filterFacet(facet)) {
          FacetItems(facet: facet, facts: facts) { editingRange = true }
        }
      }
      if facts.isActive {
        Divider()
        CommandButton(gnome: gnome, command: .clearFilters)
      }
    } label: {
      Label {
        Text(verbatim: l10n.filter)
      } icon: {
        Image(systemName: facts.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
      }
    }
    // Titled like the New issue button: a person looking for Linear's Filter finds the word, not an unlabelled symbol.
    .labelStyle(.titleAndIcon)
    .menuIndicator(.hidden)
    .help(l10n.filter)
    .popover(isPresented: $editingRange, arrowEdge: .bottom) {
      CustomRangeEditor(facts: facts, clock: gnome.clock, isPresented: $editingRange)
    }
  }
}

/// The items of one facet: toggles with checkmarks (glyphs and dots as menu images), or the Created presets and
/// "Custom range...". One view for the toolbar submenu and the chip's menu, so they cannot differ.
struct FacetItems: View {
  @Environment(Gnome.self) private var gnome
  let facet: FilterFacet
  let facts: FilterFacts
  /// "Custom range...": the caller shows its popover.
  let editRange: () -> Void

  var body: some View {
    switch facet {
    case .status:
      ForEach(facts.statuses) { option in
        Toggle(isOn: Binding(get: { option.isSelected }, set: { gnome.setStatusFilter(option.status, selected: $0) })) {
          Label {
            Text(verbatim: option.label)
          } icon: {
            option.status.glyph.menuImage
          }
        }
      }
    case .priority:
      ForEach(facts.priorities) { option in
        Toggle(
          isOn: Binding(get: { option.isSelected }, set: { gnome.setPriorityFilter(option.priority, selected: $0) })
        ) {
          Label {
            Text(verbatim: option.label)
          } icon: {
            PriorityID.glyph(of: option.priority).menuImage
          }
        }
      }
    case .label:
      if facts.labels.isEmpty {
        Text(verbatim: gnome.l10n.noLabels)
      } else {
        ForEach(facts.labels) { row in
          Toggle(
            isOn: Binding(
              get: { row.isSelected }, set: { gnome.setLabelFilter(row.option.key, selected: $0) })
          ) {
            Label {
              Text(verbatim: row.option.label)
            } icon: {
              TagDot.menuImage(index: row.option.paletteIndex)
            }
          }
        }
      }
    case .created:
      // A preset is a single choice: choosing the active one again clears the facet.
      ForEach(facts.presets) { option in
        Toggle(
          isOn: Binding(
            get: { option.isSelected }, set: { gnome.setCreatedPreset($0 ? option.preset : nil) })
        ) {
          Text(verbatim: option.label)
        }
      }
      Divider()
      Toggle(isOn: Binding(get: { facts.isCustomRange }, set: { _ in editRange() })) {
        Text(verbatim: gnome.l10n.customRange)
      }
    }
  }
}

// MARK: - Custom range

/// "Custom range...": two optional local days (each a checkbox and a native date field), both ends inclusive. Apply writes
/// `setCreatedRange(from:to:)`; Cancel discards. The drafts are view state (rule U3): nothing is written until Apply.
struct CustomRangeEditor: View {
  @Environment(Gnome.self) private var gnome
  @Binding var isPresented: Bool
  @State private var fromEnabled: Bool
  @State private var toEnabled: Bool
  @State private var from: Date
  @State private var to: Date

  /// The drafts start from the ends the facet holds now, and from today where an end is open.
  init(facts: FilterFacts, clock: LocalClock, isPresented: Binding<Bool>) {
    _isPresented = isPresented
    _fromEnabled = State(initialValue: facts.customFrom != nil)
    _toEnabled = State(initialValue: facts.customTo != nil)
    _from = State(initialValue: clock.date(facts.customFrom ?? clock.today))
    _to = State(initialValue: clock.date(facts.customTo ?? clock.today))
  }

  var body: some View {
    let l10n = gnome.l10n
    VStack(alignment: .leading, spacing: 12) {
      endRow(l10n.rangeFrom, enabled: $fromEnabled, date: $from)
      endRow(l10n.rangeTo, enabled: $toEnabled, date: $to)
      HStack {
        Spacer(minLength: 0)
        Button(l10n.cancel, role: .cancel) { isPresented = false }.keyboardShortcut(.cancelAction)
        Button(l10n.apply) { apply() }
          .buttonStyle(.borderedProminent)
          .keyboardShortcut(.defaultAction)
          .disabled(!fromEnabled && !toEnabled)
      }
    }
    .padding(16)
    .frame(width: Metric.customRangeWidth)
    .environment(\.locale, gnome.locale)
  }

  private func endRow(_ title: String, enabled: Binding<Bool>, date: Binding<Date>) -> some View {
    HStack(spacing: 8) {
      Toggle(isOn: enabled) { Text(verbatim: title) }.toggleStyle(.checkbox)
      Spacer(minLength: 0)
      DatePicker(selection: date, displayedComponents: .date) { Text(verbatim: title) }
        .datePickerStyle(.compact).labelsHidden()
        .disabled(!enabled.wrappedValue)
    }
  }

  private func apply() {
    gnome.setCreatedRange(
      from: fromEnabled ? gnome.clock.day(of: from) : nil, to: toEnabled ? gnome.clock.day(of: to) : nil)
    isPresented = false
  }
}

// MARK: - Active-filter bar

/// The slim row under the toolbar while any facet is set: one chip per facet, a trailing "クリア".
struct FilterBar: View {
  @Environment(Gnome.self) private var gnome

  var body: some View {
    let facts = gnome.filterFacts
    HStack(alignment: .top, spacing: Metric.filterBarGap) {
      FlowLayout(spacing: Metric.filterBarGap) {
        ForEach(facts.chips) { chip in FilterChipView(chip: chip, facts: facts) }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      // The link button is 26 pt tall, the chips 22: the negative padding centres it on the first row.
      CommandButton(gnome: gnome, command: .clearFilters).buttonStyle(.inlineLink)
        .padding(.vertical, -(Metric.inlineLinkHeight - Metric.chipHeight) / 2)
    }
    .padding(Metric.filterBarInsets)
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text(verbatim: gnome.l10n.activeFilters))
  }
}

/// One facet's chip: its body reopens the facet's menu, its x clears the facet.
struct FilterChipView: View {
  @Environment(Gnome.self) private var gnome
  let chip: FilterChip
  let facts: FilterFacts
  @State private var editingRange = false

  var body: some View {
    Chip(removeLabel: chip.clearLabel, maxWidth: Metric.filterChipMaxWidth) {
      Menu {
        FacetItems(facet: chip.facet, facts: facts) { editingRange = true }
      } label: {
        Text(verbatim: chip.text).textRole(.chip).foregroundStyle(GnomeColor.muted.color)
      }
      // A plain button label: the chip draws the border, the text and the tint are the chip's.
      .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
      .help(chip.text)
      .popover(isPresented: $editingRange, arrowEdge: .bottom) {
        CustomRangeEditor(facts: facts, clock: gnome.clock, isPresented: $editingRange)
      }
    } remove: {
      gnome.perform(.clearFilter(chip.facet))
    }
  }
}
