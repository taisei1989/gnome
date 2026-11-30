import Foundation
import Testing

@testable import GnomeInstall

// The updater end to end on a temp world (UpdateSupport.swift): check against a fake `gh`, fetch + verify + unpack a
// fake release, apply with rollback. Every failure path has a test, because the failures are the point.

// MARK: - check

@Suite("Update check")
struct UpdateCheckTests {
  @Test func aNewerReleaseIsAnOfferWithItsNotesAndAssets() throws {
    let rig = UpdateRig()
    rig.installGH()
    rig.publish()
    let result = try rig.updater().check(current: MCPVersion(semver: (1, 0, 0)))
    guard case .available(let offer) = result else {
      Issue.record("expected an offer, got \(result)")
      return
    }
    #expect(offer.version == "1.0.1")
    #expect(offer.tag == "v1.0.1")
    #expect(offer.notes == "- fixed things\n- added things")
    #expect(offer.assets == ["Gnome-1.0.1.zip", "SHA256SUMS"])
    #expect(offer.archiveName == "Gnome-1.0.1.zip")
    #expect(offer.published == Date(timeIntervalSince1970: 1_796_117_400))
    #expect(rig.ghCalls == ["api repos/taisei1989/gnome/releases/latest"])
    #expect(rig.log.contains("update available: 1.0.1"))
  }

  @Test func theSameOrAnOlderReleaseIsUpToDate() throws {
    let rig = UpdateRig()
    rig.installGH()
    rig.publish(.init(bundle: .init(version: "1.0.0")))
    #expect(try rig.updater().check(current: MCPVersion(semver: (1, 0, 0))) == .upToDate("1.0.0"))
    #expect(try rig.updater().check(current: MCPVersion(semver: (1, 2, 0))) == .upToDate("1.2.0"))
  }

  @Test func versionsCompareNumericallyNotLexically() throws {
    let rig = UpdateRig()
    rig.installGH()
    rig.publish(.init(bundle: .init(version: "1.10.0")))
    guard case .available(let offer) = try rig.updater().check(current: MCPVersion(semver: (1, 9, 0))) else {
      Issue.record("1.10.0 must be newer than 1.9.0")
      return
    }
    #expect(offer.version == "1.10.0")
  }

  @Test func draftsPrereleasesAndTagsThatAreNotPlainSemverAreIgnored() throws {
    let current = MCPVersion(semver: (1, 0, 0))
    for options in [
      UpdateRig.ReleaseOptions(bundle: .init(version: "1.0.1"), draft: true),
      UpdateRig.ReleaseOptions(bundle: .init(version: "1.0.1"), prerelease: true),
      UpdateRig.ReleaseOptions(bundle: .init(version: "1.0.1"), tag: "v1.0.1-rc1"),
      UpdateRig.ReleaseOptions(bundle: .init(version: "1.0.1"), tag: "1.0.1"),
      UpdateRig.ReleaseOptions(bundle: .init(version: "1.0.1"), tag: "v1.0"),
      UpdateRig.ReleaseOptions(bundle: .init(version: "1.0.1"), tag: "nightly"),
    ] {
      let rig = UpdateRig()
      rig.installGH()
      rig.publish(options)
      #expect(try rig.updater().check(current: current) == .upToDate("1.0.0"), "\(options.tag ?? "")")
    }
  }

  @Test func aNewerReleaseWithoutItsArchiveOrChecksumsIsNoRelease() {
    for assets in [["SHA256SUMS"], ["Gnome-1.0.1.zip"], []] {
      let rig = UpdateRig()
      rig.installGH()
      rig.publish(.init(assets: assets))
      #expect(throws: UpdateError.self) { try rig.updater().check(current: MCPVersion(semver: (1, 0, 0))) }
      do throws(UpdateError) {
        _ = try rig.updater().check(current: MCPVersion(semver: (1, 0, 0)))
      } catch {
        #expect(error.code == .noRelease)
        #expect(error.detail.contains("v1.0.1"))
      }
    }
  }

  @Test func anOlderReleaseWithoutAssetsIsStillJustUpToDate() throws {
    let rig = UpdateRig()
    rig.installGH()
    rig.publish(.init(bundle: .init(version: "1.0.0"), assets: []))
    #expect(try rig.updater().check(current: MCPVersion(semver: (1, 0, 0))) == .upToDate("1.0.0"))
  }

  @Test func downloadingAnOfferWithoutItsAssetsIsNoRelease() throws {
    let rig = UpdateRig()
    rig.installGH()
    let offer = UpdateOffer(version: "1.0.1", tag: "v1.0.1", notes: "", published: nil, assets: ["SHA256SUMS"])
    do throws(UpdateError) {
      _ = try rig.updater().download(offer)
      Issue.record("expected no_release")
    } catch {
      #expect(error.code == .noRelease)
    }
    #expect(rig.ghCalls.isEmpty)
  }

  @Test func gnomeIsNotAnAnswerThatLooksLikeARelease() {
    let rig = UpdateRig()
    rig.installGH()
    rig.publishRaw(latest: #"{"message":"hello"}"#)
    do throws(UpdateError) {
      _ = try rig.updater().check()
      Issue.record("expected no_release")
    } catch {
      #expect(error.code == .noRelease)
    }
  }

  @Test func aSpecificVersionIsFetchedFromItsTag() throws {
    let rig = UpdateRig()
    rig.installGH()
    rig.publish(.init(bundle: .init(version: "1.0.1")))
    rig.publish(.init(bundle: .init(version: "1.0.2")))
    let offer = try rig.updater().offer(version: MCPVersion(semver: (1, 0, 1)))
    #expect(offer.version == "1.0.1")
    #expect(rig.ghCalls.last == "api repos/taisei1989/gnome/releases/tags/v1.0.1")
    do throws(UpdateError) {
      _ = try rig.updater().offer(version: MCPVersion(semver: (9, 9, 9)))
      Issue.record("expected no_release")
    } catch {
      #expect(error.code == .noRelease)
    }
  }
}

@Suite("Update errors from gh")
struct UpdateGHErrorTests {
  private func code(_ mode: GHMode, tools: [String]? = nil, timeouts: UpdateConfiguration.Timeouts? = nil)
    -> UpdateErrorCode?
  {
    let rig = UpdateRig()
    rig.installGH(mode)
    do throws(UpdateError) {
      _ = try rig.updater(tools: tools, timeouts: timeouts).check()
      return nil
    } catch {
      return error.code
    }
  }

  @Test func aMissingGHIsGhNotFound() {
    let empty = NSTemporaryDirectory() + "no-gh-" + UUID().uuidString
    #expect(code(.normal, tools: [empty]) == .ghNotFound)
  }

  @Test func ghNotFoundNamesTheFix() {
    let rig = UpdateRig()
    do throws(UpdateError) {
      _ = try rig.updater(tools: [rig.t.root + "/nowhere"]).check()
      Issue.record("expected gh_not_found")
    } catch {
      #expect(error.code == .ghNotFound)
      #expect(error.detail.contains("brew install gh"))
      #expect(error.message.hasPrefix("gh_not_found: "))
    }
  }

  @Test func aLoggedOutGHIsGhNotLoggedIn() { #expect(code(.notLoggedIn) == .ghNotLoggedIn) }
  @Test func aMissingRepositoryOrReleaseIsNoRelease() { #expect(code(.notFound) == .noRelease) }
  @Test func anythingElseIsTheNetwork() { #expect(code(.network) == .network) }

  @Test func aHungGHTimesOutAsTheNetwork() {
    var timeouts = UpdateConfiguration.Timeouts()
    timeouts.check = 0.5
    #expect(code(.hang, timeouts: timeouts) == .network)
  }

  @Test func theFailingCommandAndItsStderrAreLogged() {
    let rig = UpdateRig()
    rig.installGH(.notLoggedIn)
    _ = try? rig.updater().check()
    #expect(rig.log.contains("[gh] gh api repos/taisei1989/gnome/releases/latest: exit 4"))
    #expect(rig.log.contains("gh auth login"))
  }

  @Test func ghIsStartedWithNoShellAndAnExplicitPath() throws {
    let rig = UpdateRig()
    // A gh that prints its own environment: the PATH it saw starts with the tool directories, prompts are off.
    rig.t.script(
      "gh",
      "#!/bin/sh\necho \"$PATH|$GH_PROMPT_DISABLED|$NO_COLOR\" > '\(rig.t.root)/env.txt'\necho '{\"tag_name\":\"v1.0.0\",\"assets\":[]}'\n"
    )
    _ = try rig.updater().check(current: MCPVersion(semver: (1, 0, 0)))
    let seen = try String(contentsOfFile: rig.t.root + "/env.txt", encoding: .utf8).trimmingCharacters(
      in: .whitespacesAndNewlines)
    #expect(seen.hasPrefix(rig.binDirectory + ":"))
    #expect(seen.hasSuffix("|1|1"))
  }

  @Test func repositorySlugsAreValidatedBeforeGHRuns() {
    for bad in ["", "gnome", "a/b/c", "-x/y", "a/-y", "a b/c", "../x", "a/../b", "a/b;rm"] {
      let rig = UpdateRig()
      rig.installGH()
      var configuration = rig.configuration()
      configuration.repository = bad
      do throws(UpdateError) {
        _ = try AppUpdater(configuration).check()
        Issue.record("`\(bad)` must be refused")
      } catch {
        #expect(error.code == .noRelease)
      }
      #expect(rig.ghCalls.isEmpty, "gh must not run for `\(bad)`")
    }
    #expect(UpdateConfiguration.isValidRepository("taisei1989/gnome"))
    #expect(UpdateConfiguration.isValidRepository("a.b-c_d/e.f"))
  }
}

@Suite("Release tags")
struct ReleaseTagTests {
  @Test func onlyPlainThreePartVersionsWithAVAreVersions() {
    #expect(ReleaseTag.version(ofTag: "v1.2.3")?.description == "1.2.3")
    #expect(ReleaseTag.version(ofTag: "v10.0.0")?.description == "10.0.0")
    for bad in ["1.2.3", "v1.2", "v1.2.3.4", "v1.2.3-rc1", "v1.2.x", "v01.2.3", "v1..3", "v", "", "V1.2.3", "v+1.2.3"] {
      #expect(ReleaseTag.version(ofTag: bad) == nil, "\(bad)")
    }
  }
}

// MARK: - eligibility

@Suite("Update eligibility")
struct UpdateEligibilityTests {
  @Test func aReleaseBuildInUserApplicationsIsEligible() throws {
    let rig = UpdateRig()
    let target = rig.installed()
    #expect(AppUpdater.eligibility(bundlePath: target, home: rig.t.home, isReleaseBuild: true) == .eligible)
  }

  @Test func aDebugBuildNeverInstalls() {
    let rig = UpdateRig()
    let target = rig.installed()
    #expect(
      AppUpdater.eligibility(bundlePath: target, home: rig.t.home, isReleaseBuild: false) == .blocked(.debugBuild))
  }

  @Test func aBundleOutsideApplicationsIsBlocked() {
    let rig = UpdateRig()
    let build = rig.installed(at: rig.t.root + "/build/Release/Gnome.app")
    guard
      case .blocked(.notInApplications(let path)) = AppUpdater.eligibility(
        bundlePath: build, home: rig.t.home, isReleaseBuild: true)
    else {
      Issue.record("a build directory must be blocked")
      return
    }
    #expect(path.hasSuffix("/build/Release/Gnome.app"))
  }

  @Test func aNestedFolderOrAnotherUsersApplicationsIsBlocked() {
    let rig = UpdateRig()
    let nested = rig.installed(at: rig.applications + "/Tools/Gnome.app")
    let other = rig.installed(at: rig.t.root + "/other/Applications/Gnome.app")
    for bundle in [nested, other] {
      #expect(!AppUpdater.eligibility(bundlePath: bundle, home: rig.t.home, isReleaseBuild: true).isEligible)
    }
  }

  @Test func aSymlinkIsResolvedBeforeTheFolderIsJudged() throws {
    let rig = UpdateRig()
    let real = rig.installed(at: rig.t.root + "/build/Gnome.app")
    try FileManager.default.createDirectory(atPath: rig.applications, withIntermediateDirectories: true)
    let link = rig.applications + "/Gnome.app"
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real)
    #expect(!AppUpdater.eligibility(bundlePath: link, home: rig.t.home, isReleaseBuild: true).isEligible)
  }

  @Test func aFolderTheUserCannotWriteIsBlocked() throws {
    let rig = UpdateRig()
    let target = rig.installed()
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: rig.applications)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: rig.applications) }
    guard
      case .blocked(.notWritable) = AppUpdater.eligibility(
        bundlePath: target, home: rig.t.home, isReleaseBuild: true)
    else {
      Issue.record("a read-only Applications folder must block")
      return
    }
  }
}

// MARK: - fetch

@Suite("Update fetch")
struct UpdateFetchTests {
  /// The latest release of the rig's fake gh (test setup: a missing one is a broken test).
  private func offer(_ rig: UpdateRig) -> UpdateOffer {
    guard let offer = try? rig.updater().latestOffer() else { fatalError("the fixture has no usable latest release") }
    return offer
  }

  @Test func fetchDownloadsVerifiesUnpacksAndValidates() throws {
    let rig = UpdateRig()
    rig.installGH()
    rig.publish()
    let updater = rig.updater()
    let staged = try updater.fetch(offer(rig))
    #expect(staged.version == "1.0.1")
    #expect(staged.bundlePath == rig.stagingRoot + "/1.0.1/Gnome.app")
    #expect(staged.directory == rig.stagingRoot + "/1.0.1")
    #expect(rig.version(of: staged.bundlePath) == "1.0.1")
    #expect(
      rig.listing(staged.directory) == ["Gnome.app"], "the downloaded files are removed once the bundle is staged")
    let download = try #require(rig.ghCalls.last)
    #expect(
      download
        == "release download v1.0.1 --repo taisei1989/gnome --pattern Gnome-1.0.1.zip --pattern SHA256SUMS --dir \(staged.directory)/download --clobber"
    )
    #expect(rig.log.contains("[verify] staged \(staged.bundlePath)"))
  }

  @Test func fetchHonoursAnExplicitDirectory() throws {
    let rig = UpdateRig()
    rig.installGH()
    rig.publish()
    let directory = rig.t.root + "/explicit"
    let staged = try rig.updater().fetch(offer(rig), into: directory)
    #expect(staged.bundlePath == directory + "/Gnome.app")
    #expect(rig.version(of: staged.bundlePath) == "1.0.1")
  }

  @Test func aSecondFetchReplacesWhatTheFirstLeft() throws {
    let rig = UpdateRig()
    rig.installGH()
    rig.publish()
    let updater = rig.updater()
    let first = try updater.fetch(offer(rig))
    try Data("stale".utf8).write(to: URL(fileURLWithPath: first.bundlePath + "/Contents/stale.txt"))
    let second = try updater.fetch(offer(rig))
    #expect(first.bundlePath == second.bundlePath)
    #expect(!FileManager.default.fileExists(atPath: second.bundlePath + "/Contents/stale.txt"))
  }

  @Test func aChecksumMismatchStagesNothing() throws {
    let rig = UpdateRig()
    rig.installGH()
    rig.publish(.init(checksumOverride: String(repeating: "0", count: 64)))
    do throws(UpdateError) {
      _ = try rig.updater().fetch(offer(rig))
      Issue.record("expected checksum_mismatch")
    } catch {
      #expect(error.code == .checksumMismatch)
      #expect(error.detail.contains("Gnome-1.0.1.zip"))
    }
    #expect(!FileManager.default.fileExists(atPath: rig.stagingRoot + "/1.0.1/Gnome.app"))
    #expect(
      !FileManager.default.fileExists(atPath: rig.stagingRoot + "/1.0.1/download"), "the unverified download is removed"
    )
    #expect(rig.log.contains("MISMATCH"))
  }

  @Test func aChecksumFileThatDoesNotListTheArchiveIsAMismatch() throws {
    let rig = UpdateRig()
    rig.installGH()
    rig.publish(.init(omitChecksumLine: true))
    do throws(UpdateError) {
      _ = try rig.updater().fetch(offer(rig))
      Issue.record("expected checksum_mismatch")
    } catch {
      #expect(error.code == .checksumMismatch)
      #expect(error.detail.contains("lists no Gnome-1.0.1.zip"))
    }
  }

  @Test func checksumLinesAreReadInShasumFormat() throws {
    let rig = UpdateRig()
    let file = rig.t.write(
      "sums",
      """
      \(String(repeating: "A", count: 64)) *Gnome-1.0.1.zip
      \(String(repeating: "b", count: 64))  ./other.zip
      not-a-digest  nothing
      """)
    #expect(try AppUpdater.expectedChecksum(of: "Gnome-1.0.1.zip", in: file) == String(repeating: "a", count: 64))
    #expect(try AppUpdater.expectedChecksum(of: "other.zip", in: file) == String(repeating: "b", count: 64))
    #expect(throws: UpdateError.self) { try AppUpdater.expectedChecksum(of: "nothing", in: file) }
  }

  @Test func theBundleMustBeGnome() throws {
    let rig = UpdateRig()
    rig.installGH()
    rig.publish(.init(bundle: .init(identifier: "com.example.other")))
    do throws(UpdateError) {
      _ = try rig.updater().fetch(offer(rig))
      Issue.record("expected invalid_bundle")
    } catch {
      #expect(error.code == .invalidBundle)
      #expect(error.detail.contains("com.example.other"))
    }
    #expect(
      !FileManager.default.fileExists(atPath: rig.stagingRoot + "/1.0.1/Gnome.app"), "a rejected bundle is removed")
  }

  @Test func theBundleVersionMustBeTheReleaseVersion() throws {
    let rig = UpdateRig()
    rig.installGH()
    // The release says 1.0.1 (tag and asset names) but the bundle inside says 1.0.0.
    let directory = rig.publish(.init(bundle: .init(version: "1.0.1")))
    let work = rig.t.root + "/relabel"
    rig.bundle(at: work + "/Gnome.app", .init(version: "1.0.0"))
    let archive = directory + "/Gnome-1.0.1.zip"
    try FileManager.default.removeItem(atPath: archive)
    _ = try Spawner.run(
      "/usr/bin/ditto", ["-c", "-k", "--keepParent", work + "/Gnome.app", archive],
      environment: ["PATH": "/usr/bin:/bin"], timeout: 60)
    let digest = try Digest.sha256Hex(ofFile: archive)
    try Data("\(digest)  Gnome-1.0.1.zip\n".utf8).write(to: URL(fileURLWithPath: directory + "/SHA256SUMS"))
    do throws(UpdateError) {
      _ = try rig.updater().fetch(offer(rig))
      Issue.record("expected invalid_bundle")
    } catch {
      #expect(error.code == .invalidBundle)
      #expect(error.detail.contains("CFBundleShortVersionString is 1.0.0"))
    }
  }

  @Test func aTamperedSignatureIsRejectedByCodesign() throws {
    let rig = UpdateRig()
    rig.installGH()
    rig.publish(.init(bundle: .init(tamper: true)))
    do throws(UpdateError) {
      _ = try rig.updater().fetch(offer(rig))
      Issue.record("expected invalid_bundle")
    } catch {
      #expect(error.code == .invalidBundle)
      #expect(error.detail.contains("codesign"))
    }
  }

  @Test func anUnsignedBundleIsRejected() throws {
    let rig = UpdateRig()
    rig.installGH()
    rig.publish(.init(bundle: .init(sign: false)))
    do throws(UpdateError) {
      _ = try rig.updater().fetch(offer(rig))
      Issue.record("expected invalid_bundle")
    } catch {
      #expect(error.code == .invalidBundle)
    }
  }

  @Test func theEmbeddedHelperMustPrintTheReleaseVersion() throws {
    let rig = UpdateRig()
    rig.installGH()
    rig.publish(.init(bundle: .init(helperVersion: "0.9.9")))
    do throws(UpdateError) {
      _ = try rig.updater().fetch(offer(rig))
      Issue.record("expected invalid_bundle")
    } catch {
      #expect(error.code == .invalidBundle)
      #expect(error.detail.contains("0.9.9"))
    }
  }

  @Test func aBundleWithoutTheHelperIsRejected() throws {
    let rig = UpdateRig()
    rig.installGH()
    rig.publish(.init(bundle: .init(omitHelper: true)))
    do throws(UpdateError) {
      _ = try rig.updater().fetch(offer(rig))
      Issue.record("expected invalid_bundle")
    } catch {
      #expect(error.code == .invalidBundle)
      #expect(error.detail.contains("Contents/Helpers/gnome-mcp"))
    }
  }

  @Test func anArchiveThatDoesNotUnpackToGnomeAppIsRejected() throws {
    let rig = UpdateRig()
    rig.installGH()
    rig.publish(.init(topLevel: "Other.app"))
    do throws(UpdateError) {
      _ = try rig.updater().fetch(offer(rig))
      Issue.record("expected invalid_bundle")
    } catch {
      #expect(error.code == .invalidBundle)
      #expect(error.detail.contains("did not unpack"))
    }
  }

  @Test func downloadAndStageAreSeparateSteps() throws {
    let rig = UpdateRig()
    rig.installGH()
    rig.publish()
    let updater = rig.updater()
    let downloaded = try updater.download(offer(rig))
    #expect(rig.listing(downloaded.directory + "/download") == ["Gnome-1.0.1.zip", "SHA256SUMS"])
    #expect(!FileManager.default.fileExists(atPath: downloaded.directory + "/Gnome.app"))
    let staged = try updater.stage(downloaded)
    #expect(rig.version(of: staged.bundlePath) == "1.0.1")
  }

  @Test func aDownloadThatFailsIsClassifiedLikeACheck() throws {
    let rig = UpdateRig()
    rig.installGH()
    rig.publish()
    let found = offer(rig)
    rig.installGH(.network)
    do throws(UpdateError) {
      _ = try rig.updater().download(found)
      Issue.record("expected network")
    } catch {
      #expect(error.code == .network)
    }
  }
}

// MARK: - apply

@Suite("Update apply")
struct UpdateApplyTests {
  @Test func theStagedBundleReplacesTheTargetAndTheOldOneIsRemoved() throws {
    let rig = UpdateRig()
    let target = rig.installed(version: "1.0.0")
    let staged = rig.staged(version: "1.0.1")
    let probe = HookProbe()
    let outcome = try rig.updater().apply(
      ApplyRequest(staged: staged.bundlePath, target: target, waitPID: nil, relaunch: true), hooks: probe.hooks)
    #expect(outcome == ApplyOutcome(installedVersion: "1.0.1", replacedVersion: "1.0.0", relaunched: true))
    #expect(rig.version(of: target) == "1.0.1")
    #expect(rig.listing(rig.applications) == ["Gnome.app"], "no .old-, .failed- or incoming leftovers")
    #expect(!FileManager.default.fileExists(atPath: staged.directory), "the staging directory is removed")
    #expect(probe.opens == [target])
    #expect(probe.renames.count == 2)
    #expect(probe.renames[0].0 == target)
    #expect(probe.renames[0].1.hasPrefix(target + ".old-"))
    #expect(probe.renames[1].0 == staged.bundlePath)
    #expect(probe.renames[1].1 == target)
    for step in [
      "moved \(target) aside", "moved \(staged.bundlePath) to \(target)", "opened \(target)", "done: 1.0.0 -> 1.0.1",
    ] {
      #expect(rig.log.contains(step), "\(step)")
    }
  }

  @Test func withoutRelaunchNothingIsOpened() throws {
    let rig = UpdateRig()
    let target = rig.installed()
    let staged = rig.staged()
    let probe = HookProbe()
    let outcome = try rig.updater().apply(
      ApplyRequest(staged: staged.bundlePath, target: target), hooks: probe.hooks)
    #expect(!outcome.relaunched)
    #expect(probe.opens.isEmpty)
    #expect(rig.version(of: target) == "1.0.1")
  }

  @Test func aFreshInstallCreatesTheFolderAndMovesNothingAside() throws {
    let rig = UpdateRig()
    let staged = rig.staged()
    let target = rig.applications + "/Gnome.app"
    let probe = HookProbe()
    let outcome = try rig.updater().apply(
      ApplyRequest(staged: staged.bundlePath, target: target), hooks: probe.hooks)
    #expect(outcome.replacedVersion == nil)
    #expect(outcome.installedVersion == "1.0.1")
    #expect(probe.renames.count == 1)
  }

  @Test func aStagedBundleOutsideTheStagingRootIsLeftForItsOwner() throws {
    let rig = UpdateRig()
    let target = rig.installed()
    let staged = rig.staged(inStagingRoot: false)
    _ = try rig.updater().apply(ApplyRequest(staged: staged.bundlePath, target: target), hooks: HookProbe().hooks)
    #expect(
      FileManager.default.fileExists(atPath: staged.directory), "only a directory inside the staging root is removed")
  }

  // The failure injection: the new bundle cannot be moved into place, and the old one must be exactly where it was.
  @Test func aFailedMoveInRestoresTheOldBundleAndReopensIt() throws {
    let rig = UpdateRig()
    let target = rig.installed(version: "1.0.0")
    let marker = target + "/Contents/marker.txt"
    try Data("old".utf8).write(to: URL(fileURLWithPath: marker))
    let staged = rig.staged(version: "1.0.1")
    let probe = HookProbe()
    probe.failRename = { $0 == 2 }  // 1: target -> .old-, 2: staged -> target
    do throws(UpdateError) {
      _ = try rig.updater().apply(
        ApplyRequest(staged: staged.bundlePath, target: target, waitPID: nil, relaunch: true), hooks: probe.hooks)
      Issue.record("expected apply_failed")
    } catch {
      #expect(error.code == .applyFailed)
      #expect(error.detail.contains("injected failure"))
    }
    #expect(rig.version(of: target) == "1.0.0", "the old bundle is back")
    #expect(try String(contentsOfFile: marker, encoding: .utf8) == "old", "byte for byte the same bundle")
    #expect(rig.listing(rig.applications) == ["Gnome.app"], "nothing is left beside it")
    #expect(FileManager.default.fileExists(atPath: staged.bundlePath), "the staged bundle is untouched")
    #expect(probe.opens == [target], "the old app is opened again")
    #expect(rig.log.contains("FAILED"))
    #expect(rig.log.contains("restored"))
    #expect(rig.log.contains("reopened the previous version"))
  }

  @Test func aFailedRelaunchRollsTheWholeSwapBack() throws {
    let rig = UpdateRig()
    let target = rig.installed(version: "1.0.0")
    let staged = rig.staged(version: "1.0.1")
    let probe = HookProbe()
    probe.failOpen = { $0 == 1 }  // the first open (of the new app) fails, the second (of the old one) works
    do throws(UpdateError) {
      _ = try rig.updater().apply(
        ApplyRequest(staged: staged.bundlePath, target: target, waitPID: nil, relaunch: true), hooks: probe.hooks)
      Issue.record("expected apply_failed")
    } catch {
      #expect(error.code == .applyFailed)
      #expect(error.detail.contains("open"))
    }
    #expect(rig.version(of: target) == "1.0.0")
    #expect(rig.listing(rig.applications) == ["Gnome.app"], "the rejected new bundle is deleted, not left behind")
    #expect(probe.opens == [target, target])
  }

  @Test func ifTheOldBundleCannotBeMovedAsideNothingChanges() throws {
    let rig = UpdateRig()
    let target = rig.installed(version: "1.0.0")
    let staged = rig.staged()
    let probe = HookProbe()
    probe.failRename = { $0 == 1 }
    #expect(throws: UpdateError.self) {
      try rig.updater().apply(
        ApplyRequest(staged: staged.bundlePath, target: target, relaunch: true), hooks: probe.hooks)
    }
    #expect(rig.version(of: target) == "1.0.0")
    #expect(rig.listing(rig.applications) == ["Gnome.app"])
    #expect(probe.opens == [target], "the app that was waiting to be replaced is reopened")
  }

  @Test func ifTheRollbackItselfFailsTheErrorSaysWhereTheOldBundleIs() throws {
    let rig = UpdateRig()
    let target = rig.installed(version: "1.0.0")
    let staged = rig.staged()
    let probe = HookProbe()
    probe.failRename = { $0 == 2 || $0 == 3 }  // the move in fails, and so does the move back
    do throws(UpdateError) {
      _ = try rig.updater().apply(ApplyRequest(staged: staged.bundlePath, target: target), hooks: probe.hooks)
      Issue.record("expected apply_failed")
    } catch {
      #expect(error.code == .applyFailed)
      #expect(error.detail.contains(target + ".old-"))
      #expect(error.detail.contains("could not be moved back"))
    }
    let kept = rig.listing(rig.applications).filter { $0.hasPrefix("Gnome.app.old-") }
    #expect(kept.count == 1, "the old bundle is kept where the message says")
    #expect(rig.log.contains("CRITICAL"))
  }

  @Test func theAppMustHaveExitedBeforeAnythingMoves() throws {
    let rig = UpdateRig()
    let target = rig.installed()
    let staged = rig.staged()
    let probe = HookProbe()
    probe.aliveFor = 3
    _ = try rig.updater().apply(
      ApplyRequest(staged: staged.bundlePath, target: target, waitPID: 4242), hooks: probe.hooks)
    #expect(probe.sleeps == [0.2, 0.2, 0.2])
    #expect(rig.version(of: target) == "1.0.1")
    #expect(rig.log.contains("pid 4242 exited"))
  }

  @Test func aPidThatNeverExitsFailsWithoutTouchingAnything() throws {
    let rig = UpdateRig()
    let target = rig.installed(version: "1.0.0")
    let staged = rig.staged()
    var timeouts = UpdateConfiguration.Timeouts()
    timeouts.quit = 1
    let probe = HookProbe()
    probe.aliveFor = Int.max
    do throws(UpdateError) {
      _ = try rig.updater(timeouts: timeouts).apply(
        ApplyRequest(staged: staged.bundlePath, target: target, waitPID: 4242, relaunch: true), hooks: probe.hooks)
      Issue.record("expected apply_failed")
    } catch {
      #expect(error.code == .applyFailed)
      #expect(error.detail.contains("nothing was changed"))
    }
    #expect(probe.renames.isEmpty)
    #expect(probe.opens.isEmpty, "the old app is still running: it is not opened again")
    #expect(rig.version(of: target) == "1.0.0")
  }

  @Test func pidZeroOrNilMeansDoNotWait() throws {
    let rig = UpdateRig()
    let target = rig.installed()
    let staged = rig.staged()
    let probe = HookProbe()
    probe.aliveFor = Int.max
    _ = try rig.updater().apply(ApplyRequest(staged: staged.bundlePath, target: target, waitPID: 0), hooks: probe.hooks)
    #expect(probe.sleeps.isEmpty)
  }

  @Test(.tags(.timing)) func theRealPidCheckSeesAProcessLeave() throws {
    let rig = UpdateRig()
    let sleeper = Process()
    sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
    sleeper.arguments = ["0.4"]
    try sleeper.run()
    let target = rig.installed()
    let staged = rig.staged()
    let started = Date()
    _ = try rig.updater().apply(
      ApplyRequest(staged: staged.bundlePath, target: target, waitPID: sleeper.processIdentifier))
    sleeper.waitUntilExit()
    #expect(Date().timeIntervalSince(started) >= 0.3, "apply waited for the process")
    #expect(rig.version(of: target) == "1.0.1")
  }

  @Test func onlyAGnomeBundleIsEverReplaced() throws {
    let rig = UpdateRig()
    let other = rig.applications + "/Gnome.app"
    rig.bundle(at: other, .init(version: "9.9.9", identifier: "com.apple.Safari"))
    let staged = rig.staged()
    do throws(UpdateError) {
      _ = try rig.updater().apply(ApplyRequest(staged: staged.bundlePath, target: other), hooks: HookProbe().hooks)
      Issue.record("expected apply_failed")
    } catch {
      #expect(error.code == .applyFailed)
      #expect(error.detail.contains("not a Gnome bundle"))
    }
    #expect(rig.version(of: other) == "9.9.9")
  }

  @Test func theTargetMustBeAnAbsoluteAppPath() throws {
    let rig = UpdateRig()
    let staged = rig.staged()
    for target in ["relative/Gnome.app", rig.applications + "/Gnome", "/"] {
      do throws(UpdateError) {
        _ = try rig.updater().apply(ApplyRequest(staged: staged.bundlePath, target: target), hooks: HookProbe().hooks)
        Issue.record("`\(target)` must be refused")
      } catch {
        #expect(error.code == .applyFailed)
      }
    }
  }

  @Test func theStagedBundleMustBeAGnomeBundle() throws {
    let rig = UpdateRig()
    let target = rig.installed()
    let bogus = rig.t.root + "/bogus/Gnome.app"
    rig.bundle(at: bogus, .init(version: "1.0.1", identifier: "com.example.other"))
    do throws(UpdateError) {
      _ = try rig.updater().apply(ApplyRequest(staged: bogus, target: target), hooks: HookProbe().hooks)
      Issue.record("expected invalid_bundle")
    } catch {
      #expect(error.code == .invalidBundle)
    }
    #expect(rig.version(of: target) == "1.0.0")
  }

  @Test func stagingOnAnotherVolumeIsCopiedNextToTheTargetFirst() throws {
    let rig = UpdateRig()
    let target = rig.installed(version: "1.0.0")
    let staged = rig.staged(inStagingRoot: false)
    let probe = HookProbe()
    probe.sameVolume = false
    let outcome = try rig.updater().apply(ApplyRequest(staged: staged.bundlePath, target: target), hooks: probe.hooks)
    #expect(outcome.installedVersion == "1.0.1")
    #expect(
      probe.renames.last?.0.contains(".Gnome.app.incoming-") == true, "the copy, not the staged original, is moved in")
    #expect(rig.listing(rig.applications) == ["Gnome.app"])
    #expect(FileManager.default.fileExists(atPath: staged.bundlePath), "the staged original is the caller's")
  }

  @Test func aFailedCrossVolumeSwapRemovesTheCopy() throws {
    let rig = UpdateRig()
    let target = rig.installed(version: "1.0.0")
    let staged = rig.staged(inStagingRoot: false)
    let probe = HookProbe()
    probe.sameVolume = false
    probe.failRename = { $0 == 2 }
    #expect(throws: UpdateError.self) {
      try rig.updater().apply(ApplyRequest(staged: staged.bundlePath, target: target), hooks: probe.hooks)
    }
    #expect(rig.listing(rig.applications) == ["Gnome.app"])
    #expect(rig.version(of: target) == "1.0.0")
  }
}

// MARK: - launch

@Suite("Update launch")
struct UpdateLaunchTests {
  @Test(.tags(.timing)) func theStagedHelperIsStartedDetachedWithTheApplyArguments() throws {
    let rig = UpdateRig()
    let staged = rig.staged()
    let record = rig.t.root + "/helper-run.txt"
    // The staged helper is a script that records how it was started.
    let helper = staged.bundlePath + "/Contents/Helpers/gnome-mcp"
    let script =
      "#!/bin/sh\n{ printf '%s\\n' \"$*\"; ps -o pid=,pgid= -p $$; env | grep -c '^CLAUDE' ; } > '\(record)'\n"
    FileManager.default.createFile(atPath: helper, contents: Data(script.utf8), attributes: [.posixPermissions: 0o755])
    try rig.updater().launchApply(staged, target: rig.applications + "/Gnome.app", waitingFor: 4321)

    var text = ""
    for _ in 0..<100 {
      text = (try? String(contentsOfFile: record, encoding: .utf8)) ?? ""
      if text.split(separator: "\n").count >= 3 { break }
      Thread.sleep(forTimeInterval: 0.05)
    }
    let lines = text.split(separator: "\n").map(String.init)
    try #require(lines.count == 3, "the helper ran and wrote its record: \(text)")
    #expect(
      lines[0]
        == "app-update apply --staged \(staged.bundlePath) --target \(rig.applications)/Gnome.app --wait-pid 4321 --relaunch"
    )
    let ids = lines[1].split(separator: " ").compactMap { Int($0) }
    #expect(ids.count == 2 && ids[0] == ids[1], "its own session: the process group id is its pid (\(lines[1]))")
    #expect(lines[2].trimmingCharacters(in: .whitespaces) == "0", "no inherited agent environment")
    #expect(rig.log.contains("launching \(helper)"))
  }

  @Test func aMissingHelperIsAnApplyFailure() {
    let rig = UpdateRig()
    let staged = rig.staged()
    try? FileManager.default.removeItem(atPath: staged.bundlePath + "/Contents/Helpers/gnome-mcp")
    do throws(UpdateError) {
      try rig.updater().launchApply(staged, target: rig.applications + "/Gnome.app", waitingFor: 1)
      Issue.record("expected apply_failed")
    } catch {
      #expect(error.code == .applyFailed)
    }
  }
}

// MARK: - the log

@Suite("Update log")
struct UpdateLogTests {
  @Test func linesAreAppendedWithATimestampAndScope() throws {
    let rig = UpdateRig()
    let log = UpdateLog(path: rig.logFile)
    log.write("check", "first")
    log.write("apply", "second")
    let lines = rig.log.split(separator: "\n").map(String.init)
    #expect(lines.count == 2)
    #expect(lines[0].contains("[check] first"))
    #expect(lines[1].contains("[apply] second"))
    #expect(lines[0].hasPrefix("20") && lines[0].contains("T") && lines[0].contains("Z "))
  }

  @Test func aLargeLogIsRotatedOnce() throws {
    let rig = UpdateRig()
    let log = UpdateLog(path: rig.logFile)
    log.write("a", String(repeating: "x", count: UpdateLog.rotateAt + 10))
    log.write("b", "after")
    #expect(FileManager.default.fileExists(atPath: rig.logFile + ".1"))
    #expect(rig.log.contains("[b] after") && !rig.log.contains("[a]"))
  }

  @Test func anUnwritableLogNeverFailsTheCaller() {
    let log = UpdateLog(path: "/dev/null/impossible/update.log")
    log.write("check", "this goes nowhere")
  }
}
