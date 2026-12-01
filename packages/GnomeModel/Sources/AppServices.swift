// The service bundle `Gnome` talks to. Internal: views never see it; fakes in tests, `.live()` in the app.
//
// `live()` wires the real thing, in one place: the store (location from `TASKBOARD_FILE`, so the Debug scheme points at
// `.gnome-dev/` and never at the live board, rule R6), the T3 bridge (child processes through `ProcessRunner`, `open`
// for the thread URL), the link enricher with the Keychain-backed Notion, Slack and Google connectors, UNUserNotificationCenter
// for `notify` notices, and, in a Release build that runs on the real data directory only, the lockstep installer.
//
// MARK: Usage
//
//   let gnome = Gnome(services: AppServices(store: store, bridge: fake, ...), clock: LocalClock(fixed: minute),
//                     preferences: Preferences(defaults: suite))                                                    // tests
//   Gnome.live()                                                                                                    // app

internal import Foundation
internal import GnomeInstall
internal import GnomeIntegrations
internal import TaskboardStore

struct AppServices: Sendable {
  let store: TaskboardStore
  let bridge: any T3Bridging
  let enricher: LinkEnricher
  let notion: NotionConnector
  let slack: SlackConnector
  let google: GoogleConnector
  let processes: ProcessRunner
  let notifier: any SystemNotifier
  /// Release builds only: lockstep install of the embedded gnome-mcp (round 1). nil: never touches the install layout.
  let installer: Installer?
  /// `Gnome.app/Contents/Helpers/gnome-mcp`: what `installer` installs.
  let helperPath: String?
  let home: String
  /// The process zone, for the timeline's `M/d HH:mm`.
  let zone: SystemTimeZone
  /// App updates (ADR 0003). nil: a bare process (no bundle), which has nothing to update.
  var updater: AppUpdater?
  /// Whether this running bundle may be replaced: a Release build directly in /Applications or ~/Applications. A build
  /// that is not can still CHECK; it never installs.
  var updateEligibility: UpdateEligibility = .blocked(.debugBuild)
  /// The running bundle (the target of an update) and this process (what the swap waits for).
  var bundlePath = ""
  var processID: Int32 = 0
  /// The OAuth client this build signs in to Google with (Info.plist, `GoogleClient`). nil: Settings asks for the user's own.
  var googleClient: GoogleClient?
  /// The owner's schedulers (docs/AUTOMATIONS.md), read from `<board dir>/automations`. nil: a service bundle that reads none.
  var automations: AutomationReader?

  /// The session the Google connector talks through (the Drive API and the token endpoint both carry a Bearer or
  /// a secret): ephemeral, with no URL cache and no cookie store, so none of it is cached or kept as a cookie.
  static func googleSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.urlCache = nil
    configuration.httpCookieStorage = nil
    configuration.httpShouldSetCookies = false
    return URLSession(configuration: configuration)
  }

  /// The store location honours TASKBOARD_FILE, so the Debug scheme points at .gnome-dev/ (rule R6).
  static func live(
    environment: [String: String] = ProcessInfo.processInfo.environment, bundle: Bundle = .main
  ) -> AppServices {
    let location = StoreLocation.fromEnvironment(environment)
    let store = TaskboardStore(location: location)
    let processes = ProcessRunner(environment: environment)
    let home = processes.homeDirectory
    let secrets = KeychainSecretStore()
    let notion = NotionConnector(secrets: secrets)
    let slack = SlackConnector(secrets: secrets)
    let google = GoogleConnector(secrets: secrets, session: googleSession())
    let enricher = LinkEnricher(store: store, processes: processes, notion: notion, slack: slack, google: google)
    let t3Home = environment["T3CODE_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? "\(home)/.t3"
    let bridge = T3Bridge(t3Home: t3Home, processes: processes, opener: CommandURLOpener(processes: processes))
    // A bare process (a test host, a CLI) has no bundle and so no notification centre: it gets no notifier.
    let notifier: any SystemNotifier =
      bundle.bundleIdentifier == nil ? UnavailableNotifier() : UserNotificationsNotifier()
    let helper = bundle.bundleURL.appending(path: "Contents/Helpers/gnome-mcp").path
    // Lockstep install only in Release and only on the real data directory: a Debug build, or a run pointed at another
    // board through TASKBOARD_FILE, never writes the install layout (rule R6).
    var installer: Installer?
    #if !DEBUG
      if (environment["TASKBOARD_FILE"] ?? "").isEmpty, FileManager.default.isExecutableFile(atPath: helper) {
        installer = Installer(layout: .standard(home: home))
      }
    #endif
    // Updates: the repository is the Info.plist key `GnomeUpdateRepository`. Only a Release build on the real data directory
    // may install (a Debug build, or a run pointed at another board through TASKBOARD_FILE, only checks).
    let repository = (bundle.object(forInfoDictionaryKey: "GnomeUpdateRepository") as? String).flatMap {
      $0.isEmpty ? nil : $0
    }
    let updater =
      bundle.bundleIdentifier == nil
      ? nil
      : AppUpdater(
        .standard(home: home, repository: repository ?? UpdateConfiguration.defaultRepository, environment: environment)
      )
    var isRelease = false
    #if !DEBUG
      isRelease = (environment["TASKBOARD_FILE"] ?? "").isEmpty
    #endif
    return AppServices(
      store: store, bridge: bridge, enricher: enricher, notion: notion, slack: slack, google: google,
      processes: processes, notifier: notifier, installer: installer,
      helperPath: installer == nil ? nil : helper,
      home: home,
      zone: SystemTimeZone(), updater: updater,
      updateEligibility: AppUpdater.eligibility(
        bundlePath: bundle.bundleURL.path, home: home, isReleaseBuild: isRelease && updater != nil),
      bundlePath: bundle.bundleURL.path, processID: ProcessInfo.processInfo.processIdentifier,
      googleClient: GoogleClient(bundle: bundle),
      automations: AutomationReader(
        directory: location.directory + "/automations", home: home,
        launchctl: { await processes.run("/bin/launchctl", $0, timeout: .seconds(5)) }))
  }
}
