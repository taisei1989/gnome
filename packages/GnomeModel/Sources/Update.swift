// App updates in the model (ADR 0003): what the window knows about a newer release and the two verbs that act on it.
//
// State: `Gnome.update` (`UpdateState`) is written ONLY by the intents in this file. The views read `Gnome.updateFacts`, a
// presentation value derived from the state, the eligibility of the running bundle and `L10n`; no `GnomeInstall` type is
// public API (rule M6).
//
//   .idle -> .checking -> .upToDate(v) | .available(offer) | .failed(code)
//   .available -> .downloading -> .verifying -> .readyToRelaunch   (the shell then quits the app) | .failed(code)
//
// A check runs on launch + 10 s, then every 6 h while 「自動的に確認する」 is on (`updateLoop`, one of `Gnome.start`'s
// model-owned tasks, sleeping on the injectable `Attention.Timing`); the menu item and Settings run it on demand
// (`userInitiated`: the result is also announced by toast). Installing needs a Release bundle in an Applications folder
// (`AppUpdater.eligibility`); a build that is not can still check. The install itself is `GnomeInstall`'s: download,
// verify and stage on a background thread, then start the STAGED bundle's helper detached (it waits for this process to exit,
// swaps the bundles and reopens the app), then `.readyToRelaunch`, which the shell mirrors by quitting.
//
// MARK: Usage
//
//   gnome.checkForUpdates(userInitiated: true)         // Gnome menu 「アップデートを確認…」, Settings; a no-op while busy
//   gnome.perform(.installUpdate)                       // 「アップデートして再起動」: .available and eligible, else a no-op
//   gnome.presentUpdatePrompt()                         // sidebar row: the release notes and the install button as a sheet
//   Text(verbatim: gnome.updateFacts.status)            // Settings > 一般 > アップデート
//   if let offer = gnome.updateFacts.offer { Text(verbatim: L10n.updateAvailable(offer.version)) }
//   shell: if gnome.update == .readyToRelaunch { NSApp.terminate(nil) }

internal import Foundation
internal import GnomeInstall
public import Observation

/// Where the update flow stands. Closed: every state has a status line in `UpdateFacts`.
nonisolated public enum UpdateState: Equatable, Sendable {
  case idle
  case checking
  /// The running version is the newest (its text is carried).
  case upToDate(String)
  case available(UpdateOfferFacts)
  case downloading
  case verifying
  /// The helper has been started: the shell quits the app now.
  case readyToRelaunch
  /// `UpdateErrorCode.rawValue`; the text is `L10n.updateFailure(code)`.
  case failed(code: String)

  /// A check or an install is in flight: nothing else may start.
  public var isBusy: Bool {
    switch self {
    case .checking, .downloading, .verifying, .readyToRelaunch: true
    case .idle, .upToDate, .available, .failed: false
    }
  }

  /// Past the point of choosing: the offer was accepted.
  var isInstalling: Bool {
    switch self {
    case .downloading, .verifying, .readyToRelaunch: true
    case .idle, .checking, .upToDate, .available, .failed: false
    }
  }
}

/// A release on offer, as the sheet and Settings show it.
nonisolated public struct UpdateOfferFacts: Equatable, Sendable {
  /// `1.0.1`
  public let version: String
  /// The release notes (Markdown source) shown as plain text; empty when the release has none.
  public let notes: String
  /// `2026-12-01` in the local zone; nil when GitHub gave no date.
  public let published: String?

  public init(version: String, notes: String, published: String?) {
    self.version = version
    self.notes = notes
    self.published = published
  }
}

/// Everything Settings > 一般 > アップデート and the sidebar row render, derived from `Gnome.update`.
nonisolated public struct UpdateFacts: Equatable, Sendable {
  public enum Tone: Sendable { case neutral, ok, warn, bad }

  /// The running version (`1.0.0`).
  public let currentVersion: String
  /// One line: 最新です (1.0.0) / 新しいバージョン 1.0.1 / ダウンロード中… / the failure text.
  public let status: String
  public let tone: Tone
  /// Non-nil while a newer release is on offer.
  public let offer: UpdateOfferFacts?
  /// A check or an install is running (a ProgressView, buttons disabled).
  public let isBusy: Bool
  /// Why the offer cannot be installed here (a build directory, a Debug build, a read-only folder); nil = it can.
  public let installBlockedReason: String?
  /// The check button is enabled.
  public let canCheck: Bool
  /// The install button is enabled.
  public let canInstall: Bool

  public init(
    currentVersion: String, status: String, tone: Tone, offer: UpdateOfferFacts?, isBusy: Bool,
    installBlockedReason: String?, canCheck: Bool, canInstall: Bool
  ) {
    self.currentVersion = currentVersion
    self.status = status
    self.tone = tone
    self.offer = offer
    self.isBusy = isBusy
    self.installBlockedReason = installBlockedReason
    self.canCheck = canCheck
    self.canInstall = canInstall
  }
}

/// Identity of the open release-notes sheet (`Sheet.update`); the content is derived from `Gnome.update`.
@MainActor @Observable
public final class UpdatePrompt {
  init() {}
}

/// Identity of the open 定期実行 sheet (`Sheet.automations`); the content is derived from `Gnome.automationsFacts`.
@MainActor @Observable
public final class AutomationsSheet {
  init() {}
}

/// The product version as text (`MCPVersion.current`): one derivation for the facts and the fixture.
nonisolated enum ProductVersion {
  static var text: String { MCPVersion.current.description }
}

extension Gnome {
  // MARK: Derived

  /// The one derivation of what the update UI shows.
  public var updateFacts: UpdateFacts {
    let l10n = self.l10n
    let offer: UpdateOfferFacts?
    let status: String
    let tone: UpdateFacts.Tone
    switch update {
    case .idle: (offer, status, tone) = (nil, l10n.updateNotChecked, .neutral)
    case .checking: (offer, status, tone) = (nil, l10n.checking, .neutral)
    case .upToDate(let version): (offer, status, tone) = (nil, l10n.updateUpToDate(version), .ok)
    case .available(let facts): (offer, status, tone) = (facts, l10n.updateAvailable(facts.version), .warn)
    case .downloading: (offer, status, tone) = (nil, l10n.updateDownloading, .neutral)
    case .verifying: (offer, status, tone) = (nil, l10n.updateVerifying, .neutral)
    case .readyToRelaunch: (offer, status, tone) = (nil, l10n.updateRestarting, .neutral)
    case .failed(let code): (offer, status, tone) = (nil, l10n.updateFailure(code), .bad)
    }
    let blocked = updateInstallBlockedReason
    return UpdateFacts(
      currentVersion: ProductVersion.text, status: status, tone: tone, offer: offer, isBusy: update.isBusy,
      installBlockedReason: offer == nil ? nil : blocked, canCheck: canCheck, canInstall: canInstall)
  }

  /// Why this bundle cannot install an update (L10n), nil when it can.
  var updateInstallBlockedReason: String? {
    if let preview { return preview.updateBlockedReason }
    guard let services else { return l10n.updateBlockedDebug }
    switch services.updateEligibility {
    case .eligible: return nil
    case .blocked(let reason): return l10n.updateBlocked(reason)
    }
  }

  /// A check can start: there is something to check against (or this is a fixture) and nothing else is in flight.
  var canCheck: Bool { (services?.updater != nil || preview != nil) && !update.isBusy && !checkInFlight }

  var canInstall: Bool {
    guard case .available = update, updateInstallBlockedReason == nil else { return false }
    return preview != nil || (pendingOffer != nil && services?.updater != nil)
  }

  // MARK: Check

  /// Ask GitHub (through `gh`) for the newest release. A no-op while a check or an install is running (M3). A background
  /// check (`userInitiated: false`) leaves an offer on screen while it asks again and says nothing when it fails;
  /// a user-initiated one shows 確認中… and announces its result by toast.
  public func checkForUpdates(userInitiated: Bool) {
    guard beginCheck(userInitiated: userInitiated) else { return }
    spawn { await self.finishCheck(userInitiated: userInitiated) }
  }

  func beginCheck(userInitiated: Bool) -> Bool {
    guard services?.updater != nil, !checkInFlight, !update.isInstalling else { return false }
    checkInFlight = true
    if userInitiated || !isAvailable { update = .checking }
    return true
  }

  private var isAvailable: Bool {
    if case .available = update { return true }
    return false
  }

  func finishCheck(userInitiated: Bool) async {
    defer { checkInFlight = false }
    guard let updater = services?.updater else { return }
    let result = await Gnome.performCheck(updater)
    // The user accepted an offer while this check was out: the install owns the state now.
    guard !update.isInstalling else { return }
    switch result {
    case .success(.upToDate(let version)):
      pendingOffer = nil
      update = .upToDate(version)
      if userInitiated { attention.show(l10n.updateUpToDate(version)) }
    case .success(.available(let offer)):
      pendingOffer = offer
      update = .available(Gnome.facts(of: offer))
      if userInitiated { attention.show(l10n.updateAvailableToast(offer.version)) }
    case .failure(let error):
      pendingOffer = nil
      update = .failed(code: error.code.rawValue)
      if userInitiated { attention.show(l10n.updateFailure(error.code.rawValue)) }
    }
    closeUpdatePromptIfStale()
  }

  @concurrent
  private nonisolated static func performCheck(_ updater: AppUpdater) async -> Result<UpdateCheck, UpdateError> {
    do throws(UpdateError) {
      return .success(try updater.check(current: .current))
    } catch {
      return .failure(error)
    }
  }

  static func facts(of offer: UpdateOffer) -> UpdateOfferFacts {
    UpdateOfferFacts(
      version: offer.version, notes: offer.notes.trimmingCharacters(in: .whitespacesAndNewlines),
      published: offer.published.map(Gnome.day))
  }

  /// `2026-12-01`, in the local zone.
  private static func day(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.string(from: date)
  }

  // MARK: Prompt

  /// A prompt that no longer has an offer to show closes itself.
  func closeUpdatePromptIfStale() {
    guard case .update(let prompt) = sheet else { return }
    if case .available = update { return }
    dismissSheet(ifCurrent: ObjectIdentifier(prompt))
  }

  // MARK: Install

  /// 「アップデートして再起動」: download, verify and stage the offered release, start the staged bundle's helper, and
  /// become `.readyToRelaunch` (the shell quits the app, the helper swaps the bundles and reopens it). A failure is
  /// `.failed(code)` plus a toast; the running app is untouched. Only an `.available` offer on an eligible bundle.
  public func installUpdate() {
    guard canInstall, let services, let updater = services.updater, let offer = pendingOffer else { return }
    update = .downloading
    closeUpdatePromptIfStale()
    spawn {
      let target = services.bundlePath
      let pid = services.processID
      switch await Gnome.performDownload(updater, offer) {
      case .failure(let error): return self.installFailed(error)
      case .success(let downloaded):
        self.update = .verifying
        switch await Gnome.performStage(updater, downloaded) {
        case .failure(let error): return self.installFailed(error)
        case .success(let staged):
          if let error = await Gnome.performLaunch(updater, staged, target: target, pid: pid) {
            return self.installFailed(error)
          }
          self.update = .readyToRelaunch
        }
      }
    }
  }

  private func installFailed(_ error: UpdateError) {
    pendingOffer = nil
    update = .failed(code: error.code.rawValue)
    attention.show(l10n.updateFailure(error.code.rawValue))
  }

  @concurrent
  private nonisolated static func performDownload(_ updater: AppUpdater, _ offer: UpdateOffer) async -> Result<
    DownloadedUpdate, UpdateError
  > {
    do throws(UpdateError) {
      return .success(try updater.download(offer))
    } catch {
      return .failure(error)
    }
  }

  @concurrent
  private nonisolated static func performStage(_ updater: AppUpdater, _ downloaded: DownloadedUpdate) async -> Result<
    StagedUpdate, UpdateError
  > {
    do throws(UpdateError) {
      return .success(try updater.stage(downloaded))
    } catch {
      return .failure(error)
    }
  }

  /// nil: the helper was started.
  @concurrent
  private nonisolated static func performLaunch(
    _ updater: AppUpdater, _ staged: StagedUpdate, target: String, pid: Int32
  ) async -> UpdateError? {
    do throws(UpdateError) {
      try updater.launchApply(staged, target: target, waitingFor: pid)
      return nil
    } catch {
      return error
    }
  }

  // MARK: The periodic check

  /// 10 s after launch, then every 6 h, while the preference is on. Only a bundle that could INSTALL the result polls: a
  /// Debug build or a build directory never reaches out on its own (the menu item still checks on demand).
  func updateLoop() async {
    guard let services, services.updater != nil, services.updateEligibility == .eligible else { return }
    try? await sleep(updateTiming.first)
    while !Task.isCancelled {
      if preferences.autoCheckForUpdates, beginCheck(userInitiated: false) { await finishCheck(userInitiated: false) }
      do { try await sleep(updateTiming.every) } catch { return }
    }
  }
}
