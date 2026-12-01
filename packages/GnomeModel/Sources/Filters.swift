// The Filter menu: what is selected (`Gnome.filterSelection`), the intents that change it and the facts the toolbar
// control and the active-filter bar draw. Four facets (Status, Priority, Labels, Created date): the values inside one
// facet are ORed, the facets and the search query are ANDed. Transient, like the query: a launch starts unfiltered.
//
// Every intent is idempotent (rule M3): a menu item sets "selected" rather than toggling, so a `Toggle`'s binding and a
// repeated call end in the same state. A label that leaves the board is dropped from the facet by `Gnome.receive`.
//
// MARK: Usage
//
//   let facts = gnome.filterFacts
//   ForEach(facts.statuses) { option in
//     Toggle(isOn: Binding(get: { option.isSelected }, set: { gnome.setStatusFilter(option.status, selected: $0) })) {
//       Label { Text(verbatim: option.label) } icon: { option.status.glyph.menuImage } } }
//   ForEach(facts.presets) { Button(...) { gnome.setCreatedPreset($0.preset) } }      // single choice
//   gnome.setCreatedRange(from: LocalDay(year: 2026, month: 11, day: 1), to: nil)     // the popover's Apply
//   ForEach(facts.chips) { chip in Chip { Text(verbatim: chip.text) } remove: { gnome.perform(.clearFilter(chip.facet)) } }
//   gnome.perform(.clearFilters)                                                        // the bar's "クリア"

// MARK: - Facts

/// One chip of the active-filter bar: a facet that has a value, as text. `text` is `title: value` (`ステータス: 未着手, 進行中`).
nonisolated public struct FilterChip: Identifiable, Hashable, Sendable {
  public let facet: FilterFacet
  /// The facet's name (`ステータス`).
  public let title: String
  /// What is selected, comma separated (`未着手, 進行中`), or the preset / range of the Created facet.
  public let value: String
  public var text: String { title + ": " + value }
  /// The chip's x (`ステータスの絞り込みを解除`): VoiceOver and tooltip.
  public let clearLabel: String
  public var id: FilterFacet { facet }
}

/// Everything the Filter menu and the active-filter bar draw, in menu order.
nonisolated public struct FilterFacts: Equatable, Sendable {
  public struct StatusOption: Identifiable, Hashable, Sendable {
    public let status: StatusID
    public let label: String
    public let isSelected: Bool
    public var id: StatusID { status }
  }

  public struct PriorityOption: Identifiable, Hashable, Sendable {
    /// nil = "No priority".
    public let priority: PriorityID?
    public let label: String
    public let isSelected: Bool
    public var id: String { priority?.persistentID ?? "none" }
  }

  public struct LabelRow: Identifiable, Hashable, Sendable {
    public let option: LabelOption
    public let isSelected: Bool
    public var id: TagKey { option.key }
  }

  public struct PresetOption: Identifiable, Hashable, Sendable {
    public let preset: CreatedPreset
    public let label: String
    public let isSelected: Bool
    public var id: CreatedPreset { preset }
  }

  /// All seven statuses, in column order (a hidden column can be filtered on too).
  public let statuses: [StatusOption]
  /// No priority, Urgent, High, Medium, Low.
  public let priorities: [PriorityOption]
  /// Every label on the board (count descending), empty when the board has none (`L10n.noLabels`).
  public let labels: [LabelRow]
  /// The six presets (single choice).
  public let presets: [PresetOption]
  /// The custom range's current ends, for the popover's two pickers; both nil unless a custom range is active.
  public let customFrom: LocalDay?
  public let customTo: LocalDay?
  /// True while a custom range (not a preset) is the Created facet's value.
  public let isCustomRange: Bool
  /// One chip per active facet, in menu order. Empty = unfiltered.
  public let chips: [FilterChip]

  /// Any facet at all (the bar is shown, the toolbar control is highlighted).
  public var isActive: Bool { !chips.isEmpty }
}

// MARK: - State and intents

extension Gnome {
  /// Selects or deselects one status. Idempotent.
  public func setStatusFilter(_ status: StatusID, selected: Bool) {
    var next = filterSelection.statuses
    if selected { next.insert(status) } else { next.remove(status) }
    if next != filterSelection.statuses { filterSelection.statuses = next }
  }

  /// Selects or deselects one priority (`nil` is "No priority"). Idempotent.
  public func setPriorityFilter(_ priority: PriorityID?, selected: Bool) {
    var next = filterSelection.priorities
    if selected { next.insert(priority) } else { next.remove(priority) }
    if next != filterSelection.priorities { filterSelection.priorities = next }
  }

  /// Selects or deselects one label (`LabelOption.key`). Idempotent. A label that is not on the board cannot be selected.
  public func setLabelFilter(_ label: TagKey, selected: Bool) {
    var next = filterSelection.labels
    if selected {
      guard index.hasTag(label) else { return }
      next.insert(label)
    } else {
      next.remove(label)
    }
    if next != filterSelection.labels { filterSelection.labels = next }
  }

  /// The Created facet as a preset (single choice); nil clears it. Idempotent.
  public func setCreatedPreset(_ preset: CreatedPreset?) {
    let next = preset.map(CreatedFilter.preset)
    if next != filterSelection.created { filterSelection.created = next }
  }

  /// The Created facet as a custom range of local days, both ends inclusive, either open. Both nil clears the facet; ends in
  /// the wrong order are put right (the earlier day is the start). Idempotent.
  public func setCreatedRange(from: LocalDay?, to: LocalDay?) {
    let next: CreatedFilter?
    switch (from, to) {
    case (nil, nil): next = nil
    case (let from?, let to?) where to < from: next = .range(from: to, to: from)
    default: next = .range(from: from, to: to)
    }
    if next != filterSelection.created { filterSelection.created = next }
  }

  /// Clears one facet. Idempotent.
  public func clearFilter(_ facet: FilterFacet) {
    guard filterSelection.isActive(facet) else { return }
    filterSelection.clear(facet)
  }

  /// Clears every facet (not the search query). Idempotent.
  public func clearFilters() {
    guard filterSelection.isActive else { return }
    filterSelection = FilterSelection()
  }

  /// The facts of the Filter menu and the active-filter bar, in the active language.
  public var filterFacts: FilterFacts {
    let l10n = self.l10n
    let selection = filterSelection
    let labels = index.labelOptions
    let statuses = StatusID.allCases.map {
      FilterFacts.StatusOption(status: $0, label: l10n.status($0), isSelected: selection.statuses.contains($0))
    }
    let priorityChoices: [PriorityID?] = [nil] + PriorityID.allCases.map { Optional($0) }
    let priorities = priorityChoices.map {
      FilterFacts.PriorityOption(priority: $0, label: l10n.priority($0), isSelected: selection.priorities.contains($0))
    }
    let labelRows = labels.map { FilterFacts.LabelRow(option: $0, isSelected: selection.labels.contains($0.key)) }
    var activePreset: CreatedPreset?
    var customFrom: LocalDay?
    var customTo: LocalDay?
    switch selection.created {
    case .preset(let preset)?: activePreset = preset
    case .range(let from, let to)?:
      customFrom = from
      customTo = to
    case nil: break
    }
    let presets = CreatedPreset.allCases.map {
      FilterFacts.PresetOption(preset: $0, label: l10n.createdPreset($0), isSelected: $0 == activePreset)
    }

    var chips: [FilterChip] = []
    func chip(_ facet: FilterFacet, _ value: String) {
      chips.append(
        FilterChip(
          facet: facet, title: l10n.filterFacet(facet), value: value, clearLabel: l10n.clearFilter(facet)))
    }
    if !selection.statuses.isEmpty {
      chip(.status, statuses.filter(\.isSelected).map(\.label).joined(separator: ", "))
    }
    if !selection.priorities.isEmpty {
      chip(.priority, priorities.filter(\.isSelected).map(\.label).joined(separator: ", "))
    }
    if !selection.labels.isEmpty {
      // Board order first (count descending); a selected label the board no longer lists cannot linger (`receive` drops it).
      chip(.label, labelRows.filter(\.isSelected).map(\.option.label).joined(separator: ", "))
    }
    switch selection.created {
    case .preset(let preset)?: chip(.created, l10n.createdPreset(preset))
    case .range(let from, let to)?: chip(.created, l10n.createdRange(from: from, to: to))
    case nil: break
    }
    return FilterFacts(
      statuses: statuses, priorities: priorities, labels: labelRows, presets: presets, customFrom: customFrom,
      customTo: customTo, isCustomRange: customFrom != nil || customTo != nil, chips: chips)
  }
}
