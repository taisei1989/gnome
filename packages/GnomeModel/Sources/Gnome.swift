// GnomeModel: `Gnome`, the app's ONE state owner. No SwiftUI, no AppKit (the layer table does not allow either), so
// every rule here is testable headless and the shell can change without touching it.
//
// Ownership (one writer per piece of state):
//   index           <- receive(StoreEvent) only (rule A3). Local writes, agent writes and link-meta writes all arrive
//                      through the same stream; an intent NEVER assigns it.
//   indexOrigin     <- receive(StoreEvent), in the same statement block as `index` (and the fixture's `movePreview`,
//                      the fixture's own `index` writer): who wrote the snapshot the index came from.
//   selection, query, sheet, deleteRequest, draggedIDs, searchFocusRequest  <- navigation intents
//                      (+ `receive` reconciles deleteRequest, the label facet and the picker's targets)
//   showsAllCompleted  <- showAllCompleted() / showRecentCompleted() only (transient: a launch starts with the recent
//                      window). The hidden columns and the layout are `preferences.hiddenColumns` / `preferences.layout`,
//                      written by hideColumn / showColumn / setLayout only.
//   filterSelection    <- the filter intents (Filters.swift) only; transient, like `query`
//   picker             <- the picker intents (Pickers.swift) only; closed by `receive` when its targets vanish and by a sheet
//                      or the delete confirmation opening
//   expandedHiddenRows, listGroupOverrides  <- Columns.swift only (transient view state of the hidden panel and the list)
//   favicons        <- the enricher's favicon stream only
//   mcpEnabled      <- refreshConfig() only (config.json is not on the event stream)
//   attention / clock / preferences / integrations / context / automations / agentSkills  <- their own objects, owned here for the app's lifetime
//   catalog         <- noteCatalog(_:) only (the run sheet and Settings > エージェント each fetch one; it also caches the projects)
//   update, pendingOffer, checkInFlight  <- the update intents (Update.swift) only
//
// Derived, never stored (derive, do not sync):
//   inspector = the selection resolved in `index`: the inspector is presented iff it is non-nil. Ids are never
//     reused (nextNumber is monotonic), so a deleted issue's id can never resurrect; that is why selection needs no
//     "vanished" rule and why create-then-select is race-free in either event order.
//   filter = (filterSelection, query, the Done age window); columns = index.column(status, matching: filter)
//   visibleStatuses / hiddenPanel / listGroups = the hidden columns and the facets applied to `index` (Columns.swift)
//
// The command table: `AppCommand` (AppCommand.swift) is the verb list; `isEnabled(_:on:)` / `perform(_:on:)` are its
// one implementation; the intent methods below (and in Gnome+Intents.swift) are what `perform` calls.
//
// Lifetime: owned by the app delegate, NOT the window. Closing the window leaves polling, the Dock badge, notices
// and link resolution running (the reference behaviour of a long-running host app).
//
// MARK: Usage (README-level)
//
//   // shell
//   final class AppLifecycle: NSObject, NSApplicationDelegate {
//     let gnome = Gnome.live()
//     func applicationDidFinishLaunching(_ n: Notification) { gnome.start() }
//   }
//   // views read presentation values and call intents; they never await and never create a Task (rule A2)
//   ForEach(gnome.index.column(.todo, matching: gnome.filter).cards) { CardView(card: $0) }
//   Button(L10n.cancel) { gnome.perform(.deleteIssue, on: card.id) }
//   GrowingTextView(.committed(value: title) { gnome.rename(id, to: $0) }, placeholder: L10n.issueTitle, returnKey: .commit)
//   // drafts whose fate depends on the write get a completion, still no Task in the view
//   TextField(L10n.addURL, text: $link).onSubmit { gnome.addLink(id, typed: link) { ok in if ok { link = "" } } }

public import Foundation
internal import GnomeInstall
internal import GnomeIntegrations
internal import JSCompat
public import Observation
internal import TaskboardCore
internal import TaskboardStore
internal import os

@MainActor @Observable
public final class Gnome {
  // MARK: Mirror (assigned only in `receive`)

  public private(set) var index: BoardIndex = .empty
  /// Who wrote the snapshot `index` came from; the board view animates only changes that are not the user's own
  /// (`Motion.cardMove`: a move the user just made snaps). Written only where `index` is: `receive`, and `movePreview`
  /// (the fixture's own writer of `index`). It changes only when `index` does, so a re-delivered, unchanged snapshot
  /// leaves it alone.
  public private(set) var indexOrigin: IndexOrigin = .external
  /// Written by `receive` (`.ready`) and by the boot probe (`.failed`, `.connecting`).
  public var connection: Connection {
    switch storedConnection {
    case .connecting:
      return .connecting
    case .ready:
      return .ready
    case .failed(let error):
      // `BoardUnavailable` already wraps `reason` with `l10n.cannotAccessFiles(reason)`, so `.fileSystem` passes its
      // underlying diagnostic verbatim while other core errors are localized through `l10n.taskboardError`.
      if case .fileSystem(let detail) = error { return .failed(reason: detail.string) }
      return .failed(reason: l10n.taskboardError(error))
    }
  }
  private enum StoredConnection: Equatable {
    case connecting
    case ready
    case failed(TaskboardError)
  }
  private var storedConnection: StoredConnection = .connecting
  /// favicon key (`FaviconKey.of`) -> PNG. Written only by the favicon stream.
  public private(set) var favicons: [String: Data] = [:]
  /// nil = config.json unreadable: the Settings MCP switch is hidden (reference rule).
  public private(set) var mcpEnabled: Bool?

  /// `.local`: every write behind the snapshot was this app's own. `.external`: another writer (an agent over MCP,
  /// another process) contributed, including the first snapshot of a stream. A store event that is `.local` but carries
  /// `added` tasks absorbed from other writers by our own locked re-read counts as `.external`: part of what changed is
  /// not the user's doing.
  public enum IndexOrigin: Equatable, Sendable {
    case local
    case external
  }

  public enum Connection: Equatable, Sendable {
    case connecting
    case ready
    /// "ファイルにアクセスできません: <reason>" + 再試行 (the only surviving gate state, docs/spec/03 Non-Obvious 12).
    case failed(reason: String)
  }

  // MARK: Navigation (IA state of the single window)

  public private(set) var selection: IssueID?
  /// Bound by `.searchable`. Live filter, no debounce (precomputed haystacks make it cheap).
  public var query = ""
  /// A sheet closes the picker: they are never up together.
  public private(set) var sheet: Sheet? {
    didSet { if sheet != nil { picker = nil } }
  }
  /// Pending delete confirmation: ONE dialog at the window root serves the inspector footer, the context menu and the
  /// Issue menu (one way to do one task).
  public private(set) var deleteRequest: IssueID? {
    didSet { if deleteRequest != nil { picker = nil } }
  }
  /// What the Filter menu has selected (statuses, priorities, labels, created date). Transient. Written only by the filter
  /// intents (Filters.swift) and `receive` (a label that left the board is dropped).
  public internal(set) var filterSelection = FilterSelection()
  /// The open status or priority palette: its kind, the issues it acts on, the search text and the highlighted row.
  /// Written only by the picker intents (Pickers.swift), `receive` and the `sheet` / `deleteRequest` observers.
  public internal(set) var picker: PickerRequest?
  /// The hidden statuses whose issues the board's "Hidden columns" panel lists under their row. Transient. Written only by
  /// Columns.swift.
  public internal(set) var expandedHiddenRows: Set<StatusID> = []
  /// The statuses whose list group is the OPPOSITE of its default (a visible status is open, a hidden one is collapsed).
  /// Transient. Written only by Columns.swift.
  public internal(set) var listGroupOverrides: Set<StatusID> = []
  /// Cards currently being dragged (source dimming). Non-empty means board snapshots are held (reference freeze).
  public private(set) var draggedIDs: Set<IssueID> = []
  /// Bumped by `AppCommand.focusSearch`; the board view focuses the search field when it changes (the view owns the
  /// `@FocusState`, the model owns the verb).
  public private(set) var searchFocusRequest = 0
  /// The Settings tab showing (or to show). Transient: a launch starts on 一般. Written only by `selectSettingsTab(_:)`
  /// (the tab bar's binding and `showAutomations(scheduler:run:)`).
  public private(set) var settingsTab: SettingsTab = .general
  /// Bumped by `showAutomations(scheduler:run:)`; the main window opens the Settings window when it changes (the view owns
  /// the `openSettings` action, the model owns the verb), the same pattern as `searchFocusRequest`.
  public private(set) var settingsRequest = 0
  /// Whether the Done column lists every completed issue instead of the last `LocalClock.recentDays` days' (the footer's
  /// すべて表示 / 最近7日間のみ表示). Not persisted: a launch starts tidy. Written only by `showAllCompleted()` and
  /// `showRecentCompleted()`.
  public private(set) var showsAllCompleted = false
  /// The update flow (ADR 0003). Written only by the intents in Update.swift, and by the fixture initializer.
  public internal(set) var update: UpdateState = .idle

  /// The resolved UI language (`preferences.resolvedLanguage`). Views reading `gnome.l10n` or `gnome.language`
  /// automatically update when the user changes the language in Settings.
  public var language: AppLanguage { preferences.resolvedLanguage }
  /// The resolved locale for SwiftUI controls (preserves regional formatting when `.system` is selected).
  public var locale: Locale { preferences.resolvedLocale }
  /// The string table for the active language.
  public var l10n: L10n { L10n(language) }

  /// The open issue as the inspector renders it; nil when nothing is selected or the id does not (yet) resolve.
  public var inspector: InspectorFacts? {
    guard let selection else { return nil }
    if let preview { return preview.inspector(for: selection) }  // fixture model (Fixtures.swift): no core involved
    guard let task = index.task(selection) else { return nil }
    return InspectorFacts(
      task: task, index: index, catalog: catalogNames, zone: zone, language: language,
      automation: automations.touches(of: task.id.raw.string))
  }
  /// Whether an issue is open: `inspector != nil`, without building the facts. It still observes the selection and the
  /// index, so a view that only needs the Bool reads it in a tiny body of its own (`InspectorGate`), never in one that
  /// would be re-evaluated for nothing on every switch from one issue to another.
  public var isInspectorOpen: Bool { selection.map { index.hasIssue($0) } ?? false }
  /// The age window applies unless everything is shown or a search is under way (searching must find old issues). No facet
  /// lifts it. `clock.recentCutoff` moves once a day, so a minute tick re-evaluates no column. A "past N days" preset reads
  /// `clock.now`, so with one active the columns re-evaluate each minute (it is a rolling window); a custom range does not.
  public var filter: BoardFilter {
    let windowed = !showsAllCompleted && Gnome.isBlank(query)
    var filter = BoardFilter(
      statuses: filterSelection.statuses, priorities: filterSelection.priorities, labels: filterSelection.labels,
      query: query, completedSince: windowed ? clock.recentCutoff : nil)
    switch filterSelection.created {
    case .preset(let preset)?: filter.createdSince = clock.cutoff(for: preset)
    case .range(let from, let to)?:
      filter.createdFrom = from
      filter.createdTo = to
    case nil: break
    }
    return filter
  }
  /// Board or List (`Preferences.layout`, persisted).
  public var layout: BoardLayout { preferences.layout }
  /// The columns hidden from the board (`Preferences.hiddenColumns`, persisted).
  public var hiddenColumns: Set<StatusID> { preferences.hiddenColumns }
  /// The Done column's footer row: only while something is hidden or everything is shown; no other column has one.
  public func footer(of column: ColumnFacts) -> ColumnFooter? {
    guard column.status == .done else { return nil }
    if showsAllCompleted { return .showingAll }
    return column.hiddenCount > 0 ? .hidden(count: column.hiddenCount) : nil
  }
  /// What the 定期実行 sheet shows (the chips resolve their cards in the current index).
  public var automationsFacts: AutomationsFacts {
    automations.facts { index.card(IssueID(text: $0)) }
  }
  /// What Settings > エージェント shows: the cached projects with the skills each requires.
  public var agentSkillsFacts: AgentSkillsFacts { agentSkills.facts }

  // MARK: Owned sub-models (app lifetime)

  public let attention: Attention
  public let clock: LocalClock
  public let preferences: Preferences
  public let integrations: IntegrationsModel
  public let context: ContextModel
  public let automations: AutomationsModel
  public let agentSkills: AgentSkillsModel

  // MARK: Private

  /// nil only for a fixture model (`Gnome.preview(_:)`) and the empty placeholder: no store, no integrations.
  let services: AppServices?
  /// The process zone: formats the timeline's `M/d HH:mm`. Injected in tests.
  let zone: any JSTimeZone
  /// Fixture projections, initialized together and moved together by `movePreview`.
  private var previewBoards: [AppLanguage: PreviewBoard]?
  var preview: PreviewBoard? { previewBoards?[language] }
  /// Latest snapshot that arrived during a drag, with the UNION of every held event's `added` (a newer held board must
  /// not swallow an older one's external additions) and the origin of the whole hold: `.local` only if EVERY held event
  /// was local, so a held snapshot that holds nothing but our own drop stays the user's own change. Applied by
  /// `dragEnded()`.
  @ObservationIgnored private var heldWhileDragging: (board: Board, added: [BoardTask], origin: StoreEvent.Origin)?
  @ObservationIgnored private var dragWatchdog: Task<Void, Never>?
  @ObservationIgnored private var loops: [Task<Void, Never>] = []
  /// How long a drag may freeze the board before `dragEnded()` is forced (docs/spec/05 pitfall 7).
  @ObservationIgnored var dragWatchdogDuration: Duration = .seconds(10)
  @ObservationIgnored let sleep: Sleep
  /// The release `.available` came from (the facts in `update` are its presentation). Written only by Update.swift.
  @ObservationIgnored var pendingOffer: UpdateOffer?
  /// A check is out (so a second one does not start). Written only by Update.swift.
  @ObservationIgnored var checkInFlight = false
  /// When the update check first runs after launch, and how often after that (`Attention.Timing`, injectable).
  @ObservationIgnored let updateTiming: (first: Duration, every: Duration)
  /// T3 catalog cache (in memory, refreshed on every run-sheet open). Private: views get display rows. Written only by
  /// `noteCatalog(_:)` (the run sheet's `refreshCatalog` and the Settings > エージェント refresh). The project list is ALSO kept
  /// in `preferences.projectCache`, which survives a launch.
  var catalog: T3Catalog?
  /// The provider and model display names of the cached catalog (run labels of the Activity feed).
  var catalogNames: T3CatalogNames? { catalog.map(T3CatalogNames.init) }

  private static let log = Logger(subsystem: "dev.gnome.Gnome", category: "model")

  init(
    services: AppServices?, clock: LocalClock, preferences: Preferences, notifier: (any SystemNotifier)? = nil,
    timing: Attention.Timing = .reference, zone: (any JSTimeZone)? = nil
  ) {
    self.services = services
    self.clock = clock
    self.preferences = preferences
    sleep = timing.sleep
    updateTiming = (timing.updateFirstCheck, timing.updateInterval)
    self.zone = zone ?? services?.zone ?? SystemTimeZone()
    attention = Attention(
      notifier: notifier ?? services?.notifier ?? UnavailableNotifier(), timing: timing, spawn: { Gnome.spawn($0) })
    integrations = IntegrationsModel(services: services, preferences: preferences, spawn: { Gnome.spawn($0) })
    context = ContextModel(services: services, preferences: preferences, spawn: { Gnome.spawn($0) })
    automations = AutomationsModel(
      services: services, preferences: preferences, zone: zone ?? services?.zone ?? SystemTimeZone(),
      spawn: { Gnome.spawn($0) })
    agentSkills = AgentSkillsModel(
      services: services, preferences: preferences, zone: zone ?? services?.zone ?? SystemTimeZone(),
      spawn: { Gnome.spawn($0) })
    context.showError = { [weak self] error in self?.showContextError(error) }
    agentSkills.adoptCatalog = { [weak self] catalog in self?.noteCatalog(catalog) }
  }

  isolated deinit {
    for loop in loops { loop.cancel() }
    dragWatchdog?.cancel()
  }

  /// The inspect-only fixture follows the language preference. An explicit board supplies exact values for snapshots.
  public static func preview(_ board: PreviewBoard? = nil, preferences: Preferences = Preferences()) -> Gnome {
    let language = preferences.resolvedLanguage
    let initial = board ?? .seed(language: language)
    let boards = Dictionary(
      uniqueKeysWithValues: AppLanguage.allCases.map { ($0, $0 == language ? initial : board ?? .seed(language: $0)) })
    let gnome = Gnome(
      services: nil, clock: LocalClock(fixed: initial.now), preferences: preferences, notifier: UnavailableNotifier())
    gnome.previewBoards = boards
    gnome.index = BoardIndex(preview: initial)
    gnome.storedConnection = .ready
    gnome.favicons = initial.favicons
    gnome.mcpEnabled = initial.mcpEnabled
    gnome.integrations.applyPreview(boards, notifications: initial.notifications)
    gnome.context.applyPreview(Dictionary(uniqueKeysWithValues: boards.map { ($0.key, $0.value.context) }))
    gnome.automations.applyPreview(Dictionary(uniqueKeysWithValues: boards.map { ($0.key, $0.value.automations) }))
    gnome.agentSkills.applyPreview(Dictionary(uniqueKeysWithValues: boards.map { ($0.key, $0.value.agentSkills) }))
    gnome.update = initial.update
    return gnome
  }

  /// The one intent a fixture model honours: a card moves to the top of its new column (what `setStatus` does to the
  /// real board), so drag and drop and the status picker can be exercised before the store is wired.
  func movePreview(_ id: IssueID, to status: StatusID) {
    guard let previewBoards else { return }
    let moved = previewBoards.mapValues { $0.moving(id, to: status) }
    guard let active = moved[language] else { return }
    self.previewBoards = moved
    index = BoardIndex(preview: active)
    indexOrigin = .local  // the user's own move: it snaps, like a real local write
  }

  /// The fixture's priority change: the card and its inspector carry the new priority, in place (a priority change does not
  /// reorder a column here, as `setPriority` does not on the real board: it bumps `updatedAt` only through the store, which
  /// a fixture has none of).
  func markPreview(_ id: IssueID, priority: PriorityID?) {
    guard let previewBoards else { return }
    let marked = previewBoards.mapValues { $0.settingPriority(id, to: priority) }
    guard let active = marked[language] else { return }
    self.previewBoards = marked
    index = BoardIndex(preview: active)
    indexOrigin = .local
  }

  /// The real app model: the real store, integrations and Keychain, `UserDefaults` preferences, the system clock.
  public static func live() -> Gnome {
    Gnome(services: .live(), clock: LocalClock(), preferences: Preferences())
  }

  /// An empty board, no services, never crashes: what the empty-window tests and previews of an unconnected model use.
  static func placeholder() -> Gnome {
    Gnome(services: nil, clock: LocalClock(), preferences: Preferences(), notifier: UnavailableNotifier())
  }

  var requiredServices: AppServices {
    guard let services else {
      fatalError("this model has no services (fixture or placeholder): guard `services != nil`")
    }
    return services
  }

  // MARK: Lifecycle

  /// Idempotent. Consumes `store.events()` (its first event is the current board, so the first snapshot takes the same
  /// path as every other), the favicon stream and the minute clock; probes the board file so an unreadable one shows the
  /// gate; delivers the notices queued while the app was closed; reads the MCP switch and the notification permission;
  /// and (Release, real data directory only) installs the embedded gnome-mcp when its version is strictly newer than the
  /// installed one, never over a `gnome-mcp rollback` (the installer decides; see `Installer.install`).
  public func start() {
    guard let services, loops.isEmpty else { return }
    loops = [
      spawn {
        for await event in services.store.events() {
          guard !Task.isCancelled else { break }  // see `stop()`
          self.receive(event)
        }
      },
      spawn {
        for await map in services.enricher.favicons {
          guard !Task.isCancelled else { break }
          self.favicons = Dictionary(map.map { ($0.key.string, $0.value) }, uniquingKeysWith: { _, last in last })
        }
      },
      spawn { await self.clock.tick() },
      spawn { await self.updateLoop() },
    ]
    clock.observeSystemChanges()
    spawn { await self.probeBoard() }
    spawn { await self.deliverNotices() }
    refreshConfig()
    automations.refresh()
    integrations.launch()
    installHelper()
  }

  /// Cancels every loop and timer (tests, and the app's termination). A stopped model can be started again.
  ///
  /// Synchronous with respect to what the loops write: they run on this actor, so one that already holds an element
  /// (handed over while the actor was busy, or buffered while it was between two `next()` calls, which hop off the actor
  /// and may be starved for seconds) finds its task cancelled and drops it instead of applying it after `stop()` returned.
  func stop() {
    for loop in loops { loop.cancel() }
    loops = []
    dragWatchdog?.cancel()
    dragWatchdog = nil
    attention.stop()
  }

  /// `.failed` to `.connecting`, then `readBoard` again.
  public func retryConnection() {
    guard services != nil, case .failed = storedConnection else { return }
    storedConnection = .connecting
    spawn { await self.probeBoard() }
  }

  /// The first `readBoard`: its one job is to tell an unreadable board file apart from an empty one (the event stream
  /// stays silent on a file it cannot read). A readable board is only fed through `receive` when no snapshot has
  /// arrived yet, so this older read can never replace a newer snapshot.
  private func probeBoard() async {
    guard let services else { return }
    do throws(TaskboardError) {
      let board = try await services.store.readBoard()
      if storedConnection != .ready { receive(.board(board, origin: .external, added: [])) }
    } catch {
      if storedConnection != .ready { storedConnection = .failed(error) }
    }
  }

  /// `deliverPendingNotices`: ONE combined body per call, presented as a system notification (window inactive and
  /// authorized) or the toast, then marked delivered under the lock. Concurrent calls return 0 (the store guards it).
  private func deliverNotices() async {
    guard let services else { return }
    _ = try? await services.store.deliverPendingNotices { await self.attention.present(notice: $0.string) }
  }

  private func installHelper() {
    guard let installer = services?.installer, let helper = services?.helperPath else { return }
    spawn {
      if let failure = await Gnome.install(installer, helper: helper) {
        self.attention.show(self.l10n.helperInstallFailed(failure))
      }
    }
  }

  /// Off the main actor AND off the cooperative pool: the install copies the binary, takes the install lock and runs the
  /// copy to verify it, all with blocking calls (semaphores, sleeps, waitpid). On a cooperative thread those calls
  /// starve every other task (with three cores, CI saw the notify handshake miss its window), so they run on a
  /// dispatch thread and the caller only awaits the result. `.onlyIfNewer` leaves a verified binary that is as new, or
  /// that a rollback pinned, alone: the outcome is not an error and is not shown.
  private nonisolated static func install(_ installer: Installer, helper: String) async -> String? {
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .utility).async {
        do {
          _ = try installer.install(binaryPath: helper, version: .current, policy: .onlyIfNewer)
          continuation.resume(returning: nil)
        } catch {
          continuation.resume(returning: "\(error)")
        }
      }
    }
  }

  /// The ONLY writer of `index` (rule A3). Idempotent: re-delivering a snapshot changes nothing visible.
  func receive(_ event: StoreEvent) {
    switch event {
    case .board(let board, let origin, let added):
      guard draggedIDs.isEmpty else {  // the reference freezes the board during a drag
        let held = heldWhileDragging
        heldWhileDragging = (
          board, (held?.added ?? []) + added,
          origin == .local && (held?.origin ?? .local) == .local ? .local : .external
        )
        return
      }
      let originText = origin == .local ? "local" : "external"
      Gnome.log.info(
        "snapshot origin=\(originText, privacy: .public) tasks=\(board.tasks.count) added=\(added.count) windowActive=\(self.attention.isWindowActive)"
      )
      let snapshotOrigin: IndexOrigin = origin == .local && added.isEmpty ? .local : .external
      if storedConnection != .ready {
        index = BoardIndex(board: board, reusing: index, zone: zone)
        indexOrigin = snapshotOrigin
      } else if let next = index.updated(to: board, zone: zone) {
        index = next
        indexOrigin = snapshotOrigin
      }
      if storedConnection != .ready { storedConnection = .ready }
      // Label names CAN come back (ids cannot), so a vanished label is dropped from the label facet on the transition, not
      // derived at read time: otherwise an agent re-adding the label would silently re-filter the board.
      let remaining = filterSelection.labels.filter { index.hasTag($0) }
      if remaining != filterSelection.labels { filterSelection.labels = remaining }
      if let id = deleteRequest, !index.hasIssue(id) { deleteRequest = nil }
      reconcilePicker()
      // `added` = tasks other writers created since the last snapshot, INCLUDING ones absorbed by our own locked
      // re-read (fixes reference Gotcha 8); the store excludes the task our own command created.
      attention.noteAdded(added.map { IssueID($0.id) })
      if let services { spawn { await services.enricher.consider(board) } }
    case .noticesMayHaveChanged:
      if services != nil { spawn { await self.deliverNotices() } }
    }
  }

  // MARK: Navigation intents

  public func open(_ id: IssueID) {
    selection = id
    attention.opened(id)
  }

  public func closeInspector() { selection = nil }

  /// Esc, layered like the reference's `closeTop` for the layers the model owns: the sheet, then the delete
  /// confirmation, then the picker, then the inspector. (The description editor, the composer and the sub-issue row, which the reference
  /// puts between them, consume Esc in the view before it reaches here.)
  func dismissTopLayer() {
    if sheet != nil {
      dismissSheet()
    } else if deleteRequest != nil {
      cancelDelete()
    } else if picker != nil {
      dismissPicker()
    } else {
      closeInspector()
    }
  }

  /// "Issues" clears the filters AND the query (reference `clear-filters`).
  public func selectSidebar(_ item: SidebarItem) {
    switch item {
    case .issues:
      clearFilters()
      query = ""
    }
  }

  func requestSearchFocus() { searchFocusRequest += 1 }

  public func showAllCompleted() { showsAllCompleted = true }

  public func showRecentCompleted() { showsAllCompleted = false }

  public func presentNewIssue(_ status: StatusID = .default) {
    guard sheet == nil else { return }
    sheet = .newIssue(NewIssueSheet(status: status))
  }

  public func presentRun(_ id: IssueID) {
    guard services != nil, sheet == nil, let task = index.task(id) else { return }  // a fixture has no T3 bridge
    let session = RunSession(task: task, owner: self)
    sheet = .run(session)
    session.refreshCatalog()
  }

  /// Settings > 定期実行 (`AppCommand.showAutomations`, the card timeline rows). `scheduler` and `run` select that
  /// scheduler's run list with the run highlighted; with neither, the tab shows what it showed last. Asks the main window
  /// to open the Settings window (`settingsRequest`).
  public func showAutomations(scheduler: String? = nil, run: String? = nil) {
    if let scheduler { automations.show(scheduler: scheduler, run: run) }
    selectSettingsTab(.automations)
    settingsRequest += 1
  }

  /// The Settings tab bar's binding. Selecting 定期実行 reads the schedulers again (the files are not on `store.events()`);
  /// selecting エージェント reads the installed skills again and refreshes the project list when it is old or missing.
  public func selectSettingsTab(_ tab: SettingsTab) {
    settingsTab = tab
    if tab == .automations { automations.refresh(loadVisible: true) }
    if tab == .agents { agentSkills.appeared() }
  }

  /// Settings appeared with エージェント already the tab showing (it is transient, but the window can be closed and opened
  /// again): the same read and refresh as selecting it.
  public func refreshAgentSkills() {
    if settingsTab == .agents { agentSkills.appeared() }
  }

  /// A catalog was just fetched from T3 Code: the in-memory cache, and the project list for the next launch. The only writer
  /// of `catalog`.
  func noteCatalog(_ fresh: T3Catalog) {
    catalog = fresh
    preferences.cacheProjects(fresh.projects.map { CachedProject($0) }, at: Date())
  }

  /// Settings appeared or the app became active: read the schedulers again; the text of the open file only while the
  /// 定期実行 tab is the one showing.
  public func refreshAutomations() { automations.refresh(loadVisible: settingsTab == .automations) }

  /// A run's task chip: selects the card in the main window (the same intent as a click on the board). The view brings the
  /// main window forward; the Settings window stays open.
  public func openFromAutomations(_ id: IssueID) { open(id) }

  /// The sidebar row: the release notes and 「アップデートして再起動」 in a sheet (ADR 0003). Only for an offer, and never over
  /// another sheet; the sheet's content is derived from `update`, so it closes itself when the offer goes away.
  public func presentUpdatePrompt() {
    guard case .available = update, sheet == nil else { return }
    sheet = .update(UpdatePrompt())
  }

  /// Dismissal only. A run that is `.starting` keeps going and reports by toast (reference rule).
  public func dismissSheet() { sheet = nil }

  /// `closeIfOpen`: closes the sheet only when it is still the one that asked (a newer sheet is left alone).
  func dismissSheet(ifCurrent id: ObjectIdentifier) {
    if sheet?.id == id { sheet = nil }
  }

  /// Whether `session` is the run sheet that is currently open ("close only if still open" is an identity comparison).
  func isPresenting(_ session: RunSession) -> Bool { sheet?.id == ObjectIdentifier(session) }

  public func requestDelete(_ id: IssueID) { deleteRequest = id }
  public func cancelDelete() { deleteRequest = nil }

  public func confirmDelete() {
    guard let id = deleteRequest else { return }
    deleteRequest = nil
    if selection == id { selection = nil }
    write(.deleteTask(id.raw))
  }

  // MARK: Drag (idempotent; fed by the board container's onDragSessionUpdated)

  /// Called on EVERY `.active` session update (many per second): mutate only on a real change, or every card
  /// observing `draggedIDs` would re-render per mouse move.
  public func dragBegan(_ ids: [IssueID]) {
    guard !draggedIDs.isSuperset(of: ids) else { return }
    draggedIDs.formUnion(ids)
    // The drop or cancel normally ends the drag; if the container never reports it, the board must not stay frozen.
    dragWatchdog?.cancel()
    let duration = dragWatchdogDuration
    let sleep = sleep
    dragWatchdog = spawn { [weak self] in
      try? await sleep(duration)
      guard !Task.isCancelled, let self else { return }
      dragEnded()
    }
  }

  public func dragEnded() {
    guard !draggedIDs.isEmpty else { return }
    draggedIDs = []
    dragWatchdog?.cancel()
    dragWatchdog = nil
    if let held = heldWhileDragging {
      heldWhileDragging = nil
      receive(.board(held.board, origin: held.origin, added: held.added))
    }
  }

  /// Whole column (header and empty area included) is the target; the same column = no-op (in `setStatus`).
  public func drop(_ ids: [IssueID], on status: StatusID) -> Bool {
    for id in ids { setStatus(id, status) }
    return !ids.isEmpty
  }

  // MARK: Window

  public func windowActivityChanged(_ active: Bool) {
    attention.windowActivityChanged(active)
    if active {
      context.refresh()  // an agent may have written the context while the app was in the background
      refreshAutomations()  // a scheduler may have run: the card timelines read it too
    }
  }

  private func showContextError(_ error: TaskboardError) { attention.show(l10n.taskboardError(error)) }

  // MARK: Settings > MCP

  /// `mcpEnabled = try? store.config().mcpEnabled` (nil when config.json cannot be read).
  public func refreshConfig() {
    guard services != nil else { return }  // a fixture model keeps the fixture's switch
    spawn { await self.readConfig() }
  }

  private func readConfig() async {
    guard let services else { return }
    mcpEnabled = (try? await services.store.config())?.mcpEnabled
  }

  /// Writes config.json (compact, atomic, no lock: the reference's rule), then re-reads it, so `mcpEnabled` always shows
  /// what is on disk.
  public func setMCPEnabled(_ on: Bool) {
    guard let services else {
      mcpEnabled = on  // a fixture model has no config.json: the switch just moves
      return
    }
    spawn {
      do throws(TaskboardError) {
        try await services.store.setMCPEnabled(on)
      } catch {
        self.attention.show(self.l10n.taskboardError(error))
      }
      await self.readConfig()
    }
  }

  /// What the copy boxes show: the board file and the native `gnome-mcp` at its stable path (round-1 divergence D8), with
  /// the commands that register it. The server's command line is the path alone: it needs no Node and no arguments.
  public var mcpSetup: MCPSetup {
    if let preview { return preview.mcpSetup }
    guard let services else { return MCPSetup(boardPath: "", serverPath: "", commands: []) }
    let server = InstallLayout.standard(home: services.home).stableBinary
    let quoted = Gnome.shellQuoted(server)
    return MCPSetup(
      boardPath: services.store.location.boardFile, serverPath: server,
      commands: [
        CopyCommand(
          id: "claude", label: L10n.copyLabelClaude, text: "claude mcp add -s user taskboard -- " + quoted),
        CopyCommand(id: "codex", label: L10n.copyLabelCodex, text: "codex mcp add taskboard -- " + quoted),
        CopyCommand(id: "json", label: L10n.copyLabelJSON, text: Gnome.mcpJSON(server)),
      ])
  }

  /// A word as a shell would need it: bare when it is all safe characters, else single-quoted.
  static func shellQuoted(_ word: String) -> String {
    let safe = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-./:=@%+,")
    if !word.isEmpty && word.allSatisfy({ safe.contains($0) }) { return word }
    return "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }

  /// `{"mcpServers": {"taskboard": {"command": <server>}}}`, pretty-printed with two spaces (the reference's snippet, with
  /// the native command).
  static func mcpJSON(_ server: String) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes]
    let command = (try? encoder.encode(server)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
    return "{\n  \"mcpServers\": {\n    \"taskboard\": {\n      \"command\": \(command)\n    }\n  }\n}"
  }

  // MARK: Work ownership: the ONLY place the app creates unstructured tasks (rule A2)

  @discardableResult
  func spawn(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> { Gnome.spawn(work) }

  /// Also the seam the sub-models (`Attention`, `IntegrationsModel`) receive, so they never create a task themselves.
  @discardableResult
  static func spawn(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
    Task { await work() }
  }

  /// One board command; failures are shown verbatim as a toast (`TaskboardError.message`). The new board is NOT taken
  /// from the result: it arrives through `receive` like every other change.
  func write(_ command: BoardCommand, then: Completion? = nil, success: (@MainActor (CommandResult) -> Void)? = nil) {
    guard services != nil else {  // a fixture model has no store: nothing is written, the draft keeps its text
      then?(false)
      return
    }
    spawn {
      do throws(TaskboardError) {
        let result = try await self.requiredServices.store.apply(command)
        success?(result)
        then?(true)
      } catch {
        self.attention.show(self.l10n.taskboardError(error))
        then?(false)
      }
    }
  }
}

/// Completion for intents whose draft depends on the outcome (`true` = written).
public typealias Completion = @MainActor @Sendable (Bool) -> Void

/// The tabs of the Settings window, in tab-bar order.
public enum SettingsTab: Hashable, CaseIterable, Sendable {
  case general, integrations, context, mcp, automations, agents
}

/// What the window presents as a sheet. Identity is stable for the presentation's lifetime.
public enum Sheet: Identifiable {
  case newIssue(NewIssueSheet)
  case run(RunSession)
  /// The release notes of an available update with 「アップデートして再起動」 (`Gnome.presentUpdatePrompt`).
  case update(UpdatePrompt)

  public var id: ObjectIdentifier {
    switch self {
    case .newIssue(let sheet): ObjectIdentifier(sheet)
    case .run(let session): ObjectIdentifier(session)
    case .update(let prompt): ObjectIdentifier(prompt)
    }
  }
}

/// New-issue sheet state that is not a draft (drafts are view state and die with the sheet).
@MainActor @Observable
public final class NewIssueSheet {
  public var status: StatusID
  /// nil = no priority.
  public var priority: PriorityID?
  init(status: StatusID, priority: PriorityID? = nil) {
    self.status = status
    self.priority = priority
  }
}

/// Settings > MCP: what the copy boxes show (the native binary, round-1 divergence D8).
public struct MCPSetup: Sendable, Hashable {
  public let boardPath: String
  public let serverPath: String
  public let commands: [CopyCommand]
}

public struct CopyCommand: Sendable, Hashable, Identifiable {
  public let id: String
  public let label: String
  public let text: String
}
