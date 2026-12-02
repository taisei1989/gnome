// Presentation fixtures: a `Gnome` whose board is hand-built PRESENTATION values, with no store, no core and no
// services. It exists for three consumers and no others:
//   - snapshot tests of GnomeUI (every surface, light and dark, at fixed values),
//   - `GNOME_FIXTURE=1`, the shell's inspect-only launch mode (a real window before the store is wired),
//   - UI tests of drag, status and priority changes (`setStatus` moves the fixture card, `setPriority` re-marks it: see
//     `Gnome.movePreview` / `Gnome.markPreview`).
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
internal import GnomeIntegrations
internal import JSCompat
internal import TaskboardCore

nonisolated public struct PreviewBoard: Sendable {
  /// Every issue; the order within one status is the column order (the model's `updatedAt` descending).
  public var cards: [CardFacts]
  /// The inspector of an issue; an issue without an entry gets `PreviewBoard.basicInspector`.
  public var inspectors: [IssueID: InspectorFacts]
  public var favicons: [String: Data] = [:]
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
  /// What the 定期実行 settings tab shows.
  public var automations = AutomationsFacts(load: .loaded, directory: "~/.taskboard/automations")
  /// What the エージェント settings tab shows.
  public var agentSkills = AgentSkillsFacts()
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
      priority: card.priority, due: card.due, tags: card.tags,
      links: card.links.map {
        LinkRow(
          url: $0.url, label: $0.label, faviconKey: $0.faviconKey, isClickable: $0.url.hasPrefix("https://"),
          errorHelp: nil)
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

  /// Sets (nil clears) the priority of a card and of its inspector. Used by `Gnome.markPreview` only.
  func settingPriority(_ id: IssueID, to priority: PriorityID?) -> PreviewBoard {
    var next = self
    guard let at = next.cards.firstIndex(where: { $0.id == id }) else { return self }
    next.cards[at] = next.cards[at].with(priority: priority)
    if let facts = next.inspector(for: id) { next.inspectors[id] = facts.with(priority: priority) }
    return next
  }
}

// MARK: - Memberwise construction (internal: tests reach it with `@testable`)

nonisolated extension CardFacts {
  /// A card from plain values (haystack and tag keys derived), for fixtures and tests. `createdAt` defaults to
  /// 2026-11-27 09:00 (the `作成` row of a basic inspector); its day is read in the process calendar, which is the one
  /// `LocalClock(fixed:)` reads its own day with.
  init(
    number: Int, title: String, status: StatusID, priority: PriorityID? = nil, tags: [String] = [],
    links: [(label: String, url: String)] = [], description: String = "", runCount: Int = 0, due: DueValue? = nil,
    createdAt: Date? = nil, completedAt: Date? = nil
  ) {
    let rows = PreviewBoard.rows(of: description)
    let checkboxes = rows.compactMap { row -> Bool? in
      if case .checkbox(_, _, let checked, _) = row { checked } else { nil }
    }
    let created = createdAt ?? PreviewBoard.localInstant(11, 27, 9, 0)
    let parts = Calendar.current.dateComponents([.year, .month, .day], from: created)
    self.init(
      id: IssueID(text: "TB-\(number)"), idText: "TB-\(number)", title: title, status: status, priority: priority,
      runCount: runCount,
      checklist: checkboxes.isEmpty
        ? nil : ChecklistFraction(done: checkboxes.filter { $0 }.count, total: checkboxes.count),
      due: due, tags: tags.map { TagChip(label: $0, paletteIndex: PreviewBoard.paletteIndex($0)) },
      links: links.map { LinkChip(label: $0.label, url: $0.url, faviconKey: PreviewBoard.faviconKey(of: $0.url)) },
      createdDay: LocalDay(year: parts.year ?? 2026, month: parts.month ?? 11, day: parts.day ?? 27),
      createdAt: created,
      haystack: JSString(
        (["TB-\(number)", title, description] + tags).joined(separator: "\n").lowercased()),
      tagKeys: Set(tags.map { TagList.key(JSString($0)) }), completedAt: completedAt)
  }

  /// A card that changes status is newly placed there: whatever it was completed at no longer applies.
  func with(status: StatusID) -> CardFacts {
    CardFacts(
      id: id, idText: idText, title: title, status: status, priority: priority, runCount: runCount,
      checklist: checklist, due: due, tags: tags, links: links, createdDay: createdDay, createdAt: createdAt,
      haystack: haystack, tagKeys: tagKeys, completedAt: nil)
  }

  func with(priority: PriorityID?) -> CardFacts {
    CardFacts(
      id: id, idText: idText, title: title, status: status, priority: priority, runCount: runCount,
      checklist: checklist, due: due, tags: tags, links: links, createdDay: createdDay, createdAt: createdAt,
      haystack: haystack, tagKeys: tagKeys, completedAt: completedAt)
  }
}

nonisolated extension InspectorFacts {
  init(
    id: IssueID, idText: String, title: String, description: String, descriptionRows: [DescriptionRow],
    status: StatusID, priority: PriorityID? = nil, due: DueValue?, tags: [TagChip], links: [LinkRow],
    parent: ParentCrumb?, subIssues: [SubIssueRow], subIssueProgress: ChecklistFraction?, timeline: [TimelineRow]
  ) {
    self.id = id
    self.idText = idText
    self.title = title
    self.description = description
    self.descriptionIsBlank = description.allSatisfy { $0.isWhitespace }
    self.descriptionRows = descriptionRows
    self.status = status
    self.priority = priority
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
      status: status, priority: priority, due: due, tags: tags, links: links, parent: parent, subIssues: subIssues,
      subIssueProgress: subIssueProgress, timeline: timeline)
  }

  func with(priority: PriorityID?) -> InspectorFacts {
    InspectorFacts(
      id: id, idText: idText, title: title, description: description, descriptionRows: descriptionRows,
      status: status, priority: priority, due: due, tags: tags, links: links, parent: parent, subIssues: subIssues,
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

  /// The real key rule (`FaviconKey`), so a fixture link draws the icon the live app would.
  static func faviconKey(of url: String) -> String {
    HTTPURL(normalizing: JSString(url)).map { FaviconKey.of($0).string } ?? ""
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
        number: 1, title: "ダークモードのコントラストを確認する", status: .backlog, priority: .low, tags: ["design"],
        links: [("Design tokens", "https://www.notion.so/acme/Design-tokens-0a1b2c3d")], due: due(2026, 12, 3),
        createdAt: localInstant(11, 20, 10, 0)),
      CardFacts(
        number: 2, title: "検索に担当者フィルタを追加する", status: .backlog, tags: ["search"], description: tb2Description,
        createdAt: localInstant(11, 22, 18, 30)),
      CardFacts(
        number: 9, title: "とても長いタイトルのイシューが列の幅で折り返されて表示されることを確認するためのサンプル", status: .backlog,
        tags: ["design", "search", "feature", "a-rather-long-tag-name-that-truncates"],
        createdAt: localInstant(11, 25, 9, 15)),
      CardFacts(
        number: 3, title: "ドロップ後にスクロール位置が戻らない", status: .todo, priority: .urgent, tags: ["bug", "board"],
        links: [
          ("#42 Board scroll jumps after drop", "https://github.com/acme/taskboard/issues/42"),
          (
            "HTML Drag and Drop API - Web APIs | MDN",
            "https://developer.mozilla.org/en-US/docs/Web/API/HTML_Drag_and_Drop_API"
          ),
        ], due: due(2026, 11, 29, (14, 30)), createdAt: localInstant(11, 26, 14, 20)),
      CardFacts(
        number: 7, title: "Slack のスレッド取得を実装する", status: .todo, priority: .high, tags: ["links"], due: due(2026, 11, 30),
        createdAt: localInstant(11, 29, 15, 41)),
      CardFacts(
        number: 4, title: "MCPサーバーの接続手順をまとめる", status: .todo, tags: ["docs", "mcp"],
        createdAt: localInstant(11, 28, 11, 0)),
      CardFacts(
        number: 5, title: "リンクのタイトルをGitHub・Notion・Slackから取得する", status: .inProgress, priority: .high,
        tags: ["links", "feature"],
        links: [
          ("#57 Resolve link titles via gh and connectors", "https://github.com/acme/taskboard/pull/57"),
          ("来週のリリース範囲を決めたい", "https://acme.slack.com/archives/C0123456789/p1700000000123456"),
          ("notion.so/acme/Private-Page-9f", "https://www.notion.so/acme/Private-Page-9f"),
        ], description: tb5Description, runCount: 2, due: due(2026, 12, 1, (10, 0)),
        createdAt: localInstant(11, 29, 15, 40)),
      CardFacts(
        number: 6, title: "カンバンの列とステータスアイコンを実装する", status: .done, priority: .medium, tags: ["board"],
        description: tb6Description,
        due: due(2026, 11, 28), completedAt: localInstant(11, 29, 11, 30)),
      CardFacts(
        number: 8, title: "Notion のOAuth接続を確認する", status: .done, tags: ["links"],
        createdAt: localInstant(11, 29, 10, 0), completedAt: localInstant(11, 30, 8, 30)),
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
      descriptionRows: rows(of: tb5Description), status: .inProgress, priority: tb5.priority, due: tb5.due,
      tags: tb5.tags,
      links: tb5.links.enumerated().map { index, link in
        LinkRow(
          url: link.url, label: link.label, faviconKey: link.faviconKey, isClickable: true,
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
      descriptionRows: rows(of: tb6Description), status: .done, priority: tb6.priority, due: tb6.due,
      tags: tb6.tags, links: [],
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
      priority: tb7.priority, due: tb7.due, tags: tb7.tags, links: [],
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

// MARK: - The seed with every status

nonisolated extension PreviewBoard {
  /// The seed plus one issue in each of In Review, Canceled and Duplicate (and a second Canceled one), so all seven columns,
  /// the hidden-columns panel and the list's groups have content. A separate board, so the seed's snapshots keep their
  /// layout.
  public static var withEveryStatus: PreviewBoard {
    var board = seed
    board.cards += [
      CardFacts(
        number: 13, title: "認証まわりのPRをレビューする", status: .inReview, priority: .high, tags: ["links"],
        createdAt: localInstant(11, 30, 8, 0)),
      CardFacts(
        number: 14, title: "古いMCP設定の移行案", status: .canceled, tags: ["mcp"], createdAt: localInstant(11, 21, 9, 0)),
      CardFacts(
        number: 15, title: "カードの余白を詰める案", status: .canceled, priority: .low, tags: ["design"],
        createdAt: localInstant(11, 24, 13, 0)),
      CardFacts(
        number: 16, title: "ドロップ後にスクロール位置が戻る (重複)", status: .duplicate, tags: ["bug"],
        createdAt: localInstant(11, 27, 16, 0)),
    ]
    return board
  }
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

// MARK: - The seed with schedulers (定期実行)

nonisolated extension AutomationsFacts {
  /// The two schedulers of docs/AUTOMATIONS.md as the settings tab draws them: meeting-to-gnome with the 12/1 10:31 run that
  /// updated TB-13 (not on the seed board: its chip is disabled) and TB-3, a failed run and a run that registered nothing;
  /// the prompts of its manifest. `tab` picks what the right side shows.
  public static func sample(
    language: AppLanguage = .ja, tab: AutomationsTab = .runs, highlighted: Bool = false
  ) -> AutomationsFacts {
    let l10n = L10n(language)
    let directory = "/Users/me/.taskboard/automations"
    func chip(_ id: String, _ title: String, _ action: String, onBoard: Bool) -> TaskChip {
      TaskChip(
        id: id, issue: onBoard ? IssueID(text: id) : nil, label: "\(id) \(title) · \(l10n.automationsAction(action))",
        help: onBoard ? l10n.automationsChipHelp(id) : l10n.automationsChipNotOnBoard)
    }
    let wg = "実証実験WG定例"
    let runs = [
      DayGroup(
        title: "12/1",
        runs: [
          RunRow(
            id: "2026-12-01T11:00:12+09:00", runID: "2026-12-01T11:00:12+09:00", time: "11:00",
            badge: l10n.automationsFailed, isFailure: true, trigger: l10n.automationsTrigger("mail"),
            summary: "Gemini メモの取得に失敗した",
            tasks: [], skippedLabel: nil, skipped: [], error: "gws: 401 invalid_grant (トークンの期限切れ)", cost: nil,
            isHighlighted: false),
          RunRow(
            id: "2026-12-01T10:31:40+09:00", runID: "2026-12-01T10:31:40+09:00", time: "10:31",
            badge: l10n.automationsUpdated(2), isFailure: false, trigger: l10n.automationsTrigger("schedule"),
            summary: "『\(wg)』から2件を更新",
            tasks: [
              chip("TB-13", "命題評価の検証の土台を仕上げてハジメさんと合意する", "updated", onBoard: false),
              chip("TB-3", "ドロップ後にスクロール位置が戻らない", "updated", onBoard: true),
            ], skippedLabel: l10n.automationsSkipped(1), skipped: ["正解データ生成のスキルを作る: 共有の場のため新規登録しない"], error: nil,
            cost: l10n.automationsCost(1.13), isHighlighted: highlighted),
          RunRow(
            id: "2026-12-01T09:10:05+09:00", runID: "2026-12-01T09:10:05+09:00", time: "09:10",
            badge: l10n.automationsNothingRegistered, isFailure: false, trigger: l10n.automationsTrigger("schedule"),
            summary: "『朝会』に自分の担当はなかった", tasks: [], skippedLabel: nil, skipped: [], error: nil,
            cost: l10n.automationsCost(0.42), isHighlighted: false),
        ]),
      DayGroup(
        title: "11/30",
        runs: [
          RunRow(
            id: "2026-11-30T17:02:00+09:00", runID: "2026-11-30T17:02:00+09:00", time: "17:02",
            badge: l10n.automationsAdded(1), isFailure: false, trigger: l10n.automationsTrigger("mail"),
            summary: "『リリース準備』から1件を追加",
            tasks: [chip("TB-5", "リンクのタイトルをGitHub・Notion・Slackから取得する", "added", onBoard: true)],
            skippedLabel: nil, skipped: [], error: nil, cost: l10n.automationsCost(0.9), isHighlighted: false)
        ]),
    ]
    let skillPath = "/Users/me/.agents/skills/meeting-to-gnome/SKILL.md"
    func entry(_ label: String, _ path: String, _ size: String, selected: Bool = false, missing: Bool = false)
      -> PromptEntry
    {
      PromptEntry(
        label: label, path: path, sizeLabel: missing ? "" : size, modifiedLabel: missing ? "" : "11/28 20:15",
        isMissing: missing, isSelected: selected)
    }
    let skill = entry("skill: meeting-to-gnome", skillPath, "12 KB", selected: true)
    let groups = [
      PromptGroup(
        role: .system, title: l10n.automationsRole(.system),
        entries: [skill, entry("分類方針", "/Users/me/.agents/skills/meeting-to-gnome/policy.md", "3 KB")]),
      PromptGroup(
        role: .user, title: l10n.automationsRole(.user),
        entries: [
          entry(
            "判断役への指示", "/Users/me/.claude/scheduled-tasks/meeting-to-gnome/lib/judge_prompt.md", "1 KB",
            missing: false)
        ]),
      PromptGroup(
        role: .settings, title: l10n.automationsRole(.settings),
        entries: [
          entry("権限", "/Users/me/.claude/scheduled-tasks/meeting-to-gnome/headless-settings.json", "1 KB")
        ]),
    ]
    let promptText = """
      ---
      name: meeting-to-gnome
      description: Google Meet の Gemini メモから、自分の担当をカードにする。
      ---

      # meeting-to-gnome

      ## 手順
      1. メールから議事録の本文を取得する。
      2. 自分の担当だけを候補にする。共有の場の発言は新規登録しない。
      3. `list_tasks` で同じ source のカードを探し、あれば `update_task`、なければ `add_task`。

      ## 注意
      - **これは Markdown の原文**として表示される。
      """
    let log = """
      2026-12-01 10:30:02 start trigger=schedule
      2026-12-01 10:30:41 fetched 1 mail
      2026-12-01 10:31:40 judged 4 candidates: 2 update, 1 skip
      2026-12-01 10:31:40 done cost=1.13
      """
    let detail = Detail(
      id: "meeting-to-gnome", name: "会議 → タスク", description: "Google Meet の Gemini メモから自分の担当をカードにする。",
      schedule: "10分ごと(8時〜)。Gemini メモのメールが届いたときも起動",
      launchdLine: l10n.automationsLaunchd(.loaded) + " · " + l10n.automationsExitCode(0), launchdTone: .ok,
      heartbeatLine: l10n.automationsHeartbeat("12/1 11:10"), days: runs,
      unreadableNote: l10n.automationsUnreadable(2), promptGroups: groups, selectedPrompt: skill,
      promptText: TextPane(text: promptText), log: TextPane(text: log, message: l10n.automationsLogNote(300)))
    let list = [
      SchedulerRow(
        id: "meeting-to-gnome", name: "会議 → タスク", schedule: "10分ごと(8時〜)。Gemini メモのメールが届いたときも起動",
        tone: .bad, statusLabel: l10n.automationsFailed, lastActivity: "12/1 11:00", isSelected: true),
      SchedulerRow(
        id: "weekly-review", name: "週次レビュー", schedule: "毎週金曜 17:00", tone: .warn,
        statusLabel: l10n.automationsLaunchd(.notLoaded), lastActivity: l10n.automationsNoActivity, isSelected: false),
    ]
    return AutomationsFacts(
      load: .loaded, directory: directory, schedulers: list,
      broken: [
        BrokenRow(
          path: directory + "/old.json", reason: l10n.automationsBrokenReason(.unsupportedVersion))
      ], tab: tab, detail: detail)
  }

  /// No manifest at all: the explanation with the directory to put them in, and one broken file.
  public static func empty(language: AppLanguage = .ja, broken: Bool = false) -> AutomationsFacts {
    let l10n = L10n(language)
    let directory = "/Users/me/.taskboard/automations"
    return AutomationsFacts(
      load: .loaded, directory: directory,
      broken: broken
        ? [BrokenRow(path: directory + "/meeting.json", reason: l10n.automationsBrokenReason(.missingField("id")))] : []
    )
  }

  /// The same facts with the log tab's pane or another tab showing.
  public func showing(_ tab: AutomationsTab) -> AutomationsFacts {
    var copy = self
    copy.tab = tab
    return copy
  }
}

nonisolated extension PreviewBoard {
  /// The seed with the 定期実行 tab showing `automations`, and TB-3's timeline carrying the scheduler row that opens it.
  public static func withAutomations(_ automations: AutomationsFacts, language: AppLanguage = .ja) -> PreviewBoard {
    var board = seed(language: language)
    board.automations = automations
    if let card = board.cards.first(where: { $0.idText == "TB-3" }) {
      let base = board.inspector(for: card.id) ?? basicInspector(for: card)
      board.inspectors[card.id] = base.with(
        status: base.status,
        timeline: base.timeline + [
          .automation(
            id: "automation-1", time: "12/1 10:31",
            label: L10n(language).automationsTimeline(name: "会議 → タスク", action: "updated"), source: "実証実験WG定例",
            schedulerID: "meeting-to-gnome", runID: "2026-12-01T10:31:40+09:00")
        ])
    }
    return board
  }
}

// MARK: - The seed with required skills (Settings > エージェント)

nonisolated extension AgentSkillsFacts {
  /// Three cached projects as the tab draws them: ranga on its built-in default (`ranga-ship`, so the 既定 note shows), a project
  /// whose owner chose two skills, and one with no installed skill to offer (a disabled menu, nothing required).
  public static func sample(language: AppLanguage = .ja) -> AgentSkillsFacts {
    let l10n = L10n(language)
    func choices(_ names: [String], required: Set<String>) -> [SkillChoice] {
      names.map { SkillChoice(name: $0, isRequired: required.contains($0)) }
    }
    let installed = ["git-commit", "ranga-ship", "swiftui-pro"]
    return AgentSkillsFacts(
      projects: [
        ProjectRow(
          id: "p-ranga", title: "ranga", root: "/Users/me/work/ranga", required: ["ranga-ship"], isDefault: true,
          choices: choices(installed, required: ["ranga-ship"])),
        ProjectRow(
          id: "p-gnome", title: "gnome", root: "/Users/me/work/gnome", required: ["git-commit", "swiftui-pro"],
          isDefault: false, choices: choices(installed, required: ["git-commit", "swiftui-pro"])),
        ProjectRow(
          id: "p-docs", title: "docs-with-a-rather-long-project-title", root: "/Users/me/work/docs", required: [],
          isDefault: false, choices: []),
      ], updatedLabel: l10n.agentSkillsUpdated("12/2 10:30"))
  }

  /// No project cached yet; `refreshing` shows the fetch in flight, `error` the bridge's text.
  public static func empty(
    language: AppLanguage = .ja, refreshing: Bool = false, error: String? = nil
  ) -> AgentSkillsFacts {
    AgentSkillsFacts(
      projects: [], updatedLabel: L10n(language).agentSkillsNeverUpdated, isRefreshing: refreshing, error: error)
  }

  /// The same facts with a fetch in flight, or with a failed one (the cache stays).
  public func with(refreshing: Bool, error: String? = nil) -> AgentSkillsFacts {
    var copy = self
    copy.isRefreshing = refreshing
    copy.error = error
    return copy
  }
}

nonisolated extension PreviewBoard {
  /// The seed with Settings > エージェント showing `agentSkills`.
  public static func withAgentSkills(_ agentSkills: AgentSkillsFacts, language: AppLanguage = .ja) -> PreviewBoard {
    var board = seed(language: language)
    board.agentSkills = agentSkills
    return board
  }
}
