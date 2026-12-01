// The per-snapshot index is built incrementally (`BoardIndex(board:reusing:)` keeps the card facts of every task that did
// not change). Whatever happened between two snapshots, the result must be indistinguishable from a fresh build: these
// tests compare every value the views and the model read, never internals.

import Foundation
import JSCompat
import Observation
import Synchronization
import TaskboardCore
import Testing

@testable import GnomeModel

/// Everything a view or an intent can read from a `BoardIndex`, as plain `Equatable` values.
private struct Observed: Equatable {
  let total: Int
  let columns: [ColumnFacts]
  let searched: [ColumnFacts]
  let cards: [IssueID: CardFacts]
  let labelOptions: [LabelOption]
  let linkErrorCounts: [LinkErrorCount]
  let children: [IssueID: [String]]
  let parents: [IssueID: String?]
  let tags: [Bool]

  init(_ index: BoardIndex, board: Board, probes: [String]) {
    total = index.total
    columns = StatusID.allCases.map { index.column($0, matching: BoardFilter()) }
    // the haystack path: a query that matches some tasks and not others, and a label facet
    searched =
      StatusID.allCases.map { index.column($0, matching: BoardFilter(query: "alpha")) }
      + StatusID.allCases.map { index.column($0, matching: BoardFilter(labels: [TagKey(JSString("bug"))])) }
    let ids = board.tasks.map { IssueID($0.id) }
    cards = Dictionary(uniqueKeysWithValues: ids.compactMap { id in index.card(id).map { (id, $0) } })
    labelOptions = index.labelOptions
    linkErrorCounts = index.linkErrorCounts
    children = Dictionary(uniqueKeysWithValues: ids.map { ($0, index.subIssues(of: $0).map(\.id.raw.string)) })
    parents = Dictionary(
      uniqueKeysWithValues: board.tasks.map { (IssueID($0.id), index.parent(of: $0)?.id.raw.string) })
    tags = probes.map { index.hasTag(TagKey(JSString($0))) }
  }
}

private let probes = ["bug", "BUG", "alpha", "beta", "gone", "new", "Docs"]

@MainActor
private func expectSameAsFresh(
  from old: Board, to new: Board, sourceLocation: SourceLocation = #_sourceLocation
) {
  let previous = BoardIndex(board: old)
  let incremental = BoardIndex(board: new, reusing: previous)
  let fresh = BoardIndex(board: new)
  #expect(
    Observed(incremental, board: new, probes: probes) == Observed(fresh, board: new, probes: probes),
    sourceLocation: sourceLocation)
}

/// A board with every kind of fact: tags in mixed case, a checklist, a due, links in the ok and error states, a run, a
/// parent with two children, and tasks in each column.
private func sampleBoard() -> (builder: TestBoard, ids: [TaskID]) {
  var builder = TestBoard()
  let a = builder.add(
    "Alpha task", description: "- [x] one\n- [ ] two", tags: ["Bug", "alpha"], links: ["https://a.example/x"])
  let b = builder.add("Beta task", status: .inProgress, tags: ["bug", "beta"], due: "2026-12-03T14:30")
  let c = builder.add("Child one", status: .backlog, tags: ["docs"], parent: a)
  let d = builder.add("Child two", status: .done, parent: a)
  let e = builder.add("Gamma task", description: "alpha beta", links: ["https://b.example/y", "https://c.example/z"])
  builder.apply(.setLinkMeta(e.raw, url: "https://b.example/y", LinkMeta(title: nil, state: .error(code: "no_title"))))
  builder.apply(.recordRun(b.raw, runRecord(thread: "th-1")))
  return (builder, [a, b, c, d, e])
}

/// The same tasks with the file's task order reversed (the only way a snapshot can reorder a board: a hand edit).
private func inFileOrder(reversing board: Board) -> Board {
  guard case .object(var root) = setup({ try JSON.parse(board.encodedForDisk()) }),
    case .array(let tasks)? = root["tasks"]
  else { fatalError("an encoded board is an object with a task array") }
  root["tasks"] = .array(tasks.reversed())
  return Board.decode(
    JSON.stringify(.object(root), indent: 2), now: { Timestamp(epochMilliseconds: 0) }, zone: JSFixedOffsetTimeZone.utc)
}

@MainActor
@Suite("Incremental BoardIndex equals a fresh build")
struct IncrementalIndexTests {
  @Test func aMovedCard() {
    var (builder, ids) = sampleBoard()
    let before = builder.board
    builder.update(ids[0], .status(.done))
    expectSameAsFresh(from: before, to: builder.board)
    builder.update(ids[0], .status(.todo))  // and back
    expectSameAsFresh(from: before, to: builder.board)
  }

  @Test func anEditOfTitleDescriptionAndDue() {
    var (builder, ids) = sampleBoard()
    let before = builder.board
    builder.update(ids[0], TaskPatch(title: "Alpha renamed", description: "- [x] one\n- [x] two\n- [ ] three"))
    builder.update(ids[1], TaskPatch(due: .set("2027-01-01")))
    expectSameAsFresh(from: before, to: builder.board)
  }

  @Test func aTagChange() {
    var (builder, ids) = sampleBoard()
    let before = builder.board
    builder.update(ids[1], TaskPatch(removeTags: ["bug"]))  // "Bug" on TB-1 is now the only spelling
    expectSameAsFresh(from: before, to: builder.board)
    builder.update(ids[0], TaskPatch(tags: ["new"]))  // "Bug" and "alpha" disappear from the sidebar
    expectSameAsFresh(from: before, to: builder.board)
    builder.update(ids[4], TaskPatch(addTags: ["Docs", "BUG"]))
    expectSameAsFresh(from: before, to: builder.board)
  }

  @Test func aLinkStateChange() {
    var (builder, ids) = sampleBoard()
    let before = builder.board
    builder.apply(
      .setLinkMeta(ids[0].raw, url: "https://a.example/x", LinkMeta(title: "A page", state: .error(code: "http_404"))))
    builder.apply(.setLinkMeta(ids[4].raw, url: "https://b.example/y", LinkMeta(title: "B page", state: .ok)))
    expectSameAsFresh(from: before, to: builder.board)
    builder.apply(.resetLinkMeta)
    expectSameAsFresh(from: before, to: builder.board)
  }

  @Test func anAddedTask() {
    var (builder, ids) = sampleBoard()
    let before = builder.board
    builder.add("Fresh", status: .inProgress, tags: ["new"], links: ["https://d.example/"], parent: ids[1])
    expectSameAsFresh(from: before, to: builder.board)
  }

  @Test func aDeletedTaskAndItsDetachedChildren() {
    var (builder, ids) = sampleBoard()
    let before = builder.board
    builder.apply(.deleteTask(ids[0].raw))  // TB-1 had two children: they lose their parent
    expectSameAsFresh(from: before, to: builder.board)
    builder.apply(.deleteTask(ids[4].raw))  // the last holder of a link error
    expectSameAsFresh(from: before, to: builder.board)
  }

  @Test func aReparentedTask() {
    // The commands cannot reparent, but a snapshot can differ in nothing else: same stamps, only `parent` moved.
    func board(childParent: Int) -> Board {
      var builder = TestBoard()
      let a = builder.add("A")
      let b = builder.add("B")
      builder.add("C", parent: childParent == 1 ? a : b)
      return builder.board
    }
    expectSameAsFresh(from: board(childParent: 1), to: board(childParent: 2))
    expectSameAsFresh(from: board(childParent: 2), to: board(childParent: 1))
  }

  @Test func anUnchangedRedelivery() {
    let (builder, _) = sampleBoard()
    expectSameAsFresh(from: builder.board, to: builder.board)
  }

  @Test func aCompletedAndReopenedTaskKeepsItsRunCount() {
    var (builder, ids) = sampleBoard()
    let before = builder.board
    builder.apply(.completeTask(ids[1].raw, report: "done"))
    builder.apply(.addComment(ids[1].raw, body: "back again"))
    builder.update(ids[1], .status(.todo))
    expectSameAsFresh(from: before, to: builder.board)
    #expect(BoardIndex(board: builder.board, reusing: BoardIndex(board: before)).card(issue(2))?.runCount == 1)
  }

  @Test func theEmptyAndTheFixtureIndexesHaveNothingToReuse() {
    let (builder, _) = sampleBoard()
    let fresh = Observed(BoardIndex(board: builder.board), board: builder.board, probes: probes)
    #expect(Observed(BoardIndex(board: builder.board, reusing: .empty), board: builder.board, probes: probes) == fresh)
    let fixture = BoardIndex(preview: PreviewBoard.seed)
    #expect(Observed(BoardIndex(board: builder.board, reusing: fixture), board: builder.board, probes: probes) == fresh)
    // and an empty board from a full one
    expectSameAsFresh(from: builder.board, to: .empty)
  }

  @Test func aLongSequenceOfEditsThroughReceiveStaysEqualToAFreshBuild() {
    var (builder, ids) = sampleBoard()
    let gnome = makeGnome()
    deliver(gnome, builder.board)
    let steps: [BoardCommand] = [
      .updateTask(ids[0].raw, .status(.done)),
      .updateTask(ids[2].raw, TaskPatch(title: "Child 1 renamed", addTags: ["Bug"])),
      .addComment(ids[3].raw, body: "hello"),
      .deleteTask(ids[1].raw),
      .addTask(
        NewTask(
          title: "Late", description: "alpha", status: "todo", tags: ["bug"], links: [], due: nil, parent: ids[0].raw)),
      .updateTask(ids[4].raw, TaskPatch(removeLinks: ["https://c.example/z"])),
      .resetLinkMeta,
      .deleteTask(ids[0].raw),
    ]
    for step in steps {
      builder.apply(step)
      deliver(gnome, builder.board)
      let fresh = BoardIndex(board: builder.board)
      #expect(
        Observed(gnome.index, board: builder.board, probes: probes)
          == Observed(fresh, board: builder.board, probes: probes))
    }
  }

  @Test func aRedeliveredEqualSnapshotKeepsTheIndexAndNotifiesNobody() {
    let gnome = makeGnome()
    deliver(gnome, sampleBoard().builder.board)
    let fired = Mutex(0)
    withObservationTracking {
      _ = gnome.index
    } onChange: {
      fired.withLock { $0 += 1 }
    }
    deliver(gnome, sampleBoard().builder.board)  // equal value, separately built: nothing to do
    #expect(fired.withLock { $0 } == 0)
    var (builder, ids) = sampleBoard()
    builder.update(ids[0], .status(.done))
    deliver(gnome, builder.board)
    #expect(fired.withLock { $0 } == 1)
    #expect(gnome.index.card(issue(1))?.status == .done)
  }

  @Test func updatedToReturnsNilOnlyForTheSameBoard() {
    var (builder, ids) = sampleBoard()
    let index = BoardIndex(board: builder.board)
    #expect(index.updated(to: sampleBoard().builder.board) == nil)  // equal value, separately built
    #expect(index.updated(to: builder.board) == nil)
    builder.update(ids[2], .status(.done))
    let moved = index.updated(to: builder.board)
    #expect(moved != nil)
    if let moved {
      #expect(
        Observed(moved, board: builder.board, probes: probes)
          == Observed(BoardIndex(board: builder.board), board: builder.board, probes: probes))
    }
    #expect(index.updated(to: inFileOrder(reversing: builder.board)) != nil)
    #expect(index.updated(to: .empty) != nil)
    #expect(BoardIndex.empty.updated(to: .empty) == nil)
  }

  @Test func aReorderedBoardOfEqualTasksIsStillANewSnapshot() {
    // The same tasks in another file order: ties in a column and the children order follow the board order.
    let board = sampleBoard().builder.board
    let reordered = inFileOrder(reversing: board)
    expectSameAsFresh(from: board, to: reordered)
    let gnome = makeGnome()
    deliver(gnome, board)
    let before = gnome.index
    deliver(gnome, reordered)
    #expect(
      Observed(gnome.index, board: reordered, probes: probes)
        == Observed(BoardIndex(board: reordered), board: reordered, probes: probes))
    #expect(before.subIssues(of: issue(1)).map(\.id.raw.string) == ["TB-3", "TB-4"])
    #expect(gnome.index.subIssues(of: issue(1)).map(\.id.raw.string) == ["TB-4", "TB-3"])
  }

  @Test func columnsKeepTheCoresUpdatedDescendingOrderWithTies() {
    var builder = TestBoard()
    for number in 1...24 {
      let status: Status = [.backlog, .todo, .inProgress, .done][number % 4]
      builder.add("Task \(number)", status: status, tickFirst: number % 3 != 0)  // every third task ties with the last
      if number % 5 == 0 { builder.tick(minutes: -7) }  // and some are older than their predecessors
    }
    builder.update(tbid(2), TaskPatch(title: "touched"))  // bump to newest
    let board = builder.board
    let index = BoardIndex(board: board, reusing: BoardIndex(board: board))
    for status in StatusID.allCases {
      let expected = board.tasks.filter { StatusID($0.status) == status }.sortedByUpdatedDescending().map(
        \.id.raw.string)
      #expect(index.column(status, matching: BoardFilter()).cards.map(\.idText) == expected)
    }
  }
}
