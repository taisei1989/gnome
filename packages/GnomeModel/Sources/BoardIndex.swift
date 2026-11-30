// BoardIndex: everything the UI reads about the board, derived ONCE per board snapshot (pure, Sendable). It is the
// only shape views see (as presentation values, see PresentationValues.swift); they never walk `board.tasks`
// themselves (docs/spec/05 pitfalls 1-2).
//
// Dominant access patterns, traced through this structure:
//   board render   4 x `column(_:matching:)`: ids pre-sorted per status (updatedAt desc, stable), filtered by a
//                  precomputed JS-lowercased haystack through the core `TaskFilter` shared with MCP `list_tasks`:
//                  one `includes` per task per keystroke; no sort, no lowercasing, no checklist parse on the hot path.
//   card render    `CardFacts` precomputed (title, run count, checklist progress, due, chips). The due LABEL and
//                  overdue depend on the clock, so they are computed in the view from `card.due` + `clock.now`.
//   sidebar        `sidebarTags` (count desc, then `localizedCompare`), `total`.
//   inspector      O(1) `task(_:)`, `parent(of:)`; `subIssues(of:)` from the children map built here.
//   tag reconcile  `hasTag(_:)`: O(1) set lookup (Gnome.receive clears a vanished tag filter).
//   settings       `linkErrorCounts` (live; CHANGE: the reference recomputed it only on re-render).
//
// MARK: Usage
//
//   let column = gnome.index.column(.inProgress, matching: gnome.filter)     // ColumnFacts
//   Text(gnome.index.total, format: .number)                                  // sidebar "Issues" count (unfiltered)
//   gnome.index.hasTag(tag)                                                   // reconcile a tag filter

internal import Foundation
internal import GnomeIntegrations
internal import JSCompat
internal import TaskboardCore

nonisolated public struct BoardIndex: Sendable {
  public static let empty = BoardIndex()

  /// Internal: the board the facts were derived from (views never see it).
  let board: Board
  public var total: Int { isPreview ? previewTotal : board.tasks.count }
  private var previewTotal = 0
  /// "Issues" / "イシュー" with the unfiltered total.
  public func sidebarIssues(in language: AppLanguage = .ja) -> SidebarRow {
    SidebarRow(item: .issues, title: L10n(language).issues, count: total, paletteIndex: nil)
  }
  public var sidebarIssues: SidebarRow { sidebarIssues(in: .ja) }
  /// Tag rows: count descending, then a locale-aware compare (the core only counts).
  public let sidebarTags: [SidebarRow]
  /// Link error code to count, over all links in the error state (`l.error ?? "failed"`).
  public let linkErrorCounts: [LinkErrorCount]

  private let cardsByID: [IssueID: CardFacts]
  private let orderByStatus: [StatusID: [IssueID]]  // updatedAt desc, stable
  private let childrenByParent: [IssueID: [IssueID]]  // board (creation) order
  private let tagKeys: Set<JSString>
  /// True only for a fixture index (`init(preview:)`): there is no core board behind it, so `column` filters on the
  /// cards' own haystacks instead of `TaskFilter`.
  private var isPreview = false

  /// The empty board, built without the heavy initializer (the placeholder launch path reads it).
  private init() {
    board = .empty
    sidebarTags = []
    linkErrorCounts = []
    cardsByID = [:]
    orderByStatus = [:]
    childrenByParent = [:]
    tagKeys = []
  }

  /// O(n log n): one pass to build facts, one stable sort per status, one pass for children, tags and link errors.
  init(board: Board) {
    var cards: [IssueID: CardFacts] = [:]
    var grouped: [StatusID: [BoardTask]] = [:]
    var children: [IssueID: [IssueID]] = [:]
    var errorOrder: [String] = []
    var errorCounts: [String: Int] = [:]
    for task in board.tasks {
      let id = IssueID(task.id)
      cards[id] = CardFacts(task: task)
      grouped[StatusID(task.status), default: []].append(task)
      if let parent = task.parent { children[IssueID(parent), default: []].append(id) }
      for link in task.links {
        guard case .error(let code) = link.state else { continue }
        let key = code?.string ?? LinkErrorCode.failed.rawValue  // `l.error ?? 'failed'`
        if errorCounts[key] == nil { errorOrder.append(key) }
        errorCounts[key, default: 0] += 1
      }
    }
    let tagCounts = board.tagCounts()
    self.board = board
    cardsByID = cards
    orderByStatus = grouped.mapValues { $0.sortedByUpdatedDescending().map { IssueID($0.id) } }
    childrenByParent = children
    tagKeys = Set(tagCounts.map { TagList.key($0.tag) })
    // Count descending, then a locale-aware compare (`a.tag.localeCompare(b.tag)`); the core only counts.
    sidebarTags =
      tagCounts
      .sorted {
        $0.count != $1.count ? $0.count > $1.count : $0.tag.string.localizedCompare($1.tag.string) == .orderedAscending
      }
      .map {
        SidebarRow(
          item: .tag(TagKey($0.tag)), title: $0.tag.string, count: $0.count, paletteIndex: tagPaletteIndex($0.tag))
      }
    linkErrorCounts = errorOrder.map { LinkErrorCount(code: $0, count: errorCounts[$0] ?? 0) }
  }

  /// A fixture index from presentation values (Fixtures.swift): no core board, cards in the given order per status.
  init(preview: PreviewBoard) {
    board = .empty
    var order: [StatusID: [IssueID]] = [:]
    var cards: [IssueID: CardFacts] = [:]
    var counts: [String: (display: String, count: Int, palette: Int)] = [:]
    for card in preview.cards {
      order[card.status, default: []].append(card.id)
      cards[card.id] = card
      for tag in card.tags {
        let key = tag.label.lowercased()
        let existing = counts[key]
        counts[key] = (existing?.display ?? tag.label, (existing?.count ?? 0) + 1, tag.paletteIndex)
      }
    }
    cardsByID = cards
    orderByStatus = order
    childrenByParent = [:]
    tagKeys = Set(preview.cards.flatMap(\.tagKeys))
    sidebarTags = counts.values
      .sorted {
        $0.count != $1.count ? $0.count > $1.count : $0.display.localizedCompare($1.display) == .orderedAscending
      }
      .map {
        SidebarRow(
          item: .tag(TagKey(JSString($0.display))), title: $0.display, count: $0.count, paletteIndex: $0.palette)
      }
    linkErrorCounts = preview.linkErrorCounts
    isPreview = true
    previewTotal = preview.cards.count
  }

  public func card(_ id: IssueID) -> CardFacts? { cardsByID[id] }
  public func hasIssue(_ id: IssueID) -> Bool { cardsByID[id] != nil }
  public func hasTag(_ tag: TagKey) -> Bool { tagKeys.contains(tag.key) }

  public func column(_ status: StatusID, matching filter: BoardFilter) -> ColumnFacts {
    if isPreview {
      let query = JSString(filter.query).trim().toLowerCase()
      let cards = (orderByStatus[status] ?? []).compactMap { cardsByID[$0] }.filter { card in
        (filter.tag.map { card.tagKeys.contains($0.key) } ?? true) && (query.isEmpty || card.haystack.includes(query))
      }
      return ColumnFacts(status: status, cards: cards)
    }
    let taskFilter = filter.taskFilter
    let cards = (orderByStatus[status] ?? []).compactMap { id -> CardFacts? in
      guard let card = cardsByID[id], let task = board.task(id: id.raw) else { return nil }
      return taskFilter.matches(task, haystack: card.haystack) ? card : nil
    }
    return ColumnFacts(status: status, cards: cards)
  }

  // MARK: Internal (the model resolves; views never see core types)

  func task(_ id: IssueID) -> BoardTask? { board.task(id: id.raw) }

  func subIssues(of id: IssueID) -> [BoardTask] { (childrenByParent[id] ?? []).compactMap(task) }

  func parent(of task: BoardTask) -> BoardTask? {
    guard let parent = task.parent else { return nil }
    return board.task(id: parent.raw)
  }
}
