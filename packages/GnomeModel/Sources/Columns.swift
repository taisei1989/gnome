// The hidden columns and the List layout: what the Board draws as columns and as the "Hidden columns" panel, what the List
// draws as groups, and the intents behind them.
//
// A column is HIDDEN (`Preferences.hiddenColumns`, persisted; Canceled and Duplicate until the user chooses): the Board
// takes it out of its columns and lists it in the panel at the right end, one row per hidden status with its count; the List
// shows it as a group collapsed by default. Hiding is a view preference: it does not touch the issues, and a card dropped on
// a panel row moves to that status like a drop on a column (`Gnome.drop`).
//
// The status facet of the Filter menu narrows both: only the selected statuses' columns (and panel rows, and groups) are
// drawn. Filtering by a status never un-hides it.
//
// Expansion state is transient, like the search query: which panel rows list their issues (`expandedHiddenRows`) and which
// list groups are the opposite of their default (`listGroupOverrides`: a visible group is open, a hidden one collapsed).
// Hiding or showing a column resets its own group to the new default.
//
// MARK: Usage
//
//   ForEach(gnome.visibleStatuses) { ColumnView(status: $0) }                   // the columns
//   if let panel = gnome.hiddenPanel { HiddenColumnsPanel(panel: panel) }       // rows: status, count, isExpanded, cards
//   ForEach(gnome.listGroups) { group in ... group.isCollapsed ... }            // the List layout
//   gnome.perform(.hideColumn(.done)); gnome.setHiddenRowExpanded(.canceled, true)
//   gnome.perform(.setLayout(.list))

/// The "Hidden columns" panel of the Board: one row per hidden status, in column order.
nonisolated public struct HiddenPanelFacts: Equatable, Sendable {
  public struct Row: Identifiable, Equatable, Sendable {
    public let status: StatusID
    /// Every issue of the status that matches the filter (the Done age window's hidden ones included, like a column header).
    public let count: Int
    /// The row lists its issues under it.
    public let isExpanded: Bool
    /// The issues to list: what matches the filter less the Done age window's; empty unless `isExpanded`.
    public let cards: [CardFacts]
    /// The Done window's footer (only when expanded; only Done has one).
    public let footer: ColumnFooter?
    public var id: StatusID { status }
  }

  public let rows: [Row]
}

/// One status group of the List layout.
nonisolated public struct ListGroupFacts: Identifiable, Equatable, Sendable {
  public let status: StatusID
  /// Every issue of the status that matches the filter, the Done age window's hidden ones included (the header's count).
  public let count: Int
  /// The rows to list: what matches the filter less the Done age window's. Present even when the group is collapsed.
  public let cards: [CardFacts]
  /// The group shows only its header (the disclosure is closed).
  public let isCollapsed: Bool
  /// The status is a hidden column (its group started collapsed).
  public let isHidden: Bool
  /// The Done window's footer (only Done has one).
  public let footer: ColumnFooter?
  public var id: StatusID { status }
}

extension Gnome {
  // MARK: Derived

  /// The statuses the Board draws as columns: every status but the hidden ones, in column order, limited to the status
  /// facet when one is set.
  public var visibleStatuses: [StatusID] {
    let hidden = hiddenColumns
    let facet = filterSelection.statuses
    return StatusID.allCases.filter { !hidden.contains($0) && (facet.isEmpty || facet.contains($0)) }
  }

  /// The hidden statuses that are drawn (the panel's rows): in column order, limited to the status facet when one is set.
  public var hiddenStatuses: [StatusID] {
    let hidden = hiddenColumns
    let facet = filterSelection.statuses
    return StatusID.allCases.filter { hidden.contains($0) && (facet.isEmpty || facet.contains($0)) }
  }

  /// The Board's "Hidden columns" panel; nil when there is no hidden status to list (none hidden, or the status facet
  /// leaves none).
  public var hiddenPanel: HiddenPanelFacts? {
    let statuses = hiddenStatuses
    guard !statuses.isEmpty else { return nil }
    let filter = self.filter
    let expanded = expandedHiddenRows
    return HiddenPanelFacts(
      rows: statuses.map { status in
        let column = index.column(status, matching: filter)
        let isExpanded = expanded.contains(status)
        return HiddenPanelFacts.Row(
          status: status, count: column.count, isExpanded: isExpanded, cards: isExpanded ? column.cards : [],
          footer: isExpanded ? footer(of: column) : nil)
      })
  }

  /// The List layout: the visible statuses' groups in column order, then the hidden ones' (collapsed by default). A status
  /// with no issue (after the filter) has no group.
  public var listGroups: [ListGroupFacts] {
    let filter = self.filter
    let hidden = hiddenColumns
    return (visibleStatuses + hiddenStatuses).compactMap { status in
      let column = index.column(status, matching: filter)
      guard column.count > 0 else { return nil }
      return ListGroupFacts(
        status: status, count: column.count, cards: column.cards,
        isCollapsed: isListGroupCollapsed(status), isHidden: hidden.contains(status), footer: footer(of: column))
    }
  }

  /// Whether `status`'s list group shows only its header: a hidden status by default, flipped by the user.
  public func isListGroupCollapsed(_ status: StatusID) -> Bool {
    hiddenColumns.contains(status) != listGroupOverrides.contains(status)
  }

  // MARK: Intents

  /// Hides a column: it leaves the board for the panel and its list group collapses. Idempotent.
  public func hideColumn(_ status: StatusID) {
    guard !hiddenColumns.contains(status) else { return }
    preferences.setHidden(status, true)
    resetGroupState(of: status)
  }

  /// Shows a hidden column again: it returns to the board and its list group opens. Idempotent.
  public func showColumn(_ status: StatusID) {
    guard hiddenColumns.contains(status) else { return }
    preferences.setHidden(status, false)
    resetGroupState(of: status)
  }

  /// A panel row lists its issues under it (or stops). Idempotent.
  public func setHiddenRowExpanded(_ status: StatusID, _ expanded: Bool) {
    guard expanded != expandedHiddenRows.contains(status) else { return }
    if expanded {
      expandedHiddenRows.insert(status)
    } else {
      expandedHiddenRows.remove(status)
    }
  }

  /// A list group's disclosure. Idempotent.
  public func setListGroupCollapsed(_ status: StatusID, _ collapsed: Bool) {
    guard collapsed != isListGroupCollapsed(status) else { return }
    if collapsed != hiddenColumns.contains(status) {
      listGroupOverrides.insert(status)
    } else {
      listGroupOverrides.remove(status)
    }
  }

  /// Board or List. Idempotent: the same layout writes nothing.
  public func setLayout(_ layout: BoardLayout) { preferences.setLayout(layout) }

  /// A status that changes between hidden and visible starts its row closed and its group at the new default.
  private func resetGroupState(of status: StatusID) {
    if expandedHiddenRows.contains(status) { expandedHiddenRows.remove(status) }
    if listGroupOverrides.contains(status) { listGroupOverrides.remove(status) }
  }
}
