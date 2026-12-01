// Snapshot handling: `BoardIndex` ordering and facts, search parity with MCP `list_tasks`, the tag-filter reconcile, the
// drag freeze, halo and badge accounting, and create-then-select. All of it runs on `Gnome.receive` with hand-built core
// boards: no store, no file system, no UI framework.

import Foundation
import JSCompat
import TaskboardCore
import TaskboardStore
import Testing

@testable import GnomeModel

@MainActor
@Suite("Snapshots: ordering and facts")
struct SnapshotOrderingTests {
  @Test func columnsAreOrderedByUpdatedAtDescendingAndTiesKeepBoardOrder() {
    var builder = TestBoard()
    let a = builder.add("A")
    builder.add("B")
    builder.add("C")
    builder.add("D", status: .done)
    builder.update(a, TaskPatch(title: "A!"))  // bumps updatedAt: A jumps to the top
    // E and F share an instant: stable sort keeps their board (creation) order
    builder.add("E", status: .backlog)
    builder.add("F", status: .backlog, tickFirst: false)
    let gnome = makeGnome()
    deliver(gnome, builder.board)
    #expect(column(gnome, .todo) == ["TB-1", "TB-3", "TB-2"])
    #expect(column(gnome, .done) == ["TB-4"])
    #expect(column(gnome, .backlog) == ["TB-5", "TB-6"])
    #expect(column(gnome, .inProgress).isEmpty)
    #expect(gnome.connection == .ready)
    #expect(gnome.index.total == 6)
  }

  @Test func theFilterMenuListsLabelsByCountThenLocaleOrderOverTheWholeBoard() {
    var builder = TestBoard()
    builder.add("one", tags: ["beta", "Bug"])
    builder.add("two", tags: ["bug", "alpha"])
    builder.add("three", tags: ["BUG"])
    builder.add("four", tags: ["alpha"])
    let gnome = makeGnome()
    deliver(gnome, builder.board)
    // "Bug" is the first spelling; 3 uses; then alpha (2) before beta (1)
    #expect(gnome.index.labelOptions.map(\.label) == ["Bug", "alpha", "beta"])
    #expect(gnome.index.labelOptions.map(\.count) == [3, 2, 1])
    #expect(gnome.filterFacts.labels.map(\.option.label) == ["Bug", "alpha", "beta"])
    #expect(gnome.index.sidebarIssues.count == 4)
    // the counts ignore the query
    gnome.query = "three"
    #expect(gnome.index.labelOptions.map(\.count) == [3, 2, 1])
  }

  @Test func cardFactsCarryChecklistRunsDueTagsAndLinks() {
    var builder = TestBoard()
    let id = builder.add(
      "Ship", description: "- [x] a\n- [ ] b\n```\n- [ ] fenced\n```", tags: ["Bug"],
      links: ["https://example.com/a/b?c=1"], due: "2026-12-03T14:30")
    builder.apply(.recordRun(id.raw, runRecord(thread: "th-1")))
    builder.add("Plain")
    let gnome = makeGnome()
    deliver(gnome, builder.board)
    let card = gnome.index.card(issue(1))
    #expect(card?.checklist == ChecklistFraction(done: 1, total: 2))
    #expect(card?.runCount == 1)
    #expect(card?.due == DueValue(year: 2026, month: 12, day: 3, hour: 14, minute: 30))
    #expect(card?.tags == [TagChip(label: "Bug", paletteIndex: tagPaletteIndex("Bug"))])
    #expect(card?.links.first?.label == "example.com/a/b?c=1")
    #expect(card?.links.first?.faviconKey == "example.com")
    // a card without checklist items has no progress item
    #expect(gnome.index.card(issue(2))?.checklist == nil)
    #expect(gnome.index.card(issue(2))?.runCount == 0)
    // the run moved the task to in progress
    #expect(column(gnome, .inProgress) == ["TB-1"])
  }

  @Test func linkErrorCountsFollowTheBoardInFirstSeenOrder() {
    var builder = TestBoard()
    let id = builder.add("L", links: ["https://a.example/", "https://b.example/", "https://c.example/"])
    builder.apply(
      .setLinkMeta(id.raw, url: "https://a.example/", LinkMeta(title: nil, state: .error(code: "no_title"))))
    builder.apply(
      .setLinkMeta(id.raw, url: "https://b.example/", LinkMeta(title: nil, state: .error(code: "fetch_failed"))))
    builder.apply(
      .setLinkMeta(id.raw, url: "https://c.example/", LinkMeta(title: nil, state: .error(code: "no_title"))))
    let gnome = makeGnome()
    deliver(gnome, builder.board)
    #expect(
      gnome.index.linkErrorCounts == [
        LinkErrorCount(code: "no_title", count: 2), LinkErrorCount(code: "fetch_failed", count: 1),
      ])
  }

  @Test func receivingTheSameBoardAgainLeavesTheIndexAsItWas() {
    var builder = TestBoard()
    builder.add("A")
    let gnome = makeGnome()
    deliver(gnome, builder.board)
    let before = gnome.index.board
    deliver(gnome, builder.board)
    #expect(gnome.index.board == before)
    #expect(visibleIDs(gnome) == ["TB-1"])
  }
}

@MainActor
@Suite("Search parity with MCP list_tasks")
struct SearchParityTests {
  /// The MCP `list_tasks` path: `Board.tasks(matching:now:)`. The app's columns must agree on every query.
  private func expected(_ board: Board, tag: String? = nil, query: String) -> Set<String> {
    let filter = TaskFilter(tag: tag.map { JSString($0) }, query: JSString(query))
    let now = LocalStamp(year: 2026, month: 11, day: 30, hour: 12, minute: 0)
    return Set(board.tasks(matching: filter, now: now).map { $0.id.raw.string })
  }

  @Test func theAppFilterAndListTasksAgreeOnEveryQuery() {
    var builder = TestBoard()
    builder.add("Fix the Board scroll", description: "Alpha\nbeta line", tags: ["Bug", "board"])
    builder.add("Docs for MCP", description: "gamma", tags: ["docs"], links: ["https://example.com/secret-path"])
    builder.add("検索フィルタ", description: "日本語の説明\nline2", tags: ["search"], due: "2026-11-30")
    builder.add("Ünïcode ÅÄÖ", description: "straße", tags: ["BUG"])
    let board = builder.board
    let gnome = makeGnome()
    deliver(gnome, board)
    let queries = [
      "", "   ", "BUG", "bug", " bug ", "tb-2", "TB-3", "alpha", "ALPHA\nBETA", "beta line", "line2", "docs mcp",
      "example.com", "secret-path", "2026-11-30", "検索", "日本語", "ünïcode", "ÜNÏCODE", "STRASSE", "straße", "gamma",
      "nothing matches this",
    ]
    for query in queries {
      gnome.query = query
      #expect(Set(visibleIDs(gnome)) == expected(board, query: query), "query: \(query.debugDescription)")
    }
  }

  @Test func theLabelFacetAndTheQueryBothApply() {
    var builder = TestBoard()
    builder.add("Alpha", tags: ["Bug"])
    builder.add("Beta", tags: ["bug", "docs"])
    builder.add("Gamma", tags: ["docs"])
    let board = builder.board
    let gnome = makeGnome()
    deliver(gnome, board)
    let bug = gnome.index.labelOptions.first { $0.label == "Bug" }!.key
    gnome.setLabelFilter(bug, selected: true)
    #expect(Set(visibleIDs(gnome)) == expected(board, tag: "bug", query: ""))
    gnome.query = "beta"
    #expect(Set(visibleIDs(gnome)) == expected(board, tag: "bug", query: "beta"))
    #expect(visibleIDs(gnome) == ["TB-2"])
    // "Issues" clears both
    gnome.selectSidebar(.issues)
    #expect(!gnome.filterSelection.isActive && gnome.query.isEmpty)
    #expect(Set(visibleIDs(gnome)) == ["TB-1", "TB-2", "TB-3"])
  }

  @Test func theSelectedIssueStaysOpenWhenTheFilterHidesIt() {
    var builder = TestBoard()
    builder.add("Alpha")
    builder.add("Beta")
    let gnome = makeGnome()
    deliver(gnome, builder.board)
    gnome.open(issue(1))
    gnome.query = "beta"
    #expect(visibleIDs(gnome) == ["TB-2"])
    #expect(gnome.inspector?.idText == "TB-1")
  }
}

@MainActor
@Suite("Snapshots: reconcile")
struct ReconcileTests {
  @Test func aVanishedLabelIsDroppedFromTheFacetAndDoesNotComeBackWithTheLabel() {
    var builder = TestBoard()
    let a = builder.add("A", tags: ["Bug"])
    builder.add("B", tags: ["docs"])
    let gnome = makeGnome()
    deliver(gnome, builder.board)
    gnome.setLabelFilter(gnome.index.labelOptions.first { $0.label == "Bug" }!.key, selected: true)
    #expect(gnome.filterSelection.labels.first?.display == "Bug")

    // the last task with the label loses it: the facet drops it in `receive`
    builder.update(a, TaskPatch(removeTags: ["bug"]))
    deliver(gnome, builder.board)
    #expect(gnome.filterSelection.labels.isEmpty)
    #expect(Set(visibleIDs(gnome)) == ["TB-1", "TB-2"])

    // an agent adds the label again: the board is NOT silently re-filtered
    builder.update(a, TaskPatch(addTags: ["Bug"]))
    deliver(gnome, builder.board)
    #expect(gnome.filterSelection.labels.isEmpty)
    #expect(Set(visibleIDs(gnome)) == ["TB-1", "TB-2"])
  }

  @Test func aLabelFacetSurvivesACaseChangeOfTheSpelling() {
    var builder = TestBoard()
    let a = builder.add("A", tags: ["Bug"])
    let gnome = makeGnome()
    deliver(gnome, builder.board)
    gnome.setLabelFilter(gnome.index.labelOptions[0].key, selected: true)
    builder.update(a, TaskPatch(tags: ["BUG"]))
    deliver(gnome, builder.board)
    #expect(!gnome.filterSelection.labels.isEmpty)
    #expect(visibleIDs(gnome) == ["TB-1"])
  }

  @Test func aPendingDeleteRequestForAnIssueThatVanishedIsDropped() {
    var builder = TestBoard()
    let a = builder.add("A")
    builder.add("B")
    let gnome = makeGnome()
    deliver(gnome, builder.board)
    gnome.requestDelete(issue(1))
    builder.apply(.deleteTask(a.raw))
    deliver(gnome, builder.board)
    #expect(gnome.deleteRequest == nil)
    // an open inspector of a deleted issue has nothing to show (ids are never reused)
    gnome.open(issue(1))
    #expect(gnome.inspector == nil)
  }
}

@MainActor
@Suite("Drag freeze")
struct DragFreezeTests {
  @Test func snapshotsAreHeldDuringADragAndAppliedOnEndWithAddedUnioned() {
    var builder = TestBoard()
    builder.add("A")
    let gnome = makeGnome()
    deliver(gnome, builder.board)
    let before = visibleIDs(gnome)

    gnome.dragBegan([issue(1)])
    #expect(gnome.draggedIDs == [issue(1)])
    let first = builder.add("B")
    let afterB = builder.board
    deliver(gnome, afterB, added: afterB.tasks.filter { $0.id == first })
    let second = builder.add("C")
    let afterC = builder.board
    deliver(gnome, afterC, added: afterC.tasks.filter { $0.id == second })

    // nothing visible changed, no halo, no badge yet
    #expect(visibleIDs(gnome) == before)
    #expect(gnome.attention.fresh.isEmpty)

    gnome.dragEnded()
    #expect(gnome.draggedIDs.isEmpty)
    #expect(Set(visibleIDs(gnome)) == ["TB-1", "TB-2", "TB-3"])
    // the newer held board did not swallow the older one's external addition
    #expect(gnome.attention.fresh == [issue(2), issue(3)])
  }

  @Test func beganAndEndedTwiceChangeNothing() {
    var builder = TestBoard()
    builder.add("A")
    let gnome = makeGnome()
    deliver(gnome, builder.board)
    gnome.dragBegan([issue(1)])
    gnome.dragBegan([issue(1)])
    #expect(gnome.draggedIDs == [issue(1)])
    gnome.dragEnded()
    gnome.dragEnded()
    #expect(gnome.draggedIDs.isEmpty)
    #expect(visibleIDs(gnome) == ["TB-1"])
  }

  @Test func theWatchdogEndsADragTheContainerNeverReportedAfterTenSeconds() async {
    let time = ManualTime()
    var builder = TestBoard()
    builder.add("A")
    let gnome = makeGnome(timing: Attention.Timing(sleep: time.sleep))
    deliver(gnome, builder.board)
    gnome.dragBegan([issue(1)])
    #expect(await eventually { time.waiting == 1 })
    builder.add("B")
    deliver(gnome, builder.board)
    #expect(visibleIDs(gnome) == ["TB-1"])
    time.advance(by: .seconds(9.9))
    #expect(await settles { time.waiting == 1 })
    #expect(gnome.draggedIDs == [issue(1)])
    time.advance(by: .seconds(0.1))
    #expect(await eventually { gnome.draggedIDs.isEmpty })
    #expect(Set(visibleIDs(gnome)) == ["TB-1", "TB-2"])
  }

  @Test func aDropMovesTheCardsAndReportsWhetherAnythingWasDropped() {
    let gnome = makeGnome()
    #expect(gnome.drop([], on: .done) == false)
  }
}

@MainActor
@Suite("Halo and badge")
struct AttentionAccountingTests {
  private func oneIssueBoard() -> TestBoard {
    var builder = TestBoard()
    builder.add("A")
    return builder
  }

  private func gnome(for builder: TestBoard, active: Bool, time: ManualTime = ManualTime()) -> Gnome {
    let gnome = makeGnome(timing: Attention.Timing(sleep: time.sleep), active: active)
    deliver(gnome, builder.board)
    return gnome
  }

  /// Another writer adds a task: the snapshot carries it in `added`.
  private func addExternally(_ title: String, to gnome: Gnome, _ builder: inout TestBoard) -> IssueID {
    let before = builder.board
    let id = builder.add(title)
    deliver(gnome, builder.board, added: builder.board.added(since: before))
    return IssueID(id)
  }

  @Test func anActiveWindowGetsTheHaloAndNoBadge() {
    var builder = oneIssueBoard()
    let gnome = gnome(for: builder, active: true)
    let id = addExternally("B", to: gnome, &builder)
    #expect(gnome.attention.fresh == [id])
    #expect(gnome.attention.badge == nil)
  }

  @Test func anInactiveWindowCountsInTheBadgeAndStartsNoHaloTimer() {
    var builder = oneIssueBoard()
    let gnome = gnome(for: builder, active: false)
    _ = addExternally("B", to: gnome, &builder)
    #expect(gnome.attention.badge == "1")
    _ = addExternally("C", to: gnome, &builder)
    #expect(gnome.attention.badge == "2")
    #expect(gnome.attention.fresh.count == 2)
  }

  @Test func activatingClearsTheBadgeAndStartsTheHaloTimerForWhatArrivedAway() async {
    let time = ManualTime()
    var builder = oneIssueBoard()
    let gnome = gnome(for: builder, active: false, time: time)
    _ = addExternally("B", to: gnome, &builder)
    // nothing runs while away: the ring stays however long it takes
    #expect(time.waiting == 0)
    time.advance(by: .seconds(600))
    #expect(gnome.attention.fresh.count == 1)
    gnome.windowActivityChanged(true)
    #expect(gnome.attention.badge == nil)
    #expect(await eventually { time.waiting == 1 })
    time.advance(by: .seconds(5.9))
    #expect(await settles { time.waiting == 1 })
    #expect(gnome.attention.fresh.count == 1)
    time.advance(by: .seconds(0.1))  // six seconds after activation
    #expect(await eventually { gnome.attention.fresh.isEmpty })
  }

  @Test func aNewBatchRestartsTheTimerForTheWholeSet() async {
    let time = ManualTime()
    var builder = oneIssueBoard()
    let gnome = gnome(for: builder, active: true, time: time)
    let first = addExternally("B", to: gnome, &builder)
    #expect(await eventually { time.waiting == 1 })
    time.advance(by: .seconds(4))
    let second = addExternally("C", to: gnome, &builder)  // restarts the timer for BOTH ids
    #expect(await eventually { time.waiting == 1 })
    time.advance(by: .seconds(5))  // 9 s after the first batch, 5 s after the second
    #expect(await settles { time.waiting == 1 })
    #expect(gnome.attention.fresh == [first, second])
    time.advance(by: .seconds(1))
    #expect(await eventually { gnome.attention.fresh.isEmpty })
  }

  @Test func openingACardClearsItsHalo() {
    var builder = oneIssueBoard()
    let gnome = gnome(for: builder, active: true)
    let id = addExternally("B", to: gnome, &builder)
    gnome.open(id)
    #expect(gnome.attention.fresh.isEmpty)
    #expect(gnome.selection == id)
  }

  @Test func anEmptyAddedListNeitherRingsNorBadges() {
    var builder = oneIssueBoard()
    let gnome = gnome(for: builder, active: false)
    builder.add("own write")
    deliver(gnome, builder.board, origin: .local, added: [])
    #expect(gnome.attention.fresh.isEmpty)
    #expect(gnome.attention.badge == nil)
  }
}

@MainActor
@Suite("Create then select")
struct CreateThenSelectTests {
  private func setUp() -> (Gnome, TestBoard, TaskID) {
    var builder = TestBoard()
    builder.add("Existing")
    let gnome = makeGnome()
    deliver(gnome, builder.board)
    gnome.presentNewIssue()
    let created = builder.add("New")
    return (gnome, builder, created)
  }

  @Test func theSnapshotMayArriveBeforeTheResult() throws {
    let (gnome, builder, created) = setUp()
    let opened = try #require(gnome.sheet)
    deliver(gnome, builder.board, origin: .local, added: [])  // our own create: never an "added" halo
    #expect(gnome.inspector == nil)  // not selected yet
    gnome.didCreate(IssueID(created), closing: opened)
    #expect(gnome.inspector?.idText == created.raw.string)
    #expect(gnome.sheet == nil)
    #expect(gnome.attention.fresh.isEmpty)
  }

  @Test func theResultMayArriveBeforeTheSnapshot() throws {
    let (gnome, builder, created) = setUp()
    let opened = try #require(gnome.sheet)
    gnome.didCreate(IssueID(created), closing: opened)
    #expect(gnome.selection == IssueID(created))
    #expect(gnome.inspector == nil)  // the id does not resolve yet: no inspector, no crash
    #expect(gnome.sheet == nil)
    deliver(gnome, builder.board, origin: .local, added: [])
    #expect(gnome.inspector?.idText == created.raw.string)
    #expect(gnome.attention.fresh.isEmpty)
  }

  @Test func aNewerSheetIsNotClosedByAnOlderCreate() throws {
    let (gnome, builder, created) = setUp()
    let oldSheet = try #require(gnome.sheet)
    gnome.dismissSheet()
    gnome.presentNewIssue(.done)
    let newSheet = try #require(gnome.sheet?.id)
    gnome.didCreate(IssueID(created), closing: oldSheet)
    #expect(gnome.sheet?.id == newSheet)
    deliver(gnome, builder.board, origin: .local, added: [])
    #expect(gnome.inspector?.idText == created.raw.string)
  }
}
