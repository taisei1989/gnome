// Snapshots (rule A17) of the inspector: the whole panel for four issues, then each section on its own.

import AppKit
import GnomeDesign
import GnomeModel
import SwiftUI
import Testing

@testable import GnomeUI

extension GnomeUISuite {
  @MainActor
  @Suite("Inspector")
  struct InspectorSnapshots {
    private let width = 520

    private func whole(_ name: String, number: Int, height: Int, modes: [Snapshot.Mode] = Snapshot.standardModes)
      -> [Snapshot.Shot]
    {
      let gnome = Fixture.gnome(open: "TB-\(number)")
      return Snapshot.captureAll(name, modes: modes, size: CGSize(width: width, height: height)) {
        InspectorHost().environment(gnome).tint(GnomeColor.accent.color)
      }
    }

    /// One section on the board background with the inspector's 24 pt gutter.
    private func section<Content: View>(
      _ name: String, number: Int = 5, height: Int, modes: [Snapshot.Mode] = Snapshot.standardModes,
      interact: ((NSView) -> Void)? = nil, @ViewBuilder content: @escaping (InspectorFacts, Gnome) -> Content
    ) -> [Snapshot.Shot] {
      let gnome = Fixture.gnome()
      let facts = Fixture.facts(number, in: gnome)
      return Snapshot.captureAll(name, modes: modes, size: CGSize(width: width, height: height), interact: interact) {
        OnBoard(gnome, padding: 24) { content(facts, gnome).frame(maxWidth: .infinity, alignment: .topLeading) }
      }
    }

    // MARK: The whole panel

    @Test func tb5HasEverySection() {
      let shots = whole("inspector-tb5", number: 5, height: 1500)
      Expect.rendered(shots, width: width, height: 1500)
      for shot in shots {
        Expect.pixel(shot, x: 4, y: 700, is: .bg, "inspector background")
        // the run row's `T3 Code で開く` inline link is accent text (below the status and priority rows); the In Progress
        // glyph is --warn and the High priority bars sit under it
        Expect.contains(
          shot, .accent, in: CGRect(x: 280, y: 898, width: 200, height: 34), tolerance: 0.15, "T3 Code link")
        Expect.contains(
          shot, .secondary, in: CGRect(x: 20, y: 488, width: 60, height: 24), tolerance: 0.1, "priority glyph")
        Expect.contains(shot, .warn, in: CGRect(x: 20, y: 450, width: 400, height: 40), tolerance: 0.1, "status glyph")
      }
    }

    @Test func tb6ShowsTheCompletedReportAndTheReopenedRow() {
      let shots = whole("inspector-tb6", number: 6, height: 1100)
      Expect.rendered(shots, width: width, height: 1100)
    }

    @Test func tb7ShowsTheParentCrumb() {
      let shots = whole("inspector-tb7-parent", number: 7, height: 760)
      Expect.rendered(shots, width: width, height: 760)
    }

    @Test func tb1IsTheBasicInspector() {
      let shots = whole("inspector-tb1-basic", number: 1, height: 760)
      Expect.rendered(shots, width: width, height: 760)
    }

    // MARK: Sections

    @Test func headerWithAndWithoutTheParentCrumb() {
      let parent = section("inspector-header-parent", number: 7, height: 56) { facts, gnome in
        InspectorHeader(issue: facts)
      }
      let plain = section("inspector-header", number: 5, height: 56) { facts, gnome in InspectorHeader(issue: facts) }
      Expect.rendered(parent, width: width, height: 56, minInk: 0.005)
      Expect.rendered(plain, width: width, height: 56, minInk: 0.005)
    }

    @Test func titleAndDescriptionReadView() {
      let title = section("inspector-title", height: 120) { facts, _ in TitleField(issue: facts) }
      Expect.rendered(title, width: width, height: 120, minInk: 0.01)
      let read = section("inspector-description-read", height: 400) { facts, _ in DescriptionSection(issue: facts) }
      Expect.rendered(read, width: width, height: 400, minInk: 0.01)
      let empty = section("inspector-description-empty", number: 1, height: 100) { facts, _ in
        DescriptionSection(issue: facts)
      }
      Expect.rendered(empty, width: width, height: 100, minInk: 0.002)
    }

    @Test func descriptionEditMode() {
      let edit = section("inspector-description-edit", height: 420) { facts, _ in
        DescriptionSection(issue: facts, editing: .init(token: 1, caret: nil))
      }
      Expect.rendered(edit, width: width, height: 420, minInk: 0.01)
    }

    @Test func propertiesStatusDueTagsAndLinks() {
      let props = section("inspector-properties", height: 420) { facts, _ in PropertiesSection(issue: facts) }
      Expect.rendered(props, width: width, height: 420)
    }

    @Test func dueRowStates() {
      // TB-5: date + time (not overdue); TB-3 is overdue (needs its own facts); TB-7: today; TB-4: none
      let set = section("inspector-due-set", number: 5, height: 64) { facts, _ in DueRow(issue: facts) }
      let overdue = section("inspector-due-overdue", number: 3, height: 64) { facts, _ in DueRow(issue: facts) }
      let none = section("inspector-due-empty", number: 4, height: 64) { facts, _ in DueRow(issue: facts) }
      for shots in [set, overdue, none] { Expect.rendered(shots, width: width, height: 64, minInk: 0.002) }
      for shot in overdue {
        Expect.contains(
          shot, .danger, in: CGRect(x: 24, y: 10, width: 300, height: 44), tolerance: 0.12, "overdue chip")
      }
    }

    @Test func duePopoverContent() {
      let dateTime = section("inspector-due-popover-datetime", number: 5, height: 420) { facts, _ in
        DueEditor(issue: facts)
      }
      let dateOnly = section("inspector-due-popover-dateonly", number: 1, height: 420) { facts, _ in
        DueEditor(issue: facts)
      }
      let empty = section("inspector-due-popover-empty", number: 4, height: 420) { facts, _ in DueEditor(issue: facts) }
      for shots in [dateTime, dateOnly, empty] { Expect.rendered(shots, width: width, height: 420, minInk: 0.005) }
    }

    @Test func tagEditorAndLinkRows() {
      let tags = section("inspector-tags", height: 90) { facts, _ in TagEditor(issue: facts) }
      Expect.rendered(tags, width: width, height: 90, minInk: 0.005)
      let links = section("inspector-links", height: 230) { facts, _ in LinkList(issue: facts) }
      Expect.rendered(links, width: width, height: 230)
      for shot in links {
        // the third link is in the error state: the 取得失敗 badge is --warn. The rows are unboxed, Metric.linkRowHeight
        // tall with 2 pt between them, from the 24 pt gutter.
        let third = 24 + 2 * (Metric.linkRowHeight + 2)
        Expect.contains(
          shot, .warn, in: CGRect(x: 24, y: third, width: 470, height: Metric.linkRowHeight), tolerance: 0.12,
          "取得失敗 badge")
      }
    }

    @Test func subIssueRowsAndTheAddRow() {
      let rows = section("inspector-subissues", height: 140) { facts, _ in SubIssuesSection(issue: facts) }
      Expect.rendered(rows, width: width, height: 140)
      let add = section("inspector-subissue-add", height: 190) { facts, _ in
        SubIssuesSection(issue: facts, adding: true)
      }
      Expect.rendered(add, width: width, height: 190)
    }

    @Test func timelineRowsAndCards() {
      let tb5 = section("inspector-timeline-tb5", height: 330) { facts, _ in
        VStack(alignment: .leading, spacing: 2) { ForEach(facts.timeline) { ActivityRow(row: $0) } }
      }
      Expect.rendered(tb5, width: width, height: 330)
      let tb6 = section("inspector-timeline-tb6", number: 6, height: 250) { facts, _ in
        VStack(alignment: .leading, spacing: 2) { ForEach(facts.timeline) { ActivityRow(row: $0) } }
      }
      Expect.rendered(tb6, width: width, height: 250)
    }

    @Test func composerEmptyAndFilled() {
      let empty = section("inspector-composer-empty", height: 80) { _, _ in Composer(issueID: Fixture.issue(5)) }
      Expect.rendered(empty, width: width, height: 80, minInk: 0.005)
      let filled = section(
        "inspector-composer-filled", height: 120,
        interact: { root in
          for textView in Snapshot.descendants(of: root, as: NSTextView.self) {
            textView.insertText("OAuth のリフレッシュを確認した。\nあとで再実行する。", replacementRange: NSRange(location: 0, length: 0))
          }
        }
      ) { _, _ in Composer(issueID: Fixture.issue(5)) }
      Expect.rendered(filled, width: width, height: 120, minInk: 0.005)
      for shot in filled {
        // a non-blank draft enables the send button: an accent circle at the trailing end
        Expect.contains(shot, .accent, in: CGRect(x: 440, y: 20, width: 80, height: 90), tolerance: 0.06, "send button")
      }
      for shot in empty {
        let accent = Snapshot.resolve(GnomeColor.accent.nsColor, in: shot.mode)
        #expect(
          !shot.contains(accent, in: CGRect(x: 440, y: 20, width: 80, height: 50), tolerance: 0.04),
          "\(shot.mode): disabled send is not accent")
      }
    }

    @Test func footerBar() {
      let shots = section("inspector-footer", height: 64) { facts, _ in InspectorFooter(issue: facts) }
      Expect.rendered(shots, width: width, height: 64, minInk: 0.002)
    }
  }
}
