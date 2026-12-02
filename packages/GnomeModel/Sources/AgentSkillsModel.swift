// Settings > エージェント: which skills an agent MUST use when a card is handed to it, per T3 Code project. App-owned like
// `AutomationsModel`, so a refresh in flight survives switching Settings tabs.
//
// Where the data comes from:
//   projects  the T3 project list of the last catalog fetch, kept in `Preferences.projectCache` (so the pane lists them while
//             T3 Code is not running). Refreshed through `bridge.catalog()` on a model task: by the button, and by itself when
//             the pane appears and the cache is missing or older than an hour.
//   skills    the directories holding a `SKILL.md` under `~/.agents/skills`, `~/.claude/skills` and the project's own
//             `.claude/skills` / `.agents/skills` (`GnomeIntegrations.discoverSkills`), read off the main actor.
//   choices   `Preferences.requiredSkills(projectID:title:root:)`: the owner's explicit choice, else the built-in default
//             (ranga requires `ranga-ship`). Toggling a skill writes an explicit entry, whatever the default was.
//
// The run sheet reads the same resolver, so what this pane shows is what a hand-off applies (`RunSession`,
// `messageWithRequiredSkills`).
//
// MARK: Usage
//
//   gnome.agentSkills.appeared()                                  // the pane appears: read the skills, refresh a stale list
//   let facts = gnome.agentSkillsFacts                            // one Equatable value for the whole tab
//   gnome.agentSkills.reload()                                    // プロジェクトを再読み込み
//   gnome.agentSkills.setSkill("ranga-ship", required: false, in: "p1")   // a Menu toggle

internal import Foundation
internal import GnomeIntegrations
internal import JSCompat
public import Observation
internal import TaskboardCore

/// What Settings > エージェント shows. Every string is final text in the active language, except the owner's own names (a
/// project title, a root path, a skill directory name).
nonisolated public struct AgentSkillsFacts: Equatable, Sendable {
  public struct SkillChoice: Equatable, Sendable, Identifiable {
    public var id: String { name }
    public let name: String
    public let isRequired: Bool

    public init(name: String, isRequired: Bool) {
      self.name = name
      self.isRequired = isRequired
    }
  }

  public struct ProjectRow: Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    /// Mono hint under the title.
    public let root: String
    /// The skills this project requires now (the explicit choice, else the default), in the order a hand-off names them.
    public let required: [String]
    /// The built-in default applies: the owner has not chosen for this project and the default is not empty.
    public let isDefault: Bool
    /// Every skill the menu offers: the installed ones for this project (machine-wide and its own) plus any required one that
    /// is not installed (so it can still be switched off), sorted.
    public let choices: [SkillChoice]

    public init(
      id: String, title: String, root: String, required: [String], isDefault: Bool, choices: [SkillChoice]
    ) {
      self.id = id
      self.title = title
      self.root = root
      self.required = required
      self.isDefault = isDefault
      self.choices = choices
    }
  }

  public var projects: [ProjectRow]
  /// `最終更新: 12/2 10:30`, or `最終更新: なし` before the first fetch.
  public var updatedLabel: String
  /// A catalog fetch is out.
  public var isRefreshing: Bool
  /// Why the last fetch failed (the bridge's own text); the cached projects stay. nil after a fetch that worked.
  public var error: String?

  public init(
    projects: [ProjectRow] = [], updatedLabel: String = "", isRefreshing: Bool = false, error: String? = nil
  ) {
    self.projects = projects
    self.updatedLabel = updatedLabel
    self.isRefreshing = isRefreshing
    self.error = error
  }
}

@MainActor @Observable
public final class AgentSkillsModel {
  /// The project list is refreshed by itself when the pane appears and it is older than this (one hour).
  static let staleAfter: TimeInterval = 3600

  /// project root -> the skills available to it (machine-wide plus its own).
  private var discovered: [String: [String]] = [:]
  private var isRefreshing = false
  private var refreshError: BridgeError?
  /// Fixture model only (Fixtures.swift): one projection per language, like `AutomationsModel`.
  private var previewByLanguage: [AppLanguage: AgentSkillsFacts]?
  /// A read that started before a newer one must not land after it.
  @ObservationIgnored private var generation = 0
  /// Hands a fetched catalog to `Gnome` (`noteCatalog`: the in-memory cache and the project cache). Set once by `Gnome`.
  @ObservationIgnored var adoptCatalog: ((T3Catalog) -> Void)?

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

  /// `Gnome.spawn`, result ignored: nothing here cancels its work.
  private func later(_ work: @escaping @MainActor () async -> Void) { _ = spawn(work) }

  func applyPreview(_ facts: [AppLanguage: AgentSkillsFacts]) { previewByLanguage = facts }

  private var l10n: L10n { L10n(preferences.resolvedLanguage) }

  // MARK: Reading

  /// The pane appeared (or its tab was selected). Idempotent: the installed skills are read again (they live in files, not on
  /// the store's event stream) and the project list is refreshed when it is missing or older than `staleAfter`.
  public func appeared() {
    loadSkills()
    refreshIfStale(now: Date())
  }

  func refreshIfStale(now: Date) {
    guard let cache = preferences.projectCache else {
      reload()
      return
    }
    if now.timeIntervalSince(cache.date) > Self.staleAfter { reload() }
  }

  /// プロジェクトを再読み込み: asks T3 Code for its catalog. The cache and `Gnome.catalog` take what comes; a failure keeps the
  /// cache and shows the bridge's own text. A no-op while a fetch is out.
  public func reload() {
    guard let services, !isRefreshing else { return }
    isRefreshing = true
    refreshError = nil
    later { [self] in
      do throws(BridgeError) {
        let fresh = try await services.bridge.catalog()
        adoptCatalog?(fresh)
      } catch {
        refreshError = error
      }
      isRefreshing = false
      loadSkills()
    }
  }

  /// Reads the installed skills of every cached project off the main actor. A read that started before a newer one never lands
  /// after it.
  func loadSkills() {
    guard let services else { return }  // a fixture model keeps the fixture's facts
    let roots = (preferences.projectCache?.projects ?? []).map(\.root)
    let home = services.home
    generation += 1
    let mine = generation
    later { [self] in
      let found = await discoverSkills(home: home, projectRoots: roots)
      guard mine == generation else { return }
      if found != discovered { discovered = found }
    }
  }

  // MARK: Intents

  /// A Menu toggle: `name` becomes (or stops being) required for the project. Writes the owner's explicit choice for that
  /// project, starting from what applies now (so the first toggle on ranga keeps `ranga-ship` unless it is the one switched
  /// off). Idempotent: a skill already in the wanted state writes nothing.
  public func setSkill(_ name: String, required on: Bool, in projectID: String) {
    guard let project = preferences.projectCache?.projects.first(where: { $0.id == projectID }) else { return }
    var names = preferences.requiredSkills(projectID: projectID, title: project.title, root: project.root)
    guard names.contains(name) != on else { return }
    if on { names.append(name) } else { names.removeAll { $0 == name } }
    preferences.setRequiredSkills(names, for: projectID)
  }

  // MARK: Facts

  public var facts: AgentSkillsFacts {
    if let preview = previewByLanguage?[preferences.resolvedLanguage] { return preview }
    let l10n = l10n
    let cache = preferences.projectCache
    return AgentSkillsFacts(
      projects: (cache?.projects ?? []).map(row),
      updatedLabel: cache.map { l10n.agentSkillsUpdated(time($0.date)) } ?? l10n.agentSkillsNeverUpdated,
      isRefreshing: isRefreshing, error: refreshError.map { l10n.bridgeError($0) })
  }

  private func row(_ project: CachedProject) -> AgentSkillsFacts.ProjectRow {
    let required = preferences.requiredSkills(projectID: project.id, title: project.title, root: project.root)
    let offered = Set(discovered[project.root] ?? []).union(required).sorted()
    return AgentSkillsFacts.ProjectRow(
      id: project.id, title: project.title, root: project.root, required: required,
      isDefault: !preferences.hasExplicitSkills(projectID: project.id) && !required.isEmpty,
      choices: offered.map { AgentSkillsFacts.SkillChoice(name: $0, isRequired: required.contains($0)) })
  }

  private func time(_ date: Date) -> String {
    Presentation.shortTime(Timestamp(epochMilliseconds: date.timeIntervalSince1970 * 1000), in: zone)
  }
}
