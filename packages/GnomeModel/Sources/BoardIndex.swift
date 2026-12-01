// BoardIndex: everything the UI reads about the board, derived ONCE per board snapshot (pure, Sendable). It is the
// only shape views see (as presentation values, see PresentationValues.swift); they never walk `board.tasks`
// themselves (docs/spec/05 pitfalls 1-2).
//
// Dominant access patterns, traced through this structure:
//   board render   4 x `column(_:matching:)`: ids pre-sorted per status (updatedAt desc, stable), filtered by a
//                  precomputed JS-lowercased haystack through the core `TaskFilter` shared with MCP `list_tasks`:
//                  one `includes` per task per keystroke; no sort, no lowercasing, no checklist parse on the hot path.
//                  The Done column's age window is one `Date` comparison per card against its precomputed
//                  `completedAt`. The Filter menu's facets (statuses, priorities, labels, created) are set lookups
//                  and comparisons on the card's own presentation values.
//   card render    `CardFacts` precomputed (title, run count, checklist progress, due, chips). The due LABEL and
//                  overdue depend on the clock, so they are computed in the view from `card.due` + `clock.now`.
//   sidebar        `total`. Filter menu: `labelOptions` (count desc, then `localizedCompare`).
//   inspector      O(1) `task(_:)`, `parent(of:)`; `subIssues(of:)` from the children map built here.
//   label reconcile `hasTag(_:)`: O(1) set lookup (Gnome.receive drops a vanished label from the label facet).
//   settings       `linkErrorCounts` (live; CHANGE: the reference recomputed it only on re-render).
//
// Each snapshot after the first is built on the previous index (`updated(to:)`): the card facts of every task that did not
// change are carried over, because building them (haystack, checklist parse, link labels) was most of the cost and a move
// changes one task. The result is always equal to a fresh `init(board:)`.
//
// MARK: Usage
//
//   let column = gnome.index.column(.inProgress, matching: gnome.filter)     // ColumnFacts
//   Text(gnome.index.total, format: .number)                                  // sidebar "Issues" count (unfiltered)
//   gnome.index.hasTag(tag)                                                   // reconcile the label facet
//   gnome.index.labelOptions                                                  // the Filter menu's Labels submenu

internal import Foundation
internal import GnomeIntegrations
internal import JSCompat
internal import TaskboardCore
internal import TaskboardStore

nonisolated public struct BoardIndex: Sendable {
  public static let empty = BoardIndex()

  /// Internal: the board the facts were derived from (views never see it).
  let board: Board
  public var total: Int { isPreview ? previewTotal : board.tasks.count }
  private var previewTotal = 0
  /// "Issues" / "イシュー" with the unfiltered total.
  public func sidebarIssues(in language: AppLanguage = .ja) -> SidebarRow {
    SidebarRow(item: .issues, title: L10n(language).issues, count: total)
  }
  public var sidebarIssues: SidebarRow { sidebarIssues(in: .ja) }
  /// Every label on the board for the Filter menu: count descending, then a locale-aware compare (the core only counts).
  public let labelOptions: [LabelOption]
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
    labelOptions = []
    linkErrorCounts = []
    cardsByID = [:]
    orderByStatus = [:]
    childrenByParent = [:]
    tagKeys = []
  }

  /// O(n log n): one pass to build facts, one stable sort per status, one pass for children, tags and link errors.
  /// With a `previous` index, the facts of every task that did not change since it are reused instead of rebuilt (they
  /// are most of the work, and a move or an agent write changes one task). The result is equal to a fresh build in every
  /// observable: reuse is keyed on the whole `BoardTask`, so a task that differs in ANY field is rebuilt.
  /// `zone` reads the zone-less stamps of a hand-edited file when a Done task's completion instant is derived.
  init(board: Board, reusing previous: BoardIndex? = nil, zone: any JSTimeZone = SystemTimeZone()) {
    self.init(board: board, carried: previous?.carried(to: board).facts ?? [], zone: zone)
  }

  /// The index of `board` built on this one, or nil when `board` is the very board this index was built from (every
  /// task equal, same order, same `nextNumber`). One comparison pass decides both, so an unchanged snapshot costs only
  /// that pass and `Gnome.receive` keeps the index it has: a re-delivered snapshot invalidates nothing.
  func updated(to board: Board, zone: any JSTimeZone = SystemTimeZone()) -> BoardIndex? {
    let carry = carried(to: board)
    return carry.isSameBoard ? nil : BoardIndex(board: board, carried: carry.facts, zone: zone)
  }

  /// `carried` holds, by position in `board.tasks`, the facts a previous index lends (nil: build them).
  private init(board: Board, carried: [CardFacts?], zone: any JSTimeZone) {
    let tasks = board.tasks
    var cards: [IssueID: CardFacts] = [:]
    cards.reserveCapacity(tasks.count)
    var grouped: [StatusID: [(stamp: JSString, id: IssueID)]] = [:]
    var children: [IssueID: [IssueID]] = [:]
    var errorOrder: [String] = []
    var errorCounts: [String: Int] = [:]
    for (position, task) in tasks.enumerated() {
      let id = IssueID(task.id)
      cards[id] = (position < carried.count ? carried[position] : nil) ?? CardFacts(task: task, zone: zone)
      grouped[StatusID(task.status), default: []].append((task.updatedAt.raw, id))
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
    orderByStatus = grouped.mapValues(BoardIndex.updatedDescending)
    childrenByParent = children
    tagKeys = Set(tagCounts.map { TagList.key($0.tag) })
    // Count descending, then a locale-aware compare (`a.tag.localeCompare(b.tag)`); the core only counts.
    labelOptions =
      tagCounts
      .sorted {
        $0.count != $1.count ? $0.count > $1.count : $0.tag.string.localizedCompare($1.tag.string) == .orderedAscending
      }
      .map {
        LabelOption(
          key: TagKey($0.tag), label: $0.tag.string, count: $0.count, paletteIndex: tagPaletteIndex($0.tag))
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
    labelOptions = counts.values
      .sorted {
        $0.count != $1.count ? $0.count > $1.count : $0.display.localizedCompare($1.display) == .orderedAscending
      }
      .map {
        LabelOption(key: TagKey(JSString($0.display)), label: $0.display, count: $0.count, paletteIndex: $0.palette)
      }
    linkErrorCounts = preview.linkErrorCounts
    isPreview = true
    previewTotal = preview.cards.count
  }

  /// What this index lends a new board: the facts of every task that is the same value it was built from, by position in
  /// `board.tasks`, and whether the board as a whole is unchanged. A fixture or empty index has no core board behind it,
  /// so it lends nothing.
  private func carried(to next: Board) -> (facts: [CardFacts?], isSameBoard: Bool) {
    let tasks = next.tasks
    let before = board.tasks
    var sameOrder = tasks.count == before.count
    var unchanged = 0
    var facts: [CardFacts?] = []
    facts.reserveCapacity(tasks.count)
    for (position, task) in tasks.enumerated() {
      if let built = board.task(id: task.id.raw), built == task, let card = cardsByID[IssueID(task.id)] {
        facts.append(card)
        unchanged += 1
      } else {
        facts.append(nil)
      }
      if sameOrder, before[position].id != task.id { sameOrder = false }
    }
    return (facts, sameOrder && unchanged == tasks.count && next.nextNumber == board.nextNumber)
  }

  /// One column's ids in `sortedByUpdatedDescending` order (code-unit order of `updatedAt`, newest first, ties in board
  /// order). Sorted as (stamp, id) pairs: sorting the `BoardTask` values themselves shuffled every retained field and
  /// was most of a 2000-task build once the facts were reused. A test pins this to the core's order.
  private static func updatedDescending(_ entries: [(stamp: JSString, id: IssueID)]) -> [IssueID] {
    entries.enumerated().sorted { l, r in
      if r.element.stamp < l.element.stamp { return true }
      if l.element.stamp < r.element.stamp { return false }
      return l.offset < r.offset
    }.map(\.element.id)
  }

  public func card(_ id: IssueID) -> CardFacts? { cardsByID[id] }
  public func hasIssue(_ id: IssueID) -> Bool { cardsByID[id] != nil }
  public func hasTag(_ tag: TagKey) -> Bool { tagKeys.contains(tag.key) }

  public func column(_ status: StatusID, matching filter: BoardFilter) -> ColumnFacts {
    guard filter.admits(status) else { return ColumnFacts(status: status, cards: []) }
    if isPreview {
      let query = JSString(filter.query).trim().toLowerCase()
      let cards = (orderByStatus[status] ?? []).compactMap { cardsByID[$0] }.filter { card in
        filter.admits(card) && (query.isEmpty || card.haystack.includes(query))
      }
      return Self.windowed(status, cards, since: filter.completedSince)
    }
    let taskFilter = filter.taskFilter
    let cards = (orderByStatus[status] ?? []).compactMap { id -> CardFacts? in
      guard let card = cardsByID[id], filter.admits(card), let task = board.task(id: id.raw) else { return nil }
      return taskFilter.matches(task, haystack: card.haystack) ? card : nil
    }
    return Self.windowed(status, cards, since: filter.completedSince)
  }

  /// The Done column drops the cards completed before `cutoff` and counts them; every other column, and a nil cutoff,
  /// keep all. A card with no completion instant is kept: nothing says it is old.
  private static func windowed(_ status: StatusID, _ cards: [CardFacts], since cutoff: Date?) -> ColumnFacts {
    guard status == .done, let cutoff else { return ColumnFacts(status: status, cards: cards) }
    let recent = cards.filter { $0.completedAt.map { $0 >= cutoff } ?? true }
    return ColumnFacts(status: status, cards: recent, hiddenCount: cards.count - recent.count)
  }

  // MARK: Internal (the model resolves; views never see core types)

  func task(_ id: IssueID) -> BoardTask? { board.task(id: id.raw) }

  func subIssues(of id: IssueID) -> [BoardTask] { (childrenByParent[id] ?? []).compactMap(task) }

  func parent(of task: BoardTask) -> BoardTask? {
    guard let parent = task.parent else { return nil }
    return board.task(id: parent.raw)
  }
}
