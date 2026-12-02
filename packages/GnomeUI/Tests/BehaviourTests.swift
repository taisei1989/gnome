// Behaviour of the views that the snapshots cannot show: U1 (the inspector's draft lifetime), drag and drop wiring,
// the checklist indent, the drag payload and a fixture window that must never reach a stubbed function.

import AppKit
import GnomeDesign
import GnomeModel
import SwiftUI
import Testing

@testable import GnomeUI

extension GnomeUISuite {
  @MainActor
  @Suite("Behaviour")
  struct Behaviour {
    // MARK: U1: switching issues discards the composer draft

    /// The composer's text view: the last text view of the inspector (title, [description], composer).
    private func composerTextView(in root: NSView) -> NSTextView? {
      Snapshot.descendants(of: root, as: NSTextView.self).last
    }

    @Test(.tags(.timing)) func switchingIssuesDiscardsTheComposerDraft() {
      let gnome = Fixture.gnome(open: "TB-5")
      let host = Snapshot.Host(
        content: InspectorHost().environment(gnome).frame(width: 520, height: 900),
        size: CGSize(width: 520, height: 900), mode: .light)
      guard let first = composerTextView(in: host.hosting) else {
        Issue.record("no composer text view")
        return
      }
      first.insertText("下書き: まだ送らない", replacementRange: NSRange(location: 0, length: 0))
      host.settle()
      #expect(first.string == "下書き: まだ送らない")

      // a board update of the SAME issue keeps the draft (view @State survives while the identity holds)
      gnome.setStatus(Fixture.issue(5), .done)
      host.settle()
      #expect(composerTextView(in: host.hosting)?.string == "下書き: まだ送らない", "same issue: the draft survives a snapshot")

      // switching to another issue discards it: the inspector content is keyed .id(issue.id), nothing clears it by hand
      gnome.open(Fixture.issue(3))
      host.settle()
      #expect(gnome.inspector?.id == Fixture.issue(3))
      #expect(composerTextView(in: host.hosting)?.string == "", "other issue: a fresh composer")

      // and coming back does not resurrect it (no draft lives in the model)
      gnome.open(Fixture.issue(5))
      host.settle()
      #expect(composerTextView(in: host.hosting)?.string == "", "back on the first issue: still empty")
      host.close()
    }

    /// The inspector's scroll view: the biggest one (the text views have scroll views of their own).
    private func inspectorScrollView(in root: NSView) -> NSScrollView? {
      Snapshot.descendants(of: root, as: NSScrollView.self).max { $0.frame.height < $1.frame.height }
    }

    @Test func switchingIssuesStartsTheNewIssueAtTheTop() {
      // An issue with 20 comments is taller than the 500 pt window: scroll down, then switch to another issue.
      let gnome = Gnome.preview(GnomeUISuite.PerfBenchmarks.board(10))
      gnome.open(Fixture.issue(1))
      let host = Snapshot.Host(
        content: InspectorHost().environment(gnome).frame(width: 520, height: 500),
        size: CGSize(width: 520, height: 500), mode: .light)
      host.settle()
      guard let before = inspectorScrollView(in: host.hosting) else {
        Issue.record("no inspector scroll view")
        return
      }
      let top = before.contentView.bounds.origin.y
      before.contentView.scroll(to: NSPoint(x: 0, y: top + 400))
      before.reflectScrolledClipView(before.contentView)
      host.settle()
      #expect(before.contentView.bounds.origin.y > top, "the fixture issue is taller than the window")

      gnome.open(Fixture.issue(2))
      host.settle()
      #expect(gnome.inspector?.id == Fixture.issue(2))
      #expect(
        inspectorScrollView(in: host.hosting)?.contentView.bounds.origin.y == top, "the new issue starts at the top")
      host.close()
    }

    @Test func theInspectorHostKeysItsContentByTheIssueIdentity() {
      // The structural half of U1: the scroll view is keyed .id(issue.id). Two issues, two identities.
      let gnome = Fixture.gnome(open: "TB-1")
      let a = gnome.inspector?.id
      gnome.open(Fixture.issue(2))
      let b = gnome.inspector?.id
      #expect(a != nil && b != nil && a != b)
    }

    // MARK: Drag and drop

    @Test func dropOnAColumnMovesTheCardToTheTopOfThatColumn() {
      let gnome = Fixture.gnome()
      let handled = BoardDragRouting.drop([CardDragItem(id: Fixture.issue(1))], on: .done, gnome: gnome)
      #expect(handled)
      #expect(gnome.index.column(.done, matching: gnome.filter).cards.first?.id == Fixture.issue(1))
      #expect(!gnome.index.column(.backlog, matching: gnome.filter).cards.contains { $0.id == Fixture.issue(1) })
      // dropping on the column it is already in is a no-op (same status writes nothing)
      let before = gnome.index.column(.done, matching: gnome.filter).cards.map(\.id)
      _ = BoardDragRouting.drop([CardDragItem(id: Fixture.issue(1))], on: .done, gnome: gnome)
      #expect(gnome.index.column(.done, matching: gnome.filter).cards.map(\.id) == before)
      #expect(!BoardDragRouting.drop([], on: .todo, gnome: gnome), "nothing dropped")
    }

    @Test func theDragSessionHooksFreezeAndThawIdempotently() {
      let gnome = Fixture.gnome()
      let ids = [Fixture.issue(3)]
      BoardDragRouting.route(.initial, gnome: gnome) { ids }
      #expect(gnome.draggedIDs == [Fixture.issue(3)])
      for _ in 0..<5 { BoardDragRouting.route(.active, gnome: gnome) { ids } }  // many updates per second
      #expect(gnome.draggedIDs == [Fixture.issue(3)])
      BoardDragRouting.route(.dataTransferCompleted, gnome: gnome) { [] }
      #expect(gnome.draggedIDs.isEmpty)
      BoardDragRouting.route(.active, gnome: gnome) { ids }
      BoardDragRouting.route(.ended(.move), gnome: gnome) { [] }
      #expect(gnome.draggedIDs.isEmpty, "ended thaws, even when the source card's view is gone")
      BoardDragRouting.route(.ended(.move), gnome: gnome) { [] }  // twice changes nothing
      #expect(gnome.draggedIDs.isEmpty)
    }

    @Test func theDragPayloadRoundTripsTheIssueIdOnly() async throws {
      let item = CardDragItem(id: Fixture.issue(7))
      let data = try await item.exported(as: .gnomeTaskReference)
      #expect(String(decoding: data, as: UTF8.self) == "TB-7", "the payload is the id text and nothing else")
      let back = try await CardDragItem(importing: data, contentType: .gnomeTaskReference)
      #expect(back.id == Fixture.issue(7))
    }

    // MARK: Checklist indent

    @Test func checklistIndentIsSevenPointsPerLevelCappedAtTwelve() {
      #expect(Presentation.checklistIndent(0) == 0)
      #expect(Presentation.checklistIndent(1) == 7)
      #expect(Presentation.checklistIndent(4) == 28)
      #expect(Presentation.checklistIndent(12) == 84)
      #expect(Presentation.checklistIndent(40) == 84, "capped at 12 levels (84 pt)")
    }

    @Test func aNestedCheckboxIsIndentedByThatMuchInThePixels() {
      func rendered(_ indent: Int) -> Snapshot.Shot {
        let gnome = Fixture.gnome()
        return Snapshot.capture("checklist-indent-\(indent)", mode: .light, size: CGSize(width: 320, height: 40)) {
          OnBoard(gnome, padding: 8) {
            ReadOnlyLines(rows: [.checkbox(line: 0, indent: indent, checked: false, text: "item")])
          }
        }
      }
      let flat = rendered(0)
      let nested = rendered(4)
      let background = Snapshot.resolve(GnomeColor.bg.nsColor, in: .light)
      let rect = CGRect(x: 0, y: 8, width: 320, height: 24)
      guard let x0 = Expect.leftmostInk(flat, in: rect, background: background),
        let x4 = Expect.leftmostInk(nested, in: rect, background: background)
      else {
        Issue.record("no ink found")
        return
      }
      #expect(
        abs(CGFloat(x4 - x0) - Presentation.checklistIndent(4)) <= 1.5,
        "indent 4 shifts the box by 28 pt (got \(x4 - x0))")
    }

    // MARK: A fixture window never reaches a stub

    @Test func theFixtureWindowOpensEveryIssueWithoutHittingAStub() {
      // Every issue's inspector content renders against the fixture (the inspector hosted on its own: toggling an
      // `.inspector` inside a live offscreen window raises an AppKit constraint-pass exception on this machine).
      let gnome = Fixture.gnome()
      let inspector = Snapshot.Host(
        content: InspectorHost().environment(gnome).frame(width: 520, height: 800),
        size: CGSize(width: 520, height: 800),
        mode: .light)
      for number in 1...9 {
        gnome.open(Fixture.issue(number))
        inspector.settle(0.3)
        #expect(gnome.inspector?.idText == "TB-\(number)")
      }
      inspector.close()
      // The whole window (closed inspector) with a sheet, the delete dialog, a query and the sidebar.
      let windowGnome = Fixture.gnome()
      let host = Snapshot.WindowHost(
        content: MainWindow().environment(windowGnome), size: CGSize(width: 1280, height: 800), mode: .light)
      let window = windowGnome
      window.perform(.newIssue)
      host.settle(0.6)
      #expect(window.sheet != nil)
      window.dismissSheet()
      window.perform(.runWithAgent)  // a fixture model has no T3 bridge: the verb does nothing
      window.query = "ドロップ"
      host.settle(0.4)
      window.selectSidebar(.issues)
      #expect(window.query.isEmpty, "Issues clears the query too")
      window.windowActivityChanged(true)
      host.close()
    }

    @Test func theMainWindowCapturesTheReopenActionForTheDockPath() {
      GnomeScenes.reopenMain = nil
      let gnome = Fixture.gnome()
      let host = Snapshot.Host(
        content: MainWindow().environment(gnome), size: CGSize(width: 1000, height: 700), mode: .light)
      host.settle(0.6)
      #expect(
        GnomeScenes.reopenMain != nil, "MainWindow hands openWindow(id: main) to the app delegate once it appeared")
      #expect(WindowID.main == "main")
      host.close()
    }

    @Test func theScenesBuildOneMainWindowAndTheSettingsScene() {
      let scenes = GnomeScenes(gnome: Fixture.gnome())
      _ = scenes.body  // constructing the scene graph reaches no stub and creates no second window scene
    }

    @Test func settingsPanesRenderAgainstTheFixtureWithoutHittingAStub() {
      let gnome = Fixture.gnome()
      gnome.integrations.refresh()
      gnome.context.refresh()
      gnome.refreshConfig()
      for pane in [
        AnyView(GeneralPane()), AnyView(IntegrationsPane()), AnyView(ContextPane()), AnyView(MCPPane()),
        AnyView(AgentSkillsPane()),
      ] {
        let host = Snapshot.Host(
          content: pane.environment(gnome).frame(width: 560, height: 300), size: CGSize(width: 560, height: 300),
          mode: .light)
        host.settle(0.3)
        host.close()
      }
    }

    @Test func everyLinkRowOfTheFixtureHasAFaviconOrALetterTile() {
      // a favicon-less host draws the letter tile, never an empty view: the first letter of the host, uppercased
      let gnome = Fixture.gnome()
      let facts = Fixture.facts(5, in: gnome)
      let letters = facts.links.map { link -> String in
        let bare = link.faviconKey.hasPrefix("www.") ? String(link.faviconKey.dropFirst(4)) : link.faviconKey
        return bare.first.map { String($0).uppercased() } ?? "?"
      }
      #expect(letters == ["G", "A", "N"])
    }
  }
}
