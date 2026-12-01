import Testing

@testable import GnomeModel

/// The fixture model (Fixtures.swift) and the due-mark rules the views need to render at all.
@MainActor
@Suite("Preview fixtures")
struct PreviewFixtureTests {
  private let today = LocalMinute(year: 2026, month: 11, day: 30, hour: 9, minute: 0)

  private func mark(_ y: Int, _ m: Int, _ d: Int, _ time: (Int, Int)? = nil, status: StatusID = .todo)
    -> Presentation.DueMark
  {
    let due = DueValue(year: y, month: m, day: d, hour: time?.0, minute: time?.1)!
    return Presentation.dueMark(due, status: status, now: today)
  }

  /// docs/spec/02 A.2 "Number formatting": today = 2026-11-30.
  @Test func dueLabelsFollowTheReference() {
    #expect(mark(2026, 11, 30).text == "今日")
    #expect(mark(2026, 12, 1, (9, 0)).text == "明日 09:00")
    #expect(mark(2026, 12, 3).text == "12/3")
    #expect(mark(2026, 11, 2, (14, 30)).text == "11/2 14:30")
    #expect(mark(2027, 1, 9).text == "2027/1/9")
    #expect(mark(2026, 12, 3, (14, 30)).accessibilityLabel == "期限 2026/12/3 14:30")
  }

  @Test func overdueFollowsTheDueEndAndNeverAppliesToDone() {
    #expect(!mark(2026, 11, 30).isOverdue)  // a date-only due ends at 23:59
    #expect(mark(2026, 11, 29).isOverdue)
    #expect(mark(2026, 11, 30, (8, 59)).isOverdue)
    #expect(!mark(2026, 11, 30, (9, 0)).isOverdue)
    #expect(!mark(2026, 11, 29, status: .done).isOverdue)
    #expect(mark(2026, 11, 29).accessibilityLabel == "期限切れ 2026/11/29")
  }

  @Test func dueEditorInputIsCalendarValidated() {
    #expect(DueValue(year: 2026, month: 2, day: 29) == nil)
    #expect(DueValue(year: 2028, month: 2, day: 29) != nil)
    #expect(DueValue(year: 2026, month: 13, day: 1) == nil)
    #expect(DueValue(year: 2026, month: 1, day: 1, hour: 24, minute: 0) == nil)
    #expect(DueValue(year: 2026, month: 1, day: 1, hour: 9, minute: nil) == nil)
  }

  @Test func theSeedBoardHasTheReferenceFourColumnsAndTheReferenceCards() {
    let gnome = Gnome.preview()
    #expect(gnome.index.total == PreviewBoard.seed.cards.count)
    // the seed is the reference board: the three statuses added later (D19) start empty
    for status: StatusID in [.backlog, .todo, .inProgress, .done] {
      #expect(!gnome.index.column(status, matching: gnome.filter).cards.isEmpty, "\(status)")
    }
    for status: StatusID in [.inReview, .canceled, .duplicate] {
      #expect(gnome.index.column(status, matching: gnome.filter).cards.isEmpty, "\(status)")
    }
    #expect(gnome.index.card(IssueID(text: "TB-5"))?.checklist == ChecklistFraction(done: 2, total: 5))
    #expect(gnome.index.labelOptions.first?.count ?? 0 >= 2)  // count descending
  }

  @Test func selectionOpensThePreviewInspectorAndTheParentCrumbResolves() {
    let gnome = Gnome.preview()
    gnome.open(IssueID(text: "TB-7"))
    #expect(gnome.inspector?.parent?.idText == "TB-5")
    gnome.open(IssueID(text: "TB-1"))  // no explicit inspector: the basic one
    #expect(gnome.inspector?.title == "ダークモードのコントラストを確認する")
    gnome.perform(.closeInspector)
    #expect(gnome.inspector == nil)
  }

  @Test func seedPreviewFollowsTheLanguageAndKeepsTheOpenIssueAndEdits() throws {
    let preferences = Preferences(defaults: freshDefaults(), preferredLanguages: { ["en-GB"] })
    let gnome = Gnome.preview(preferences: preferences)
    let id = IssueID(text: "TB-5")
    gnome.open(id)

    #expect(gnome.integrations.google.status == "Not connected")
    let english = try #require(gnome.inspector)
    #expect(
      english.links.compactMap(\.errorHelp) == ["Notion is not connected. Connect it in Settings → Integrations."])
    #expect(english.subIssues.first?.accessibilityLabel.hasSuffix(", Todo") == true)

    gnome.setStatus(id, .done)
    preferences.language = .ja

    #expect(gnome.integrations.google.status == "未接続")
    let japanese = try #require(gnome.inspector)
    #expect(japanese.id == id)
    #expect(japanese.links.compactMap(\.errorHelp) == ["Notion が未接続です。設定の「連携」から接続してください。"])
    #expect(japanese.subIssues.first?.accessibilityLabel.hasSuffix(", 未着手") == true)
    #expect(japanese.status == .done)
    #expect(gnome.index.column(.done, matching: gnome.filter).cards.first?.id == id)
    #expect(japanese.timeline.count == english.timeline.count + 1)
  }

  @Test func searchAndLabelFacetRunOnTheFixtureHaystacks() {
    let gnome = Gnome.preview()
    gnome.query = "スクロール"
    let todo = gnome.index.column(.todo, matching: gnome.filter).cards
    #expect(todo.map(\.idText) == ["TB-3"])
    gnome.query = ""
    gnome.setLabelFilter(gnome.index.labelOptions.first { $0.label == "links" }!.key, selected: true)
    let ids = StatusID.allCases.flatMap { gnome.index.column($0, matching: gnome.filter).cards.map(\.idText) }
    #expect(Set(ids) == ["TB-5", "TB-7", "TB-8"])
  }

  @Test func settingAStatusMovesTheFixtureCardToTheTopOfItsColumn() {
    let gnome = Gnome.preview()
    let id = IssueID(text: "TB-1")
    gnome.setStatus(id, .inProgress)
    #expect(gnome.index.column(.inProgress, matching: gnome.filter).cards.first?.id == id)
    #expect(gnome.index.column(.backlog, matching: gnome.filter).cards.contains { $0.id == id } == false)
    gnome.setStatus(id, .done)
    gnome.open(id)
    #expect(gnome.inspector?.status == .done)
    if case .completed(_, _, let report)? = gnome.inspector?.timeline.last {
      #expect(report.isEmpty)
    } else {
      Issue.record("crossing Done records a completed row")
    }
    // the same status again is a no-op
    gnome.setStatus(id, .done)
    #expect(gnome.index.column(.done, matching: gnome.filter).cards.filter { $0.id == id }.count == 1)
  }

  @Test func dragFreezeIsUnaffectedByTheFixture() {
    let gnome = Gnome.preview()
    gnome.dragBegan([IssueID(text: "TB-1")])
    #expect(gnome.draggedIDs.count == 1)
    gnome.dragEnded()
    #expect(gnome.draggedIDs.isEmpty)
  }
}
