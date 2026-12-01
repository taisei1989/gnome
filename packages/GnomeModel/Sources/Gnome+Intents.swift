// Board intents: each user verb is ONE method that builds ONE BoardCommand (store.apply is the only write path).
// Every surface (inspector, card context menu, Issue menu, drag, VoiceOver action, keyboard) reaches these through
// `Gnome.perform(_:on:)` or directly, so a rule (e.g. "same status = no-op", "split tags on [,、]") lives in exactly
// one place.
//
// Failure policy (reference `guarded`): the core's message verbatim as a toast; the inspector re-renders from the
// board, so a rejected edit visibly reverts.
//
// MARK: Usage
//
//   gnome.setStatus(card.id, .done)                                   // drag, Picker, context menu, a11y action
//   gnome.setPriority(card.id, .high)                                 // Picker, context menu, the palette (nil clears)
//   gnome.toggleChecklistItem(issue.id, line: row.line, text: row.text)
//   gnome.addSubIssue(under: issue.id, title: draft) { ok in if !ok, draftWasCleared { draft = typed } }
//   gnome.addComment(issue.id, draft) { ok in ... }                    // composer clears first, restores on failure

internal import GnomeIntegrations
internal import JSCompat
internal import TaskboardCore

extension Gnome {
  /// Blank by the reference's rule (JS `trim()`, which differs from Foundation's whitespace set): views use it to
  /// disable "send", close an empty add row, and skip empty submits, without ever touching `JSString`.
  public static func isBlank(_ text: String) -> Bool { JSString(text).trim().isEmpty }

  /// New-issue sheet "Create issue" / Cmd Return. Success: the sheet closes and the new issue is selected (the
  /// inspector opens). Selection is set from the RESULT id before the snapshot may have arrived; that is safe because
  /// the inspector presents only once `index` contains it (derived). Failure: toast, the sheet stays.
  public func createIssue(title: String, description: String, status: StatusID, priority: PriorityID? = nil) {
    guard services != nil else { return dismissSheet() }  // a fixture model creates nothing; the sheet just closes
    let sheetAtStart = sheet  // held strongly: an identity of a freed sheet could be reused by the next one
    write(
      .addTask(
        NewTask(
          title: JSString(title), description: JSString(description), status: status.core.id,
          priority: priority?.core.id)),
      success: { result in self.didCreate(result.task.map { IssueID($0.id) }, closing: sheetAtStart) })
  }

  /// The create succeeded: close the sheet that asked (only if it is still the open one) and select the new issue. The
  /// selection is set from the RESULT, which may beat the snapshot that contains the issue (or follow it): the inspector
  /// presents only once `index` has the id, and ids are never reused, so either order ends in the same state.
  func didCreate(_ id: IssueID?, closing sheetAtStart: Sheet?) {
    if let sheetAtStart { dismissSheet(ifCurrent: sheetAtStart.id) }
    if let id { open(id) }
  }

  /// Commit-on-blur title. Empty after trim: the core throws "title must not be empty": toast + revert.
  public func rename(_ id: IssueID, to title: String) {
    write(.updateTask(id.raw, TaskPatch(title: JSString(title))))
  }

  /// Commit-on-blur description (stored raw, not trimmed).
  public func setDescription(_ id: IssueID, _ text: String) {
    write(.updateTask(id.raw, TaskPatch(description: JSString(text))))
  }

  /// Checklist checkbox: saves immediately, applied to the FRESH description under the lock, guarded by the item text
  /// (`BoardCommand.toggleChecklistItem`). `then` lets the row drop its optimistic state.
  public func toggleChecklistItem(_ id: IssueID, line: Int, text: String, then: Completion? = nil) {
    write(.toggleChecklistItem(id.raw, line: line, expectedText: JSString(text)), then: then)
  }

  /// The single status entry point. Same status = no-op (no write, no updatedAt bump). Crossing Done records
  /// completed/reopened in the core (`BoardTask.moving`), whatever surface called this.
  public func setStatus(_ id: IssueID, _ status: StatusID) {
    guard let card = index.card(id), card.status != status else { return }
    if preview != nil { return movePreview(id, to: status) }  // fixture model: move the fixture card
    write(.updateTask(id.raw, .status(status.core)))
  }

  /// The single priority entry point (nil clears). Same priority = no-op (no write, no updatedAt bump). A fixture model
  /// re-marks its card instead of writing.
  public func setPriority(_ id: IssueID, _ priority: PriorityID?) {
    guard let card = index.card(id), card.priority != priority else { return }
    if preview != nil { return markPreview(id, priority: priority) }
    write(.updateTask(id.raw, .priority(priority?.core)))
  }

  /// Due editor (popover). nil clears. Date-only vs date+time is the `DueValue` shape, not a flag.
  public func setDue(_ id: IssueID, _ due: DueValue?) {
    write(.updateTask(id.raw, TaskPatch(due: due.map { .set($0.raw) } ?? .clear)))
  }

  /// Tag field Enter or ",": split on [,、], trim, drop empties; nothing left: no write (reference).
  public func addTags(_ id: IssueID, typed: String) {
    guard services != nil else { return }  // fixture model
    let tags = Gnome.splitTags(typed)
    guard !tags.isEmpty else { return }
    write(.updateTask(id.raw, TaskPatch(addTags: tags)))
  }

  /// `value.split(/[,、]/).map(trim).filter(Boolean)`, on UTF-16 units like the reference: a full-width "、" splits only
  /// here, at commit, so typing it while composing (IME) is never interrupted.
  static func splitTags(_ typed: String) -> [JSString] {
    var parts: [JSString] = []
    var current: [UInt16] = []
    for unit in typed.utf16 {
      if unit == 0x2C || unit == 0x3001 {
        parts.append(JSString(units: current))
        current = []
      } else {
        current.append(unit)
      }
    }
    parts.append(JSString(units: current))
    return parts.map { $0.trim() }.filter { !$0.isEmpty }
  }

  public func removeTag(_ id: IssueID, _ tag: String) {
    write(.updateTask(id.raw, TaskPatch(removeTags: [JSString(tag)])))
  }

  /// URL field Enter. Empty: ignored. Invalid: toast "Invalid link (only http/https URLs): ..." and `then(false)`
  /// (the text stays). Duplicate: still a write (updatedAt bumps) and `then(true)` (reference).
  public func addLink(_ id: IssueID, typed: String, then: @escaping Completion) {
    guard services != nil else { return then(false) }  // fixture model: nothing is written, the text stays
    let url = JSString(typed).trim()  // JS trim, never Foundation's
    guard !url.isEmpty else { return then(false) }
    write(.updateTask(id.raw, TaskPatch(addLinks: [url])), then: then)
  }

  /// The resolution attempt of the removed (task, url) is forgotten by the enricher itself when the next snapshot no
  /// longer lists the link (`LinkEnricher.consider`), so re-adding the same URL resolves it again (reference
  /// `remove-link`).
  public func removeLink(_ id: IssueID, url: String) {
    guard services != nil else { return }  // fixture model
    write(.updateTask(id.raw, TaskPatch(removeLinks: [JSString(url)])))
  }

  /// Sub-issue add row Enter: a Todo child of `parent`. Never navigates, never highlights (own write), never bumps
  /// the parent. A parent deleted meanwhile: "Task X not found" toast + `then(false)`.
  public func addSubIssue(under parent: IssueID, title: String, then: @escaping Completion) {
    guard services != nil else { return then(false) }  // fixture model
    guard !Gnome.isBlank(title) else { return then(false) }
    write(.addTask(NewTask(title: JSString(title), status: Status.todo.id, parent: parent.raw)), then: then)
  }

  /// Composer send (button or Cmd Return). Blank: nothing. The view clears its draft first; `then(false)` lets it
  /// restore the text if the box is still empty (reference `sendComment`).
  public func addComment(_ id: IssueID, _ body: String, then: @escaping Completion) {
    guard !JSString(body).trim().isEmpty else { return }
    write(.addComment(id.raw, body: JSString(body)), then: then)
  }

  /// Settings > 連携 "リンク情報を再取得": forget attempts, reset every link to pending (no updatedAt bump), toast
  /// "リンク情報を再取得しています". Resolution restarts from the resulting snapshot.
  public func refetchLinkTitles() {
    guard let services else { return }  // fixture model
    spawn {
      // The attempts are forgotten BEFORE the reset is written: the snapshot that follows the write is what re-enqueues
      // every link, and it must find nothing marked as tried.
      await services.enricher.forgetAttempts()
      self.attention.show(self.l10n.refetchingLinks)
      self.write(.resetLinkMeta)
    }
  }
}
