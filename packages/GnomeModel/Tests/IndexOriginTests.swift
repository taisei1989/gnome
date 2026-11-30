// `Gnome.indexOrigin`: who wrote the snapshot the index came from. The board animates only changes another writer made;
// the user's own move snaps. The origin is written with the index in `receive`, held together with a drag's held board,
// and left alone by a snapshot that changes nothing. All of it runs on `Gnome.receive` with hand-built core boards.

import Foundation
import JSCompat
import TaskboardCore
import TaskboardStore
import Testing

@testable import GnomeModel

@MainActor
@Suite("Index origin")
struct IndexOriginTests {
  /// A board of two todo issues, and a model connected to it (so later snapshots take the normal path).
  private func twoIssues() -> TestBoard {
    var builder = TestBoard()
    builder.add("A")
    builder.add("B")
    return builder
  }

  private func connected(to builder: TestBoard) -> Gnome {
    let gnome = makeGnome()
    deliver(gnome, builder.board)
    return gnome
  }

  /// A board where `TB-1` moved to Done, as an agent's or the user's `setStatus` leaves it.
  private func movedToDone(_ builder: inout TestBoard) -> Board {
    builder.update(tbid(1), TaskPatch.status(.done))
    return builder.board
  }

  @Test func theFirstSnapshotOfAStreamIsExternal() {
    var builder = TestBoard()
    builder.add("A")
    let gnome = makeGnome()
    #expect(gnome.indexOrigin == .external)
    deliver(gnome, builder.board, origin: .external)
    #expect(gnome.indexOrigin == .external)
  }

  @Test func aLocalSnapshotIsLocalAndAnExternalOneIsExternal() {
    var builder = twoIssues()
    let gnome = connected(to: builder)
    deliver(gnome, movedToDone(&builder), origin: .local)
    #expect(gnome.indexOrigin == .local)
    #expect(column(gnome, .done) == ["TB-1"])

    builder.update(tbid(2), TaskPatch.status(.done))
    deliver(gnome, builder.board, origin: .external)
    #expect(gnome.indexOrigin == .external)
    #expect(column(gnome, .done) == ["TB-2", "TB-1"])
  }

  @Test func aLocalSnapshotThatAbsorbedAnotherWritersTaskIsExternal() {
    var builder = twoIssues()
    let gnome = connected(to: builder)
    // our own locked re-read picked up a task an agent added: `added` carries it even on a `.local` event
    let agentTask = builder.add("from an agent")
    let board = builder.board
    deliver(gnome, board, origin: .local, added: board.tasks.filter { $0.id == agentTask })
    #expect(gnome.indexOrigin == .external)
    #expect(column(gnome, .todo).contains("TB-3"))
  }

  @Test func aSnapshotThatChangesNothingLeavesTheOriginAlone() {
    var builder = twoIssues()
    let gnome = connected(to: builder)
    let moved = movedToDone(&builder)
    deliver(gnome, moved, origin: .local)
    #expect(gnome.indexOrigin == .local)
    // the file watcher reports our own write back as an external event: the same board, so nothing changes
    deliver(gnome, moved, origin: .external)
    #expect(gnome.indexOrigin == .local)
  }

  @Test func theOriginTracksTheLatestChangeNotTheLatestEvent() {
    var builder = twoIssues()
    let gnome = connected(to: builder)
    deliver(gnome, movedToDone(&builder), origin: .local)
    builder.update(tbid(2), TaskPatch(title: "B!"))
    deliver(gnome, builder.board, origin: .external)
    #expect(gnome.indexOrigin == .external)
    builder.update(tbid(2), TaskPatch.status(.done))
    deliver(gnome, builder.board, origin: .local)
    #expect(gnome.indexOrigin == .local)
  }

  // MARK: The drag hold (`dragEnded` re-delivers what the drag held)

  @Test func aHeldSnapshotThatHoldsOnlyOurOwnDropStaysLocal() {
    var builder = twoIssues()
    let gnome = connected(to: builder)
    gnome.dragBegan([issue(1)])
    deliver(gnome, movedToDone(&builder), origin: .local)
    #expect(column(gnome, .done).isEmpty, "held: nothing visible yet")
    gnome.dragEnded()
    #expect(column(gnome, .done) == ["TB-1"])
    #expect(gnome.indexOrigin == .local)
  }

  @Test func severalHeldLocalSnapshotsStayLocal() {
    var builder = twoIssues()
    let gnome = connected(to: builder)
    gnome.dragBegan([issue(1), issue(2)])
    deliver(gnome, movedToDone(&builder), origin: .local)
    builder.update(tbid(2), TaskPatch.status(.done))
    deliver(gnome, builder.board, origin: .local)
    gnome.dragEnded()
    #expect(Set(column(gnome, .done)) == ["TB-1", "TB-2"])
    #expect(gnome.indexOrigin == .local)
  }

  @Test func aHeldExternalSnapshotMakesTheWholeHoldExternal() {
    var builder = twoIssues()
    let gnome = connected(to: builder)
    gnome.dragBegan([issue(1)])
    builder.update(tbid(2), TaskPatch.status(.done))
    deliver(gnome, builder.board, origin: .external)
    deliver(gnome, movedToDone(&builder), origin: .local)  // our drop lands after the agent's move
    gnome.dragEnded()
    #expect(Set(column(gnome, .done)) == ["TB-1", "TB-2"])
    #expect(gnome.indexOrigin == .external)
  }

  @Test func anExternalSnapshotHeldBeforeOurDropStillMakesTheHoldExternal() {
    var builder = twoIssues()
    let gnome = connected(to: builder)
    gnome.dragBegan([issue(1)])
    deliver(gnome, movedToDone(&builder), origin: .local)
    builder.update(tbid(2), TaskPatch(title: "B!"))
    deliver(gnome, builder.board, origin: .external)  // the newer held board came from another writer
    gnome.dragEnded()
    #expect(gnome.indexOrigin == .external)
  }

  @Test func aHeldExternalSnapshotAloneIsExternal() {
    var builder = twoIssues()
    let gnome = connected(to: builder)
    gnome.dragBegan([issue(1)])
    deliver(gnome, movedToDone(&builder), origin: .external)
    gnome.dragEnded()
    #expect(gnome.indexOrigin == .external)
  }

  @Test func aHeldLocalSnapshotWithAnAbsorbedTaskIsExternal() {
    var builder = twoIssues()
    let gnome = connected(to: builder)
    gnome.dragBegan([issue(1)])
    builder.update(tbid(1), TaskPatch.status(.done))
    let agentTask = builder.add("from an agent")
    let board = builder.board
    deliver(gnome, board, origin: .local, added: board.tasks.filter { $0.id == agentTask })
    gnome.dragEnded()
    #expect(gnome.indexOrigin == .external)
  }

  @Test func theHoldOriginDoesNotLeakIntoTheNextDrag() {
    var builder = twoIssues()
    let gnome = connected(to: builder)
    gnome.dragBegan([issue(1)])
    builder.update(tbid(2), TaskPatch.status(.done))
    deliver(gnome, builder.board, origin: .external)
    gnome.dragEnded()
    #expect(gnome.indexOrigin == .external)

    gnome.dragBegan([issue(1)])
    deliver(gnome, movedToDone(&builder), origin: .local)
    gnome.dragEnded()
    #expect(gnome.indexOrigin == .local)
  }

  // MARK: The fixture

  @Test func theFixtureMoveIsALocalChange() {
    let gnome = Gnome.preview()
    #expect(gnome.indexOrigin == .external, "the fixture's first index is not a change of the user's")
    let id = issue(1)
    gnome.setStatus(id, gnome.index.card(id)?.status == .done ? .todo : .done)
    #expect(gnome.indexOrigin == .local)
  }
}
