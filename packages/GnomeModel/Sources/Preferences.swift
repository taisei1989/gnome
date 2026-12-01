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

public import Foundation
internal import GnomeIntegrations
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
}
