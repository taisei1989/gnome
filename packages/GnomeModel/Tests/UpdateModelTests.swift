import Foundation
import GnomeInstall
import Testing

@testable import GnomeModel

// The update flow of `Gnome` (Update.swift) on a fake `gh` and a fake release (UpdateFixtures.swift): the states in order,
// the toasts, the guards, the command-table rules, the periodic check on a hand-advanced clock.

@MainActor
private func rig(
  eligible: Bool = true, defaults: UserDefaults? = nil, timing: Attention.Timing = .reference
) throws -> (gnome: Gnome, world: UpdateWorld, box: Sandbox) {
  let world = UpdateWorld()
  let box = try Sandbox()
  let gnome = makeGnome(
    world.services(box: box, eligible: eligible), defaults: defaults, timing: timing)
  return (gnome, world, box)
}

@MainActor
@Suite("Update: check")
struct UpdateCheckModelTests {
  @Test func aCheckFindsTheOfferAndShowsItsFacts() async throws {
    let (gnome, world, _) = try rig()
    world.installGH()
    world.publish(version: UpdateWorld.newer, notes: "\n## What's Changed\n* fixed things\n")
    #expect(gnome.update == .idle)
    gnome.checkForUpdates(userInitiated: false)
    #expect(gnome.update == .checking)
    #expect(await eventually { gnome.update != .checking })
    let expected = UpdateOfferFacts(
      version: UpdateWorld.newer, notes: "## What's Changed\n* fixed things", published: UpdateWorld.expectedDay())
    #expect(gnome.update == .available(expected))
    #expect(gnome.updateFacts.offer == expected)
    #expect(gnome.updateFacts.status == "新しいバージョン \(UpdateWorld.newer)")
    #expect(gnome.updateFacts.tone == .warn)
    #expect(world.calls == ["api repos/taisei1989/gnome/releases/latest"])
  }

  @Test func aReleaseThatIsNotNewerIsUpToDate() async throws {
    let (gnome, world, _) = try rig()
    world.installGH()
    world.publish(version: UpdateWorld.current)
    gnome.checkForUpdates(userInitiated: false)
    #expect(await eventually { gnome.update == .upToDate(UpdateWorld.current) })
    #expect(gnome.updateFacts.status == "最新です (\(UpdateWorld.current))")
    #expect(gnome.updateFacts.tone == .ok)
    #expect(gnome.updateFacts.currentVersion == UpdateWorld.current)
    #expect(gnome.updateFacts.offer == nil)
  }

  @Test func aUserInitiatedCheckAnnouncesEachResultByToast() async throws {
    let (gnome, world, _) = try rig()
    world.installGH()
    world.publish(version: UpdateWorld.current)
    gnome.checkForUpdates(userInitiated: true)
    #expect(await eventually { gnome.attention.toast?.text == "最新です (\(UpdateWorld.current))" })
    world.publish(version: UpdateWorld.newer)
    gnome.checkForUpdates(userInitiated: true)
    #expect(await eventually { gnome.attention.toast?.text == "新しいバージョン \(UpdateWorld.newer) があります" })
    world.installGH(.failing("error connecting to api.github.com: no such host"))
    gnome.checkForUpdates(userInitiated: true)
    #expect(await eventually { gnome.attention.toast?.text == "GitHub に接続できません。ネットワークを確認してください。" })
    #expect(gnome.update == .failed(code: "network"))
  }

  @Test func aBackgroundCheckSaysNothingEvenWhenItFails() async throws {
    let (gnome, world, _) = try rig()
    world.installGH(.failing("To get started with GitHub CLI, please run:  gh auth login"))
    gnome.checkForUpdates(userInitiated: false)
    #expect(await eventually { gnome.update == .failed(code: "gh_not_logged_in") })
    #expect(gnome.attention.toast == nil)
    #expect(gnome.updateFacts.status == "gh にログインしていません。gh auth login を実行してください。")
    #expect(gnome.updateFacts.tone == .bad)
  }

  @Test func aMissingGHIsReportedWithItsFix() async throws {
    let (gnome, _, _) = try rig()  // no gh installed in the world's tool directory
    gnome.checkForUpdates(userInitiated: false)
    #expect(await eventually { gnome.update == .failed(code: "gh_not_found") })
    #expect(gnome.updateFacts.status.contains("brew install gh"))
  }

  @Test func aSecondCheckWhileOneIsOutDoesNothing() async throws {
    let (gnome, world, _) = try rig()
    world.installGH()
    world.publish(version: UpdateWorld.newer)
    gnome.checkForUpdates(userInitiated: true)
    gnome.checkForUpdates(userInitiated: true)
    #expect(!gnome.isEnabled(.checkForUpdates))
    #expect(await eventually { gnome.update != .checking })
    #expect(world.calls.count == 1)
    #expect(gnome.isEnabled(.checkForUpdates))
  }

  @Test func aBackgroundCheckLeavesAnOfferOnScreenWhileItAsksAgain() async throws {
    let (gnome, world, _) = try rig()
    world.installGH()
    world.publish(version: UpdateWorld.newer)
    gnome.checkForUpdates(userInitiated: false)
    #expect(await eventually { gnome.updateFacts.offer != nil })
    let before = gnome.update
    gnome.checkForUpdates(userInitiated: false)
    #expect(gnome.update == before, "no flicker through .checking")
    #expect(!gnome.canCheck, "and the check that is out blocks another")
    #expect(await eventually { gnome.canCheck })
    gnome.checkForUpdates(userInitiated: true)
    #expect(gnome.update == .checking, "an explicit check does show it")
  }

  @Test func aCheckThatFinishesAfterTheInstallBeganChangesNothing() async throws {
    let (gnome, world, _) = try rig()
    world.installGH()
    world.publish(version: UpdateWorld.newer)
    gnome.update = .downloading
    #expect(!gnome.beginCheck(userInitiated: false), "an install blocks a check")
    gnome.checkInFlight = true  // a check that was already out when the install began
    await gnome.finishCheck(userInitiated: true)
    #expect(gnome.update == .downloading)
    #expect(!gnome.checkInFlight)
  }

  @Test func aModelWithoutAnUpdaterNeverChecks() async throws {
    let gnome = Gnome.placeholder()
    #expect(!gnome.isEnabled(.checkForUpdates))
    gnome.checkForUpdates(userInitiated: true)
    #expect(gnome.update == .idle)
    gnome.perform(.checkForUpdates)
    #expect(gnome.update == .idle)
  }

  @Test func theFixtureShowsItsOwnStateAndNeverReachesOut() throws {
    var board = PreviewBoard.seed
    board.update = .available(UpdateOfferFacts(version: "1.0.1", notes: "n", published: "2026-12-01"))
    board.updateBlockedReason = L10n(.ja).updateBlockedDebug
    let gnome = Gnome.preview(board)
    #expect(gnome.updateFacts.offer?.version == "1.0.1")
    #expect(gnome.updateFacts.installBlockedReason == L10n(.ja).updateBlockedDebug)
    #expect(!gnome.updateFacts.canInstall)
    #expect(gnome.updateFacts.canCheck)
    gnome.perform(.checkForUpdates)
    #expect(gnome.update == board.update, "a fixture check is a no-op")
  }
}

@MainActor
@Suite("Update: install")
struct UpdateInstallModelTests {
  private func available(_ gnome: Gnome, _ world: UpdateWorld, version: String = UpdateWorld.newer) async {
    world.publish(version: version)
    gnome.checkForUpdates(userInitiated: false)
    _ = await eventually { gnome.updateFacts.offer != nil }
  }

  @Test func theFlowEndsReadyToRelaunchAfterStartingTheStagedHelper() async throws {
    let (gnome, world, _) = try rig()
    world.installGH(.slowDownload(0.4))
    await available(gnome, world)
    var seen: [UpdateState] = []
    let watcher = Task { @MainActor in
      while !Task.isCancelled {
        if seen.last != gnome.update { seen.append(gnome.update) }
        try? await Task.sleep(for: .milliseconds(2))
      }
    }
    defer { watcher.cancel() }

    #expect(gnome.isEnabled(.installUpdate))
    gnome.perform(.installUpdate)
    #expect(gnome.update == .downloading)
    #expect(await eventually { gnome.update == .readyToRelaunch })
    #expect(seen.contains(.downloading))
    if let downloading = seen.firstIndex(of: .downloading), let done = seen.firstIndex(of: .readyToRelaunch) {
      #expect(downloading < done)
    }
    #expect(gnome.updateFacts.status == L10n(.ja).updateRestarting)
    #expect(gnome.updateFacts.isBusy)

    // The staged bundle's helper was started with the apply arguments: this app's bundle and pid.
    var record = ""
    for _ in 0..<200 {
      record = (try? String(contentsOfFile: world.helperRecord, encoding: .utf8)) ?? ""
      if !record.isEmpty { break }
      try? await Task.sleep(for: .milliseconds(25))
    }
    let staging = world.home + "/Library/Caches/dev.gnome.app/Updates/\(UpdateWorld.newer)/Gnome.app"
    #expect(
      record.trimmingCharacters(in: .whitespacesAndNewlines)
        == "app-update apply --staged \(staging) --target \(world.applications)/Gnome.app --wait-pid 4242 --relaunch")
    #expect(world.downloads.count == 1)
    #expect(!gnome.isEnabled(.installUpdate))
    #expect(!gnome.isEnabled(.checkForUpdates))
  }

  @Test func aBundleThatCannotBeReplacedOnlyChecks() async throws {
    let (gnome, world, _) = try rig(eligible: false)
    world.installGH()
    await available(gnome, world)
    #expect(gnome.updateFacts.offer != nil)
    #expect(gnome.updateFacts.installBlockedReason == L10n(.ja).updateBlockedNotInApplications)
    #expect(!gnome.updateFacts.canInstall)
    #expect(!gnome.isEnabled(.installUpdate))
    gnome.perform(.installUpdate)
    gnome.installUpdate()
    #expect(await settles { gnome.update != .downloading })
    #expect(world.downloads.isEmpty)
    #expect(gnome.updateFacts.offer != nil, "the offer stays visible")
  }

  @Test func installNeedsAnOfferAndDoesNotRunTwice() async throws {
    let (gnome, world, _) = try rig()
    world.installGH(.slowDownload(0.3))
    gnome.installUpdate()  // nothing offered yet
    #expect(gnome.update == .idle)
    await available(gnome, world)
    gnome.installUpdate()
    gnome.installUpdate()
    #expect(await eventually { gnome.update == .readyToRelaunch })
    #expect(world.downloads.count == 1)
  }

  @Test func aFailedDownloadIsFailedWithItsCodeAndAToast() async throws {
    let (gnome, world, _) = try rig()
    world.installGH(.failDownload("error connecting to github.com: dial tcp: no such host"))
    await available(gnome, world)
    gnome.perform(.installUpdate)
    #expect(await eventually { gnome.update == .failed(code: "network") })
    #expect(gnome.attention.toast?.text == L10n(.ja).updateFailure("network"))
    #expect(!FileManager.default.fileExists(atPath: world.helperRecord), "no helper was started")
    #expect(gnome.isEnabled(.checkForUpdates), "the user can try again")
  }

  @Test func aBadChecksumNeverStartsTheHelper() async throws {
    let (gnome, world, _) = try rig()
    world.installGH()
    await available(gnome, world)
    // corrupt the archive after its SHA256SUMS was written
    let archive = world.releases + "/v\(UpdateWorld.newer)/Gnome-\(UpdateWorld.newer).zip"
    var bytes = try Data(contentsOf: URL(fileURLWithPath: archive))
    bytes.append(0)
    try bytes.write(to: URL(fileURLWithPath: archive))
    gnome.perform(.installUpdate)
    #expect(await eventually { gnome.update == .failed(code: "checksum_mismatch") })
    #expect(gnome.updateFacts.status == "ダウンロードしたファイルの検証に失敗しました。")
    #expect(!FileManager.default.fileExists(atPath: world.helperRecord))
  }

  @Test func theReleaseNotesSheetOpensOnlyForAnOfferAndClosesWithIt() async throws {
    let (gnome, world, _) = try rig()
    world.installGH(.slowDownload(0.2))
    gnome.presentUpdatePrompt()
    #expect(gnome.sheet == nil, "nothing to show yet")
    await available(gnome, world)
    gnome.presentUpdatePrompt()
    guard case .update = gnome.sheet else {
      Issue.record("the update sheet should be open")
      return
    }
    #expect(!gnome.isEnabled(.newIssue), "one sheet at a time")
    gnome.perform(.installUpdate)
    #expect(gnome.sheet == nil, "accepting the offer closes its sheet")
    #expect(await eventually { gnome.update == .readyToRelaunch })
  }

  @Test func theSheetNeverOpensOverAnotherSheet() async throws {
    let (gnome, world, _) = try rig()
    world.installGH()
    await available(gnome, world)
    gnome.presentNewIssue()
    gnome.presentUpdatePrompt()
    guard case .newIssue = gnome.sheet else {
      Issue.record("the new-issue sheet must stay")
      return
    }
  }

  @Test func anOfferThatVanishesTakesItsSheetWithIt() async throws {
    let (gnome, world, _) = try rig()
    world.installGH()
    await available(gnome, world)
    gnome.presentUpdatePrompt()
    world.publish(version: UpdateWorld.current)  // the release was pulled: the newest is the running version
    gnome.checkForUpdates(userInitiated: false)
    #expect(await eventually { gnome.update == .upToDate(UpdateWorld.current) })
    #expect(gnome.sheet == nil)
  }
}

@MainActor
@Suite("Update: the periodic check")
struct UpdateLoopTests {
  private func run(
    eligible: Bool = true, auto: Bool = true, _ body: (Gnome, UpdateWorld, ManualTime) async -> Void
  ) async throws {
    let time = ManualTime()
    let defaults = freshDefaults()
    defaults.set(auto, forKey: "gnome-update-auto")
    let (gnome, world, _) = try rig(
      eligible: eligible, defaults: defaults, timing: Attention.Timing(sleep: time.sleep))
    world.installGH()
    world.publish(version: UpdateWorld.current)
    let loop = Task { @MainActor in await gnome.updateLoop() }
    defer { loop.cancel() }
    await body(gnome, world, time)
  }

  @Test func theFirstCheckIsTenSecondsAfterLaunchThenEverySixHours() async throws {
    try await run { gnome, world, time in
      #expect(await eventually { time.waiting == 1 })
      #expect(world.calls.isEmpty, "nothing before the delay")
      time.advance(by: .seconds(9))
      #expect(await settles { world.calls.isEmpty })
      time.advance(by: .seconds(1))
      #expect(await eventually { world.calls.count == 1 })
      #expect(await eventually { gnome.update == .upToDate(UpdateWorld.current) })
      #expect(await eventually { time.waiting == 1 }, "now sleeping until the next check")
      time.advance(by: .seconds(6 * 3600 - 1))
      #expect(await settles { world.calls.count == 1 })
      time.advance(by: .seconds(1))
      #expect(await eventually { world.calls.count == 2 })
    }
  }

  @Test func theSwitchOffMeansNoCheckAndTurningItOnResumes() async throws {
    try await run(auto: false) { gnome, world, time in
      #expect(await eventually { time.waiting == 1 })
      time.advance(by: .seconds(10))
      #expect(await eventually { time.waiting == 1 })
      #expect(world.calls.isEmpty, "the preference is read at each tick")
      gnome.preferences.autoCheckForUpdates = true
      time.advance(by: .seconds(6 * 3600))
      #expect(await eventually { world.calls.count == 1 })
    }
  }

  @Test func aBuildThatCannotInstallNeverPollsOnItsOwn() async throws {
    try await run(eligible: false) { gnome, world, time in
      #expect(await settles { time.waiting == 0 })
      #expect(world.calls.isEmpty)
      #expect(gnome.isEnabled(.checkForUpdates), "the menu item still checks on demand")
    }
  }

  @Test func theLoopStopsWhenItsTaskIsCancelled() async throws {
    let time = ManualTime()
    let (gnome, world, _) = try rig(timing: Attention.Timing(sleep: time.sleep))
    world.installGH()
    world.publish(version: UpdateWorld.current)
    let loop = Task { @MainActor in await gnome.updateLoop() }
    #expect(await eventually { time.waiting == 1 })
    loop.cancel()
    await loop.value
    #expect(time.waiting == 0)
    #expect(world.calls.isEmpty)
  }
}

@MainActor
@Suite("Update: preference, command table, strings")
struct UpdateTableTests {
  @Test func theAutoCheckPreferenceDefaultsOnAndPersistsUnderItsKey() {
    let defaults = freshDefaults()
    let preferences = Preferences(defaults: defaults)
    #expect(preferences.autoCheckForUpdates)
    preferences.autoCheckForUpdates = false
    #expect(defaults.object(forKey: "gnome-update-auto") as? Bool == false)
    #expect(!Preferences(defaults: defaults).autoCheckForUpdates)
    preferences.autoCheckForUpdates = true
    #expect(Preferences(defaults: defaults).autoCheckForUpdates)
  }

  @Test func theTwoCommandsAreTableEntriesWithTheirSurfaces() {
    #expect(AppCommand.all.contains(.checkForUpdates) && AppCommand.all.contains(.installUpdate))
    #expect(AppCommand.menuItems(in: .app) == [.checkForUpdates])
    #expect(AppCommand.items(on: .update) == [.checkForUpdates, .installUpdate])
    #expect(AppCommand.checkForUpdates.spec.title == "アップデートを確認…")
    #expect(AppCommand.installUpdate.spec.title == "アップデートして再起動")
    #expect(AppCommand.checkForUpdates.spec.menuShortcut == nil, "the menu item has no shortcut")
    #expect(!AppCommand.checkForUpdates.spec.needsIssue && !AppCommand.installUpdate.spec.needsIssue)
  }

  @Test func installIsEnabledOnlyForAnOfferThatCanBeInstalled() async throws {
    let (gnome, world, _) = try rig()
    world.installGH()
    #expect(!gnome.isEnabled(.installUpdate))
    world.publish(version: UpdateWorld.newer)
    gnome.checkForUpdates(userInitiated: false)
    #expect(await eventually { gnome.updateFacts.offer != nil })
    #expect(gnome.isEnabled(.installUpdate))
    gnome.update = .upToDate(UpdateWorld.current)
    #expect(!gnome.isEnabled(.installUpdate))
  }

  @Test func everyFailureCodeHasItsOwnText() {
    for language in AppLanguage.allCases {
      let l10n = L10n(language)
      let texts = UpdateErrorCode.allCases.map { l10n.updateFailure($0.rawValue) }
      #expect(texts.allSatisfy { !$0.isEmpty })
      #expect(Set(texts).count == texts.count)
      #expect(l10n.updateFailure("not_installed") == l10n.updateBlockedNotInApplications)
      #expect(!l10n.updateFailure("something-new").isEmpty)
    }
    #expect(L10n(.ja).updateFailure("something-new") == "アップデートに失敗しました。")
    #expect(L10n(.en).updateFailure("something-new") == "Update failed.")
  }

  @Test func theStateKnowsWhatIsBusy() {
    let offer = UpdateOfferFacts(version: "1.0.1", notes: "", published: nil)
    for busy in [UpdateState.checking, .downloading, .verifying, .readyToRelaunch] { #expect(busy.isBusy) }
    for idle in [UpdateState.idle, .upToDate(UpdateWorld.current), .available(offer), .failed(code: "network")] {
      #expect(!idle.isBusy)
    }
    #expect(UpdateState.downloading.isInstalling && !UpdateState.checking.isInstalling)
  }

  @Test func blockedReasonsHaveTheirOwnWords() {
    for language in AppLanguage.allCases {
      let l10n = L10n(language)
      #expect(l10n.updateBlocked(.debugBuild) == l10n.updateBlockedDebug)
      #expect(l10n.updateBlocked(.notInApplications(path: "/x")) == l10n.updateBlockedNotInApplications)
      #expect(l10n.updateBlocked(.notWritable(folder: "/x")) == l10n.updateBlockedNotWritable)
    }
  }
}
