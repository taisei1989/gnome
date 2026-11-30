// Markdown checklists inside a description (`- [ ] item`). One parser, shared by the card progress
// badge, the panel's checkbox rendering and the toggle that edits the description text.
//
// MARK: Usage
//
//   // Card badge "2/3"
//   let progress = checklistProgress(task.description)
//   // Panel: render lines; a click on a checkbox rewrites the description through the store
//   for line in descriptionLines(task.description) { ... }
//   try await store.apply(.updateTask(id, TaskPatch(description: toggleChecklistItem(task.description, line: n))))

public import JSCompat

/// One line of a description, classified. `line` is the zero-based index into `split("\n")`.
public enum DescriptionLine: Hashable, Sendable {
  case text(line: Int, text: JSString)
  /// `indent` counts a tab as 4 columns; `text` is what follows the box (one leading space removed).
  case task(line: Int, indent: Int, checked: Bool, text: JSString)
}

/// `descriptionLines(description)`: splits on "\n" (a trailing "\r" is removed from each line) and
/// tracks fenced code blocks (``` or ~~~, closing fence at least as long, same character, nothing
/// after it): lines inside or on a fence are always `.text`. A task line matches
/// `^(\s*)(?:[-*+]|\d{1,9}[.)])\s+\[([ xX])\](?=\s|$)`.
public func descriptionLines(_ description: JSString) -> [DescriptionLine] {
  var open: (char: UInt16, length: Int)?
  return description.split("\n").enumerated().map { line, raw in
    var units = raw.units
    if units.last == 0x0D { units.removeLast() }  // replace(/\r$/, '')
    let text = JSString(units: units)
    let fence = fenceLine(units)
    if let current = open {
      if let fence, fence.char == current.char, fence.length >= current.length, fence.info.trim().isEmpty { open = nil }
      return .text(line: line, text: text)
    }
    if let fence, !(fence.char == 0x60 && fence.info.units.contains(0x60)) {
      open = (fence.char, fence.length)
      return .text(line: line, text: text)
    }
    guard let task = taskLine(units) else { return .text(line: line, text: text) }
    return .task(line: line, indent: task.indent, checked: task.checked, text: task.text)
  }
}

/// `FENCE_LINE = ^\s*(`{3,}|~{3,})(.*)$`: `.` does not match \n, \r, U+2028 or U+2029, and `$` is end-of-input only.
private func fenceLine(_ units: [UInt16]) -> (char: UInt16, length: Int, info: JSString)? {
  var i = 0
  while i < units.count, JSRegexClass.isSpace(units[i]) { i += 1 }
  guard i < units.count, units[i] == 0x60 || units[i] == 0x7E else { return nil }
  let char = units[i]
  var end = i
  while end < units.count, units[end] == char { end += 1 }
  guard end - i >= 3 else { return nil }
  let info = units[end...]
  guard !info.contains(where: { $0 == 0x0A || $0 == 0x0D || $0 == 0x2028 || $0 == 0x2029 }) else { return nil }
  return (char, end - i, JSString(units: info))
}

/// `TASK_LINE = ^(\s*)(?:[-*+]|\d{1,9}[.)])\s+\[([ xX])\](?=\s|$)`; returns the classified line and the length of
/// the match (`m[0].length`).
private func matchTaskLine(_ units: [UInt16]) -> (indent: Int, checked: Bool, matchLength: Int)? {
  var i = 0
  var indent = 0
  while i < units.count, JSRegexClass.isSpace(units[i]) {
    indent += units[i] == 0x09 ? 4 : 1
    i += 1
  }
  guard i < units.count else { return nil }
  switch units[i] {
  case 0x2D, 0x2A, 0x2B:
    i += 1
  default:
    var digits = 0
    while i < units.count, JSRegexClass.isDigit(units[i]) {
      digits += 1
      i += 1
    }
    guard digits >= 1, digits <= 9, i < units.count, units[i] == 0x2E || units[i] == 0x29 else { return nil }
    i += 1
  }
  var spaces = 0
  while i < units.count, JSRegexClass.isSpace(units[i]) {
    spaces += 1
    i += 1
  }
  guard spaces >= 1, i + 2 < units.count, units[i] == 0x5B, units[i + 2] == 0x5D else { return nil }
  let box = units[i + 1]
  guard box == 0x20 || box == 0x78 || box == 0x58 else { return nil }
  let end = i + 3
  guard end == units.count || JSRegexClass.isSpace(units[end]) else { return nil }
  return (indent, box != 0x20, end)
}

private func taskLine(_ units: [UInt16]) -> (indent: Int, checked: Bool, text: JSString)? {
  guard let match = matchTaskLine(units) else { return nil }
  var rest = units[match.matchLength...]
  if let first = rest.first, JSRegexClass.isSpace(first) { rest = rest.dropFirst() }  // replace(/^\s/, '')
  return (match.indent, match.checked, JSString(units: rest))
}

public struct ChecklistProgress: Hashable, Sendable {
  public let done: Int
  public let total: Int
}

/// `checklistProgress(description)`
public func checklistProgress(_ description: JSString) -> ChecklistProgress {
  var done = 0
  var total = 0
  for case .task(_, _, let checked, _) in descriptionLines(description) {
    total += 1
    if checked { done += 1 }
  }
  return ChecklistProgress(done: done, total: total)
}

/// `toggleChecklistItem(description, line)`: flips `[ ]` and `[x]`/`[X]` on that line only; any other
/// line (text, fenced, out of range) returns the description unchanged.
public func toggleChecklistItem(_ description: JSString, line: Int) -> JSString {
  let lines = descriptionLines(description)
  guard lines.indices.contains(line), case .task(_, _, let checked, _) = lines[line] else { return description }
  var rows = description.split("\n")
  var units = rows[line].units
  guard let match = matchTaskLine(units) else { return description }
  units[match.matchLength - 2] = checked ? 0x20 : 0x78
  rows[line] = JSString(units: units)
  return rows.joined(separator: "\n")
}
