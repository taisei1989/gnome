// Presentation fixtures: a `Gnome` whose board is hand-built PRESENTATION values, with no store, no core and no
// services. It exists for three consumers and no others:
//   - snapshot tests of GnomeUI (every surface, light and dark, at fixed values),
//   - `GNOME_FIXTURE=1`, the shell's inspect-only launch mode (a real window before the store is wired),
//   - UI tests of drag and status changes (`setStatus` moves the fixture card, see `Gnome.movePreview`).
// It is NOT a second data path for the product: `Gnome.live()` never builds one, and nothing here reads or writes
// the board files. The seed is the reference's `seedBoard` (docs/spec/03 section N) plus the v0.2.0 features the
// reference seed lacks (checklists, dues, a parent with sub-issues, runs, comments, a link error), so every
// inspector section has content.
//
// MARK: Usage
//
//   let gnome = Gnome.preview()                        // the seed board, frozen at 2026-11-30 09:00
//   gnome.open(IssueID(text: "TB-5"))                  // the inspector shows PreviewBoard.seed.inspectors[TB-5]
//   var board = PreviewBoard.seed; board.cards.removeAll { $0.status == .done }
//   let sparse = Gnome.preview(board)

public import Foundation
internal import JSCompat
internal import TaskboardCore

nonisolated public struct PreviewBoard: Sendable {
  /// Every issue; the order within one status is the column order (the model's `updatedAt` descending).
  public var cards: [CardFacts]
  /// The inspector of an issue; an issue without an entry gets `PreviewBoard.basicInspector`.
  public var inspectors: [IssueID: InspectorFacts]
  public var favicons: [String: Data] = [:]
  /// `LinkRow.url` -> the preview image `Gnome.linkPreviews` holds.
  public var linkPreviews: [String: Data] = [:]
  public var linkErrorCounts: [LinkErrorCount] = []
  /// The frozen local minute of the preview clock.
  public var now: LocalMinute
  public var mcpEnabled: Bool? = true
  public var mcpSetup: MCPSetup
  public var github: IntegrationsModel.Row
  public var notion: IntegrationsModel.Row
  public var slack: IntegrationsModel.Row
  public var google: IntegrationsModel.Row
  public var notifications: NotificationAuthorization = .prompt
  /// What Settings > コンテキスト shows.
  public var context = ContextFacts(load: .empty)
  /// The update flow the fixture window shows (Settings > 一般 > アップデート, the sidebar row).
  public var update: UpdateState = .upToDate(ProductVersion.text)
  /// Why the fixture cannot install an update (L10n text); nil = it can.
  public var updateBlockedReason: String?

  /// The inspector of `id`: the explicit one, else a basic one derived from the card (never nil for a card).
  public func inspector(for id: IssueID) -> InspectorFacts? {
    if let explicit = inspectors[id] { return explicit }
    return cards.first { $0.id == id }.map(PreviewBoard.basicInspector)
  }

  /// A header, the title, the links and a `作成` row: what an issue with nothing else shows.
  public static func basicInspector(for card: CardFacts) -> InspectorFacts {
    InspectorFacts(
      id: card.id, idText: card.idText, title: card.title, description: "", descriptionRows: [], status: card.status,
      due: card.due, tags: card.tags,
      links: card.links.map {
        LinkRow(
          url: $0.url, label: $0.label, host: $0.host, isClickable: $0.url.hasPrefix("https://"), errorHelp: nil)
      }, parent: nil, subIssues: [], subIssueProgress: nil, timeline: [.created(id: "created", time: "11/27 09:00")])
  }

  /// Moves a card to the TOP of `status` (a status change bumps `updatedAt`, reference) and keeps its inspector and
  /// timeline in step. Used by `Gnome.movePreview` only.
  func moving(_ id: IssueID, to status: StatusID) -> PreviewBoard {
    var next = self
    guard let at = next.cards.firstIndex(where: { $0.id == id }) else { return self }
    let moved = next.cards.remove(at: at).with(status: status)
    next.cards.insert(moved, at: 0)
    if let facts = next.inspector(for: id) {
      let crossesDone = (facts.status == .done) != (status == .done)
      var timeline = facts.timeline
      if crossesDone {
        let time =
          "\(now.month)/\(now.day) " + (now.hour < 10 ? "0" : "") + "\(now.hour):"
          + (now.minute < 10 ? "0" : "") + "\(now.minute)"
        timeline.append(
          status == .done
            ? .completed(id: "c\(timeline.count)", time: time, report: [])
            : .reopened(id: "r\(timeline.count)", time: time))
      }
      next.inspectors[id] = facts.with(status: status, timeline: timeline)
    }
    return next
  }
}

// MARK: - Memberwise construction (internal: tests reach it with `@testable`)

nonisolated extension CardFacts {
  /// A card from plain values (haystack and tag keys derived), for fixtures and tests.
  init(
    number: Int, title: String, status: StatusID, tags: [String] = [], links: [(label: String, url: String)] = [],
    description: String = "", runCount: Int = 0, due: DueValue? = nil, completedAt: Date? = nil
  ) {
    let rows = PreviewBoard.rows(of: description)
    let checkboxes = rows.compactMap { row -> Bool? in
      if case .checkbox(_, _, let checked, _) = row { checked } else { nil }
    }
    self.init(
      id: IssueID(text: "TB-\(number)"), idText: "TB-\(number)", title: title, status: status, runCount: runCount,
      checklist: checkboxes.isEmpty
        ? nil : ChecklistFraction(done: checkboxes.filter { $0 }.count, total: checkboxes.count),
      due: due, tags: tags.map { TagChip(label: $0, paletteIndex: PreviewBoard.paletteIndex($0)) },
      links: links.map { LinkChip(label: $0.label, url: $0.url, host: PreviewBoard.host(of: $0.url)) },
      haystack: JSString(
        (["TB-\(number)", title, description] + tags).joined(separator: "\n").lowercased()),
      tagKeys: Set(tags.map { TagList.key(JSString($0)) }), completedAt: completedAt)
  }

  /// A card that changes status is newly placed there: whatever it was completed at no longer applies.
  func with(status: StatusID) -> CardFacts {
    CardFacts(
      id: id, idText: idText, title: title, status: status, runCount: runCount, checklist: checklist, due: due,
      tags: tags, links: links, haystack: haystack, tagKeys: tagKeys, completedAt: nil)
  }
}

nonisolated extension InspectorFacts {
  init(
    id: IssueID, idText: String, title: String, description: String, descriptionRows: [DescriptionRow],
    status: StatusID, due: DueValue?, tags: [TagChip], links: [LinkRow], parent: ParentCrumb?,
    subIssues: [SubIssueRow], subIssueProgress: ChecklistFraction?, timeline: [TimelineRow]
  ) {
    self.id = id
    self.idText = idText
    self.title = title
    self.description = description
    self.descriptionIsBlank = description.allSatisfy { $0.isWhitespace }
    self.descriptionRows = descriptionRows
    self.status = status
    self.due = due
    self.tags = tags
    self.links = links
    self.parent = parent
    self.subIssues = subIssues
    self.subIssueProgress = subIssueProgress
    self.timeline = timeline
  }

  func with(status: StatusID, timeline: [TimelineRow]) -> InspectorFacts {
    InspectorFacts(
      id: id, idText: idText, title: title, description: description, descriptionRows: descriptionRows,
      status: status, due: due, tags: tags, links: links, parent: parent, subIssues: subIssues,
      subIssueProgress: subIssueProgress, timeline: timeline)
  }
}

// MARK: - Fixture helpers (a tiny, fixture-only reading of descriptions; the product reads them with the core)

nonisolated extension PreviewBoard {
  /// The reference tag colour (docs/spec/02 A.8): 31-multiplier hash of the lowercased scalars, modulo 8.
  static func paletteIndex(_ tag: String) -> Int {
    var hash: UInt32 = 0
    for scalar in tag.lowercased().unicodeScalars { hash = hash &* 31 &+ scalar.value }
    return Int(hash % 8)
  }

  static func host(of url: String) -> String {
    let rest = url.split(separator: "://", maxSplits: 1).last.map(String.init) ?? url
    return String(rest.prefix { $0 != "/" }).lowercased()
  }

  /// One row per source line; `- [ ]`, `* [x]`, `+ [X]` lines (any indentation) are checkboxes. `caretOffset` is the
  /// UTF-16 offset at the end of the line.
  public static func rows(of description: String) -> [DescriptionRow] {
    var offset = 0
    var result: [DescriptionRow] = []
    for (line, text) in description.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
      let source = String(text)
      offset += source.utf16.count
      defer { offset += 1 }
      var indent = 0
      var rest = Substring(source)
      while let first = rest.first, first == " " || first == "\t" {
        indent += first == "\t" ? 4 : 1
        rest = rest.dropFirst()
      }
      let markers: [Character] = ["-", "*", "+"]
      let characters = Array(rest)
      if characters.count >= 6, markers.contains(characters[0]), characters[1] == " ", characters[2] == "[",
        [" ", "x", "X"].contains(characters[3]), characters[4] == "]", characters[5] == " " || characters.count == 5
      {
        let checked = characters[3] != " "
        result.append(
          .checkbox(line: line, indent: indent, checked: checked, text: String(characters.dropFirst(6))))
      } else {
        result.append(.text(line: line, text: source, caretOffset: offset))
      }
    }
    return result
  }
}

// MARK: - The seed

nonisolated extension PreviewBoard {
  /// The reference seed board plus the v0.2.0 features, at 2026-11-30 09:00 (a Monday), clock frozen.
  public static var seed: PreviewBoard { seed(language: .ja) }

  /// Seed board with app-chrome fixture labels derived for `language`.
  public static func seed(language: AppLanguage) -> PreviewBoard {
    let l10n = L10n(language)
    let now = LocalMinute(year: 2026, month: 11, day: 30, hour: 9, minute: 0)
    func due(_ y: Int, _ m: Int, _ d: Int, _ time: (Int, Int)? = nil) -> DueValue {
      guard let value = DueValue(year: y, month: m, day: d, hour: time?.0, minute: time?.1) else {
        preconditionFailure("fixture due is not a valid date")  // SAFETY: the dates below are literals
      }
      return value
    }

    let tb5Description = """
      gh CLI とClaudeのコネクタを使って、貼り付けたURLを実際のタイトルで表示する。

      - [x] GitHub (gh) のタイトル取得
      - [x] Notion コネクタ
      - [ ] Slack トークン連携
        - [ ] auth.test で検証
      - [ ] 設定画面の連携ステータス
      """
    let tb6Description = "- [x] 列とカード\n- [x] ステータスアイコン\n- [x] ドラッグ&ドロップ"
    let tb2Description = "タグだけでなく、あとから担当者でも絞り込めるようにしたい。"

    let cards: [CardFacts] = [
      CardFacts(
        number: 1, title: "ダークモードのコントラストを確認する", status: .backlog, tags: ["design"],
        links: [("Design tokens", "https://www.notion.so/acme/Design-tokens-0a1b2c3d")], due: due(2026, 12, 3)),
      CardFacts(
        number: 2, title: "検索に担当者フィルタを追加する", status: .backlog, tags: ["search"], description: tb2Description),
      CardFacts(
        number: 9, title: "とても長いタイトルのイシューが列の幅で折り返されて表示されることを確認するためのサンプル", status: .backlog,
        tags: ["design", "search", "feature", "a-rather-long-tag-name-that-truncates"]),
      CardFacts(
        number: 3, title: "ドロップ後にスクロール位置が戻らない", status: .todo, tags: ["bug", "board"],
        links: [
          ("#42 Board scroll jumps after drop", "https://github.com/acme/taskboard/issues/42"),
          (
            "HTML Drag and Drop API - Web APIs | MDN",
            "https://developer.mozilla.org/en-US/docs/Web/API/HTML_Drag_and_Drop_API"
          ),
        ], due: due(2026, 11, 29, (14, 30))),
      CardFacts(
        number: 7, title: "Slack のスレッド取得を実装する", status: .todo, tags: ["links"], due: due(2026, 11, 30)),
      CardFacts(number: 4, title: "MCPサーバーの接続手順をまとめる", status: .todo, tags: ["docs", "mcp"]),
      CardFacts(
        number: 5, title: "リンクのタイトルをGitHub・Notion・Slackから取得する", status: .inProgress, tags: ["links", "feature"],
        links: [
          ("#57 Resolve link titles via gh and connectors", "https://github.com/acme/taskboard/pull/57"),
          ("来週のリリース範囲を決めたい", "https://acme.slack.com/archives/C0123456789/p1700000000123456"),
          ("notion.so/acme/Private-Page-9f", "https://www.notion.so/acme/Private-Page-9f"),
        ], description: tb5Description, runCount: 2, due: due(2026, 12, 1, (10, 0))),
      CardFacts(
        number: 6, title: "カンバンの列とステータスアイコンを実装する", status: .done, tags: ["board"], description: tb6Description,
        due: due(2026, 11, 28), completedAt: localInstant(11, 29, 11, 30)),
      CardFacts(
        number: 8, title: "Notion のOAuth接続を確認する", status: .done, tags: ["links"],
        completedAt: localInstant(11, 30, 8, 30)),
    ]

    func card(_ number: Int) -> CardFacts {
      guard let found = cards.first(where: { $0.idText == "TB-\(number)" }) else {
        preconditionFailure("fixture card TB-\(number) missing")  // SAFETY: the list above defines TB-1...TB-9
      }
      return found
    }
    func subRow(_ number: Int) -> SubIssueRow {
      let c = card(number)
      return SubIssueRow(
        id: c.id, idText: c.idText, title: c.title, status: c.status,
        accessibilityLabel: l10n.subIssueRow(c.title, c.idText, c.status))
    }

    let tb5 = card(5)
    let tb5Inspector = InspectorFacts(
      id: tb5.id, idText: tb5.idText, title: tb5.title, description: tb5Description,
      descriptionRows: rows(of: tb5Description), status: .inProgress, due: tb5.due, tags: tb5.tags,
      links: tb5.links.enumerated().map { index, link in
        LinkRow(
          url: link.url, label: link.label, host: link.host, isClickable: true,
          errorHelp: index == 2 ? l10n.linkErrorHelp("notion_not_connected") : nil)
      }, parent: nil, subIssues: [subRow(7), subRow(8)], subIssueProgress: ChecklistFraction(done: 1, total: 2),
      timeline: [
        .created(id: "created", time: "11/29 15:40"),
        .run(
          id: "run-1", time: "11/29 16:02", label: "Claude / Sonnet 5.5", providerKey: "claudeAgent",
          providerName: "Claude", threadURL: "t3code://thread/9f3c"),
        .comment(
          id: "comment-1", time: "11/29 18:20",
          body: rows(of: "Notion の OAuth は DCR まで確認できた。\n- [x] discovery\n- [x] DCR\n- [ ] token refresh")),
        .run(
          id: "run-2", time: "11/30 08:12", label: "Codex / GPT-5.5", providerKey: "codex", providerName: "Codex",
          threadURL: nil),
      ])

    let tb6 = card(6)
    let tb6Inspector = InspectorFacts(
      id: tb6.id, idText: tb6.idText, title: tb6.title, description: tb6Description,
      descriptionRows: rows(of: tb6Description), status: .done, due: tb6.due, tags: tb6.tags, links: [],
      parent: nil, subIssues: [], subIssueProgress: nil,
      timeline: [
        .created(id: "created", time: "11/27 09:00"),
        .completed(
          id: "completed-1", time: "11/28 17:45",
          report: rows(of: "4列のボードとステータスアイコンを実装した。\n- [x] 列ヘッダの件数\n- [x] 列ごとのドロップ先")),
        .reopened(id: "reopened-1", time: "11/29 10:05"),
        .completed(id: "completed-2", time: "11/29 11:30", report: []),
      ])

    let tb7 = card(7)
    let tb7Inspector = InspectorFacts(
      id: tb7.id, idText: tb7.idText, title: tb7.title, description: "", descriptionRows: [], status: .todo,
      due: tb7.due, tags: tb7.tags, links: [],
      parent: ParentCrumb(id: tb5.id, idText: tb5.idText, title: tb5.title), subIssues: [],
      subIssueProgress: nil, timeline: [.created(id: "created", time: "11/29 15:41")])

    return PreviewBoard(
      cards: cards, inspectors: [tb5.id: tb5Inspector, tb6.id: tb6Inspector, tb7.id: tb7Inspector],
      linkErrorCounts: [LinkErrorCount(code: "notion_not_connected", count: 1)], now: now,
      mcpSetup: MCPSetup(
        boardPath: "~/.taskboard/board.json", serverPath: "~/.taskboard/bin/gnome-mcp",
        commands: [
          CopyCommand(
            id: "claude", label: "Claude Code",
            text: "claude mcp add --scope user taskboard -- ~/.taskboard/bin/gnome-mcp"),
          CopyCommand(id: "codex", label: "Codex", text: "codex mcp add taskboard -- ~/.taskboard/bin/gnome-mcp"),
        ]),
      github: IntegrationsModel.Row(
        service: .github, name: "GitHub", status: l10n.connectedAs("octocat"), tone: .ok, action: .none),
      notion: IntegrationsModel.Row(
        service: .notion, name: "Notion", status: l10n.notConnected, tone: .neutral, action: .connect),
      slack: IntegrationsModel.Row(
        service: .slack, name: "Slack", status: l10n.notConnected, tone: .neutral, action: .enterToken),
      google: IntegrationsModel.Row(
        service: .google, name: "Google", status: l10n.notConnected, tone: .neutral, action: .enterClient))
  }
}

// MARK: - The seed with old completions

nonisolated extension PreviewBoard {
  /// A local instant of 2026 in the process calendar, which is the one `LocalClock(fixed:)` reads its day with.
  static func localInstant(_ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
    let parts = DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute)
    guard let date = Calendar.current.date(from: parts) else {
      preconditionFailure("fixture instant is not a valid date")  // SAFETY: the dates passed are literals
    }
    return date
  }

  /// The seed plus three Done issues completed 8 to 25 days before the frozen clock (2026-11-30): the Done column's
  /// 7-day window hides them and its footer has a count to show. A separate board, so the seed's other snapshots keep
  /// their layout.
  public static var withOldCompletions: PreviewBoard {
    var board = seed
    board.cards += [
      CardFacts(
        number: 10, title: "ベンチマークの結果を共有する", status: .done, tags: ["perf"], completedAt: localInstant(11, 22)),
      CardFacts(
        number: 11, title: "リリースノートを書く", status: .done, tags: ["docs"], completedAt: localInstant(11, 18)),
      CardFacts(
        number: 12, title: "古いタグを整理する", status: .done, tags: ["board"], completedAt: localInstant(11, 5)),
    ]
    return board
  }
}

// MARK: - The seed with a link preview

nonisolated extension PreviewBoard {
  /// The Google Docs link that `withLinkPreview` puts on TB-4.
  public static let previewLinkURL = "https://docs.google.com/document/d/1AbCdEfGhIjKlMnOpQrStUv/edit"

  /// The seed with a Google Docs link on TB-4 and its preview image (a 320 x 180 page): the inspector of a connected
  /// Google account. A separate board, so the seed's other snapshots keep their layout.
  public static var withLinkPreview: PreviewBoard {
    var board = seed
    guard let at = board.cards.firstIndex(where: { $0.idText == "TB-4" }) else {
      preconditionFailure("fixture card TB-4 missing")  // SAFETY: the seed defines TB-1...TB-9
    }
    let card = board.cards[at]
    board.cards[at] = CardFacts(
      number: 4, title: card.title, status: card.status, tags: card.tags.map(\.label),
      links: [("MCP サーバーの接続手順", previewLinkURL)])
    board.linkPreviews[previewLinkURL] = previewImage
    return board
  }

  /// A 320 x 180 PNG: a blue title block and grey text lines on an off-white page.
  static let previewImage: Data = {
    let base64 = """
      iVBORw0KGgoAAAANSUhEUgAAAUAAAAC0CAIAAABqhmJGAAACLElEQVR42u3csQmFMBSG0WxlL67meIKVjWtYWdlaqQjGm+Qc/gke
      76tuMPXjZmaFLvkJzARsZgI2MwGbCdjMwge8A8USMAgYEDAgYBAwIGBAwICAQcCAgAEBg4ABAQMCBgQMAgYEDEQO2MdN7DxpCdgE
      jIBNwAIWsAlYwCZgBGwCRsAmYAEL2AQsYBMwAjYBC1jAJmABm4ARsAkYAZuABSxgE7CATcDEChgQMCBgEDAgYEDAgIBBwICAAQGD
      gAEBAwIGBAwCBgQMCBgQMAgYEDDwd8DTvJjZ7QRsJmABmwlYwGYCNhOwgM0EDLgDAwIGBAwCBgQMCBgQMAjYQw6zb55qCNhMwAI2
      E7CZgAVsJmABmwkYcAcGBAwCBgQMCBgQMAgYqDFg53uz/I89BGwmYAGbCdhMwAI2E7CAzdoJGHAHBgQMAgYEDAgYEDAIGKgrYKd5
      89BCwGYCFrCZgAVsAhawmYAFbCZgZyRwRgIEDAgYBAwIGBAwIGAQ8DNO/2b5n4UI2EzAAjYTsJmABWwmYAGbtRMw4A4MCBgEDAgY
      EDAgYBAwUFfAjvUeGyBgEzACNgELWMACRsAmYARsAsYZCQQMCBgQMAgYEDAgYEDAIGBAwICAAQGDgAEBAwIGAQMtBrwOnV3MXw0B
      CxgELGAELGABI2ABg4AFjIAFLGAEbAKmtIABAQMCBgEDAgYEDAgYBAwIGBAwCBgQMCBgQMAgYEDAgIABAYOAAQEDLx0Gk+9mw4bO
      GQAAAABJRU5ErkJggg==
      """
    guard let data = Data(base64Encoded: base64.filter { !$0.isNewline && $0 != " " }) else {
      preconditionFailure("fixture preview image is not base64")  // SAFETY: the literal above
    }
    return data
  }()
}

// MARK: - The seed with a saved context

nonisolated extension ContextFacts {
  /// Three entries as Settings > コンテキスト lists them (one written by an agent), and a finished import.
  public static func sample(language: AppLanguage = .ja) -> ContextFacts {
    let l10n = L10n(language)
    return ContextFacts(
      load: .loaded,
      rows: [
        Row(
          key: "role", value: "個人開発者。macOS アプリを作っている。", authorLabel: l10n.contextAuthorYou, updatedLabel: "11/30 09:00"),
        Row(
          key: "this_week_focus", value: "コンテキスト機能のリリース。\n週末までに設定画面を仕上げる。",
          authorLabel: l10n.contextAuthorAgent("claude-code"), updatedLabel: "11/30 08:40"),
        Row(
          key: "working_hours", value: "平日 10:00-19:00", authorLabel: l10n.contextAuthorYou, updatedLabel: "11/29 18:12"
        ),
      ],
      lastImport: ImportResult(
        added: 2, updated: 1, skipped: 0, message: l10n.contextImported(added: 2, updated: 1, skipped: 0),
        isError: false))
  }
}

nonisolated extension PreviewBoard {
  /// The seed with Settings > コンテキスト showing `context`.
  public static func withContext(_ context: ContextFacts, language: AppLanguage = .ja) -> PreviewBoard {
    var board = seed(language: language)
    board.context = context
    return board
  }
}
