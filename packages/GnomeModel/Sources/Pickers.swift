// The status and priority palettes (the Linear command palette): one search field over a list of rows, each a glyph, a
// name, a checkmark on the current value and a trailing shortcut digit. Opened by `AppCommand.changeStatus` /
// `.changePriority` (bare `s` / `p`, the Issue menu, the context menu); every surface that picks goes through the same
// intents as the rest of the app (`setStatus`, `setPriority`), so a rule lives in one place (rule A7).
//
// The palette is bound to model state (rule U3): `Gnome.picker` holds the kind, the target issues, the search text and the
// highlighted row. Typing filters the rows by name in either language; a digit picks that row at once (the digit is the
// row's own, whatever the search text says: no name contains one); up and down move the highlight (it stops at the ends);
// Return picks it; Escape closes the layer (`Gnome.dismissTopLayer`); a click picks a row.
//
// MARK: Usage
//
//   gnome.perform(.changeStatus)                              // `s`, the Issue menu
//   guard let facts = gnome.pickerFacts else { return }       // PickerFacts: placeholder, search, rows
//   TextField(facts.placeholder, text: Binding(get: { facts.search }, set: { gnome.setPickerSearch($0) }))
//   ForEach(facts.rows) { row in Button { gnome.pick(row.value) } label: { ... row.label, row.digit ... } }
//   .onKeyPress(.downArrow) { gnome.movePickerHighlight(by: 1); return .handled }
//   .onKeyPress(.return) { gnome.pickHighlighted(); return .handled }
//   .onKeyPress { press in press.characters.first.flatMap { $0.wholeNumberValue }.map { gnome.pickByDigit($0) } ... }

internal import JSCompat

/// Which property the palette changes.
nonisolated public enum PickerKind: Hashable, Sendable {
  case status, priority
}

/// A row's value: a status, or a priority (`nil` is "No priority").
nonisolated public enum PickerValue: Hashable, Sendable {
  case status(StatusID)
  case priority(PriorityID?)
}

/// The open palette (the model's state; `Gnome.pickerFacts` is what a view draws).
nonisolated public struct PickerRequest: Hashable, Sendable {
  public let kind: PickerKind
  /// The issues the pick applies to (never empty while the palette is open).
  public let targets: [IssueID]
  /// The search field's text.
  public internal(set) var search = ""
  /// An index into the rows the search leaves (clamped when it is read).
  public internal(set) var highlight = 0
}

/// One row of the palette.
nonisolated public struct PickerRow: Identifiable, Hashable, Sendable {
  public let value: PickerValue
  /// The status or priority name in the active language.
  public let label: String
  /// The trailing digit: statuses 1-7 in column order; priorities 0 (No priority) and 1 (Urgent) to 4 (Low).
  public let digit: Int
  /// Every target already has this value (the checkmark).
  public let isCurrent: Bool
  public let isHighlighted: Bool
  /// `High, 2, current`: the VoiceOver label.
  public let accessibilityLabel: String
  public var id: PickerValue { value }
}

/// What the palette draws.
nonisolated public struct PickerFacts: Equatable, Sendable {
  public let kind: PickerKind
  /// `Change status...` / `Change priority...`.
  public let placeholder: String
  public let search: String
  /// The rows the search leaves, in order; empty when nothing matches.
  public let rows: [PickerRow]
  /// What to say when `rows` is empty (`一致する項目がありません`).
  public let emptyText: String
}

extension Gnome {
  // MARK: Facts

  /// The palette as a view draws it; nil while it is closed.
  public var pickerFacts: PickerFacts? {
    guard let picker else { return nil }
    let rows = pickerRows(for: picker)
    return PickerFacts(
      kind: picker.kind, placeholder: l10n.pickerPlaceholder(picker.kind), search: picker.search, rows: rows,
      emptyText: l10n.pickerNoResults)
  }

  /// Every value of a kind in palette order, with its digit: the statuses in column order (1-7), No priority (0) and then
  /// the priorities in order of importance (1-4).
  private func pickerValues(_ kind: PickerKind) -> [(value: PickerValue, digit: Int)] {
    switch kind {
    case .status:
      return StatusID.allCases.enumerated().map { (PickerValue.status($0.element), $0.offset + 1) }
    case .priority:
      return [(PickerValue.priority(nil), 0)] + PriorityID.allCases.map { (PickerValue.priority($0), $0.shortcutDigit) }
    }
  }

  private func label(of value: PickerValue, in l10n: L10n) -> String {
    switch value {
    case .status(let status): l10n.status(status)
    case .priority(let priority): l10n.priority(priority)
    }
  }

  /// Whether every target of `request` already holds `value`.
  private func isCurrent(_ value: PickerValue, for request: PickerRequest) -> Bool {
    request.targets.allSatisfy { id in
      guard let card = index.card(id) else { return false }
      switch value {
      case .status(let status): return card.status == status
      case .priority(let priority): return card.priority == priority
      }
    }
  }

  /// The rows the search leaves (all of them for a blank search). A row matches when the trimmed, lowercased search is
  /// part of its name in EITHER language, so `bug` and `進行` both find In Progress. JS `trim()` / `toLowerCase()`, like
  /// every search in the app.
  private func pickerRows(for request: PickerRequest) -> [PickerRow] {
    let language = l10n
    let query = JSString(request.search).trim().toLowerCase()
    let names = AppLanguage.allCases.map { L10n($0) }
    let matching = pickerValues(request.kind).filter { entry in
      query.isEmpty
        || names.contains { JSString(label(of: entry.value, in: $0)).toLowerCase().includes(query) }
    }
    let highlighted = matching.isEmpty ? 0 : min(max(request.highlight, 0), matching.count - 1)
    return matching.enumerated().map { position, entry in
      let name = label(of: entry.value, in: language)
      let current = isCurrent(entry.value, for: request)
      return PickerRow(
        value: entry.value, label: name, digit: entry.digit, isCurrent: current, isHighlighted: position == highlighted,
        accessibilityLabel: language.pickerRow(label: name, digit: entry.digit, isCurrent: current))
    }
  }

  // MARK: Intents

  /// Opens the palette for the issues that exist (`AppCommand.changeStatus` / `.changePriority` pass the selection or the
  /// context menu's card). Never over a sheet or the delete confirmation, and not twice; the highlight starts on the
  /// current value, else the first row.
  public func presentPicker(_ kind: PickerKind, for ids: [IssueID]) {
    let targets = ids.filter { index.hasIssue($0) }
    guard !targets.isEmpty, sheet == nil, deleteRequest == nil, picker == nil else { return }
    var request = PickerRequest(kind: kind, targets: targets)
    request.highlight = pickerRows(for: request).firstIndex(where: \.isCurrent) ?? 0
    picker = request
  }

  /// The search field's text. The highlight goes back to the first row of what is left. Idempotent.
  public func setPickerSearch(_ text: String) {
    guard var request = picker, request.search != text else { return }
    request.search = text
    request.highlight = 0
    picker = request
  }

  /// Up (-1) and down (+1): moves the highlight, stopping at the first and the last row.
  public func movePickerHighlight(by delta: Int) {
    guard var request = picker else { return }
    let rows = pickerRows(for: request)
    guard !rows.isEmpty else { return }
    let current = rows.firstIndex(where: \.isHighlighted) ?? 0
    let next = min(max(current + delta, 0), rows.count - 1)
    guard next != request.highlight else { return }
    request.highlight = next
    picker = request
  }

  /// Return: picks the highlighted row. Nothing to pick (no row matches): the palette stays.
  public func pickHighlighted() {
    guard let picker, let row = pickerRows(for: picker).first(where: \.isHighlighted) else { return }
    pick(row.value)
  }

  /// A click, Return or a digit: applies `value` to every target through the same intent as every other surface, then closes
  /// the palette. A value of the other kind is ignored.
  public func pick(_ value: PickerValue) {
    guard let picker else { return }
    switch (picker.kind, value) {
    case (.status, .status(let status)):
      for id in picker.targets { setStatus(id, status) }
    case (.priority, .priority(let priority)):
      for id in picker.targets { setPriority(id, priority) }
    default:
      return
    }
    self.picker = nil
  }

  /// A typed digit: picks the row that shows it (statuses 1-7, priorities 0-4), whatever the search says. True when a row was
  /// picked (the key is consumed), false for a digit no row has.
  @discardableResult
  public func pickByDigit(_ digit: Int) -> Bool {
    guard let picker, let entry = pickerValues(picker.kind).first(where: { $0.digit == digit }) else { return false }
    pick(entry.value)
    return true
  }

  /// Escape, a click outside: closes the palette. Idempotent.
  public func dismissPicker() {
    if picker != nil { picker = nil }
  }

  /// `receive`: an issue the palette acts on may be deleted by another writer. The palette drops it, and closes when none
  /// is left.
  func reconcilePicker() {
    guard let request = picker else { return }
    let remaining = request.targets.filter { index.hasIssue($0) }
    guard remaining != request.targets else { return }
    if remaining.isEmpty {
      picker = nil
    } else {
      var next = PickerRequest(kind: request.kind, targets: remaining)
      next.search = request.search
      next.highlight = request.highlight
      picker = next
    }
  }
}
