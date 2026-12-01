// 定期実行 (Automations): the owner's schedulers as presentation values (docs/AUTOMATIONS.md). App-owned like
// `ContextModel`. The files are not on `store.events()`: they are read at launch, when the app becomes active and when the
// 定期実行 tab is selected, and a read that started before a newer one never lands after it (generation counter). Gnome only reads;
// the one thing it does to the outside is `open -R` (Finder), through `ProcessRunner`.
//
// The task id -> touches index is built from the same read, so the inspector can merge a scheduler's changes into a
// card's timeline without opening Settings.
//
// MARK: Usage
//
//   gnome.automations.refresh()                                  // launch, activation (Gnome does it)
//   let facts = gnome.automationsFacts                           // one Equatable value for the whole tab
//   gnome.automations.select("meeting-to-gnome")                 // list row
//   gnome.automations.selectTab(.prompts)                        // loads the first prompt file lazily
//   gnome.automations.selectPrompt(path: entry.path)             // loads that file's text (capped at 256 KB)
//   gnome.automations.reveal(path: entry.path)                   // Finder
//   gnome.showAutomations(scheduler: "a", run: "2026-12-01T10:31:40+09:00")   // from a card's timeline row: opens Settings

internal import Foundation
internal import GnomeIntegrations
internal import JSCompat
public import Observation
internal import TaskboardCore

nonisolated public enum AutomationsTab: String, CaseIterable, Identifiable, Sendable {
  case runs, prompts, log
  public var id: String { rawValue }
}

/// What the 定期実行 settings tab shows. Every string is final text in the active language, except what the owner's own files say.
nonisolated public struct AutomationsFacts: Equatable, Sendable {
  public enum Load: Equatable, Sendable {
    case loading
    case loaded
  }

  public enum Tone: Equatable, Sendable { case ok, warn, bad, neutral }
  public enum LaunchdState: Equatable, Sendable { case loaded, running, notLoaded, unknown, none }
  public enum PromptRole: String, Equatable, Sendable, CaseIterable { case system, user, settings }
  public enum BrokenReason: Equatable, Sendable {
    case unreadable, notJSON, unsupportedVersion
    case missingField(String)
    case duplicateID(String)
  }

  public struct SchedulerRow: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    /// The manifest's free text; empty when it has none.
    public let schedule: String
    public let tone: Tone
    /// What the dot means, for VoiceOver.
    public let statusLabel: String
    /// `M/d HH:mm` of the newest run record, or 記録なし.
    public let lastActivity: String
    public let isSelected: Bool

    public init(
      id: String, name: String, schedule: String, tone: Tone, statusLabel: String, lastActivity: String,
      isSelected: Bool
    ) {
      self.id = id
      self.name = name
      self.schedule = schedule
      self.tone = tone
      self.statusLabel = statusLabel
      self.lastActivity = lastActivity
      self.isSelected = isSelected
    }
  }

  public struct BrokenRow: Equatable, Sendable, Identifiable {
    public var id: String { path }
    public let path: String
    public let reason: String

    public init(path: String, reason: String) {
      self.path = path
      self.reason = reason
    }
  }

  /// A card a run touched. `issue` is nil when the card is not on the board (the chip is disabled).
  public struct TaskChip: Equatable, Sendable, Identifiable {
    public let id: String
    public let issue: IssueID?
    /// `TB-13 <title> · 更新`
    public let label: String
    public let help: String

    public init(id: String, issue: IssueID?, label: String, help: String) {
      self.id = id
      self.issue = issue
      self.label = label
      self.help = help
    }
  }

  public struct RunRow: Equatable, Sendable, Identifiable {
    public let id: String
    /// The record's `at`, the key a card's timeline row opens it by.
    public let runID: String
    /// `HH:mm`
    public let time: String
    public let badge: String
    public let isFailure: Bool
    public let trigger: String
    public let summary: String
    public let tasks: [TaskChip]
    public let skippedLabel: String?
    public let skipped: [String]
    public let error: String?
    public let cost: String?
    public let isHighlighted: Bool

    public init(
      id: String, runID: String, time: String, badge: String, isFailure: Bool, trigger: String, summary: String,
      tasks: [TaskChip], skippedLabel: String?, skipped: [String], error: String?, cost: String?,
      isHighlighted: Bool
    ) {
      self.id = id
      self.runID = runID
      self.time = time
      self.badge = badge
      self.isFailure = isFailure
      self.trigger = trigger
      self.summary = summary
      self.tasks = tasks
      self.skippedLabel = skippedLabel
      self.skipped = skipped
      self.error = error
      self.cost = cost
      self.isHighlighted = isHighlighted
    }
  }

  public struct DayGroup: Equatable, Sendable, Identifiable {
    public var id: String { title }
    /// `M/d`
    public let title: String
    public let runs: [RunRow]

    public init(title: String, runs: [RunRow]) {
      self.title = title
      self.runs = runs
    }
  }

  public struct PromptEntry: Equatable, Sendable, Identifiable {
    public var id: String { path }
    public let label: String
    public let path: String
    /// Empty when the file is missing.
    public let sizeLabel: String
    public let modifiedLabel: String
    public let isMissing: Bool
    public let isSelected: Bool

    public init(
      label: String, path: String, sizeLabel: String, modifiedLabel: String, isMissing: Bool, isSelected: Bool
    ) {
      self.label = label
      self.path = path
      self.sizeLabel = sizeLabel
      self.modifiedLabel = modifiedLabel
      self.isMissing = isMissing
      self.isSelected = isSelected
    }
  }

  public struct PromptGroup: Equatable, Sendable, Identifiable {
    public var id: String { role.rawValue }
    public let role: PromptRole
    public let title: String
    public let entries: [PromptEntry]

    public init(role: PromptRole, title: String, entries: [PromptEntry]) {
      self.role = role
      self.title = title
      self.entries = entries
    }
  }

  /// A file's text, read-only. `text` is empty while loading and for a missing or unreadable file (`message` says why).
  public struct TextPane: Equatable, Sendable {
    public let isLoading: Bool
    public let text: String
    /// The truncation note, or why there is no text.
    public let message: String?

    public init(isLoading: Bool = false, text: String = "", message: String? = nil) {
      self.isLoading = isLoading
      self.text = text
      self.message = message
    }
  }

  public struct Detail: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let description: String
    /// The manifest's free text about when it runs; empty when it has none.
    public let schedule: String
    /// `読み込み済み · 最終終了コード 0`
    public let launchdLine: String
    public let launchdTone: Tone
    /// `最後の確認 12/1 10:40`; nil without a heartbeat.
    public let heartbeatLine: String?
    public let days: [DayGroup]
    public let unreadableNote: String?
    public let promptGroups: [PromptGroup]
    /// The selected prompt file's path and text; nil when the scheduler lists no prompt.
    public let selectedPrompt: PromptEntry?
    public let promptText: TextPane
    public let log: TextPane

    public init(
      id: String, name: String, description: String, schedule: String, launchdLine: String, launchdTone: Tone,
      heartbeatLine: String?, days: [DayGroup], unreadableNote: String?, promptGroups: [PromptGroup],
      selectedPrompt: PromptEntry?,
      promptText: TextPane, log: TextPane
    ) {
      self.id = id
      self.name = name
      self.description = description
      self.schedule = schedule
      self.launchdLine = launchdLine
      self.launchdTone = launchdTone
      self.heartbeatLine = heartbeatLine
      self.days = days
      self.unreadableNote = unreadableNote
      self.promptGroups = promptGroups
      self.selectedPrompt = selectedPrompt
      self.promptText = promptText
      self.log = log
    }
  }

  public var load: Load
  /// `<board dir>/automations`, where manifests go.
  public var directory: String
  public var schedulers: [SchedulerRow]
  public var broken: [BrokenRow]
  public var tab: AutomationsTab
  public var detail: Detail?

  public init(
    load: Load = .loading, directory: String = "", schedulers: [SchedulerRow] = [], broken: [BrokenRow] = [],
    tab: AutomationsTab = .runs, detail: Detail? = nil
  ) {
    self.load = load
    self.directory = directory
    self.schedulers = schedulers
    self.broken = broken
    self.tab = tab
    self.detail = detail
  }
}

/// One change a run made to one card: the row the card's timeline shows.
struct AutomationTouchEntry: Equatable, Sendable {
  let schedulerID: String
  let schedulerName: String
  /// The record's `at`, as written (the key `presentAutomations(run:)` takes).
  let runAt: String
  let at: Timestamp
  let action: String?
  let source: String?
}

@MainActor @Observable
public final class AutomationsModel {
  private enum Loaded {
    case loading
    case read(AutomationSnapshot)
  }

  private var loaded = Loaded.loading
  /// The scheduler the list selected; nil or a vanished id means the first one.
  public private(set) var selectedID: String?
  public private(set) var tab: AutomationsTab = .runs
  private var selectedPromptPath: String?
  /// The run to show: the card timeline row that opened the tab. Cleared by choosing another scheduler.
  public private(set) var highlightedRun: String?
  private var promptTexts: [String: AutomationText] = [:]
  private var logTexts: [String: String] = [:]
  /// Task id (`TB-13`) -> what runs did to that card.
  private var touchIndex: [String: [AutomationTouchEntry]] = [:]
  private var previewFacts: [AppLanguage: AutomationsFacts]?
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var textGeneration = 0

  private let services: AppServices?
  private let preferences: Preferences
  private let zone: any JSTimeZone
  @ObservationIgnored private let spawn: Spawn

  init(services: AppServices?, preferences: Preferences, zone: any JSTimeZone, spawn: @escaping Spawn) {
    self.services = services
    self.preferences = preferences
    self.zone = zone
    self.spawn = spawn
  }

  private func later(_ work: @escaping @MainActor () async -> Void) { _ = spawn(work) }

  func applyPreview(_ facts: [AppLanguage: AutomationsFacts]) { previewFacts = facts }

  private var l10n: L10n { L10n(preferences.resolvedLanguage) }

  // MARK: Reading

  /// Launch, activation, Settings appearing, the tab being selected. Idempotent. `loadVisible`: also reload the text the tab shows.
  func refresh(loadVisible: Bool = false) {
    guard let services else { return }  // a fixture model keeps the fixture's facts
    guard let reader = services.automations else {
      loaded = .read(AutomationSnapshot(directory: "", schedulers: [], broken: []))
      touchIndex = [:]
      return
    }
    generation += 1
    let mine = generation
    later {
      let snapshot = await reader.snapshot()
      guard mine == self.generation else { return }
      self.loaded = .read(snapshot)
      self.touchIndex = self.buildTouchIndex(snapshot)
      if loadVisible { self.loadVisible() }
    }
  }

  private var snapshot: AutomationSnapshot? {
    if case .read(let snapshot) = loaded { snapshot } else { nil }
  }

  private var effectiveScheduler: AutomationScheduler? {
    guard let snapshot else { return nil }
    return snapshot.schedulers.first { $0.manifest.id == selectedID } ?? snapshot.schedulers.first
  }

  private func effectivePromptPath(of scheduler: AutomationScheduler) -> String? {
    let paths = scheduler.manifest.prompts.map(\.path)
    if let selectedPromptPath, paths.contains(selectedPromptPath) { return selectedPromptPath }
    return paths.first
  }

  /// The text the current tab needs, if it is not loaded yet or may have changed.
  func loadVisible() {
    guard let scheduler = effectiveScheduler else { return }
    switch tab {
    case .runs: break
    case .prompts: if let path = effectivePromptPath(of: scheduler) { loadText(path) }
    case .log: loadLog(of: scheduler)
    }
  }

  private func loadText(_ path: String) {
    guard let reader = services?.automations else { return }
    later {
      let text = await reader.text(of: path)
      self.promptTexts[path] = text
    }
  }

  private func loadLog(of scheduler: AutomationScheduler) {
    guard let reader = services?.automations else { return }
    let id = scheduler.manifest.id
    let path = scheduler.manifest.log
    later {
      let tail = await reader.logTail(of: path)
      self.logTexts[id] = tail
    }
  }

  // MARK: Intents

  public func select(_ id: String) {
    guard selectedID != id || highlightedRun != nil else { return }
    selectedID = id
    highlightedRun = nil
    selectedPromptPath = nil
    loadVisible()
  }

  public func selectTab(_ next: AutomationsTab) {
    tab = next
    loadVisible()
  }

  public func selectPrompt(path: String) {
    selectedPromptPath = path
    loadText(path)
  }

  /// `open -R <path>`: the file selected in Finder.
  public func reveal(path: String) {
    guard let processes = services?.processes else { return }
    later { _ = await processes.run("open", ["-R", path], timeout: .seconds(10)) }
  }

  /// A card's timeline row: that scheduler, the run list, the run highlighted.
  func show(scheduler id: String, run: String?) {
    selectedID = id
    tab = .runs
    highlightedRun = run
    selectedPromptPath = nil
  }

  // MARK: The touches index

  /// What schedulers did to `taskID` (`TB-13`), in no particular order.
  func touches(of taskID: String) -> [AutomationTouchEntry] { touchIndex[taskID] ?? [] }

  private func buildTouchIndex(_ snapshot: AutomationSnapshot) -> [String: [AutomationTouchEntry]] {
    var index: [String: [AutomationTouchEntry]] = [:]
    for scheduler in snapshot.schedulers {
      for record in scheduler.runs {
        guard let at = Timestamp(validating: JSString(record.at), in: zone) else { continue }
        for task in record.tasks {
          index[task.id, default: []].append(
            AutomationTouchEntry(
              schedulerID: scheduler.manifest.id, schedulerName: scheduler.manifest.name, runAt: record.at, at: at,
              action: task.action, source: task.source))
        }
      }
    }
    return index
  }

  // MARK: Facts

  /// `card` resolves a task id to the card on the board (its current title, and whether a chip can open it).
  func facts(card: (String) -> CardFacts?) -> AutomationsFacts {
    if let preview = previewFacts?[preferences.resolvedLanguage] { return preview }
    guard let snapshot else { return AutomationsFacts(load: .loading, tab: tab) }
    let l10n = l10n
    let selected = effectiveScheduler
    return AutomationsFacts(
      load: .loaded, directory: snapshot.directory,
      schedulers: snapshot.schedulers.map { row($0, selected: $0.manifest.id == selected?.manifest.id, l10n) },
      broken: snapshot.broken.map {
        AutomationsFacts.BrokenRow(path: $0.file, reason: l10n.automationsBrokenReason(Self.brokenReason($0.reason)))
      },
      tab: tab, detail: selected.map { detail($0, card: card, l10n) })
  }

  private static func brokenReason(_ reason: AutomationBroken.Reason) -> AutomationsFacts.BrokenReason {
    switch reason {
    case .unreadable: .unreadable
    case .notJSON: .notJSON
    case .unsupportedVersion: .unsupportedVersion
    case .missingField(let name): .missingField(name)
    case .duplicateID(let id): .duplicateID(id)
    }
  }

  private static func launchdState(_ launchd: AutomationLaunchd?) -> AutomationsFacts.LaunchdState {
    guard let launchd else { return .none }
    switch launchd.state {
    case .loaded: return .loaded
    case .running: return .running
    case .notLoaded: return .notLoaded
    case .unknown: return .unknown
    }
  }

  private static func tone(of state: AutomationsFacts.LaunchdState) -> AutomationsFacts.Tone {
    switch state {
    case .loaded, .running: .ok
    case .notLoaded: .warn
    case .unknown, .none: .neutral
    }
  }

  /// The newest record by time (a record whose time cannot be parsed sorts last).
  private func newestFirst(_ records: [AutomationRunRecord]) -> [AutomationRunRecord] {
    let keyed = records.enumerated().map { offset, record in
      (record, offset, Timestamp(validating: JSString(record.at), in: zone)?.epochMilliseconds(in: zone) ?? -.infinity)
    }
    return keyed.sorted { $0.2 != $1.2 ? $0.2 > $1.2 : $0.1 > $1.1 }.map(\.0)
  }

  private func time(_ iso: String) -> String {
    guard let at = Timestamp(validating: JSString(iso), in: zone) else { return iso }
    return Presentation.shortTime(at, in: zone)
  }

  private func time(_ date: Date) -> String {
    Presentation.shortTime(Timestamp(epochMilliseconds: date.timeIntervalSince1970 * 1000), in: zone)
  }

  private func row(_ scheduler: AutomationScheduler, selected: Bool, _ l10n: L10n) -> AutomationsFacts.SchedulerRow {
    let state = Self.launchdState(scheduler.launchd)
    let newest = newestFirst(scheduler.runs).first
    let tone: AutomationsFacts.Tone = newest?.status == .failed ? .bad : Self.tone(of: state)
    return AutomationsFacts.SchedulerRow(
      id: scheduler.manifest.id, name: scheduler.manifest.name, schedule: scheduler.manifest.schedule ?? "",
      tone: tone, statusLabel: newest?.status == .failed ? l10n.automationsFailed : l10n.automationsLaunchd(state),
      lastActivity: newest.map { time($0.at) } ?? l10n.automationsNoActivity, isSelected: selected)
  }

  private func detail(_ scheduler: AutomationScheduler, card: (String) -> CardFacts?, _ l10n: L10n)
    -> AutomationsFacts.Detail
  {
    let manifest = scheduler.manifest
    let state = Self.launchdState(scheduler.launchd)
    var line = l10n.automationsLaunchd(state)
    if let code = scheduler.launchd?.lastExitCode { line += " · " + l10n.automationsExitCode(code) }
    let tone = Self.tone(of: state)

    // Runs, newest first, grouped by day.
    var days: [AutomationsFacts.DayGroup] = []
    var seen: [String: Int] = [:]
    for record in newestFirst(scheduler.runs) {
      let stamp = time(record.at).split(separator: " ", maxSplits: 1).map(String.init)
      let day = stamp.count == 2 ? stamp[0] : "-"
      let hour = stamp.count == 2 ? stamp[1] : record.at
      let ordinal = seen[record.at, default: 0]
      seen[record.at] = ordinal + 1
      let row = runRow(
        record, id: ordinal == 0 ? record.at : "\(record.at)#\(ordinal)", time: hour, card: card, l10n)
      if let last = days.last, last.title == day {
        days[days.count - 1] = AutomationsFacts.DayGroup(title: day, runs: last.runs + [row])
      } else {
        days.append(AutomationsFacts.DayGroup(title: day, runs: [row]))
      }
    }

    // Prompts, grouped by role in manifest order.
    let selectedPath = effectivePromptPath(of: scheduler)
    var groups: [AutomationsFacts.PromptGroup] = []
    var selectedEntry: AutomationsFacts.PromptEntry?
    for role in AutomationPrompt.Role.allCases {
      var entries: [AutomationsFacts.PromptEntry] = []
      for (position, prompt) in manifest.prompts.enumerated() where prompt.role == role {
        let info = scheduler.promptFiles.indices.contains(position) ? scheduler.promptFiles[position] : nil
        let entry = AutomationsFacts.PromptEntry(
          label: prompt.label, path: prompt.path,
          sizeLabel: info.map { ByteCountFormatter.string(fromByteCount: Int64($0.size), countStyle: .file) } ?? "",
          modifiedLabel: info.map { time($0.modified) } ?? "", isMissing: info == nil,
          isSelected: prompt.path == selectedPath)
        if entry.isSelected { selectedEntry = entry }
        entries.append(entry)
      }
      if !entries.isEmpty {
        groups.append(
          AutomationsFacts.PromptGroup(
            role: AutomationsFacts.PromptRole(rawValue: role.rawValue) ?? .user,
            title: l10n.automationsRole(
              AutomationsFacts.PromptRole(rawValue: role.rawValue) ?? .user), entries: entries))
      }
    }

    return AutomationsFacts.Detail(
      id: manifest.id, name: manifest.name, description: manifest.description ?? "",
      schedule: manifest.schedule ?? "", launchdLine: line,
      launchdTone: tone, heartbeatLine: scheduler.heartbeat.map { l10n.automationsHeartbeat(time($0)) }, days: days,
      unreadableNote: scheduler.unreadableRuns > 0 ? l10n.automationsUnreadable(scheduler.unreadableRuns) : nil,
      promptGroups: groups, selectedPrompt: selectedEntry,
      promptText: selectedPath.map { textPane(promptTexts[$0], l10n) } ?? AutomationsFacts.TextPane(),
      log: logPane(for: scheduler, l10n))
  }

  private func runRow(
    _ record: AutomationRunRecord, id: String, time: String, card: (String) -> CardFacts?, _ l10n: L10n
  ) -> AutomationsFacts.RunRow {
    func count(_ action: String) -> Int { record.tasks.filter { $0.action == action }.count }
    var parts: [String] = []
    if count("added") > 0 { parts.append(l10n.automationsAdded(count("added"))) }
    let updated = record.tasks.count - count("added") - count("completed")
    if updated > 0 { parts.append(l10n.automationsUpdated(updated)) }
    if count("completed") > 0 { parts.append(l10n.automationsCompleted(count("completed"))) }
    let badge =
      record.status == .failed
      ? l10n.automationsFailed : (parts.isEmpty ? l10n.automationsNothingRegistered : parts.joined(separator: " · "))
    let chips = record.tasks.enumerated().map { position, task -> AutomationsFacts.TaskChip in
      let found = card(task.id)
      let title = found?.title ?? task.title ?? ""
      let label =
        ([task.id] + (title.isEmpty ? [] : [title])).joined(separator: " ") + " · "
        + l10n.automationsAction(task.action)
      return AutomationsFacts.TaskChip(
        id: "\(task.id)#\(position)", issue: found?.id, label: label,
        help: found == nil ? l10n.automationsChipNotOnBoard : l10n.automationsChipHelp(task.id))
    }
    return AutomationsFacts.RunRow(
      id: id, runID: record.at, time: time, badge: badge, isFailure: record.status == .failed,
      trigger: record.trigger.map(l10n.automationsTrigger) ?? "", summary: record.summary, tasks: chips,
      skippedLabel: record.skipped.isEmpty ? nil : l10n.automationsSkipped(record.skipped.count),
      skipped: record.skipped, error: record.status == .failed ? record.error : nil,
      cost: record.costUsd.map(l10n.automationsCost), isHighlighted: record.at == highlightedRun)
  }

  private func textPane(_ read: AutomationText?, _ l10n: L10n) -> AutomationsFacts.TextPane {
    guard let read else { return AutomationsFacts.TextPane(isLoading: true) }
    switch read.outcome {
    case .missing: return AutomationsFacts.TextPane(message: l10n.automationsFileMissing)
    case .failed: return AutomationsFacts.TextPane(message: l10n.automationsFileFailed)
    case .text:
      let note =
        read.truncated
        ? l10n.automationsTruncated(
          shown: ByteCountFormatter.string(fromByteCount: Int64(AutomationReader.textCap), countStyle: .file),
          total: ByteCountFormatter.string(fromByteCount: Int64(read.size), countStyle: .file)) : nil
      return AutomationsFacts.TextPane(text: read.text, message: note)
    }
  }

  private func logPane(for scheduler: AutomationScheduler, _ l10n: L10n) -> AutomationsFacts.TextPane {
    guard scheduler.manifest.log != nil else { return AutomationsFacts.TextPane(message: l10n.automationsNoLog) }
    guard let tail = logTexts[scheduler.manifest.id] else { return AutomationsFacts.TextPane(isLoading: true) }
    if tail.isEmpty { return AutomationsFacts.TextPane(message: l10n.automationsNoLog) }
    return AutomationsFacts.TextPane(text: tail, message: l10n.automationsLogNote(AutomationReader.logLines))
  }
}
