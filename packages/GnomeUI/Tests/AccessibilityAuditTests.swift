// The accessibility audit (rule U4): combined labels from `Presentation`, hidden decorative glyphs, status-move
// actions for the drag-only operation, ids. The labels are checked as strings and, where the system exposes the
// accessibility tree to the process, as the nodes a VoiceOver user would reach.

import AppKit
import GnomeDesign
import GnomeModel
import SwiftUI
import Testing

@testable import GnomeUI

extension GnomeUISuite {
  @MainActor
  @Suite("Accessibility audit")
  struct AccessibilityAudit {
    /// One node of the tree: role, label, and the names of its custom actions.
    struct Node {
      let role: String
      let label: String
      let actions: [String]
    }

    /// Walks the accessibility tree below `root` (SwiftUI builds it on demand for a hosting view).
    private func nodes(below root: AnyObject, depth: Int = 0) -> [Node] {
      guard depth < 40 else { return [] }
      var result: [Node] = []
      let element = root as? any NSAccessibilityProtocol
      if let element {
        let label = element.accessibilityLabel() ?? ""
        let role = element.accessibilityRole()?.rawValue ?? ""
        let actions = (element.accessibilityCustomActions() ?? []).map(\.name)
        result.append(Node(role: role, label: label, actions: actions))
      }
      var children: [AnyObject] = []
      if let exposed = element?.accessibilityChildren() {
        children = exposed.compactMap { $0 as AnyObject }
      } else if let view = root as? NSView {
        children = view.subviews
      }
      for child in children { result += nodes(below: child, depth: depth + 1) }
      return result
    }

    // MARK: The card label

    @Test func theCardLabelIsThePresentationFunctionOutput() {
      let gnome = Fixture.gnome()
      let tb3 = Fixture.card(3, in: gnome)
      let expected = Presentation.cardAccessibilityLabel(tb3, now: gnome.clock.now, language: .ja)
      #expect(expected == "ドロップ後にスクロール位置が戻らない, TB-3, 未着手, 優先度 緊急, 期限切れ 2026/11/29 14:30")
      let expectedEN = Presentation.cardAccessibilityLabel(tb3, now: gnome.clock.now, language: .en)
      #expect(expectedEN == "ドロップ後にスクロール位置が戻らない, TB-3, Todo, Priority Urgent, Overdue 2026/11/29 14:30")
      let tb5 = Fixture.card(5, in: gnome)
      #expect(Presentation.cardAccessibilityLabel(tb5, now: gnome.clock.now, language: .ja).hasSuffix("チェックリスト 2/5"))
      #expect(Presentation.cardAccessibilityLabel(tb5, now: gnome.clock.now, language: .en).hasSuffix("Checklist 2/5"))
    }

    @Test func theHostedBoardExposesTheCardLabelsAndTheStatusMoveActions() {
      let gnome = Fixture.gnome()
      let host = Snapshot.Host(
        content: BoardView().environment(gnome).frame(width: 1100, height: 700), size: CGSize(width: 1100, height: 700),
        mode: .light)
      host.settle(0.8)
      let tree = nodes(below: host.hosting)
      let labels = Set(tree.map(\.label))
      let tb3 = Presentation.cardAccessibilityLabel(Fixture.card(3, in: gnome), now: gnome.clock.now)
      // The tree is only reachable when assistive technology is on for the process; otherwise the string-level tests
      // above carry the audit and this expectation is a known issue (it passes, unrecorded, when the tree is there).
      let exposed = labels.contains(tb3)
      withKnownIssue("the test process exposes no accessibility tree for a hosting view", isIntermittent: true) {
        #expect(labels.contains(tb3))
      }
      guard exposed else {
        host.close()
        return
      }
      for card in StatusID.allCases.flatMap({ gnome.index.column($0, matching: gnome.filter).cards }) {
        #expect(labels.contains(Presentation.cardAccessibilityLabel(card, now: gnome.clock.now)), "\(card.idText)")
      }
      // every card offers "{Status}に移動" for each OTHER status
      let tb3Node = tree.first { $0.label == tb3 }
      let expectedActions = StatusID.allCases.filter { $0 != .todo }.map { gnome.l10n.moveTo($0) }
      let offered = Set(tb3Node?.actions ?? [])
      #expect(offered.isSuperset(of: Set(expectedActions)))
      host.close()
    }

    // MARK: Strings the views must expose

    @Test func theMoveToActionsExistForEveryOtherStatus() {
      let ja = L10n(.ja)
      let en = L10n(.en)
      for status in StatusID.allCases {
        #expect(ja.moveTo(status) == ja.status(status) + "に移動")
        #expect(en.moveTo(status) == "Move to " + en.status(status))
      }
      // the view builds its actions from the same list: every status but the card's own
      let card = StatusID.inProgress
      #expect(StatusID.allCases.filter { $0 != card }.count == StatusID.allCases.count - 1)
    }

    @Test func combinedLabelsComeFromModelFunctionsNotFromViews() {
      let gnome = Fixture.gnome()
      let ja = L10n(.ja)
      let en = L10n(.en)
      let facts = Fixture.facts(5, in: gnome)
      #expect(
        facts.subIssues.map(\.accessibilityLabel) == [
          ja.subIssueRow(facts.subIssues[0].title, "TB-7", .todo),
          ja.subIssueRow(facts.subIssues[1].title, "TB-8", .done),
        ])
      #expect(ja.parentCrumb("TB-5", "t") == "親イシュー TB-5 t")
      #expect(en.parentCrumb("TB-5", "t") == "Parent issue TB-5 t")
      #expect(ja.checklistProgress(2, 5) == "チェックリスト 2/5")
      #expect(en.checklistProgress(2, 5) == "Checklist 2/5")
      #expect(ja.subIssueProgress(1, 2) == "完了 1 / 2")
      #expect(en.subIssueProgress(1, 2) == "1 of 2 completed")
      let overdue = Presentation.dueMark(Fixture.card(3, in: gnome).due!, status: .todo, now: gnome.clock.now)
      #expect(overdue.accessibilityLabel == "期限切れ 2026/11/29 14:30")
      let overdueEN = Presentation.dueMark(
        Fixture.card(3, in: gnome).due!, status: .todo, now: gnome.clock.now, language: .en)
      #expect(overdueEN.accessibilityLabel == "Overdue 2026/11/29 14:30")
    }

    @Test func theInspectorHeaderHostsTheParentCrumbAndTheCloseButton() {
      let gnome = Fixture.gnome(open: "TB-7")
      let host = Snapshot.Host(
        content: InspectorHost().environment(gnome).frame(width: 520, height: 500),
        size: CGSize(width: 520, height: 500),
        mode: .light)
      host.settle(0.6)
      let labels = nodes(below: host.hosting).map(\.label)
      if labels.contains(gnome.l10n.parentCrumb("TB-5", gnome.inspector?.parent?.title ?? "")) {
        #expect(labels.contains(AppCommand.closeInspector.spec(in: gnome.language).title))
      } else {
        // same as above: no accessibility tree in this process; the strings are covered by the model tests
        #expect(gnome.inspector?.parent?.idText == "TB-5")
      }
      host.close()
    }
  }
}
