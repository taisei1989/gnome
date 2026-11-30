import CryptoKit
import Foundation
import Testing

@testable import GnomeInstall

@Suite("MCPVersion")
struct VersionTests {
  @Test func comparesNumericallyNotLexically() {
    #expect(MCPVersion(semver: (1, 2, 0)) < MCPVersion(semver: (1, 10, 0)))
    #expect(MCPVersion(semver: (2, 0, 0)) > MCPVersion(semver: (1, 99, 99)))
    #expect(MCPVersion(MCPVersion.current.description) == MCPVersion.current)
  }

  @Test func parsesAndPrintsThreeNumbers() {
    #expect(MCPVersion("1.10.3") == MCPVersion(semver: (1, 10, 3)))
    #expect(MCPVersion(semver: (1, 10, 3)).description == "1.10.3")
    #expect(MCPVersion("1.0") == nil)
    #expect(MCPVersion("1.0.x") == nil)
    #expect(MCPVersion("v1.0.0") == nil)
  }

  @Test func theLayoutIsUnderTheDataDirectory() {
    let layout = InstallLayout.standard(home: "/h")
    #expect(layout.binDirectory == "/h/.taskboard/bin")
    #expect(layout.stableBinary == "/h/.taskboard/bin/gnome-mcp")
    #expect(layout.versionsDirectory == "/h/.taskboard/bin/versions")
    #expect(layout.stateFile == "/h/.taskboard/bin/install-state.json")
    #expect(layout.backupsDirectory == "/h/.taskboard/bin/backups")
    #expect(layout.dataDirectory == "/h/.taskboard")
    #expect(InstallLayout.standard(home: "/h/").stableBinary == "/h/.taskboard/bin/gnome-mcp")
  }
}

func sha12(ofFile path: String) -> String {
  let data = FileManager.default.contents(atPath: path) ?? Data()
  return String(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined().prefix(12))
}

func jsonObject(_ text: String?) -> [String: Any] {
  guard let text, let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
    return [:]
  }
  return object
}

// Every test below runs on a TEMP home with fake binaries, never the live ~/.taskboard or the agents' real
// configs (rule R6). Verbs are idempotent (rule N2).
@Suite("Installer")
struct InstallerTests {
  /// A stand-in gnome-mcp; a different `build` is a different file (so a different content address).
  func binary(_ t: TempHome, name: String = "gnome-mcp-src", build: Int = 0, version: String = "1.0.0") -> String {
    t.script(name, Fakes.server(productVersion: version, toolsFile: t.toolsFile, build: build))
  }

  @Test func installIsContentAddressedAndIdempotent() throws {
    let t = TempHome()
    let source = binary(t)
    let installer = Installer(layout: t.layout)
    let sha = sha12(ofFile: source)

    #expect(try installer.install(binaryPath: source, version: .current) == .installed(sha12: sha))
    let copy = ".taskboard/bin/versions/\(sha)/gnome-mcp"
    #expect(t.exists(copy))
    #expect(t.permissions(copy) == 0o755)
    #expect(try Data(contentsOf: URL(fileURLWithPath: t.path(copy))) == Data(contentsOf: URL(fileURLWithPath: source)))
    #expect(
      try FileManager.default.destinationOfSymbolicLink(atPath: t.layout.stableBinary) == "versions/\(sha)/gnome-mcp")

    let state = jsonObject(t.read(".taskboard/bin/install-state.json"))
    #expect(state["current"] as? String == sha)
    #expect(state["previous"] is NSNull)
    #expect(state["version"] as? String == MCPVersion.current.description)
    #expect((state["registrations"] as? [String: Any])?.isEmpty == true)
    #expect(t.permissions(".taskboard/bin/install-state.json") == 0o600)

    // the symlink runs: the stable path is what agents execute
    let run = try Spawner.run(t.layout.stableBinary, ["--version"], environment: [:], timeout: 10)
    #expect(run.status == 0)
    #expect(run.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "1.0.0")

    // a second run is a no-op
    let stateBytes = t.read(".taskboard/bin/install-state.json")
    #expect(try installer.install(binaryPath: source, version: .current) == .unchanged)
    #expect(t.read(".taskboard/bin/install-state.json") == stateBytes)
    #expect(t.listing(".taskboard/bin/versions") == [sha])
  }

  @Test func theSha12IsTheFirstTwelveHexDigitsOfTheFileDigest() throws {
    let t = TempHome()
    let source = binary(t)
    let full = SHA256.hash(data: try Data(contentsOf: URL(fileURLWithPath: source))).map { String(format: "%02x", $0) }
      .joined()
    guard case .installed(let sha) = try Installer(layout: t.layout).install(binaryPath: source, version: .current)
    else {
      Issue.record("expected .installed")
      return
    }
    #expect(sha.count == 12)
    #expect(full.hasPrefix(sha))
  }

  @Test func onlyIfNewerRefusesAnOlderVersionAndAlwaysDoesNot() throws {
    let t = TempHome()
    let installer = Installer(layout: t.layout)
    let newer = binary(t, name: "new", build: 1, version: "2.0.0")
    let older = binary(t, name: "old", build: 2, version: "1.0.0")
    let shaNewer = sha12(ofFile: newer)
    _ = try installer.install(binaryPath: newer, version: MCPVersion(semver: (2, 0, 0)))

    let refused = try installer.install(binaryPath: older, version: MCPVersion(semver: (1, 0, 0)), policy: .onlyIfNewer)
    #expect(refused == .refusedDowngrade(installed: "2.0.0"))
    #expect(
      try FileManager.default.destinationOfSymbolicLink(atPath: t.layout.stableBinary)
        == "versions/\(shaNewer)/gnome-mcp")
    #expect(t.listing(".taskboard/bin/versions") == [shaNewer])

    // the SAME version with different bytes (a rebuild) is not newer: the verified binary stays (finding 3)
    let rebuilt = binary(t, name: "rebuilt", build: 3, version: "2.0.0")
    _ = try installer.install(binaryPath: rebuilt, version: MCPVersion(semver: (2, 0, 0)), policy: .onlyIfNewer)
    #expect(
      try FileManager.default.destinationOfSymbolicLink(atPath: t.layout.stableBinary)
        == "versions/\(shaNewer)/gnome-mcp")
    #expect(t.listing(".taskboard/bin/versions") == [shaNewer])

    // .always installs whatever it is given
    let outcomeAlways = try installer.install(binaryPath: older, version: MCPVersion(semver: (1, 0, 0)))
    #expect(outcomeAlways == .installed(sha12: sha12(ofFile: older)))
    #expect(jsonObject(t.read(".taskboard/bin/install-state.json"))["version"] as? String == "1.0.0")
  }

  /// Finding 3: the app installs its embedded helper on every launch. Only a STRICTLY newer version replaces what is
  /// installed, and a rollback pins the installed build until an explicit install says otherwise.
  @Test func launchInstallsOnlyAStrictlyNewerVersionAndNeverOverARollback() throws {
    let t = TempHome()
    let installer = Installer(layout: t.layout, pruneGrace: 0)
    let v1 = binary(t, name: "v1", build: 1, version: "1.0.0")
    let v1Rebuilt = binary(t, name: "v1b", build: 2, version: "1.0.0")
    let v2 = binary(t, name: "v2", build: 3, version: "2.0.0")
    let v3 = binary(t, name: "v3", build: 4, version: "3.0.0")
    let one = MCPVersion(semver: (1, 0, 0)), two = MCPVersion(semver: (2, 0, 0)), three = MCPVersion(semver: (3, 0, 0))
    func linked() throws -> String { try FileManager.default.destinationOfSymbolicLink(atPath: t.layout.stableBinary) }

    #expect(
      try installer.install(binaryPath: v1, version: one, policy: .onlyIfNewer) == .installed(sha12: sha12(ofFile: v1)))
    // the same bytes, and the same version with other bytes: nothing changes
    #expect(try installer.install(binaryPath: v1, version: one, policy: .onlyIfNewer) == .unchanged)
    #expect(
      try installer.install(binaryPath: v1Rebuilt, version: one, policy: .onlyIfNewer) == .notNewer(installed: "1.0.0"))
    #expect(try linked() == "versions/\(sha12(ofFile: v1))/gnome-mcp")
    // a strictly newer version is installed
    #expect(
      try installer.install(binaryPath: v2, version: two, policy: .onlyIfNewer) == .installed(sha12: sha12(ofFile: v2)))

    // `rollback` pins: the next launch (the same v2 helper, or an even newer one) must not undo it
    #expect(try installer.rollback() == sha12(ofFile: v1))
    let pinned = jsonObject(t.read(".taskboard/bin/install-state.json"))["pin"] as? [String: Any]
    #expect(pinned?["fromVersion"] as? String == "2.0.0")
    #expect(
      try installer.install(binaryPath: v2, version: two, policy: .onlyIfNewer) == .pinnedByRollback(installed: "1.0.0")
    )
    #expect(
      try installer.install(binaryPath: v3, version: three, policy: .onlyIfNewer)
        == .pinnedByRollback(installed: "1.0.0"))
    #expect(try linked() == "versions/\(sha12(ofFile: v1))/gnome-mcp")

    // an explicit install of something older than what was rolled back from keeps the pin ...
    #expect(try installer.install(binaryPath: v1Rebuilt, version: one) == .installed(sha12: sha12(ofFile: v1Rebuilt)))
    #expect(
      try installer.install(binaryPath: v3, version: three, policy: .onlyIfNewer)
        == .pinnedByRollback(installed: "1.0.0"))
    // ... and an explicit install of a newer one clears it, so launches follow the app again
    #expect(try installer.install(binaryPath: v3, version: three) == .installed(sha12: sha12(ofFile: v3)))
    #expect(jsonObject(t.read(".taskboard/bin/install-state.json"))["pin"] is NSNull)
    #expect(try installer.install(binaryPath: v3, version: three, policy: .onlyIfNewer) == .unchanged)
  }

  /// Finding 7: `rollback --to ..` made the symlink point at itself.
  @Test(arguments: [
    "..", "../versions", "a/b", "ABCDEF012345", "0123456789a", "0123456789abc", "", ".", "0123456789a/",
  ])
  func rollbackAcceptsOnlyATwelveDigitLowercaseHexVersionThatIsInstalled(bad: String) throws {
    let t = TempHome()
    let installer = Installer(layout: t.layout)
    _ = try installer.install(binaryPath: binary(t, name: "a", build: 1), version: .current)
    _ = try installer.install(binaryPath: binary(t, name: "b", build: 2), version: .current)
    let link = try FileManager.default.destinationOfSymbolicLink(atPath: t.layout.stableBinary)
    let state = t.read(".taskboard/bin/install-state.json")
    #expect(throws: InstallError.unknownVersion(bad)) { try installer.rollback(to: bad) }
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: t.layout.stableBinary) == link)
    #expect(t.read(".taskboard/bin/install-state.json") == state)
    let run = try Spawner.run(t.layout.stableBinary, ["--version"], environment: [:], timeout: 10)
    #expect(run.status == 0, "the stable path still runs")
  }

  @Test func theDataFilesAreByteBackedUpFirstAndNeverModified() throws {
    let t = TempHome()
    let board = #"{"version":1,"nextNumber":2,"tasks":[{"id":"TB-1"}]}"#
    t.write(".taskboard/board.json", board)
    t.write(".taskboard/config.json", #"{"mcp":{"enabled":true}}"#)
    // notifications.json does not exist: skipped, not an error
    let installer = Installer(layout: t.layout)
    _ = try installer.install(binaryPath: binary(t), version: .current)

    let backups = t.listing(".taskboard/bin/backups")
    #expect(backups.count == 1)
    let directory = ".taskboard/bin/backups/\(backups[0])"
    #expect(t.listing(directory) == ["board.json", "config.json"])
    #expect(t.read("\(directory)/board.json") == board)
    #expect(t.permissions("\(directory)/board.json") == 0o600)
    #expect(t.permissions(directory) == 0o700)
    #expect(t.read(".taskboard/board.json") == board)

    // an unchanged re-run takes no new backup
    _ = try installer.install(binaryPath: binary(t), version: .current)
    #expect(t.listing(".taskboard/bin/backups").count == 1)
    // a new version does
    _ = try installer.install(binaryPath: binary(t, build: 9), version: .current)
    #expect(t.listing(".taskboard/bin/backups").count == 2)
  }

  @Test func withNoDataFilesThereIsNothingToBackUp() throws {
    let t = TempHome()
    _ = try Installer(layout: t.layout).install(binaryPath: binary(t), version: .current)
    #expect(!t.exists(".taskboard/bin/backups"))
  }

  @Test func theCopyIsVerifiedByRunningItAndAFailureLeavesTheSymlinkAlone() throws {
    let t = TempHome()
    let installer = Installer(layout: t.layout)
    let good = binary(t, name: "good")
    _ = try installer.install(binaryPath: good, version: .current)
    let goodSha = sha12(ofFile: good)

    let versionFails = t.script("bad-version", "#!/bin/sh\nexit 1\n")
    let silent = t.script("silent", "#!/bin/sh\nif [ \"$1\" = --version ]; then echo 1.0.0; exit 0; fi\nexit 0\n")
    let wrongServer = t.script(
      "wrong",
      #"""
      #!/bin/sh
      if [ "$1" = --version ]; then echo 1.0.0; exit 0; fi
      while IFS= read -r line; do
        printf '{"jsonrpc":"2.0","id":1,"result":{"serverInfo":{"name":"other","version":"1"}}}\n'
      done
      """#)
    for (source, reason) in [(versionFails, "--version"), (silent, "exited with status 0"), (wrongServer, "taskboard")]
    {
      do {
        _ = try installer.install(binaryPath: source, version: MCPVersion(semver: (3, 0, 0)))
        Issue.record("\(source) should not install")
      } catch let error as InstallError {
        guard case .installVerificationFailed(_, let why) = error else {
          Issue.record("wrong error \(error)")
          continue
        }
        #expect(why.contains(reason), "\(why)")
      }
      #expect(
        try FileManager.default.destinationOfSymbolicLink(atPath: t.layout.stableBinary)
          == "versions/\(goodSha)/gnome-mcp")
      #expect(t.listing(".taskboard/bin/versions") == [goodSha])
    }
  }

  @Test func theHandshakeRunsOnAScratchHomeNeverTheRealOne() throws {
    let t = TempHome()
    let probe = t.root + "/env-probe.log"
    let source = t.script(
      "probe",
      Fakes.server(toolsFile: t.toolsFile).replacingOccurrences(
        of: "#!/bin/sh\n", with: "#!/bin/sh\necho \"$HOME|$TASKBOARD_FILE\" >> '\(probe)'\n"))
    _ = try Installer(layout: t.layout).install(binaryPath: source, version: .current)
    let lines = (try? String(contentsOfFile: probe, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
    #expect(lines.count >= 2)  // --version and the server run
    for line in lines {
      let parts = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
      #expect(parts[0].contains("gnome-install-"), "HOME was \(parts[0])")
      #expect(parts[0] != ProcessInfo.processInfo.environment["HOME"])
      #expect(parts[1].hasSuffix("/board.json") && parts[1].contains("gnome-install-"))
    }
  }

  @Test func aMissingBinaryAndAForeignFileAtTheStablePathAreErrors() throws {
    let t = TempHome()
    let installer = Installer(layout: t.layout)
    #expect(throws: InstallError.binaryNotFound("/nonexistent/gnome-mcp")) {
      try installer.install(binaryPath: "/nonexistent/gnome-mcp", version: .current)
    }
    t.write(".taskboard/bin/gnome-mcp", "not a symlink")
    #expect(throws: InstallError.foreignFileAtStablePath(t.layout.stableBinary)) {
      try installer.install(binaryPath: binary(t), version: .current)
    }
    #expect(t.read(".taskboard/bin/gnome-mcp") == "not a symlink")
  }

  @Test func rollbackFlipsTheSymlinkAndTouchesNoAgentConfig() throws {
    let t = TempHome()
    let agentConfig = #"{"mcpServers":{"taskboard":{"type":"stdio","command":"node"}}}"#
    t.write(".claude.json", agentConfig)
    let installer = Installer(layout: t.layout)
    let a = binary(t, name: "a", build: 1)
    let b = binary(t, name: "b", build: 2)
    _ = try installer.install(binaryPath: a, version: .current)
    _ = try installer.install(binaryPath: b, version: .current)
    let (shaA, shaB) = (sha12(ofFile: a), sha12(ofFile: b))
    #expect(jsonObject(t.read(".taskboard/bin/install-state.json"))["previous"] as? String == shaA)

    #expect(try installer.rollback() == shaA)
    #expect(
      try FileManager.default.destinationOfSymbolicLink(atPath: t.layout.stableBinary) == "versions/\(shaA)/gnome-mcp")
    var state = jsonObject(t.read(".taskboard/bin/install-state.json"))
    #expect(state["current"] as? String == shaA)
    #expect(state["previous"] as? String == shaB)

    // a specific version, and rolling "back" onto the current one is a no-op
    #expect(try installer.rollback(to: shaB) == shaB)
    #expect(try installer.rollback(to: shaB) == shaB)
    state = jsonObject(t.read(".taskboard/bin/install-state.json"))
    #expect(state["current"] as? String == shaB)
    #expect(state["previous"] as? String == shaA)

    #expect(t.read(".claude.json") == agentConfig)
    #expect(t.cliLog.isEmpty)
  }

  @Test func rollbackWithNothingToRollBackToOrAnUnknownVersionIsAnError() throws {
    let t = TempHome()
    let installer = Installer(layout: t.layout)
    #expect(throws: InstallError.nothingToRollBackTo) { try installer.rollback() }
    _ = try installer.install(binaryPath: binary(t), version: .current)
    #expect(throws: InstallError.nothingToRollBackTo) { try installer.rollback() }
    #expect(throws: InstallError.unknownVersion("0123456789ab")) { try installer.rollback(to: "0123456789ab") }
    #expect(throws: InstallError.unknownVersion("../versions")) { try installer.rollback(to: "../versions") }
  }

  /// Finding 4: a version installed in the last minute is never pruned (another process may be about to run it), and the
  /// version the symlink points at never is, whatever the state file says.
  @Test func pruneNeverDeletesTheSymlinkTargetOrAVersionInstalledJustNow() throws {
    let t = TempHome()
    let hasty = Installer(layout: t.layout)  // the default grace: one minute
    var shas: [String] = []
    for build in 1...8 {
      let source = binary(t, name: "src", build: build)
      shas.append(sha12(ofFile: source))
      _ = try hasty.install(binaryPath: source, version: .current)
    }
    #expect(t.listing(".taskboard/bin/versions") == shas.sorted(), "all eight were installed within the last minute")

    // with no grace the usual keep-five rule applies, and the symlink target is kept even when the state forgot it
    let strict = Installer(layout: t.layout, pruneGrace: 0)
    var state = InstallState()
    state.history = [shas[0]]
    strict.prune(&state)
    #expect(
      t.listing(".taskboard/bin/versions") == [shas[0], shas[7]].sorted(), "history kept one, the symlink another")
    #expect(
      try FileManager.default.destinationOfSymbolicLink(atPath: t.layout.stableBinary)
        == "versions/\(shas[7])/gnome-mcp")
  }

  @Test func onlyTheLastFiveVersionsAreKeptAndNeverCurrentOrPrevious() throws {
    let t = TempHome()
    let installer = Installer(layout: t.layout, pruneGrace: 0)
    var shas: [String] = []
    for build in 1...8 {
      let source = binary(t, name: "src", build: build)
      shas.append(sha12(ofFile: source))
      _ = try installer.install(binaryPath: source, version: .current)
    }
    #expect(t.listing(".taskboard/bin/versions") == Array(shas.suffix(5)).sorted())
    // rolling back to an older kept one keeps both ends of the pair
    _ = try installer.rollback(to: shas[3])
    let source = binary(t, name: "src", build: 9)
    _ = try installer.install(binaryPath: source, version: .current)
    let kept = t.listing(".taskboard/bin/versions")
    #expect(kept.count == 5)
    #expect(kept.contains(sha12(ofFile: source)))
    #expect(kept.contains(shas[3]))  // previous
  }
}
