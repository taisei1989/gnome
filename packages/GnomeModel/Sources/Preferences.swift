// Preferences (UserDefaults, the reference's localStorage key names). Holds NO secrets (rule A12: they live in the
// Keychain only).
//
// MARK: Usage
//
//   Picker(L10n.theme, selection: $prefs.theme) { ... }            // Settings > 一般
//   shell: NSApp.appearance = gnome.preferences.theme -> NSAppearance(named:) | nil
//   // model: the run dialog's last selection, written only after a SUCCESSFUL start
//   let wanted = preferences.savedRunSelection                      // nil when never saved or unreadable
//   preferences.saveRunSelection(selection)
//   // the layout and the hidden columns, written only by Gnome.setLayout / hideColumn / showColumn
//   gnome.preferences.layout                                        // .board (default) or .list
//   gnome.preferences.hiddenColumns                                 // Set<StatusID>; canceled + duplicate until the user chooses
//   // the T3 project list of the last catalog fetch, and the skills each project REQUIRES on a hand-off (Settings > エージェント)
//   preferences.cacheProjects(catalog.projects.map(CachedProject.init), at: Date())  // written on every fetched catalog
//   preferences.projectCache?.projects                                               // read at launch: no T3 Code needed
//   preferences.setRequiredSkills(["ranga-ship"], for: "p1")                         // an explicit choice, even an empty one
//   preferences.requiredSkills(projectID: "p1", title: "ranga", root: "/work/ranga") // explicit, else the built-in default

public import Foundation
internal import GnomeIntegrations
internal import JSCompat
public import Observation

@MainActor @Observable
public final class Preferences {
  /// "gnome-theme": anything other than dark/light reads as system.
  public enum Theme: String, CaseIterable, Sendable { case system, dark, light }
  /// "gnome-language": anything other than ja/en reads as system.
  public enum Language: String, CaseIterable, Sendable { case system, ja, en }
  /// "gnome-icon": anything other than light reads as dark. Dock override only (docs/adr/0002-ui-map.md row 45).
  public enum IconVariant: String, CaseIterable, Sendable { case dark, light }

  public var theme: Theme { didSet { defaults.set(theme.rawValue, forKey: Self.themeKey) } }
  public var language: Language { didSet { defaults.set(language.rawValue, forKey: Self.languageKey) } }
  public var iconVariant: IconVariant { didSet { defaults.set(iconVariant.rawValue, forKey: Self.iconKey) } }
  /// "gnome-update-auto" (default on): check for a new release 10 s after launch and every 6 h (ADR 0003).
  public var autoCheckForUpdates: Bool { didSet { defaults.set(autoCheckForUpdates, forKey: Self.updateAutoKey) } }
  /// "gnome-agent-run": the JSON run selection, written only after a SUCCESSFUL run start.
  private(set) var savedRunSelectionJSON: String?
  /// "gnome-layout": `board` or `list`; anything else (or nothing) reads as the Board. Written only by `setLayout`
  /// (`Gnome.setLayout`).
  public private(set) var layout: BoardLayout
  /// "gnome-hidden-columns": the statuses whose column is hidden (the board's "Hidden columns" panel, the list's collapsed
  /// groups), stored as status ids (`in_progress`) in column order. When the key is ABSENT (or not a list of strings) the
  /// default is Canceled and Duplicate; once the user has chosen, whatever they chose (including nothing) is stored.
  /// Written only by `setHidden` (`Gnome.hideColumn` / `showColumn`). The old "gnome-collapsed-columns" key (columns folded
  /// into a strip) is ignored.
  public private(set) var hiddenColumns: Set<StatusID>

  /// "gnome-t3-projects": the project list of the last T3 catalog fetched and when, so Settings > エージェント lists the projects
  /// while T3 Code is not running. Written only by `cacheProjects(_:at:)`, which every catalog fetch calls (the run sheet and
  /// the settings pane); nil when never fetched or unreadable.
  private(set) var projectCache: ProjectCache?
  /// "gnome-required-skills": `{projectId: [skill]}`, the owner's explicit choices. A project WITH an entry (even an empty
  /// one) never falls back to the built-in default (`RequiredSkillPolicy`). Written only by `setRequiredSkills(_:for:)`.
  private(set) var requiredSkillChoices: [String: [String]]

  /// The concrete UI language (`ja` or `en`), resolving `.system` against `preferredLanguages`.
  public var resolvedLanguage: AppLanguage {
    switch language {
    case .system: AppLanguage.resolve(preferredLanguages: preferredLanguages())
    case .ja: .ja
    case .en: .en
    }
  }

  /// The locale for SwiftUI controls: preserves system regional formatting (e.g. `en_GB`) when `.system` is selected.
  public var resolvedLocale: Locale {
    switch language {
    case .system: AppLanguage.resolveLocale(preferredLanguages: preferredLanguages(), currentLocale: currentLocale())
    case .ja: AppLanguage.ja.locale
    case .en: AppLanguage.en.locale
    }
  }

  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let preferredLanguages: @Sendable () -> [String]
  @ObservationIgnored private let currentLocale: @Sendable () -> Locale
  static let themeKey = "gnome-theme"
  static let languageKey = "gnome-language"
  static let iconKey = "gnome-icon"
  static let runKey = "gnome-agent-run"
  static let updateAutoKey = "gnome-update-auto"
  static let layoutKey = "gnome-layout"
  static let hiddenColumnsKey = "gnome-hidden-columns"
  static let projectsKey = "gnome-t3-projects"
  static let requiredSkillsKey = "gnome-required-skills"
  /// Hidden until the user chooses otherwise: the two closed-without-doing statuses.
  static let defaultHiddenColumns: Set<StatusID> = [.canceled, .duplicate]

  public init(
    defaults: UserDefaults = .standard,
    preferredLanguages: @escaping @Sendable () -> [String] = { Locale.preferredLanguages },
    currentLocale: @escaping @Sendable () -> Locale = { .autoupdatingCurrent }
  ) {
    self.defaults = defaults
    self.preferredLanguages = preferredLanguages
    self.currentLocale = currentLocale
    theme = Theme(rawValue: defaults.string(forKey: Self.themeKey) ?? "") ?? .system
    language = Language(rawValue: defaults.string(forKey: Self.languageKey) ?? "") ?? .system
    iconVariant = IconVariant(rawValue: defaults.string(forKey: Self.iconKey) ?? "") ?? .dark
    autoCheckForUpdates = defaults.object(forKey: Self.updateAutoKey) as? Bool ?? true
    savedRunSelectionJSON = defaults.string(forKey: Self.runKey)
    layout = BoardLayout(rawValue: defaults.string(forKey: Self.layoutKey) ?? "") ?? .board
    hiddenColumns =
      defaults.stringArray(forKey: Self.hiddenColumnsKey).map { Set($0.compactMap(StatusID.init(persistentID:))) }
      ?? Self.defaultHiddenColumns
    projectCache = defaults.string(forKey: Self.projectsKey).flatMap { ProjectCache.decode($0) }
    requiredSkillChoices =
      defaults.string(forKey: Self.requiredSkillsKey).flatMap { Self.decodeChoices($0) } ?? [:]
  }

  /// Switches the layout. Idempotent: the same layout writes nothing.
  func setLayout(_ next: BoardLayout) {
    guard next != layout else { return }
    layout = next
    defaults.set(next.rawValue, forKey: Self.layoutKey)
  }

  /// Hides or shows one column. The stored list is in column order, whatever order the user hid them in; an id this build
  /// does not know (a status a later version adds) is dropped on read and not written back. The first change writes the
  /// whole set, so from then on the default no longer applies.
  func setHidden(_ status: StatusID, _ hidden: Bool) {
    var next = hiddenColumns
    if hidden { next.insert(status) } else { next.remove(status) }
    guard next != hiddenColumns else { return }
    hiddenColumns = next
    defaults.set(StatusID.allCases.filter(next.contains).map(\.persistentID), forKey: Self.hiddenColumnsKey)
  }

  /// `savedRunSelection()`: the stored JSON, or nil when absent or unparsable (the reference falls back to `{}`).
  var savedRunSelection: RunSelection? {
    guard let json = savedRunSelectionJSON else { return nil }
    return try? JSONDecoder().decode(RunSelection.self, from: Data(json.utf8))
  }

  /// `localStorage['gnome-agent-run'] = JSON.stringify(selection)`: `{projectId, providerId, modelId, options}`.
  func saveRunSelection(_ selection: RunSelection) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    guard let data = try? encoder.encode(selection), let json = String(data: data, encoding: .utf8) else { return }
    savedRunSelectionJSON = json
    defaults.set(json, forKey: Self.runKey)
  }

  // MARK: T3 projects and required skills

  /// Remembers the project list of a catalog just fetched (and when). Every fetch writes, even an unchanged list: the time is
  /// the point ("last updated", and the one-hour staleness rule of Settings > エージェント).
  func cacheProjects(_ projects: [CachedProject], at date: Date) {
    let cache = ProjectCache(projects: projects, cachedAt: date.timeIntervalSince1970)
    projectCache = cache
    defaults.set(cache.json, forKey: Self.projectsKey)
  }

  /// The skills `project` requires: the owner's explicit choice when there is one, else the built-in default. The ONE
  /// resolver; the run sheet and the settings pane both call it.
  func requiredSkills(projectID: String, title: String, root: String) -> [String] {
    requiredSkillChoices[projectID] ?? RequiredSkillPolicy.defaultSkills(title: title, root: root)
  }

  /// Whether the owner has chosen for `projectID` (so the built-in default does not apply to it).
  func hasExplicitSkills(projectID: String) -> Bool { requiredSkillChoices[projectID] != nil }

  /// Stores the owner's choice for a project, normalized (`normalizedSkillNames`). An empty list is a choice: "none, whatever
  /// the default says". Idempotent: the same list writes nothing.
  func setRequiredSkills(_ skills: [String], for projectID: String) {
    let names = normalizedSkillNames(skills)
    guard requiredSkillChoices[projectID] != names else { return }
    requiredSkillChoices[projectID] = names
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    guard let data = try? encoder.encode(requiredSkillChoices), let json = String(data: data, encoding: .utf8) else {
      return
    }
    defaults.set(json, forKey: Self.requiredSkillsKey)
  }

  /// A malformed value reads as no choices at all (the built-in defaults apply again), never as a crash.
  private static func decodeChoices(_ json: String) -> [String: [String]]? {
    try? JSONDecoder().decode([String: [String]].self, from: Data(json.utf8))
  }
}

/// One project of a T3 catalog as Settings remembers it.
struct CachedProject: Codable, Equatable, Sendable {
  let id: String
  let title: String
  let root: String
}

extension CachedProject {
  init(_ project: T3Catalog.Project) {
    self.init(id: project.id.string, title: project.title.string, root: project.root.string)
  }
}

/// "gnome-t3-projects": `{"projects":[{"id","title","root"}],"cachedAt":<seconds since 1970>}`.
struct ProjectCache: Codable, Equatable, Sendable {
  let projects: [CachedProject]
  let cachedAt: Double

  var date: Date { Date(timeIntervalSince1970: cachedAt) }

  var json: String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
  }

  static func decode(_ json: String) -> ProjectCache? {
    try? JSONDecoder().decode(ProjectCache.self, from: Data(json.utf8))
  }
}
