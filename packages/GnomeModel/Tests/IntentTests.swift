// Intents against a real `TaskboardStore` on a sandbox: each user verb builds ONE command, failures toast the core's message
// verbatim, and the board changes only through `store.apply` (the model never adopts a command result).

import Foundation
import JSCompat
import Synchronization
import TaskboardCore
import TaskboardStore
import Testing

@testable import GnomeModel

@MainActor
@Suite("Intents")
struct IntentTests {
  @Test func aStaleChecklistClickChangesNothingAndToastsTheMessage() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    let id = try await harness.seed("Plan", description: "- [ ] write tests\n- [ ] ship")
    try await harness.sync()
    let before = try await harness.task(id)

    // the user saw "write", an agent has since reworded the item to "write tests"
    let written = await harness.completion {
      harness.gnome.toggleChecklistItem(IssueID(text: id), line: 0, text: "write", then: $0)
    }
    #expect(written == false)
    let message = TaskboardError.checklistItemChanged(task: JSString(id), line: 0).message.string
    #expect(harness.gnome.attention.toast?.text == message)
    #expect(try await harness.task(id) == before)  // description and updatedAt untouched
  }

  @Test func aMatchingChecklistClickTogglesOnlyThatLine() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    let id = try await harness.seed("Plan", description: "- [ ] write tests\n- [ ] ship")
    try await harness.sync()
    let written = await harness.completion {
      harness.gnome.toggleChecklistItem(IssueID(text: id), line: 1, text: "ship", then: $0)
    }
    #expect(written)
    #expect(try await harness.task(id)?.description == "- [ ] write tests\n- [x] ship")
    #expect(harness.gnome.attention.toast == nil)
    // the model did not adopt the result: it still shows the old board until a snapshot arrives
    #expect(harness.gnome.index.card(IssueID(text: id))?.checklist == ChecklistFraction(done: 0, total: 2))
    try await harness.sync()
    #expect(harness.gnome.index.card(IssueID(text: id))?.checklist == ChecklistFraction(done: 1, total: 2))
  }

  @Test func tagsAreSplitOnCommaAndIdeographicCommaAtCommit() async throws {
    #expect(Gnome.splitTags("a, b、c,,  d ").map(\.string) == ["a", "b", "c", "d"])
    #expect(Gnome.splitTags(" , 、 ").isEmpty)
    // JS trim strips the BOM; Foundation's does not
    #expect(Gnome.splitTags("\u{FEFF}x\u{FEFF}").map(\.string) == ["x"])

    let harness = try Harness()
    defer { harness.finish() }
    let id = try await harness.seed("Tags", tags: ["Bug"])
    harness.gnome.addTags(IssueID(text: id), typed: "bug, Docs、 mcp ")
    let wrote = await waitForBoard(harness) { $0.task(id: JSString(id))?.tags.count == 3 }
    #expect(wrote)
    // case-insensitive, first spelling
    #expect(try await harness.task(id)?.tags.map(\.string) == ["Bug", "Docs", "mcp"])

    harness.gnome.removeTag(IssueID(text: id), "docs")
    let removed = await waitForBoard(harness) { $0.task(id: JSString(id))?.tags.count == 2 }
    #expect(removed)
  }

  @Test func linksAreNormalizedInvalidOnesToastAndKeepTheText() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    let id = try await harness.seed("Links")
    let target = IssueID(text: id)

    let added = await harness.completion { harness.gnome.addLink(target, typed: "  https://example.com  ", then: $0) }
    #expect(added)
    #expect(try await harness.task(id)?.links.map(\.url.href.string) == ["https://example.com/"])

    let invalid = await harness.completion { harness.gnome.addLink(target, typed: "ftp://example.com/x", then: $0) }
    #expect(invalid == false)
    #expect(harness.gnome.attention.toast?.text == "Invalid link (only http/https URLs): ftp://example.com/x")

    // empty: ignored, the text stays
    let empty = await harness.completion { harness.gnome.addLink(target, typed: "   ", then: $0) }
    #expect(empty == false)

    // a duplicate is still a write (reference): it reports success so the field clears
    let duplicate = await harness.completion { harness.gnome.addLink(target, typed: "https://example.com", then: $0) }
    #expect(duplicate)
    #expect(try await harness.task(id)?.links.count == 1)

    harness.gnome.removeLink(target, url: "https://example.com/")
    let removed = await waitForBoard(harness) { $0.task(id: JSString(id))?.links.isEmpty == true }
    #expect(removed)
  }

  @Test func aSubIssueIsATodoChildAndNeverBumpsTheParent() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    let parent = try await harness.seed("Parent", status: .inProgress)
    let parentBefore = try await harness.task(parent)
    let added = await harness.completion {
      harness.gnome.addSubIssue(under: IssueID(text: parent), title: "  Child  ", then: $0)
    }
    #expect(added)
    let board = try await harness.board()
    let child = board.tasks.first { $0.parent?.raw.string == parent }
    #expect(child?.title.value == "Child")
    #expect(child?.status == .todo)
    #expect(board.task(id: JSString(parent))?.updatedAt == parentBefore?.updatedAt)
    try await harness.sync()
    harness.gnome.open(IssueID(text: parent))
    #expect(harness.gnome.inspector?.subIssues.map(\.title) == ["Child"])
    #expect(harness.gnome.inspector?.subIssueProgress == ChecklistFraction(done: 0, total: 1))

    // blank: nothing is written and the draft stays
    let blank = await harness.completion {
      harness.gnome.addSubIssue(under: IssueID(text: parent), title: " ", then: $0)
    }
    #expect(blank == false)
    #expect(harness.gnome.attention.toast == nil)

    // a parent deleted meanwhile: the core's message, the typed title can be restored
    let orphan = await harness.completion {
      harness.gnome.addSubIssue(under: IssueID(text: "TB-99"), title: "Lost", then: $0)
    }
    #expect(orphan == false)
    #expect(harness.gnome.attention.toast?.text == "Task TB-99 not found")
  }

  @Test func aCommentBumpsTheIssueAndABlankOneIsIgnored() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    let id = try await harness.seed("Talk")
    let target = IssueID(text: id)
    let before = try await harness.task(id)
    harness.gnome.addComment(target, "   ") { _ in Issue.record("a blank comment must not be sent") }
    let sent = await harness.completion { harness.gnome.addComment(target, "  looks good  ", then: $0) }
    #expect(sent)
    let after = try await harness.task(id)
    #expect(after?.timeline.count == 1)
    #expect(after!.updatedAt >= before!.updatedAt)
    try await harness.sync()
    harness.gnome.open(target)
    if case .comment(_, _, let body)? = harness.gnome.inspector?.timeline.last {
      #expect(body == [.text(line: 0, text: "looks good", caretOffset: 10)])
    } else {
      Issue.record("the comment is the last timeline row")
    }
  }

  @Test func anEmptyTitleToastsTheCoreMessageAndTheBoardKeepsItsTitle() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    let id = try await harness.seed("Keep me")
    harness.gnome.rename(IssueID(text: id), to: "   ")
    #expect(await eventually { harness.gnome.attention.toast != nil })
    #expect(harness.gnome.attention.toast?.text == "title must not be empty")
    #expect(try await harness.task(id)?.title.value == "Keep me")
  }

  @Test func theDueEditorSetsAndClears() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    let id = try await harness.seed("Due")
    let target = IssueID(text: id)
    try await harness.sync()
    harness.gnome.setDue(target, DueValue(year: 2026, month: 12, day: 3, hour: 14, minute: 30))
    #expect(await waitForBoard(harness) { $0.task(id: JSString(id))?.due?.raw == "2026-12-03T14:30" })
    harness.gnome.setDue(target, DueValue(year: 2026, month: 12, day: 3))
    #expect(await waitForBoard(harness) { $0.task(id: JSString(id))?.due?.raw == "2026-12-03" })
    harness.gnome.setDue(target, nil)
    #expect(await waitForBoard(harness) { $0.task(id: JSString(id))?.due == nil })
  }

  @Test func sameStatusWritesNothingAndCrossingDoneRecordsCompletedAndReopened() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    let id = try await harness.seed("Move", status: .todo)
    let target = IssueID(text: id)
    try await harness.sync()

    // every own write publishes a `.local` event, so counting them counts the writes
    let local = Mutex(0)
    let subscribed = Mutex(false)
    let store = harness.store
    let consumer = Task {
      for await event in store.events() {
        subscribed.withLock { $0 = true }  // the first event (the current board) proves the subscription is live
        if case .board(_, .local, _) = event { local.withLock { $0 += 1 } }
      }
    }
    defer { consumer.cancel() }
    #expect(await eventually { subscribed.withLock { $0 } })

    harness.gnome.setStatus(target, .todo)  // same status: no write
    harness.gnome.setStatus(IssueID(text: "TB-404"), .done)  // unknown id: no write
    harness.gnome.setStatus(target, .done)
    #expect(await waitForBoard(harness) { $0.task(id: JSString(id))?.status == .done })
    #expect(local.withLock { $0 } == 1)

    try await harness.sync()
    harness.gnome.setStatus(target, .backlog)
    #expect(await waitForBoard(harness) { $0.task(id: JSString(id))?.status == .backlog })
    try await harness.sync()
    harness.gnome.open(target)
    let kinds = harness.gnome.inspector?.timeline.map { row -> String in
      switch row {
      case .created: "created"
      case .run: "run"
      case .completed: "completed"
      case .reopened: "reopened"
      case .comment: "comment"
      }
    }
    #expect(kinds == ["created", "completed", "reopened"])
  }

  @Test func deletingClosesTheInspectorAndRemovesTheIssue() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    let id = try await harness.seed("Doomed")
    try await harness.sync()
    let target = IssueID(text: id)
    harness.gnome.open(target)
    harness.gnome.perform(.deleteIssue)  // asks first
    #expect(harness.gnome.deleteRequest == target)
    harness.gnome.confirmDelete()
    #expect(harness.gnome.selection == nil)
    #expect(await waitForBoard(harness) { $0.tasks.isEmpty })
    // confirming twice is harmless
    harness.gnome.confirmDelete()
  }

  @Test func refetchingForgetsAttemptsResetsLinksAndToasts() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    let id = try await harness.seed("Links", links: ["https://example.com/page"])
    let href: JSString = "https://example.com/page"
    _ = try await harness.store.apply(
      .setLinkMeta(JSString(id), url: href, LinkMeta(title: "Old", state: .ok)))
    harness.gnome.refetchLinkTitles()
    #expect(await eventually { harness.gnome.attention.toast?.text == L10n.refetchingLinks })
    // `.resetLinkMeta` clears the resolved title (the unreachable network may then record an error: either way not "Old")
    #expect(await waitForBoard(harness) { $0.task(id: JSString(id))?.links.first?.title != "Old" })
  }

  /// Polls the store's board until `condition` holds. The deadline only bounds a FAILING test (a passing one returns as
  @Test func flushPendingWritesWaitsForInFlightRenameToLandOnDisk() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    let id = try await harness.seed("Before")
    try await harness.sync()
    harness.gnome.rename(IssueID(text: id), to: "After quit flush")
    #expect(harness.gnome.hasPendingWrites)
    await harness.gnome.flushPendingWrites()
    #expect(!harness.gnome.hasPendingWrites)
    #expect(try await harness.task(id)?.title.value.string == "After quit flush")
  }

  /// soon as the write lands), so it is generous: the full suite runs in parallel under load in CI.
  private func waitForBoard(_ harness: Harness, _ condition: @escaping (Board) -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(60)
    while ContinuousClock.now < deadline {
      if let board = try? await harness.store.readBoard(), condition(board) { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return false
  }
}
