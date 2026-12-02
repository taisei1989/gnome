import Foundation
import Testing

@testable import GnomeInstall

// The profiles T3 Code itself runs (ADR 0005, rule N15): where its settings say the agents live, what `--agent all`
// covers, what a T3-exclusive profile's hooks look like (`--t3`), and the write that must not overwrite another
// process's edit. Every test runs on a TEMP home with a FAKE `~/.t3/userdata`: the real one, `~/.codex-t3` and
// `~/.claude*` are never read or written (rule R6).

/// A T3 settings file as the owner's machine has it: a disabled default Codex, a Codex of its own home, the default and
/// a second Claude Code, and Antigravity.
private let t3Settings = """
  {
    "theme": "dark",
    "providerInstances": {
      "codex": { "driver": "codex", "enabled": false },
      "codex_coten": {
        "driver": "codex", "enabled": true,
        "config": { "homePath": "~/.codex-t3/personal-standalone" }
      },
      "claudeAgent": { "driver": "claudeAgent", "enabled": true },
      "claudeAgent_claude_personal": {
        "driver": "claudeAgent", "enabled": true,
        "config": { "homePath": "~/.claude_personal" }
      },
      "antigravity": { "driver": "antigravity", "enabled": true }
    }
  }
  """

extension HookRig {
  fileprivate var home: String { t.home }
  fileprivate var codexT3: String { home + "/.codex-t3/personal-standalone" }
  fileprivate var claudePersonal: String { home + "/.claude_personal" }
  fileprivate var agyRoot: String { home + "/.t3/userdata/providers/antigravity" }

  /// T3's settings, the directories its instances run in (they have run once) and two private Antigravity profiles.
  fileprivate func lay(settings: String = t3Settings) {
    t.write(".t3/userdata/settings.json", settings)
    t.write(".codex-t3/personal-standalone/config.toml", "model = \"o3\"\n")
    t.write(".claude_personal/settings.json", "{}")
    t.write(".t3/userdata/providers/antigravity/3fa9/state.db", "x")
    t.write(".t3/userdata/providers/antigravity/b71c/state.db", "x")
    t.write(".t3/userdata/providers/antigravity/notes.txt", "not a profile")
  }

  fileprivate func discover() -> HookRegistry { HookRegistry.discover(home: home, tools: AgentTools()) }
}

@Suite("hooks: T3 Code's own profiles")
struct HookT3DiscoveryTests {
  @Test func theEnabledInstancesOfT3sSettingsAreTargetsWithoutAnyDotfileOfTheAgentsOwn() throws {
    let rig = try HookRig()
    rig.lay()
    let registry = rig.discover()
    // nothing of the shared homes exists: only what T3 runs (the second Claude profile has no .claude.json, so plain
    // discovery would never have found it)
    #expect(
      registry.targets == [
        .claudeCode(configDir: rig.claudePersonal), .codex(home: rig.codexT3),
        .antigravity(profile: rig.agyRoot + "/3fa9"), .antigravity(profile: rig.agyRoot + "/b71c"),
      ])
    #expect(try registry.resolve(agent: "all") == registry.targets)
  }

  @Test func theT3ProfilesComeAfterWhatPlainDiscoveryFindsAndNothingIsListedTwice() throws {
    let rig = try HookRig()
    rig.lay()
    rig.t.write(".codex/config.toml", "")
    rig.t.write(".claude.json", "{}")
    rig.t.write(".claude_personal/.claude.json", "{}")  // found by plain discovery AND named by T3
    rig.t.write(".gemini/settings.json", "{}")
    let registry = rig.discover()
    #expect(
      registry.targets == [
        .codex(home: nil), .claudeCode(configDir: rig.claudePersonal), .claudeCode(configDir: nil),
        .antigravity(profile: nil), .codex(home: rig.codexT3), .antigravity(profile: rig.agyRoot + "/3fa9"),
        .antigravity(profile: rig.agyRoot + "/b71c"),
      ])
  }

  @Test func aDisabledInstanceIsNotAddedButPlainDiscoveryStillFindsItsHome() throws {
    let rig = try HookRig()
    rig.lay(
      settings: """
        {"providerInstances":{
          "codex_coten":{"driver":"codex","enabled":false,"config":{"homePath":"~/.codex-t3/personal-standalone"}},
          "claudeAgent_claude_personal":{"driver":"claudeAgent","enabled":false,"config":{"homePath":"~/.claude_personal"}},
          "antigravity":{"driver":"antigravity","enabled":false}}}
        """)
    #expect(rig.discover().targets.isEmpty)
    rig.t.write(".claude_personal/.claude.json", "{}")
    #expect(rig.discover().targets == [.claudeCode(configDir: rig.claudePersonal)])
  }

  @Test func anInstanceWhoseDirectoryNeverRanIsLeftOutOfAllButCanBeNamedAndIsRefused() throws {
    let rig = try HookRig()
    rig.t.write(".t3/userdata/settings.json", t3Settings)
    #expect(rig.discover().targets.isEmpty)
    let target = try #require(try rig.registry.resolve(agent: "codex:~/.codex-t3/personal-standalone").first)
    #expect(target == .codex(home: rig.codexT3))
    #expect(throws: InstallError.self) { try rig.registry.install(target) }
    #expect(!rig.t.exists(".codex-t3"))
  }

  @Test func aHomePathThatIsTheSharedDefaultIsTheSharedDefault() throws {
    let rig = try HookRig()
    rig.t.write(".codex/config.toml", "")
    rig.t.write(
      ".t3/userdata/settings.json",
      #"{"providerInstances":{"a":{"driver":"codex","config":{"homePath":"~/.codex/"}},"b":{"driver":"codex","config":{"homePath":"~/x/../.codex"}}}}"#
    )
    #expect(rig.discover().targets == [.codex(home: nil)])
    #expect(try rig.registry.resolve(agent: "codex:~/.codex") == [.codex(home: nil)])
    #expect(try rig.registry.resolve(agent: "codex:\(rig.home)/.codex/") == [.codex(home: nil)])
  }

  @Test func aSymlinkToAnAlreadyKnownProfileIsTheSameProfile() throws {
    let rig = try HookRig()
    rig.t.write(".claude_personal/.claude.json", "{}")
    try FileManager.default.createSymbolicLink(
      atPath: rig.home + "/.claude-link", withDestinationPath: rig.claudePersonal)
    rig.t.write(
      ".t3/userdata/settings.json",
      #"{"providerInstances":{"x":{"driver":"claudeAgent","config":{"homePath":"~/.claude-link"}}}}"#)
    #expect(rig.discover().targets == [.claudeCode(configDir: rig.claudePersonal)])
  }

  @Test func providerInstancesMayBeAnArrayAndAnInstanceWithoutADriverIsKnownByItsId() throws {
    let rig = try HookRig()
    rig.t.write(".codex-t3/a/config.toml", "")
    rig.t.write(".codex-t3/b/config.toml", "")
    rig.t.write(
      ".t3/userdata/settings.json",
      #"{"providerInstances":[{"id":"codex_a","driver":"codex","config":{"homePath":"~/.codex-t3/a"}},{"id":"codex_b","config":{"homePath":"~/.codex-t3/b"}}]}"#
    )
    #expect(
      rig.discover().targets == [.codex(home: rig.home + "/.codex-t3/a"), .codex(home: rig.home + "/.codex-t3/b")])
  }

  @Test(arguments: [
    nil, "", "   ", "{", "[]", "null", #"{"providerInstances":"x"}"#, #"{"providerInstances":null}"#,
    #"{"providerInstances":{"a":5,"b":null,"c":{"driver":7}}}"#,
    // a home path that is not a path: relative, empty, not a string
    #"{"providerInstances":{"a":{"driver":"codex","config":{"homePath":"relative/dir"}},"b":{"driver":"codex","config":{"homePath":""}},"c":{"driver":"codex","config":{"homePath":42}}}}"#,
  ])
  func aMissingOrBrokenSettingsFileFallsBackToPlainDiscovery(settings: String?) throws {
    let rig = try HookRig()
    rig.t.write(".codex/config.toml", "")
    rig.t.write(".codex-t3/personal-standalone/config.toml", "")
    if let settings { rig.t.write(".t3/userdata/settings.json", settings) }
    #expect(rig.discover().targets == [.codex(home: nil)])
  }

  @Test func aSettingsFileThatCannotBeReadIsNoSettings() throws {
    let rig = try HookRig()
    rig.t.write(".codex/config.toml", "")
    try FileManager.default.createDirectory(
      atPath: rig.home + "/.t3/userdata/settings.json", withIntermediateDirectories: true)
    #expect(rig.discover().targets == [.codex(home: nil)])
  }

  @Test func antigravityProfilesComeFromTheProviderDirectoryOnlyWhileAnInstanceIsEnabled() throws {
    let rig = try HookRig()
    rig.lay(settings: #"{"providerInstances":{"codex":{"driver":"codex"}}}"#)
    #expect(rig.discover().targets.isEmpty)
    rig.lay(settings: #"{"providerInstances":{"antigravity":{"driver":"antigravity"}}}"#)
    #expect(
      rig.discover().targets == [
        .antigravity(profile: rig.agyRoot + "/3fa9"), .antigravity(profile: rig.agyRoot + "/b71c"),
      ])
  }

  @Test func theSettingsAreOnlyEverRead() throws {
    let rig = try HookRig()
    rig.lay()
    let before = rig.t.read(".t3/userdata/settings.json")
    _ = rig.discover()
    #expect(rig.t.read(".t3/userdata/settings.json") == before)
    #expect(rig.backups.isEmpty)
  }
}

@Suite("hooks: --agent specs for T3's profiles")
struct HookT3SpecTests {
  @Test func codexAndAntigravityTakeADirectoryLikeClaudeDoes() throws {
    let rig = try HookRig()
    let registry = rig.registry
    #expect(try registry.resolve(agent: "codex:~/.codex-t3/x") == [.codex(home: rig.home + "/.codex-t3/x")])
    #expect(try registry.resolve(agent: "codex:/abs/dir/") == [.codex(home: "/abs/dir")])
    #expect(try registry.resolve(agent: "codex:~") == [.codex(home: rig.home)])
    #expect(try registry.resolve(agent: "antigravity:/abs/p") == [.antigravity(profile: "/abs/p")])
    #expect(try registry.resolve(agent: "antigravity:~/.gemini") == [.antigravity(profile: nil)])
    #expect(
      try registry.resolve(agent: "antigravity:~/.t3/userdata/providers/antigravity/3fa9")
        == [.antigravity(profile: rig.agyRoot + "/3fa9")])
    #expect(
      ["claude", "codex", "antigravity", "claude:/p", "codex:/c", "antigravity:/a"]
        == (try ["claude", "codex", "antigravity", "claude:/p", "codex:/c", "antigravity:/a"].map {
          try #require(try registry.resolve(agent: $0).first).key
        }))
  }

  @Test(arguments: ["codex:", "codex:relative", "antigravity:", "antigravity:rel/x", "codex", "gemini:/x", "codexx:/x"])
  func aDirectoryThatIsNoDirectoryIsAnUnknownAgent(spec: String) throws {
    let registry = try HookRig().registry
    if spec == "codex" {
      #expect(try registry.resolve(agent: spec) == [.codex(home: nil)])
    } else {
      #expect(throws: InstallError.unknownHookAgent(spec)) { try registry.resolve(agent: spec) }
    }
  }

  @Test func onlyAProfileOfOurOwnIsT3Exclusive() {
    #expect(!HookTarget.claudeCode(configDir: nil).isT3Exclusive)
    #expect(!HookTarget.claudeCode(configDir: "/x/.claude_personal").isT3Exclusive)
    #expect(!HookTarget.codex(home: nil).isT3Exclusive && HookTarget.codex(home: "/c").isT3Exclusive)
    #expect(!HookTarget.antigravity(profile: nil).isT3Exclusive && HookTarget.antigravity(profile: "/a").isT3Exclusive)
  }

  @Test func eachProfileHasItsOwnFile() throws {
    let rig = try HookRig()
    let registry = rig.registry
    #expect(registry.hookFile(.codex(home: "/c/home")) == "/c/home/hooks.json")
    #expect(registry.hookFile(.antigravity(profile: "/a/prof")) == "/a/prof/config/hooks.json")
    #expect(registry.hookFile(.codex(home: nil)) == rig.home + "/.codex/hooks.json")
  }
}

@Suite("hooks: installing into T3's profiles")
struct HookT3InstallTests {
  @Test func aCodexHomeOfT3GetsItsHooksWithTheT3FlagAndTheSharedHomeIsNeverTouched() throws {
    let rig = try HookRig()
    rig.lay()
    let target = HookTarget.codex(home: rig.codexT3)
    let outcome = try rig.registry.install(target)
    guard case .changed(let backup, let changes) = outcome else { Issue.record("not changed"); return }
    #expect(backup == nil && changes.count == 4)
    let written = try #require(rig.t.read(".codex-t3/personal-standalone/hooks.json"))
    #expect(canonical(jsonObject(written)) == canonical(["hooks": rig.codexHooks(t3: true)]))
    #expect(written.components(separatedBy: " --t3\"").count == 5)  // every one of the four commands ends in --t3
    #expect(!written.contains("SessionEnd"))
    #expect(!rig.t.exists(".codex"))
    #expect(rig.t.read(".codex-t3/personal-standalone/config.toml") == "model = \"o3\"\n")
    #expect(try rig.registry.install(target) == .unchanged)
    #expect(rig.registry.status(target) == .installed)
    #expect(target.installNotice?.contains("CODEX_HOME=\(rig.codexT3) codex") == true)
    #expect(target.key == "codex:\(rig.codexT3)")
  }

  @Test func theOwnersHooksInATrustedCodexHomeStayAndABackupKeepsTheOriginal() throws {
    let rig = try HookRig()
    rig.lay()
    let original = #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"/x/mine.sh"}]}]},"x":1}"#
    rig.t.write(".codex-t3/personal-standalone/hooks.json", original)
    let outcome = try rig.registry.install(.codex(home: rig.codexT3))
    guard case .changed(let backup, _) = outcome else { Issue.record("not changed"); return }
    #expect(backup?.hasSuffix("/codex-personal-standalone-hooks.json") == true)
    #expect(try backup.flatMap { try String(contentsOfFile: $0, encoding: .utf8) } == original)
    try rig.registry.uninstall(.codex(home: rig.codexT3))
    #expect(canonical(rig.json(".codex-t3/personal-standalone/hooks.json")) == canonical(jsonObject(original)))
  }

  @Test func anAntigravityProfileOfT3GetsTheDefinitionInItsOwnConfigDirectory() throws {
    let rig = try HookRig()
    rig.lay()
    let profile = rig.agyRoot + "/3fa9"
    let target = HookTarget.antigravity(profile: profile)
    try rig.registry.install(target)
    let written = rig.json(".t3/userdata/providers/antigravity/3fa9/config/hooks.json")
    #expect(canonical(written) == canonical(["gnome-session-tracking": rig.antigravityDefinition(t3: true)]))
    #expect(rig.registry.status(target) == .installed)
    #expect(!rig.t.exists(".gemini"))
    #expect(!rig.t.exists(".t3/userdata/providers/antigravity/b71c/config"))
    try rig.registry.uninstall(target)
    #expect(
      canonical(rig.json(".t3/userdata/providers/antigravity/3fa9/config/hooks.json")) == canonical([String: Any]()))
  }

  @Test func aProfileThatDoesNotExistIsRefusedAndNothingIsCreated() throws {
    let rig = try HookRig()
    #expect(throws: InstallError.self) { try rig.registry.install(.antigravity(profile: rig.agyRoot + "/nope")) }
    #expect(!rig.t.exists(".t3"))
  }

  @Test func theSharedHomesCarryNoT3FlagAndClaudeProfilesNeverDo() throws {
    let rig = try HookRig()
    rig.t.write(".codex/config.toml", "")
    rig.t.write(".gemini/settings.json", "{}")
    rig.t.write(".claude_personal/.claude.json", "{}")
    try rig.registry.install(.codex(home: nil))
    try rig.registry.install(.antigravity(profile: nil))
    try rig.registry.install(.claudeCode(configDir: rig.claudePersonal))
    for file in [".codex/hooks.json", ".gemini/config/hooks.json", ".claude_personal/settings.json"] {
      #expect(rig.t.read(file)?.contains("--t3") == false, "\(file)")
    }
  }

  @Test func allTheDiscoveredProfilesCanBeInstalledAndRemovedAgain() throws {
    let rig = try HookRig()
    rig.lay()
    let registry = HookRegistry(home: rig.home, targets: rig.discover().targets, tools: AgentTools())
    for target in try registry.resolve(agent: "all") { try registry.install(target) }
    #expect(registry.targets.count == 4)
    for target in registry.targets { #expect(registry.status(target) == .installed, "\(target.key)") }
    for target in registry.targets { try registry.uninstall(target) }
    for target in registry.targets { #expect(registry.status(target) == .notInstalled, "\(target.key)") }
  }
}

@Suite("hooks: upgrading an older install of ours")
struct HookUpgradeTests {
  @Test func aClaudeInstallFromBeforeAsyncIsUpgradedInPlaceAndOnlyOurHandlersChange() throws {
    let rig = try HookRig()
    let old = rig.command("tool", agent: "claude")
    rig.t.write(
      ".claude/settings.json",
      #"{"hooks":{"PostToolUse":[{"matcher":"Edit","hooks":[{"type":"command","command":"/x/f.sh"}]},{"matcher":"Bash|mcp__.*","hooks":[{"type":"command","command":"\#(old)","timeout":5}]}]}}"#
    )
    try rig.registry.install(.claudeCode(configDir: nil))
    let hooks = try #require(rig.json(".claude/settings.json")["hooks"] as? [String: Any])
    let tool = try #require(hooks["PostToolUse"] as? [[String: Any]])
    #expect(tool.count == 2 && tool[0]["matcher"] as? String == "Edit")
    #expect(canonical(tool[1]) == canonical(rig.group("tool", agent: "claude", matcher: "Bash|mcp__.*")))
    #expect(rig.registry.status(.claudeCode(configDir: nil)) == .installed)
  }

  @Test func aCommandThatOnlyMentionsOurVerbIsLeftAloneAndOursIsAddedBesideIt() throws {
    let rig = try HookRig()
    let theirs = "/h/gnome-mcp session-hook stop"  // no --agent: not the shape we write
    rig.t.write(".claude/settings.json", #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"\#(theirs)"}]}]}}"#)
    try rig.registry.install(.claudeCode(configDir: nil))
    let hooks = try #require(rig.json(".claude/settings.json")["hooks"] as? [String: Any])
    let stop = try #require(hooks["Stop"] as? [[String: Any]])
    #expect(stop.count == 2)
    #expect(canonical(stop[0]) == canonical(["hooks": [["type": "command", "command": theirs]]]))
    try rig.registry.uninstall(.claudeCode(configDir: nil))
    #expect(
      canonical(rig.json(".claude/settings.json"))
        == canonical(["hooks": ["Stop": [["hooks": [["type": "command", "command": theirs]]]]]]))
  }
}

@Suite("hooks: the last look before the rename")
struct HookRenameGuardTests {
  /// A registry over the rig whose writes are interrupted by `interruption` between staging the bytes and the rename.
  private func registry(_ rig: HookRig, _ interruption: @escaping @Sendable () -> Void) -> HookRegistry {
    var registry = rig.registry
    registry.beforeRename = interruption
    return registry
  }

  @Test func aFileEditedByAnotherProcessJustBeforeTheRenameIsNotOverwritten() throws {
    let rig = try HookRig()
    let path = rig.t.write(".claude/settings.json", #"{"model":"opus"}"#)
    let other = #"{"model":"sonnet","edited":"by someone else"}"#
    let racing = registry(rig) { try? Data(other.utf8).write(to: URL(fileURLWithPath: path)) }
    #expect(throws: InstallError.self) { try racing.install(.claudeCode(configDir: nil)) }
    #expect(rig.t.read(".claude/settings.json") == other)
    #expect(rig.leftovers(".claude").isEmpty)
    // run again without the interference: it is simply applied to what is there now
    try rig.registry.install(.claudeCode(configDir: nil))
    let settings = rig.json(".claude/settings.json")
    #expect(settings["edited"] as? String == "by someone else" && settings["hooks"] != nil)
  }

  @Test func theErrorSaysWhatHappenedAndTheBackupHoldsTheOriginal() throws {
    let rig = try HookRig()
    let path = rig.t.write(".claude/settings.json", "{}")
    let racing = registry(rig) { try? Data("{\"a\":1}".utf8).write(to: URL(fileURLWithPath: path)) }
    do {
      try racing.install(.claudeCode(configDir: nil))
      Issue.record("the install overwrote an edit it had not seen")
    } catch {
      #expect("\(error)".contains("changed while gnome-mcp was editing it"))
    }
    #expect(rig.backups.count == 1)
  }

  @Test func aFileThatAppearsJustBeforeTheRenameIsNotOverwrittenEither() throws {
    let rig = try HookRig()
    rig.t.write(".codex/config.toml", "")
    let path = rig.t.path(".codex/hooks.json")
    let racing = registry(rig) { try? Data("{\"mine\":true}".utf8).write(to: URL(fileURLWithPath: path)) }
    #expect(throws: InstallError.self) { try racing.install(.codex(home: nil)) }
    #expect(rig.t.read(".codex/hooks.json") == "{\"mine\":true}")
    #expect(rig.leftovers(".codex").isEmpty)
  }

  @Test func anUntouchedFileIsWrittenAndTheLastLookHappensOncePerWrite() throws {
    let rig = try HookRig()
    rig.t.write(".claude/settings.json", "{}")
    let looks = Counter()
    let calm = registry(rig) { looks.add() }
    try calm.install(.claudeCode(configDir: nil))
    #expect(looks.value == 1)
    #expect(rig.registry.status(.claudeCode(configDir: nil)) == .installed)
  }

  @Test func theWriteThatPutsTheOriginalBackAfterAFailedVerificationAlsoLooksFirst() throws {
    let rig = try HookRig()
    let path = rig.t.write(".claude/settings.json", "wrote")
    // undo() replaces only while the file is still what we wrote; another editor's bytes are never replaced
    try Data("someone else".utf8).write(to: URL(fileURLWithPath: path))
    #expect(!rig.registry.undo(path: path, wrote: Data("wrote".utf8), original: Data("original".utf8)))
    #expect(rig.t.read(".claude/settings.json") == "someone else")
  }
}

private final class Counter: @unchecked Sendable {  // SAFETY: every access goes through `lock`
  private let lock = NSLock()
  private var count = 0
  func add() { lock.withLock { count += 1 } }
  var value: Int { lock.withLock { count } }
}
