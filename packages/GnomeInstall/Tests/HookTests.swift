import Foundation
import Testing

@testable import GnomeInstall

// `gnome-mcp hooks install|uninstall|status` (ADR 0005, rule N15): the three hook dialects, the transaction around one
// edit (backup, atomic write, verify, idempotence) and the refusals. Every test runs on a TEMP home with a fake stable
// binary (rule R6): the real ~/.claude, ~/.codex and ~/.gemini are never touched.

/// A temp home with an installed stable binary, and a registry over it that has no `agy` unless asked.
struct HookRig {
  let t = TempHome()
  let registry: HookRegistry

  var stable: String { t.layout.stableBinary }

  init(agy: String? = nil, lock: InstallLockPolicy = .standard) throws {
    try t.installFakeStableBinary()
    registry = HookRegistry(home: t.home, targets: [], tools: AgentTools(agy: agy), lock: lock)
  }

  /// An executable `gnome-mcp` stand-in at `<temp root>/<relative>` (a binary that was moved, or has a space in its path).
  func executable(_ relative: String) -> String {
    let path = t.root + "/" + relative
    try? FileManager.default.createDirectory(atPath: Files.parent(path), withIntermediateDirectories: true)
    FileManager.default.createFile(
      atPath: path, contents: Data("#!/bin/sh\nexit 0\n".utf8), attributes: [.posixPermissions: 0o755])
    return path
  }

  /// The command a hook runs (`t3`: the profile is one only T3 Code uses).
  func command(_ verb: String, agent: String, binary: String? = nil, t3: Bool = false) -> String {
    "\(binary ?? stable) session-hook \(verb) --agent \(agent)" + (t3 ? " --t3" : "")
  }

  /// A handler as the files hold it: Claude Code and Codex run ours `async`; Antigravity has no such field.
  func handler(
    _ verb: String, agent: String, binary: String? = nil, t3: Bool = false, timeout: Int = 5, async: Bool = true
  ) -> [String: Any] {
    var handler: [String: Any] = [
      "type": "command", "command": command(verb, agent: agent, binary: binary, t3: t3), "timeout": timeout,
    ]
    if async { handler["async"] = true }
    return handler
  }

  func group(
    _ verb: String, agent: String, matcher: String? = nil, binary: String? = nil, t3: Bool = false, timeout: Int = 5,
    async: Bool = true
  ) -> [String: Any] {
    var group: [String: Any] = [
      "hooks": [handler(verb, agent: agent, binary: binary, t3: t3, timeout: timeout, async: async)]
    ]
    if let matcher { group["matcher"] = matcher }
    return group
  }

  /// What a fresh Claude Code settings file gets (ADR 0005 §1).
  func claudeHooks(binary: String? = nil) -> [String: Any] {
    [
      "SessionStart": [group("session-start", agent: "claude", binary: binary)],
      "UserPromptSubmit": [group("prompt", agent: "claude", binary: binary)],
      "PostToolUse": [group("tool", agent: "claude", matcher: "Bash|mcp__.*", binary: binary)],
      "Stop": [group("stop", agent: "claude", binary: binary)],
      "SessionEnd": [group("session-end", agent: "claude", binary: binary)],
    ]
  }

  /// What a Codex hook file gets; `t3` for a `CODEX_HOME` only T3 Code uses. No `SessionEnd`: Codex runs it synchronously
  /// even with `async: true`, so the turn would wait for it.
  func codexHooks(t3: Bool = false) -> [String: Any] {
    [
      "SessionStart": [group("session-start", agent: "codex", matcher: "startup|resume", t3: t3)],
      "UserPromptSubmit": [group("prompt", agent: "codex", t3: t3)],
      "PostToolUse": [group("tool", agent: "codex", matcher: "^Bash$|^mcp__", t3: t3)],
      "Stop": [group("stop", agent: "codex", t3: t3)],
    ]
  }

  func antigravityDefinition(t3: Bool = false) -> [String: Any] {
    [
      "SessionStart": [handler("session-start", agent: "antigravity", t3: t3, async: false)],
      "PreInvocation": [handler("prompt", agent: "antigravity", t3: t3, async: false)],
      "PostToolUse": [
        group("tool", agent: "antigravity", matcher: "run_command|call_mcp_tool|mcp_.*", t3: t3, async: false)
      ],
      "Stop": [handler("stop", agent: "antigravity", t3: t3, async: false)],
    ]
  }

  /// The backups taken so far: `<ISO>/<file>` relative to `backups/`.
  var backups: [String] {
    t.listing(".taskboard/bin/backups").flatMap { directory in
      t.listing(".taskboard/bin/backups/" + directory).map { directory + "/" + $0 }
    }
  }

  /// A file as parsed by Foundation, for deep comparison (key order does not matter).
  func json(_ relative: String) -> [String: Any] { jsonObject(t.read(relative)) }

  /// Anything that is left next to the hook files besides them (a temp file of an interrupted write).
  func leftovers(_ directory: String) -> [String] { t.listing(directory).filter { $0.contains(".tmp-") } }
}

func canonical(_ value: Any?) -> String {
  guard let value, JSONSerialization.isValidJSONObject(value),
    let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
  else { return "\(value ?? "nil")" }
  return String(decoding: data, as: UTF8.self)
}

/// A settings file as a person keeps it: other keys, hooks of their own in events we also use, an old install of ours in
/// a moved binary's path (alone in one group, mixed with a hook of theirs in another), and an empty event array.
private func ownerSettings(oldBinary: String? = nil) -> String {
  let ours = oldBinary.map { old in
    (
      tool:
        #",{"matcher":"Bash","hooks":[{"type":"command","command":"\#(old) session-hook tool --agent claude","timeout":9}]}"#,
      stopMixed: #",{"type":"command","command":"\#(old) session-hook stop --agent claude"}"#
    )
  }
  return """
    {
      "model": "opus",
      "permissions": { "allow": ["Bash(ls)"], "deny": [] },
      "env": { "A": "1" },
      "hooks": {
        "PreToolUse": [
          { "matcher": "Bash", "hooks": [{ "type": "command", "command": "/x/guard.sh" }] }
        ],
        "PostToolUse": [
          { "matcher": "Edit|Write", "hooks": [{ "type": "command", "command": "/x/format.sh" }] }\(ours?.tool ?? "")
        ],
        "Stop": [
          { "hooks": [{ "type": "command", "command": "/x/notify.sh" }\(ours?.stopMixed ?? "")] }
        ],
        "Notification": []
      }
    }
    """
}

@Suite("hooks: recognizing our entries")
struct HookRecognitionTests {
  @Test func onlyTheExactCommandShapeWeWriteIsOurs() {
    for command in [
      "/Users/me/bin/gnome-mcp session-hook tool --agent claude",
      "gnome-mcp session-hook stop --agent codex",
      "/a/b/gnome-mcp   session-hook prompt --agent antigravity",
      "'/a b/gnome-mcp' session-hook tool --agent codex",
      "\"/a b/gnome-mcp\" session-hook session-start --agent claude",
      "/h/gnome-mcp session-hook session-end --agent codex --t3",
      "'/h/it'\\''s/gnome-mcp' session-hook stop --agent claude",
      "/h/gnome-mcp\tsession-hook\tprompt\t--agent\tclaude",
    ] {
      #expect(HookDocument.isOurs(command), "\(command)")
    }
  }

  @Test func anythingElseIsNotOursEvenWhenItMentionsTheVerb() {
    for command in [
      "/x/guard.sh", "gnome-mcp register --agent all", "/h/gnome-mcp session-hooks tool --agent claude", "/h/gnome-mcp",
      "gnome-mcpsession-hook", "session-hook gnome-mcp", "/h/gnome-mcp doctor && echo session-hook", "",
      // no --agent, an unknown verb or agent, another flag, more words
      "gnome-mcp session-hook stop", "/h/gnome-mcp session-hook", "/h/gnome-mcp session-hook tool --agent",
      "/h/gnome-mcp session-hook bogus --agent claude", "/h/gnome-mcp session-hook tool --agent gemini",
      "/h/gnome-mcp session-hook tool --agent claude --bogus",
      "/h/gnome-mcp session-hook tool --agent claude --t3 --t3",
      "/h/gnome-mcp session-hook tool --t3 --agent claude", "/h/gnome-mcp session-hook tool --agent claude extra",
      // a wrapper, a chain, a redirect, a substitution, another binary
      "env X=1 /h/gnome-mcp session-hook stop --agent claude", "/h/gnome-mcp session-hook stop --agent claude; rm x",
      "/h/gnome-mcp session-hook stop --agent claude && echo", "/h/gnome-mcp session-hook stop --agent claude | cat",
      "/h/gnome-mcp session-hook stop --agent claude > /tmp/x", "/h/gnome-mcp session-hook stop --agent $(id)",
      "/h/gnome-mcp session-hook stop --agent claude\nrm x", "/h/other-mcp session-hook stop --agent claude",
      "/h/not-gnome-mcp session-hook stop --agent claude", "\"$HOME/gnome-mcp\" session-hook stop --agent claude",
      "'/h/gnome-mcp session-hook stop --agent claude",
    ] {
      #expect(!HookDocument.isOurs(command), "\(command)")
    }
  }
}

@Suite("hooks: targets")
struct HookTargetTests {
  @Test func discoveryFindsEveryAgentThatCanHostHooksInCutOverOrder() throws {
    let rig = try HookRig()
    rig.t.write(".codex/config.toml", "")
    rig.t.write(".claude.json", "{}")
    rig.t.write(".claude_personal/.claude.json", "{}")
    rig.t.write(".claude_empty/placeholder", "not a profile")
    rig.t.write(".gemini/settings.json", "{}")
    let registry = HookRegistry.discover(home: rig.t.home, tools: AgentTools())
    #expect(
      registry.targets == [
        .codex(home: nil), .claudeCode(configDir: rig.t.home + "/.claude_personal"), .claudeCode(configDir: nil),
        .antigravity(profile: nil),
      ])
    #expect(
      registry.targets.map(\.key) == ["codex", "claude:\(rig.t.home)/.claude_personal", "claude", "antigravity"])
  }

  @Test func theDefaultClaudeProfileIsFoundByItsConfigDirectoryToo() {
    let t = TempHome()
    t.write(".claude/settings.json", "{}")
    #expect(HookRegistry.discover(home: t.home, tools: AgentTools()).targets == [.claudeCode(configDir: nil)])
  }

  @Test func antigravityIsFoundByItsCommandAloneAndNothingIsFoundInAnEmptyHome() {
    let t = TempHome()
    #expect(HookRegistry.discover(home: t.home, tools: AgentTools()).targets.isEmpty)
    #expect(
      HookRegistry.discover(home: t.home, tools: AgentTools(agy: "/x/agy")).targets == [.antigravity(profile: nil)])
  }

  @Test func agentSpecsResolve() throws {
    let rig = try HookRig()
    rig.t.write(".codex/config.toml", "")
    let registry = HookRegistry.discover(home: rig.t.home, tools: AgentTools())
    #expect(try registry.resolve(agent: "all") == [.codex(home: nil)])
    #expect(try registry.resolve(agent: "claude") == [.claudeCode(configDir: nil)])
    #expect(try registry.resolve(agent: "codex") == [.codex(home: nil)])
    #expect(try registry.resolve(agent: "antigravity") == [.antigravity(profile: nil)])
    #expect(try registry.resolve(agent: "claude:/x/profile") == [.claudeCode(configDir: "/x/profile")])
    #expect(
      try registry.resolve(agent: "claude:~/.claude_personal")
        == [.claudeCode(configDir: rig.t.home + "/.claude_personal")])
    #expect(throws: InstallError.unknownHookAgent("gemini")) { try registry.resolve(agent: "gemini") }
    #expect(throws: InstallError.unknownHookAgent("claude:")) { try registry.resolve(agent: "claude:") }
    #expect(InstallError.unknownHookAgent("x").message.contains("antigravity"))
  }

  @Test func eachTargetHasItsOwnFile() throws {
    let rig = try HookRig()
    let registry = rig.registry
    let home = rig.t.home
    #expect(registry.hookFile(.claudeCode(configDir: nil)) == home + "/.claude/settings.json")
    #expect(
      registry.hookFile(.claudeCode(configDir: home + "/.claude_personal")) == home + "/.claude_personal/settings.json")
    #expect(registry.hookFile(.codex(home: nil)) == home + "/.codex/hooks.json")
    #expect(registry.hookFile(.antigravity(profile: nil)) == home + "/.gemini/config/hooks.json")
  }
}

@Suite("hooks: Claude Code")
struct ClaudeHookTests {
  @Test func aMissingSettingsFileIsCreatedWithTheFiveHooksAndNoBackup() throws {
    let rig = try HookRig()
    let outcome = try rig.registry.install(.claudeCode(configDir: nil))
    guard case .changed(let backup, let changes) = outcome else { Issue.record("not changed: \(outcome)"); return }
    #expect(backup == nil)
    #expect(changes.count == 5 && changes.allSatisfy { $0.hasPrefix("+ ") })
    #expect(canonical(rig.json(".claude/settings.json")) == canonical(["hooks": rig.claudeHooks()]))
    #expect(rig.backups.isEmpty)
    #expect(rig.t.permissions(".claude/settings.json") == 0o644)
  }

  @Test func theWrittenFileIsTwoSpacePrettyJSONWithOurShapeAndANewline() throws {
    let rig = try HookRig()
    try rig.registry.install(.claudeCode(configDir: nil))
    let text = try #require(rig.t.read(".claude/settings.json"))
    #expect(text.hasPrefix("{\n  \"hooks\": {\n    \"SessionStart\": [\n      {\n        \"hooks\": [\n          {\n"))
    #expect(text.hasSuffix("}\n"))
    #expect(
      text.contains(
        "\"command\": \"\(rig.stable) session-hook tool --agent claude\",\n            \"timeout\": 5"))
    let tool = try #require(text.range(of: "\"matcher\": \"Bash|mcp__.*\""))
    #expect(text[tool.upperBound...].hasPrefix(",\n        \"hooks\""))
  }

  @Test func aSecondRunIsUnchangedWritesNothingAndTakesNoBackup() throws {
    let rig = try HookRig()
    rig.t.write(".claude/settings.json", ownerSettings())
    try rig.registry.install(.claudeCode(configDir: nil))
    let first = rig.t.read(".claude/settings.json")
    let backups = rig.backups
    #expect(backups.count == 1)
    #expect(try rig.registry.install(.claudeCode(configDir: nil)) == .unchanged)
    #expect(rig.t.read(".claude/settings.json") == first)
    #expect(rig.backups == backups)
  }

  @Test func everyOtherKeyAndEntryComesBackDeepEqualAndOursAreAddedInPlaceOrAppended() throws {
    let rig = try HookRig()
    let original = ownerSettings()
    rig.t.write(".claude/settings.json", original, mode: 0o600)
    let outcome = try rig.registry.install(.claudeCode(configDir: nil))
    guard case .changed(let backup, _) = outcome else { Issue.record("not changed"); return }

    let before = jsonObject(original)
    let after = rig.json(".claude/settings.json")
    #expect(canonical(after["model"]) == canonical(before["model"]))
    #expect(canonical(after["permissions"]) == canonical(before["permissions"]))
    #expect(canonical(after["env"]) == canonical(before["env"]))
    let oldHooks = try #require(before["hooks"] as? [String: Any])
    let hooks = try #require(after["hooks"] as? [String: Any])
    // events the owner has: theirs first, in their order, ours appended; events they do not: ours alone
    #expect(canonical(hooks["PreToolUse"]) == canonical(oldHooks["PreToolUse"]))
    #expect(canonical(hooks["Notification"]) == canonical(oldHooks["Notification"]))
    let wanted = rig.claudeHooks()
    #expect(
      canonical(hooks["PostToolUse"])
        == canonical([
          (oldHooks["PostToolUse"] as? [Any])?.first as Any, (wanted["PostToolUse"] as? [Any])?.first as Any,
        ]))
    #expect(
      canonical(hooks["Stop"])
        == canonical([(oldHooks["Stop"] as? [Any])?.first as Any, (wanted["Stop"] as? [Any])?.first as Any]))
    #expect(canonical(hooks["SessionStart"]) == canonical(wanted["SessionStart"]))
    #expect(canonical(hooks["SessionEnd"]) == canonical(wanted["SessionEnd"]))
    #expect(Set(hooks.keys) == Set(oldHooks.keys).union(wanted.keys))
    // the key order of the top level is the owner's, `hooks` stays where it was
    let text = try #require(rig.t.read(".claude/settings.json"))
    let positions = ["\"model\"", "\"permissions\"", "\"env\"", "\"hooks\""].compactMap {
      text.range(of: $0)?.lowerBound
    }
    #expect(positions == positions.sorted() && positions.count == 4)
    // the backup is the owner's file, byte for byte, mode 0600 in a 0700 directory
    let saved = try #require(backup)
    #expect(try String(contentsOfFile: saved, encoding: .utf8) == original)
    #expect(saved.hasSuffix("/claude-settings.json"))
    #expect(rig.t.permissions(String(saved.dropFirst(rig.t.home.count + 1))) == 0o600)
    #expect(
      rig.t.permissions(
        ".taskboard/bin/backups/" + (rig.backups.first?.split(separator: "/").first.map(String.init) ?? "")) == 0o700)
    // the mode of the owner's file is kept
    #expect(rig.t.permissions(".claude/settings.json") == 0o600)
  }

  @Test func anOlderInstallOfOursAtAnotherPathIsReplacedNotDuplicated() throws {
    let rig = try HookRig()
    rig.t.write(".claude/settings.json", ownerSettings(oldBinary: "/old/place/gnome-mcp"))
    try rig.registry.install(.claudeCode(configDir: nil))
    let hooks = try #require(rig.json(".claude/settings.json")["hooks"] as? [String: Any])
    let wanted = rig.claudeHooks()
    // PostToolUse: the owner's format group, then OURS in the place of the old one (alone in its group)
    #expect(
      canonical(hooks["PostToolUse"])
        == canonical([
          ["matcher": "Edit|Write", "hooks": [["type": "command", "command": "/x/format.sh"]]],
          (wanted["PostToolUse"] as? [Any])?.first as Any,
        ]))
    // Stop: the owner's notify.sh stays in ITS group, ours (taken out of that mixed group) is a group of its own
    #expect(
      canonical(hooks["Stop"])
        == canonical([
          ["hooks": [["type": "command", "command": "/x/notify.sh"]]], (wanted["Stop"] as? [Any])?.first as Any,
        ]))
    let text = try #require(rig.t.read(".claude/settings.json"))
    #expect(!text.contains("/old/place"))
    #expect(try rig.registry.install(.claudeCode(configDir: nil)) == .unchanged)
  }

  @Test func aMovedBinaryUpdatesEveryCommandAndLeavesNoDuplicate() throws {
    let rig = try HookRig()
    try rig.registry.install(.claudeCode(configDir: nil))
    let moved = rig.executable("moved/gnome-mcp")
    let outcome = try rig.registry.install(.claudeCode(configDir: nil), binary: moved)
    guard case .changed(let backup, let changes) = outcome else { Issue.record("not changed"); return }
    #expect(backup != nil)
    #expect(changes.filter { $0.hasPrefix("- ") }.count == 5 && changes.filter { $0.hasPrefix("+ ") }.count == 5)
    #expect(canonical(rig.json(".claude/settings.json")) == canonical(["hooks": rig.claudeHooks(binary: moved)]))
  }

  @Test func aBinaryPathThatNeedsQuotingIsQuotedAndStillRecognized() throws {
    let rig = try HookRig()
    let spaced = rig.executable("my bin/gnome-mcp")
    try rig.registry.install(.claudeCode(configDir: nil), binary: spaced)
    let text = try #require(rig.t.read(".claude/settings.json"))
    #expect(text.contains("'\(spaced)' session-hook session-start --agent claude"))
    #expect(try rig.registry.install(.claudeCode(configDir: nil), binary: spaced) == .unchanged)
    // our default path replaces the quoted one
    try rig.registry.install(.claudeCode(configDir: nil))
    #expect(canonical(rig.json(".claude/settings.json")) == canonical(["hooks": rig.claudeHooks()]))
    try rig.registry.uninstall(.claudeCode(configDir: nil))
    #expect(canonical(rig.json(".claude/settings.json")) == canonical([String: Any]()))
  }

  @Test func aProfileDirectoryHasItsOwnSettingsAndAMissingOneIsRefused() throws {
    let rig = try HookRig()
    let profile = rig.t.home + "/.claude_personal"
    rig.t.write(".claude_personal/settings.json", #"{"theme":"dark"}"#)
    try rig.registry.install(.claudeCode(configDir: profile))
    let after = rig.json(".claude_personal/settings.json")
    #expect(after["theme"] as? String == "dark")
    #expect(canonical(after["hooks"]) == canonical(rig.claudeHooks()))
    #expect(!rig.t.exists(".claude/settings.json"))
    // the agent name in the hooks is the agent, not the profile
    #expect(rig.t.read(".claude_personal/settings.json")?.contains("--agent claude\"") == true)
    #expect(rig.backups.count == 1 && rig.backups[0].hasSuffix("/claude_personal-settings.json"))

    let missing = rig.t.home + "/.claude_typo"
    #expect(throws: InstallError.self) { try rig.registry.install(.claudeCode(configDir: missing)) }
    #expect(!Files.exists(missing))
  }

  @Test func aSymlinkedFileIsFollowedTheLinkStaysAndTheModeIsKept() throws {
    let rig = try HookRig()
    let real = rig.t.write("dotfiles/settings.json", ownerSettings(), mode: 0o640)
    try FileManager.default.createDirectory(atPath: rig.t.path(".claude"), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(atPath: rig.t.path(".claude/settings.json"), withDestinationPath: real)
    try rig.registry.install(.claudeCode(configDir: nil))
    #expect(Files.isSymlink(rig.t.path(".claude/settings.json")))
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: rig.t.path(".claude/settings.json")) == real)
    #expect(
      canonical(jsonObject(try String(contentsOfFile: real, encoding: .utf8))["hooks"] as? [String: Any]).contains(
        "session-hook"))
    #expect(rig.t.permissions("dotfiles/settings.json") == 0o640)
    #expect(rig.leftovers(".claude").isEmpty && rig.leftovers("dotfiles").isEmpty)
    #expect(try rig.registry.install(.claudeCode(configDir: nil)) == .unchanged)
  }

  @Test func aFileWithoutATrailingNewlineKeepsThatHabit() throws {
    let rig = try HookRig()
    rig.t.write(".claude/settings.json", #"{"model":"opus"}"#)
    try rig.registry.install(.claudeCode(configDir: nil))
    #expect(rig.t.read(".claude/settings.json")?.hasSuffix("}\n") == false)
    rig.t.write(".claude/settings.json", "{\"model\":\"opus\"}\n")
    try rig.registry.uninstall(.claudeCode(configDir: nil))  // nothing of ours: untouched
    try rig.registry.install(.claudeCode(configDir: nil))
    #expect(rig.t.read(".claude/settings.json")?.hasSuffix("}\n") == true)
  }

  @Test func aBlankFileIsTreatedAsEmpty() throws {
    let rig = try HookRig()
    rig.t.write(".claude/settings.json", "  \n")
    try rig.registry.install(.claudeCode(configDir: nil))
    #expect(canonical(rig.json(".claude/settings.json")) == canonical(["hooks": rig.claudeHooks()]))
    #expect(rig.backups.count == 1)
  }

  @Test(arguments: [
    ("{ not json", "not valid JSON"),
    ("[]", "not a JSON object"),
    ("\"text\"", "not a JSON object"),
    ("\u{FEFF}{}", "not valid JSON"),
    (#"{"hooks":[]}"#, "`hooks` is not an object"),
    (#"{"hooks":"x"}"#, "`hooks` is not an object"),
    (#"{"hooks":{"Stop":"x"}}"#, "`hooks.Stop` is not an array"),
    (#"{"hooks":{"SessionEnd":{}}}"#, "`hooks.SessionEnd` is not an array"),
  ])
  func aFileItWillNotEditIsRefusedUntouched(content: String, reason: String) throws {
    let rig = try HookRig()
    rig.t.write(".claude/settings.json", content)
    let target = HookTarget.claudeCode(configDir: nil)
    do {
      try rig.registry.install(target)
      Issue.record("install accepted \(content)")
    } catch InstallError.unparseableConfig(let path, let why) {
      #expect(path == rig.t.path(".claude/settings.json"))
      #expect(why.contains(reason), "\(why)")
    }
    #expect(rig.t.read(".claude/settings.json") == content)
    #expect(rig.backups.isEmpty && rig.leftovers(".claude").isEmpty)
    guard case .unreadable(let why) = rig.registry.status(target) else { Issue.record("status of \(content)"); return }
    #expect(why.contains(reason))
    #expect(rig.t.read(".claude/settings.json") == content)
  }

  @Test func aFileThatCannotBeReadIsNotMistakenForAnEmptyOne() throws {
    let rig = try HookRig()
    let path = rig.t.write(".claude/settings.json", ownerSettings(), mode: 0o600)
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path) }
    try #require(!FileManager.default.isReadableFile(atPath: path), "this account can read a mode 000 file (root?)")
    #expect(throws: InstallError.unparseableConfig(path: path, reason: "cannot be read; gnome-mcp will not edit it")) {
      try rig.registry.install(.claudeCode(configDir: nil))
    }
    guard case .unreadable = rig.registry.status(.claudeCode(configDir: nil)) else { Issue.record("status"); return }
    #expect(rig.backups.isEmpty && rig.leftovers(".claude").isEmpty)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
    #expect(rig.t.read(".claude/settings.json") == ownerSettings())
  }

  @Test func uninstallRefusesTheSameFilesAndRemovesNothingFromThem() throws {
    let rig = try HookRig()
    rig.t.write(".claude/settings.json", #"{"hooks":[]}"#)
    #expect(throws: InstallError.self) { try rig.registry.uninstall(.claudeCode(configDir: nil)) }
    #expect(rig.t.read(".claude/settings.json") == #"{"hooks":[]}"#)
    #expect(rig.backups.isEmpty)
  }

  @Test func uninstallRemovesOnlyOursAndTheGroupsAndEventsItEmptied() throws {
    let rig = try HookRig()
    let original = ownerSettings()
    rig.t.write(".claude/settings.json", original)
    try rig.registry.install(.claudeCode(configDir: nil))
    let outcome = try rig.registry.uninstall(.claudeCode(configDir: nil))
    guard case .changed(let backup, let changes) = outcome else { Issue.record("not changed"); return }
    #expect(backup != nil && changes.count == 5 && changes.allSatisfy { $0.hasPrefix("- ") })
    #expect(canonical(rig.json(".claude/settings.json")) == canonical(jsonObject(original)))
    #expect(try rig.registry.uninstall(.claudeCode(configDir: nil)) == .unchanged)
  }

  @Test func uninstallLeavesTheOwnersHooksNextToOursInOneGroup() throws {
    let rig = try HookRig()
    rig.t.write(".claude/settings.json", ownerSettings(oldBinary: "/old/gnome-mcp"))
    try rig.registry.uninstall(.claudeCode(configDir: nil))
    let hooks = try #require(rig.json(".claude/settings.json")["hooks"] as? [String: Any])
    #expect(canonical(hooks["Stop"]) == canonical([["hooks": [["type": "command", "command": "/x/notify.sh"]]]]))
    #expect(
      canonical(hooks["PostToolUse"])
        == canonical([["matcher": "Edit|Write", "hooks": [["type": "command", "command": "/x/format.sh"]]]]))
    #expect(Set(hooks.keys) == ["PreToolUse", "PostToolUse", "Stop", "Notification"])
  }

  @Test func installThenUninstallOnAnEmptyObjectGivesBackAnEmptyObject() throws {
    let rig = try HookRig()
    rig.t.write(".claude/settings.json", "{}\n")
    try rig.registry.install(.claudeCode(configDir: nil))
    try rig.registry.uninstall(.claudeCode(configDir: nil))
    #expect(rig.t.read(".claude/settings.json") == "{}\n")
  }

  @Test func uninstallOfAFileThatDoesNotExistCreatesNothing() throws {
    let rig = try HookRig()
    #expect(try rig.registry.uninstall(.claudeCode(configDir: nil)) == .unchanged)
    #expect(!rig.t.exists(".claude") && rig.backups.isEmpty)
  }

  @Test func theFormattingOfAFileWithNothingToChangeIsLeftAlone() throws {
    let rig = try HookRig()
    let compact = #"{"model":"opus","hooks":{"Stop":[{"hooks":[{"type":"command","command":"/x/notify.sh"}]}]}}"#
    rig.t.write(".claude/settings.json", compact)
    #expect(try rig.registry.uninstall(.claudeCode(configDir: nil)) == .unchanged)
    #expect(rig.t.read(".claude/settings.json") == compact)
  }

  @Test func theStatusSaysInstalledPartialNotInstalledOrUnreadable() throws {
    let rig = try HookRig()
    let target = HookTarget.claudeCode(configDir: nil)
    #expect(rig.registry.status(target) == .notInstalled)
    rig.t.write(".claude/settings.json", ownerSettings())
    #expect(rig.registry.status(target) == .notInstalled)
    try rig.registry.install(target)
    #expect(rig.registry.status(target) == .installed)
    let before = rig.t.read(".claude/settings.json")

    // one event gone (the owner deleted it): partial, and the missing entry is named
    var settings = rig.json(".claude/settings.json")
    var hooks = try #require(settings["hooks"] as? [String: Any])
    hooks["SessionEnd"] = nil
    settings["hooks"] = hooks
    rig.t.write(".claude/settings.json", canonical(settings))
    guard case .partial(let missing, let outdated) = rig.registry.status(target) else {
      Issue.record("not partial: \(rig.registry.status(target))")
      return
    }
    #expect(missing == ["SessionEnd: \(rig.command("session-end", agent: "claude")) (5 s, async)"] && outdated.isEmpty)

    // an install at another path: every entry outdated
    rig.t.write(".claude/settings.json", before ?? "")
    let moved = rig.executable("moved/gnome-mcp")
    guard case .partial(let missing2, let outdated2) = rig.registry.status(target, binary: moved) else {
      Issue.record("not partial for another binary")
      return
    }
    #expect(missing2.count == 5 && outdated2.count == 5)

    rig.t.write(".claude/settings.json", "nope")
    guard case .unreadable = rig.registry.status(target) else { Issue.record("not unreadable"); return }
    #expect(rig.t.read(".claude/settings.json") == "nope")
  }
}

@Suite("hooks: Codex")
struct CodexHookTests {
  @Test func hooksJsonIsCreatedWithFourAsyncHooksAndNoSessionEnd() throws {
    let rig = try HookRig()
    rig.t.write(".codex/config.toml", "model = \"o3\"\n")
    let toml = rig.t.read(".codex/config.toml")
    let outcome = try rig.registry.install(.codex(home: nil))
    guard case .changed(let backup, let changes) = outcome else { Issue.record("not changed"); return }
    #expect(backup == nil && changes.count == 4)
    #expect(canonical(rig.json(".codex/hooks.json")) == canonical(["hooks": rig.codexHooks()]))
    let text = try #require(rig.t.read(".codex/hooks.json"))
    // Codex runs SessionEnd synchronously even with `async: true`: the entry is not installed at all
    #expect(!text.contains("SessionEnd") && !text.contains("session-end"))
    #expect(text.components(separatedBy: "\"async\": true").count == 5)
    #expect(!text.contains("--t3"))  // the shared ~/.codex is not T3's alone
    #expect(rig.t.read(".codex/config.toml") == toml)
    #expect(try rig.registry.install(.codex(home: nil)) == .unchanged)
    #expect(HookTarget.codex(home: nil).installNotice?.contains("/hooks") == true)
    #expect(
      HookTarget.antigravity(profile: nil).installNotice == nil
        && HookTarget.claudeCode(configDir: nil).installNotice == nil)
  }

  @Test func anInstallFromBeforeAsyncIsUpgradedInPlace() throws {
    let rig = try HookRig()
    let old = rig.command("prompt", agent: "codex")
    rig.t.write(
      ".codex/hooks.json",
      #"{"hooks":{"UserPromptSubmit":[{"hooks":[{"type":"command","command":"\#(old)","timeout":5}]}]}}"#)
    guard case .partial(let missing, let outdated) = rig.registry.status(.codex(home: nil)) else {
      Issue.record("not partial")
      return
    }
    #expect(missing.count == 4 && outdated.count == 1)
    #expect(
      outdated[0].hasSuffix("(5 s)")
        && missing.contains { $0.contains("UserPromptSubmit") && $0.hasSuffix("(5 s, async)") })
    try rig.registry.install(.codex(home: nil))
    #expect(canonical(rig.json(".codex/hooks.json")) == canonical(["hooks": rig.codexHooks()]))
    #expect(rig.registry.status(.codex(home: nil)) == .installed)
  }

  @Test func theOwnersHooksStayAndOnlyOursChange() throws {
    let rig = try HookRig()
    let original = """
      {
        "hooks": {
          "SessionStart": [{ "matcher": "startup", "hooks": [{ "type": "command", "command": "/x/hello.sh" }] }],
          "PreToolUse": [{ "hooks": [{ "type": "command", "command": "/x/audit.sh", "timeout": 2 }] }]
        },
        "note": "keep"
      }
      """
    rig.t.write(".codex/hooks.json", original)
    try rig.registry.install(.codex(home: nil))
    let after = rig.json(".codex/hooks.json")
    let hooks = try #require(after["hooks"] as? [String: Any])
    #expect(after["note"] as? String == "keep")
    #expect(
      canonical(hooks["PreToolUse"])
        == canonical(jsonObject(original)["hooks"].flatMap { ($0 as? [String: Any])?["PreToolUse"] }))
    let starts = try #require(hooks["SessionStart"] as? [[String: Any]])
    #expect(starts.count == 2 && starts[0]["matcher"] as? String == "startup")
    #expect(canonical(starts[1]) == canonical(rig.group("session-start", agent: "codex", matcher: "startup|resume")))
    try rig.registry.uninstall(.codex(home: nil))
    #expect(canonical(rig.json(".codex/hooks.json")) == canonical(jsonObject(original)))
  }

  @Test func aCodexSessionEndOfAnEarlierInstallIsTakenOutAndStatusCallsItOutdated() throws {
    let rig = try HookRig()
    var earlier = rig.codexHooks()
    earlier["SessionEnd"] = [rig.group("session-end", agent: "codex", timeout: 3)]
    rig.t.write(".codex/hooks.json", canonical(["hooks": earlier]))
    guard case .partial(let missing, let outdated) = rig.registry.status(.codex(home: nil)) else {
      Issue.record("not partial")
      return
    }
    #expect(missing.isEmpty)
    #expect(outdated == ["SessionEnd: \(rig.command("session-end", agent: "codex")) (3 s, async)"])
    guard case .changed(_, let changes) = try rig.registry.install(.codex(home: nil)) else {
      Issue.record("not changed")
      return
    }
    #expect(changes == ["- SessionEnd: \(rig.command("session-end", agent: "codex")) (3 s, async)"])
    #expect(canonical(rig.json(".codex/hooks.json")) == canonical(["hooks": rig.codexHooks()]))
    #expect(rig.registry.status(.codex(home: nil)) == .installed)
  }

  @Test func aCodexSessionEndOfOursInAMixedGroupLeavesTheOwnersHookAlone() throws {
    let rig = try HookRig()
    rig.t.write(
      ".codex/hooks.json",
      #"{"hooks":{"SessionEnd":[{"hooks":[{"type":"command","command":"/x/bye.sh"},{"type":"command","command":"/old/gnome-mcp session-hook session-end --agent codex"}]}]}}"#
    )
    try rig.registry.install(.codex(home: nil))
    let hooks = try #require(rig.json(".codex/hooks.json")["hooks"] as? [String: Any])
    #expect(
      canonical(hooks["SessionEnd"]) == canonical([["hooks": [["type": "command", "command": "/x/bye.sh"]]]]))
    #expect(Set(hooks.keys) == ["SessionStart", "UserPromptSubmit", "PostToolUse", "Stop", "SessionEnd"])
  }

  @Test func withoutACodexHomeNothingIsCreated() throws {
    let rig = try HookRig()
    #expect(throws: InstallError.self) { try rig.registry.install(.codex(home: nil)) }
    #expect(!rig.t.exists(".codex"))
  }
}

@Suite("hooks: Antigravity")
struct AntigravityHookTests {
  @Test func theGnomeDefinitionIsAddedNextToTheOwnersAndNothingElseMoves() throws {
    let rig = try HookRig()
    let mine =
      #"{"mine":{"Stop":[{"type":"command","command":"/x/bye.sh"}]},"other":{"PostToolUse":[{"matcher":"x","hooks":[]}]}}"#
    rig.t.write(".gemini/config/hooks.json", mine)
    let outcome = try rig.registry.install(.antigravity(profile: nil))
    guard case .changed(let backup, let changes) = outcome else { Issue.record("not changed"); return }
    #expect(backup?.hasSuffix("/antigravity-hooks.json") == true && changes.count == 4)
    let after = rig.json(".gemini/config/hooks.json")
    #expect(Set(after.keys) == ["mine", "other", "gnome-session-tracking"])
    #expect(canonical(after["gnome-session-tracking"]) == canonical(rig.antigravityDefinition()))
    #expect(canonical(after["mine"]) == canonical(jsonObject(mine)["mine"]))
    #expect(canonical(after["other"]) == canonical(jsonObject(mine)["other"]))
    #expect(try rig.registry.install(.antigravity(profile: nil)) == .unchanged)

    try rig.registry.uninstall(.antigravity(profile: nil))
    #expect(canonical(rig.json(".gemini/config/hooks.json")) == canonical(jsonObject(mine)))
    #expect(try rig.registry.uninstall(.antigravity(profile: nil)) == .unchanged)
  }

  @Test func theFileAndItsDirectoryAreCreatedWhenGeminiExistsAndAgyIsEnoughOnItsOwn() throws {
    let rig = try HookRig()
    rig.t.write(".gemini/settings.json", "{}")
    try rig.registry.install(.antigravity(profile: nil))
    #expect(
      canonical(rig.json(".gemini/config/hooks.json"))
        == canonical(["gnome-session-tracking": rig.antigravityDefinition()]))
    #expect(rig.backups.isEmpty)

    let bare = try HookRig(agy: "/usr/local/bin/agy")
    try bare.registry.install(.antigravity(profile: nil))
    #expect(
      canonical(bare.json(".gemini/config/hooks.json"))
        == canonical(["gnome-session-tracking": bare.antigravityDefinition()]))
  }

  @Test func withNeitherGeminiNorAgyNothingIsCreated() throws {
    let rig = try HookRig()
    #expect(throws: InstallError.self) { try rig.registry.install(.antigravity(profile: nil)) }
    #expect(!rig.t.exists(".gemini"))
  }

  @Test(arguments: [
    // a hook of the owner's, ours mixed with theirs, a command that only mentions ours, a non-array event, a non-object
    #"{"gnome-session-tracking":{"Stop":[{"type":"command","command":"/x/theirs.sh"}]}}"#,
    #"{"gnome-session-tracking":{"Stop":[{"type":"command","command":"/old/gnome-mcp session-hook stop --agent antigravity"},{"type":"command","command":"/x/extra.sh"}]}}"#,
    #"{"gnome-session-tracking":{"Stop":[{"hooks":[{"type":"command","command":"/old/gnome-mcp session-hook stop --agent antigravity"},{"type":"command","command":"/x/extra.sh"}]}]}}"#,
    #"{"gnome-session-tracking":{"Stop":[{"type":"command","command":"/h/gnome-mcp doctor && /h/gnome-mcp session-hook stop --agent antigravity"}]}}"#,
    #"{"gnome-session-tracking":{"Stop":"not an array"}}"#, #"{"gnome-session-tracking":[]}"#,
    #"{"gnome-session-tracking":"nope"}"#,
  ])
  func aDefinitionOfOurNameThatHoldsAnythingButOursIsRefusedUntouched(theirs: String) throws {
    let rig = try HookRig()
    rig.t.write(".gemini/config/hooks.json", theirs)
    #expect(throws: InstallError.self) { try rig.registry.install(.antigravity(profile: nil)) }
    #expect(rig.t.read(".gemini/config/hooks.json") == theirs)
    #expect(try rig.registry.uninstall(.antigravity(profile: nil)) == .unchanged)
    #expect(rig.t.read(".gemini/config/hooks.json") == theirs)
    guard case .unreadable(let why) = rig.registry.status(.antigravity(profile: nil)) else {
      Issue.record("status")
      return
    }
    #expect(why.contains("`gnome-session-tracking`"))
    #expect(rig.backups.isEmpty)
  }

  @Test func ourDefinitionIsReplacedAsAUnitWhenEveryHandlerInItIsOurs() throws {
    let rig = try HookRig()
    rig.t.write(
      ".gemini/config/hooks.json",
      #"{"gnome-session-tracking":{"Stop":[{"type":"command","command":"/old/gnome-mcp session-hook stop --agent antigravity"}],"PostToolUse":[{"matcher":"x","hooks":[{"type":"command","command":"'/old dir/gnome-mcp' session-hook tool --agent antigravity"}]}],"Weird":[]}}"#
    )
    try rig.registry.install(.antigravity(profile: nil))
    #expect(
      canonical(rig.json(".gemini/config/hooks.json"))
        == canonical(["gnome-session-tracking": rig.antigravityDefinition()]))
    // an empty definition of that name is ours to fill, too
    let empty = try HookRig()
    empty.t.write(".gemini/config/hooks.json", #"{"gnome-session-tracking":{},"mine":{"Stop":[]}}"#)
    try empty.registry.install(.antigravity(profile: nil))
    let after = empty.json(".gemini/config/hooks.json")
    #expect(canonical(after["gnome-session-tracking"]) == canonical(empty.antigravityDefinition()))
    #expect(canonical(after["mine"]) == canonical(["Stop": [Any]()]))
  }

  @Test func theFirstReleasesGnomeDefinitionIsMigratedWhenItIsEntirelyOurs() throws {
    let rig = try HookRig()
    let mine = #""mine":{"Stop":[{"type":"command","command":"/x/bye.sh"}]}"#
    rig.t.write(
      ".gemini/config/hooks.json",
      #"{"gnome":{"SessionStart":[{"type":"command","command":"/old/gnome-mcp session-hook session-start --agent antigravity","timeout":5}],"Stop":[{"type":"command","command":"/old/gnome-mcp session-hook stop --agent antigravity","timeout":5}]},\#(mine)}"#
    )
    guard case .partial(_, let outdated) = rig.registry.status(.antigravity(profile: nil)) else {
      Issue.record("the legacy definition is ours, so it is not 'not installed' either")
      return
    }
    #expect(outdated.count == 2)
    try rig.registry.install(.antigravity(profile: nil))
    let after = rig.json(".gemini/config/hooks.json")
    #expect(Set(after.keys) == ["mine", "gnome-session-tracking"])
    #expect(canonical(after["gnome-session-tracking"]) == canonical(rig.antigravityDefinition()))
    #expect(canonical(after["mine"]) == canonical(jsonObject("{\(mine)}")["mine"]))
    #expect(rig.registry.status(.antigravity(profile: nil)) == .installed)
  }

  @Test func aGnomeDefinitionThatHoldsAnythingOfTheOwnersIsLeftAloneByInstallAndUninstall() throws {
    let rig = try HookRig()
    let theirs =
      #"{"gnome":{"Stop":[{"type":"command","command":"/old/gnome-mcp session-hook stop --agent antigravity"},{"type":"command","command":"/x/extra.sh"}]}}"#
    rig.t.write(".gemini/config/hooks.json", theirs)
    try rig.registry.install(.antigravity(profile: nil))
    var after = rig.json(".gemini/config/hooks.json")
    #expect(Set(after.keys) == ["gnome", "gnome-session-tracking"])
    #expect(canonical(after["gnome"]) == canonical(jsonObject(theirs)["gnome"]))
    #expect(canonical(after["gnome-session-tracking"]) == canonical(rig.antigravityDefinition()))
    try rig.registry.uninstall(.antigravity(profile: nil))
    after = rig.json(".gemini/config/hooks.json")
    #expect(canonical(after) == canonical(jsonObject(theirs)))
  }

  @Test func uninstallDeletesTheLegacyDefinitionToo() throws {
    let rig = try HookRig()
    rig.t.write(
      ".gemini/config/hooks.json",
      #"{"gnome":{"Stop":[{"type":"command","command":"/old/gnome-mcp session-hook stop --agent antigravity"}]},"mine":{}}"#
    )
    try rig.registry.uninstall(.antigravity(profile: nil))
    #expect(canonical(rig.json(".gemini/config/hooks.json")) == canonical(["mine": [String: Any]()]))
  }

  @Test func theStatusIsReadOnlyAndSaysWhatInstallWouldDo() throws {
    let rig = try HookRig()
    rig.t.write(".gemini/settings.json", "{}")
    #expect(rig.registry.status(.antigravity(profile: nil)) == .notInstalled)
    try rig.registry.install(.antigravity(profile: nil))
    #expect(rig.registry.status(.antigravity(profile: nil)) == .installed)
    let moved = rig.executable("moved/gnome-mcp")
    guard case .partial(let missing, let outdated) = rig.registry.status(.antigravity(profile: nil), binary: moved)
    else {
      Issue.record("not partial")
      return
    }
    #expect(missing.count == 4 && outdated.count == 4)
  }
}

@Suite("hooks: the transaction")
struct HookTransactionTests {
  @Test func aDryRunPlanChangesNothingAndNamesTheEntries() throws {
    let rig = try HookRig()
    rig.t.write(".claude/settings.json", ownerSettings())
    let before = rig.t.read(".claude/settings.json")
    let plan = try rig.registry.plan(.install, .claudeCode(configDir: nil))
    #expect(!plan.isUnchanged && plan.fileExists && plan.path == rig.t.path(".claude/settings.json"))
    #expect(plan.changes.count == 5)
    #expect(plan.changes.contains("+ PostToolUse [Bash|mcp__.*]: \(rig.command("tool", agent: "claude")) (5 s, async)"))
    #expect(plan.changes.contains("+ SessionEnd: \(rig.command("session-end", agent: "claude")) (5 s, async)"))
    let missing = try rig.registry.plan(.install, .codex(home: nil))
    #expect(!missing.fileExists && missing.changes.count == 4)
    #expect(!missing.changes.contains { $0.contains("SessionEnd") })
    #expect(try rig.registry.plan(.uninstall, .claudeCode(configDir: nil)).isUnchanged)
    #expect(rig.t.read(".claude/settings.json") == before)
    #expect(!rig.t.exists(".codex") && rig.backups.isEmpty)
  }

  @Test func theStableBinaryMustBeInstalledBeforeAnythingIsWritten() throws {
    let t = TempHome()
    let registry = HookRegistry(home: t.home, targets: [], tools: AgentTools())
    t.write(".claude/settings.json", "{}")
    #expect(throws: InstallError.notInstalled(t.layout.stableBinary)) {
      try registry.install(.claudeCode(configDir: nil))
    }
    #expect(t.read(".claude/settings.json") == "{}")
    #expect(!t.exists(".taskboard"))
  }

  @Test func aLiveLockMakesInstallWaitAndFailWithoutWriting() throws {
    let rig = try HookRig(lock: InstallLockPolicy(staleAfter: 3600, waitFor: 0.3))
    rig.t.write(".claude/settings.json", "{}")
    let lock = rig.t.layout.binDirectory + "/install.lock"
    try FileManager.default.createDirectory(atPath: lock, withIntermediateDirectories: true)
    try "\(getpid())\n".write(toFile: lock + "/owner", atomically: true, encoding: .utf8)
    #expect(throws: InstallError.lockBusy(path: lock, holder: getpid())) {
      try rig.registry.install(.claudeCode(configDir: nil))
    }
    #expect(rig.t.read(".claude/settings.json") == "{}" && rig.backups.isEmpty)
    try FileManager.default.removeItem(atPath: lock)
    try rig.registry.install(.claudeCode(configDir: nil))
    #expect(!rig.t.exists(".taskboard/bin/install.lock"))
  }

  @Test func theLockIsHeldForTheWriteAndReleasedAfterwardsEvenWhenItFails() throws {
    let rig = try HookRig()
    rig.t.write(".claude/settings.json", "{\"hooks\":[]}")
    #expect(throws: InstallError.self) { try rig.registry.install(.claudeCode(configDir: nil)) }
    #expect(!rig.t.exists(".taskboard/bin/install.lock"))
  }

  @Test func theVerificationCatchesAnEntryThatMovedAndATamperedEntryOfOurs() throws {
    let rig = try HookRig()
    let target = HookTarget.claudeCode(configDir: nil)
    rig.t.write(".claude/settings.json", ownerSettings())
    // the file as it was, and the plan for it
    let planned = try rig.registry.edit(.install, target, binary: rig.stable)
    try rig.registry.install(target)
    let written = try #require(rig.t.read(".claude/settings.json"))
    func verify(_ action: HookAction = .install) throws -> [String] {
      rig.registry.verify(try rig.registry.readFile(target), against: planned, action: action, binary: rig.stable)
    }
    // exactly what was planned verifies clean; for an uninstall the entries of ours would still be there
    #expect(try verify().isEmpty)
    #expect(try verify(.uninstall).count == 1)

    // one of the owner's hooks lost, one of ours lost, one of the owner's changed
    func tamper(_ change: (inout [String: Any]) -> Void) throws {
      var settings = jsonObject(written)
      var hooks = try #require(settings["hooks"] as? [String: Any])
      change(&hooks)
      settings["hooks"] = hooks
      rig.t.write(".claude/settings.json", canonical(settings))
    }
    try tamper { $0["PreToolUse"] = nil }
    #expect(try verify() == ["entries other than ours changed"])
    try tamper { $0["SessionEnd"] = nil }
    #expect(try verify().count == 1 && (try verify()[0].hasPrefix("our hook entries are not what was written")))
    try tamper { $0["Stop"] = [["hooks": [["type": "command", "command": "/x/changed.sh"]]]] }
    #expect(try verify().count == 2)
    rig.t.write(".claude/settings.json", written)
    #expect(try verify().isEmpty)
  }

  @Test func anUndoPutsTheOriginalBackOnlyWhileTheFileIsStillWhatWeWrote() throws {
    let rig = try HookRig()
    let path = rig.t.write(".claude/settings.json", "written")
    #expect(rig.registry.undo(path: path, wrote: Data("written".utf8), original: Data("original".utf8)))
    #expect(rig.t.read(".claude/settings.json") == "original")
    #expect(!rig.registry.undo(path: path, wrote: Data("written".utf8), original: Data("other".utf8)))
    #expect(rig.t.read(".claude/settings.json") == "original")
    // a file we created is removed again; one somebody else has written since is left
    rig.t.write(".claude/created.json", "mine")
    let created = rig.t.path(".claude/created.json")
    #expect(!rig.registry.undo(path: created, wrote: Data("not mine".utf8), original: nil) && Files.exists(created))
    #expect(rig.registry.undo(path: created, wrote: Data("mine".utf8), original: nil) && !Files.exists(created))
  }
}
