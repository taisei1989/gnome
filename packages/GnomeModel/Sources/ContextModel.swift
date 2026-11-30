// Settings > コンテキスト state: the owner's context (context.json) as presentation values, the import of a pasted AI
// answer, and the two prompts around it. App-owned like `IntegrationsModel`, so a paste in flight survives switching
// Settings tabs. The context is not in `store.events()`: it is read when Settings opens, when the app becomes active
// and after every write of this model.
//
// MARK: Usage
//
//   // Settings opens / the window becomes active
//   gnome.context.refresh()
//   // views read one Equatable value and the two prompt texts, and forward the user's verbs
//   ForEach(gnome.context.facts.rows) { Text(verbatim: $0.key) }
//   CopyBox(text: gnome.context.discoveryPrompt, l10n: l10n)
//   Button(l10n.contextImport) { gnome.context.importPasted(pasted) { ok in if ok { pasted = "" } } }
//   gnome.context.set(key: "status", value: "shipping") { ok in ... }   // an empty value deletes the entry
//   gnome.context.remove(key: "status")

internal import GnomeIntegrations
internal import JSCompat
public import Observation
internal import TaskboardCore
internal import TaskboardStore

/// What Settings > コンテキスト shows. Every string is final text in the active language.
nonisolated public struct ContextFacts: Equatable, Sendable {
  public enum Load: Equatable, Sendable {
    /// Before the first read.
    case loading
    /// No file, or a file without entries.
    case empty
    case loaded
    /// context.json exists but is not valid: shown with its path, and nothing is written until the owner fixes it.
    case corrupt(path: String)
    case failed(message: String)
  }

  public struct Row: Equatable, Sendable, Identifiable {
    public var id: String { key }
    public let key: String
    public let value: String
    /// あなた / エージェント: name
    public let authorLabel: String
    /// `M/d HH:mm` in the process zone.
    public let updatedLabel: String

    public init(key: String, value: String, authorLabel: String, updatedLabel: String) {
      self.key = key
      self.value = value
      self.authorLabel = authorLabel
      self.updatedLabel = updatedLabel
    }
  }

  /// The outcome of the last 取り込む.
  public struct ImportResult: Equatable, Sendable {
    public let added: Int
    public let updated: Int
    /// Sections whose key cannot be a context key (empty after trimming, over 40 units).
    public let skipped: Int
    public let message: String
    public let isError: Bool

    public init(added: Int, updated: Int, skipped: Int, message: String, isError: Bool) {
      self.added = added
      self.updated = updated
      self.skipped = skipped
      self.message = message
      self.isError = isError
    }
  }

  public var load: Load
  public var rows: [Row]
  public var lastImport: ImportResult?

  public init(load: Load = .loading, rows: [Row] = [], lastImport: ImportResult? = nil) {
    self.load = load
    self.rows = rows
    self.lastImport = lastImport
  }

  /// Whether a write can reach the file: not while it is corrupt (the store refuses it anyway).
  public var isWritable: Bool {
    if case .corrupt = load { return false }
    return true
  }
}

@MainActor @Observable
public final class ContextModel {
  private enum Loaded {
    case loading
    case read([StoredEntry])
    case corrupt
    case failed(TaskboardError)
  }

  private struct StoredEntry {
    let key: String
    let value: String
    let author: ContextAuthor
    let updatedLabel: String
  }

  private enum ImportOutcome {
    case imported(added: Int, updated: Int, skipped: Int)
    case nothingFound
    case failed(TaskboardError)
  }

  private var loaded = Loaded.loading
  private var outcome: ImportOutcome?
  /// Fixture model only (Fixtures.swift): one projection per language, like `IntegrationsModel`.
  private var previewFacts: [AppLanguage: ContextFacts]?
  /// A read that started before a newer one must not land after it.
  @ObservationIgnored private var generation = 0

  private let services: AppServices?
  private let preferences: Preferences
  @ObservationIgnored private let spawn: Spawn

  init(services: AppServices?, preferences: Preferences, spawn: @escaping Spawn) {
    self.services = services
    self.preferences = preferences
    self.spawn = spawn
  }

  /// `Gnome.spawn`, result ignored: nothing here cancels its work.
  private func later(_ work: @escaping @MainActor () async -> Void) { _ = spawn(work) }

  func applyPreview(_ facts: [AppLanguage: ContextFacts]) { previewFacts = facts }

  private var l10n: L10n { L10n(preferences.resolvedLanguage) }

  public var facts: ContextFacts {
    if let preview = previewFacts?[preferences.resolvedLanguage] { return preview }
    let l10n = l10n
    let rows: [ContextFacts.Row]
    let load: ContextFacts.Load
    switch loaded {
    case .loading:
      rows = []
      load = .loading
    case .read(let entries):
      rows = entries.map {
        ContextFacts.Row(
          key: $0.key, value: $0.value, authorLabel: authorLabel($0.author, l10n), updatedLabel: $0.updatedLabel)
      }
      load = rows.isEmpty ? .empty : .loaded
    case .corrupt:
      rows = []
      load = .corrupt(path: services?.store.location.contextFile ?? "")
    case .failed(let error):
      rows = []
      load = .failed(message: l10n.taskboardError(error))
    }
    return ContextFacts(load: load, rows: rows, lastImport: outcome.map { importResult($0, l10n) })
  }

  /// The prompt for the AI that knows the owner, with the current context embedded once there is one.
  public var discoveryPrompt: String {
    let rows = facts.rows
    let current =
      rows.isEmpty ? nil : ContextText.render(rows.map { (key: JSString($0.key), value: JSString($0.value)) }).string
    return l10n.contextDiscoveryPrompt(current: current)
  }

  public var planningPrompt: String { l10n.contextPlanningPrompt }

  /// Settings opens, the app becomes active, a write finished. Idempotent; a fixture model keeps the fixture's rows.
  public func refresh() {
    guard let services else { return }
    generation += 1
    let mine = generation
    later {
      let result = await Self.read(services)
      if mine == self.generation { self.loaded = result }
    }
  }

  /// `.set` as the owner: an empty value deletes the entry. `then` is told whether the file changed hands (true) or the
  /// write failed or was refused (false), so a draft is cleared only on success.
  public func set(key: String, value: String, then: Completion? = nil) {
    write(.set(key: JSString(key), value: JSString(value), by: .you), then: then)
  }

  public func remove(key: String) {
    write(.remove(key: JSString(key)), then: nil)
  }

  /// Parses the pasted answer and merges every section as the owner. Unchanged entries keep their author and time, so
  /// pasting the same text twice changes nothing.
  public func importPasted(_ text: String, then: Completion? = nil) {
    guard let services, facts.isWritable else {
      then?(false)
      return
    }
    let parsed = ContextText.parse(JSString(text))
    let pairs = parsed.filter { (try? ContextKey(parsing: $0.key)) != nil }
    let skipped = parsed.count - pairs.count
    guard !pairs.isEmpty else {
      outcome = skipped > 0 ? .imported(added: 0, updated: 0, skipped: skipped) : .nothingFound
      then?(false)
      return
    }
    later {
      do throws(TaskboardError) {
        var before = UserContext.empty
        if case .ok(let current) = try await services.store.context() { before = current }
        let after = try await services.store.applyContext(.merge(pairs, by: .you))
        var added = 0
        var updated = 0
        for pair in pairs {
          guard let key = try? ContextKey(parsing: pair.key), let entry = after[key] else { continue }
          if let old = before[key] {
            if old.value != entry.value { updated += 1 }
          } else {
            added += 1
          }
        }
        self.outcome = .imported(added: added, updated: updated, skipped: skipped)
        then?(true)
      } catch {
        self.outcome = .failed(error)
        then?(false)
      }
      await self.readNow()
    }
  }

  private func write(_ change: ContextChange, then: Completion?) {
    guard let services, facts.isWritable else {  // a fixture model has no store; a corrupt file is never overwritten
      then?(false)
      return
    }
    later {
      do throws(TaskboardError) {
        _ = try await services.store.applyContext(change)
        then?(true)
      } catch {
        self.outcome = nil
        self.showError?(error)
        then?(false)
      }
      await self.readNow()
    }
  }

  /// Set by `Gnome`: a failed edit is a toast like every other failed write.
  @ObservationIgnored var showError: (@MainActor (TaskboardError) -> Void)?

  private func readNow() async {
    guard let services else { return }
    generation += 1
    let mine = generation
    let result = await Self.read(services)
    if mine == generation { loaded = result }
  }

  private static func read(_ services: AppServices) async -> Loaded {
    do throws(TaskboardError) {
      switch try await services.store.context() {
      case .missing: return .read([])
      case .corrupt: return .corrupt
      case .ok(let context):
        return .read(
          context.entries.map {
            StoredEntry(
              key: $0.key.value.string, value: $0.value.string, author: $0.by,
              updatedLabel: updatedLabel($0.updatedAt, zone: services.zone))
          })
      }
    } catch {
      return .failed(error)
    }
  }

  private static func updatedLabel(_ iso: JSString, zone: any JSTimeZone) -> String {
    guard let at = Timestamp(validating: iso, in: zone) else { return iso.string }
    return Presentation.shortTime(at, in: zone)
  }

  private func authorLabel(_ author: ContextAuthor, _ l10n: L10n) -> String {
    switch author {
    case .you: l10n.contextAuthorYou
    case .agent(let name): l10n.contextAuthorAgent(name.string)
    }
  }

  private func importResult(_ outcome: ImportOutcome, _ l10n: L10n) -> ContextFacts.ImportResult {
    switch outcome {
    case .imported(let added, let updated, let skipped):
      ContextFacts.ImportResult(
        added: added, updated: updated, skipped: skipped,
        message: l10n.contextImported(added: added, updated: updated, skipped: skipped), isError: false)
    case .nothingFound:
      ContextFacts.ImportResult(
        added: 0, updated: 0, skipped: 0, message: l10n.contextImportNothingFound, isError: true)
    case .failed(let error):
      ContextFacts.ImportResult(
        added: 0, updated: 0, skipped: 0, message: l10n.taskboardError(error), isError: true)
    }
  }
}
