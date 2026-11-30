import Foundation
import Synchronization
import Testing

@testable import GnomeInstall

// Finding 4: install, register, unregister and rollback all read-modify-write install-state.json (and install prunes
// versions), and the app runs `install` on every launch. One mkdir lock in the bin directory serializes them.
@Suite("install lock")
struct InstallLockTests {
  func binary(_ t: TempHome, build: Int) -> String {
    t.script("src-\(build)", Fakes.server(toolsFile: t.toolsFile, build: build))
  }

  func plantLock(_ t: TempHome, pid: Int32, age: TimeInterval = 0) throws -> String {
    let lock = t.layout.binDirectory + "/install.lock"
    try FileManager.default.createDirectory(atPath: lock, withIntermediateDirectories: true)
    try "\(pid)\n".write(toFile: lock + "/owner", atomically: true, encoding: .utf8)
    if age > 0 {
      try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: lock)
    }
    return lock
  }

  /// The pid of a process that has already exited.
  func deadPID() throws -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
    try process.run()
    process.waitUntilExit()
    return process.processIdentifier
  }

  @Test func aLiveHolderMakesTheVerbWaitAndThenFailNamingTheLock() throws {
    let t = TempHome()
    let lock = try plantLock(t, pid: getpid())
    let installer = Installer(layout: t.layout, lock: InstallLockPolicy(staleAfter: 3600, waitFor: 0.3))
    #expect(throws: InstallError.lockBusy(path: lock, holder: getpid())) {
      try installer.install(binaryPath: binary(t, build: 1), version: .current)
    }
    #expect(!t.exists(".taskboard/bin/install-state.json"))
    #expect(!Files.exists(t.layout.stableBinary) && !Files.isSymlink(t.layout.stableBinary))
    #expect(InstallError.lockBusy(path: lock, holder: getpid()).message.contains("remove \(lock)"))
  }

  @Test func aLockOfADeadProcessIsBrokenAtOnce() throws {
    let t = TempHome()
    _ = try plantLock(t, pid: try deadPID())
    let installer = Installer(layout: t.layout, lock: InstallLockPolicy(staleAfter: 3600, waitFor: 0.3))
    _ = try installer.install(binaryPath: binary(t, build: 1), version: .current)
    #expect(Files.isSymlink(t.layout.stableBinary))
  }

  @Test func aLockOlderThanTheStaleTimeoutIsBrokenEvenIfThePidIsAlive() throws {
    let t = TempHome()
    _ = try plantLock(t, pid: getpid(), age: 1000)
    let installer = Installer(layout: t.layout, lock: InstallLockPolicy(staleAfter: 60, waitFor: 0.3))
    _ = try installer.install(binaryPath: binary(t, build: 1), version: .current)
    #expect(Files.isSymlink(t.layout.stableBinary))
  }

  @Test func theLockIsReleasedWhenTheVerbEndsAndWhenItFails() throws {
    let t = TempHome()
    let installer = Installer(layout: t.layout)
    _ = try installer.install(binaryPath: binary(t, build: 1), version: .current)
    #expect(!t.exists(".taskboard/bin/install.lock"))
    let broken = t.script("broken", "#!/bin/sh\nexit 1\n")
    #expect(throws: InstallError.self) { try installer.install(binaryPath: broken, version: .current) }
    #expect(!t.exists(".taskboard/bin/install.lock"))
    _ = try installer.rollback(to: sha12(ofFile: binary(t, build: 1)))
    #expect(!t.exists(".taskboard/bin/install.lock"))
  }

  @Test func registerAndRestoreTakeTheSameLock() throws {
    let rig = try Rig()
    let codex = AgentTarget.codex(home: rig.t.home)
    try rig.registry.register(codex, command: rig.stable)  // a record exists now, for the restore below
    let lock = try plantLock(rig.t, pid: getpid())
    let busy = AgentRegistry(
      home: rig.t.home, targets: rig.registry.targets, tools: AgentTools(claude: rig.claudeCLI, codex: rig.codexCLI),
      lock: InstallLockPolicy(staleAfter: 3600, waitFor: 0.3))
    let claudeBefore = rig.t.read(".claude.json")
    let codexBefore = rig.t.read(".codex/config.toml")
    #expect(throws: InstallError.lockBusy(path: lock, holder: getpid())) {
      try busy.register(.claudeCode(configDir: nil), command: rig.stable)
    }
    #expect(throws: InstallError.lockBusy(path: lock, holder: getpid())) { try busy.restorePrevious(codex) }
    #expect(rig.t.read(".claude.json") == claudeBefore)
    #expect(rig.t.read(".codex/config.toml") == codexBefore)
    #expect(rig.t.cliLog.isEmpty)
  }

  /// Two processes at once: a launch-time `install` (slow: it copies and runs the binary) and a `register`. Without the
  /// lock, install's final save of install-state.json drops the entry that `register` recorded in between.
  @Test func anInstallAndARegisterRunningTogetherLoseNothing() throws {
    for round in 0..<3 {
      let rig = try Rig()
      let builds = (1...4).map { binary(rig.t, build: 100 * round + $0) }
      let failures = Mutex<[String]>([])
      let registry = rig.registry
      let stable = rig.stable
      let home = rig.t.home
      let layout = rig.t.layout
      DispatchQueue.concurrentPerform(iterations: 2) { index in
        do {
          if index == 0 {
            for target in [AgentTarget.codex(home: home), .claudeCode(configDir: nil)] {
              try registry.register(target, command: stable)
            }
          } else {
            let installer = Installer(layout: layout, pruneGrace: 0)
            for source in builds { try installer.install(binaryPath: source, version: .current) }
          }
        } catch {
          failures.withLock { $0.append("\(error)") }
        }
      }
      #expect(failures.withLock { $0 }.isEmpty, "round \(round): \(failures.withLock { $0 })")
      let state = rig.state()
      #expect(
        (state["registrations"] as? [String: Any])?.keys.sorted() == ["claude", "codex"],
        "round \(round): a recorded previous entry was lost: \(state["registrations"] ?? "nil")")
      let current = state["current"] as? String
      #expect(
        try FileManager.default.destinationOfSymbolicLink(atPath: layout.stableBinary)
          == "versions/\(current ?? "?")/gnome-mcp")
      #expect(rig.registrationsAreNative(registry))
    }
  }
}

extension Rig {
  /// Codex and the default Claude profile both point at the stable binary.
  func registrationsAreNative(_ registry: AgentRegistry) -> Bool {
    let native = RegistrationStatus.native(ServerEntry(command: stable))
    return (try? registry.status(.codex(home: t.home))) == native
      && (try? registry.status(.claudeCode(configDir: nil))) == native
  }
}
