import Foundation
import GnomeInstall
import Testing

@testable import MCPCommand

// `gnome-mcp hooks install|uninstall|status` against a temp `GNOME_HOME` (rules R6, N3, N15): the real ~/.claude, ~/.codex
// and ~/.gemini are never touched, and no agent CLI is ever spawned (hooks are written by gnome-mcp itself).

extension AdminHome {
  /// The owner's machine in miniature: default Claude with settings of its own, a personal profile, Codex, Antigravity.
  func populateHooks() {
    populate()
    write(
      ".claude/settings.json",
      #"{"model":"opus","hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"/x/guard.sh"}]}]}}"#
        + "\n"
    )
    write(".claude_personal/settings.json", #"{"theme":"dark"}"# + "\n")
    write(".gemini/config/hooks.json", #"{"mine":{"Stop":[{"type":"command","command":"/x/bye.sh"}]}}"# + "\n")
  }

  func hookFiles() -> [String: String?] {
    [
      "claude": read(".claude/settings.json"), "personal": read(".claude_personal/settings.json"),
      "codex": read(".codex/hooks.json"), "antigravity": read(".gemini/config/hooks.json"),
    ]
  }

  func object(_ relative: String) -> [String: Any] {
    guard let text = read(relative), let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) else {
      return [:]
    }
    return object as? [String: Any] ?? [:]
  }

  var backupFiles: [String] {
    let backups = home + "/.taskboard/bin/backups"
    return ((try? FileManager.default.contentsOfDirectory(atPath: backups)) ?? []).sorted().flatMap { directory in
      ((try? FileManager.default.contentsOfDirectory(atPath: backups + "/" + directory)) ?? []).sorted().map {
        directory + "/" + $0
      }
    }
  }

  /// The hook commands a file holds, in no particular order.
  func commands(_ relative: String) -> [String] {
    func walk(_ value: Any) -> [String] {
      if let object = value as? [String: Any] {
        let own = (object["command"] as? String).map { [$0] } ?? []
        return own + object.values.flatMap(walk)
      }
      if let array = value as? [Any] { return array.flatMap(walk) }
      return []
    }
    return walk(object(relative)).sorted()
  }
}

@Suite("gnome-mcp hooks")
struct HookVerbTests {
  @Test func aDryRunPrintsPerFileWhatWouldChangeAndWritesNothing() async throws {
    let admin = AdminHome()
    admin.populateHooks()
    let before = admin.hookFiles()

    #expect(await admin.run(["hooks", "install", "--dry-run"]) == 0)
    let out = admin.capture.stdout
    // cut-over order: Codex, the profile, the default profile, Antigravity
    let headers = out.filter { !$0.hasPrefix("  ") && !$0.contains(": note: ") }
    #expect(
      headers == [
        "codex: \(admin.home)/.codex/hooks.json: would create",
        "claude:\(admin.personal): \(admin.personal)/settings.json: would change",
        "claude: \(admin.home)/.claude/settings.json: would change",
        "antigravity: \(admin.home)/.gemini/config/hooks.json: would change",
      ])
    let stable = admin.stable
    #expect(
      out.contains("  + SessionStart [startup|resume]: \(stable) session-hook session-start --agent codex (5 s, async)")
    )
    #expect(out.contains("  + PostToolUse [Bash|mcp__.*]: \(stable) session-hook tool --agent claude (5 s, async)"))
    #expect(out.contains("  + SessionEnd: \(stable) session-hook session-end --agent claude (5 s, async)"))
    #expect(!out.contains { $0.contains("session-end --agent codex") })  // Codex runs SessionEnd synchronously
    #expect(out.contains("  + PreInvocation: \(stable) session-hook prompt --agent antigravity (5 s)"))
    #expect(out.contains { $0.hasPrefix("codex: note: ") && $0.contains("/hooks") })
    #expect(admin.hookFiles() == before)
    #expect(!FileManager.default.fileExists(atPath: admin.home + "/.codex/hooks.json"))
    #expect(admin.backupFiles.isEmpty && admin.cliLog.isEmpty)
    #expect(admin.capture.stderr.isEmpty)
  }

  @Test func installWritesEveryAgentAndASecondRunIsUnchangedWithoutNewBackups() async throws {
    let admin = AdminHome()
    admin.populateHooks()
    let home = admin.home

    #expect(await admin.run(["hooks", "install"]) == 0)
    let out = admin.capture.stdout
    #expect(out.count == 5)  // four targets and the Codex note
    #expect(out[0] == "codex: hooks installed in \(home)/.codex/hooks.json (backup: none, the file did not exist)")
    #expect(out[1].hasPrefix("codex: note: ") && out[1].contains("/hooks"))
    #expect(out[2].hasPrefix("claude:\(admin.personal): hooks installed in \(admin.personal)/settings.json (backup: "))
    #expect(
      out[3].hasPrefix(
        "claude: hooks installed in \(home)/.claude/settings.json (backup: \(home)/.taskboard/bin/backups/"))
    #expect(out[3].hasSuffix("/claude-settings.json)"))
    #expect(out[4].hasPrefix("antigravity: hooks installed in \(home)/.gemini/config/hooks.json (backup: "))

    // what each file holds
    #expect(admin.commands(".codex/hooks.json").count == 4)
    #expect(admin.commands(".claude/settings.json").filter { $0.contains("session-hook") }.count == 5)
    #expect(admin.commands(".claude_personal/settings.json").count == 5)
    #expect(admin.commands(".gemini/config/hooks.json").filter { $0.contains("session-hook") }.count == 4)
    #expect(admin.object(".claude/settings.json")["model"] as? String == "opus")
    #expect(admin.object(".claude_personal/settings.json")["theme"] as? String == "dark")
    #expect((admin.object(".gemini/config/hooks.json")["mine"] as? [String: Any]) != nil)
    let guardHook =
      ((admin.object(".claude/settings.json")["hooks"] as? [String: Any])?["PreToolUse"]) as? [[String: Any]]
    #expect(guardHook?.count == 1)
    #expect(admin.backupFiles.count == 3)  // Codex had no file to back up

    // the second run changes and backs up nothing
    let files = admin.hookFiles()
    let backups = admin.backupFiles
    admin.capture.reset()
    #expect(await admin.run(["hooks", "install"]) == 0)
    // four `unchanged` lines, and no Codex trust note: nothing was written
    #expect(admin.capture.stdout.count == 4 && admin.capture.stdout.allSatisfy { $0.contains(": unchanged (") })
    #expect(admin.hookFiles() == files)
    #expect(admin.backupFiles == backups)
    #expect(admin.cliLog.isEmpty)
  }

  @Test func statusReportsEachTargetAndSucceedsOnlyWhenAllAreInstalled() async throws {
    let admin = AdminHome()
    admin.populateHooks()
    #expect(await admin.run(["hooks", "status"]) == 1)
    #expect(
      admin.capture.stdout == [
        "codex: not installed (\(admin.home)/.codex/hooks.json)",
        "claude:\(admin.personal): not installed (\(admin.personal)/settings.json)",
        "claude: not installed (\(admin.home)/.claude/settings.json)",
        "antigravity: not installed (\(admin.home)/.gemini/config/hooks.json)",
      ])
    let files = admin.hookFiles()
    #expect(admin.hookFiles() == files && admin.backupFiles.isEmpty)

    #expect(await admin.run(["hooks", "install"]) == 0)
    admin.capture.reset()
    #expect(await admin.run(["hooks", "status"]) == 0)
    #expect(admin.capture.stdout.count == 4 && admin.capture.stdout.allSatisfy { $0.contains(": installed (") })

    // a hook the owner deleted shows as partial, with the entry named
    var settings = admin.object(".claude/settings.json")
    var hooks = try #require(settings["hooks"] as? [String: Any])
    hooks["SessionEnd"] = nil
    settings["hooks"] = hooks
    let edited = String(decoding: try JSONSerialization.data(withJSONObject: settings), as: UTF8.self)
    admin.write(".claude/settings.json", edited)
    admin.capture.reset()
    #expect(await admin.run(["hooks", "status", "--agent", "claude"]) == 1)
    #expect(
      admin.capture.stdout == [
        "claude: partial (\(admin.home)/.claude/settings.json)",
        "  missing: SessionEnd: \(admin.stable) session-hook session-end --agent claude (5 s, async)",
      ])
    #expect(admin.read(".claude/settings.json") == edited)
  }

  @Test func uninstallRemovesOnlyOursAndAnotherRunIsUnchanged() async throws {
    let admin = AdminHome()
    admin.populateHooks()
    let before = admin.hookFiles()
    #expect(await admin.run(["hooks", "install"]) == 0)
    admin.capture.reset()

    #expect(await admin.run(["hooks", "uninstall", "--dry-run"]) == 0)
    #expect(
      admin.capture.stdout.contains(
        "  - SessionEnd: \(admin.stable) session-hook session-end --agent claude (5 s, async)"))
    #expect(admin.commands(".claude/settings.json").contains { $0.contains("session-hook") })

    admin.capture.reset()
    #expect(await admin.run(["hooks", "uninstall"]) == 0)
    #expect(admin.capture.stdout.count == 4 && admin.capture.stdout.allSatisfy { $0.contains(": hooks removed from ") })
    for (key, relative) in [
      ("claude", ".claude/settings.json"), ("personal", ".claude_personal/settings.json"),
      ("antigravity", ".gemini/config/hooks.json"),
    ] {
      let was = before[key].flatMap { $0 }.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) }
      let now = admin.read(relative).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) }
      #expect(
        NSDictionary(dictionary: was as? [String: Any] ?? [:]).isEqual(to: now as? [String: Any] ?? [:]), "\(key)")
    }
    #expect(admin.commands(".codex/hooks.json").isEmpty)

    admin.capture.reset()
    #expect(await admin.run(["hooks", "uninstall"]) == 0)
    #expect(admin.capture.stdout.allSatisfy { $0.contains(": unchanged (no gnome hooks in ") })
  }

  @Test func oneAgentOnlyAndAProfileByPath() async throws {
    let admin = AdminHome()
    admin.populateHooks()
    #expect(await admin.run(["hooks", "install", "--agent", "claude:~/.claude_personal"]) == 0)
    #expect(admin.commands(".claude_personal/settings.json").count == 5)
    #expect(admin.read(".claude/settings.json")?.contains("session-hook") == false)
    #expect(!FileManager.default.fileExists(atPath: admin.home + "/.codex/hooks.json"))

    #expect(await admin.run(["hooks", "install", "--agent=codex"]) == 0)
    #expect(admin.commands(".codex/hooks.json").count == 4)
    #expect(admin.read(".gemini/config/hooks.json")?.contains("session-hook") == false)
  }

  @Test func aFileItWillNotEditIsRefusedUntouchedAndTheOthersStillGetTheirHooks() async throws {
    let admin = AdminHome()
    admin.populateHooks()
    admin.write(".claude_personal/settings.json", "{ not json")
    #expect(await admin.run(["hooks", "install"]) == 1)
    #expect(admin.read(".claude_personal/settings.json") == "{ not json")
    #expect(
      admin.capture.stderr == [
        "gnome-mcp: cannot parse \(admin.personal)/settings.json: not valid JSON; gnome-mcp will not edit it"
      ])
    #expect(admin.commands(".claude/settings.json").filter { $0.contains("session-hook") }.count == 5)
    #expect(admin.commands(".codex/hooks.json").count == 4)

    admin.capture.reset()
    #expect(await admin.run(["hooks", "status"]) == 1)
    #expect(
      admin.capture.stdout.contains {
        $0.hasPrefix("claude:\(admin.personal): file unreadable (") && $0.contains("not valid JSON")
      })
    admin.write(".claude_personal/settings.json", #"{"hooks":[]}"#)
    admin.capture.reset()
    #expect(await admin.run(["hooks", "install", "--dry-run"]) == 1)
    #expect(admin.capture.stderr.contains { $0.contains("`hooks` is not an object") })
    #expect(admin.read(".claude_personal/settings.json") == #"{"hooks":[]}"#)
  }

  @Test func withoutTheInstalledBinaryNothingIsWrittenAndTheDryRunSaysSo() async throws {
    let admin = AdminHome()
    admin.populateHooks()
    try FileManager.default.removeItem(atPath: admin.stable)
    let before = admin.hookFiles()
    #expect(await admin.run(["hooks", "install"]) == 1)
    #expect(admin.capture.stderr.count == 1 && admin.capture.stderr[0].contains("is not an installed gnome-mcp"))
    #expect(admin.hookFiles() == before)

    admin.capture.reset()
    #expect(await admin.run(["hooks", "install", "--dry-run"]) == 0)
    #expect(admin.capture.stderr.contains { $0.hasPrefix("# note: ") && $0.contains("gnome-mcp install") })
    #expect(admin.hookFiles() == before)
  }

  @Test func nothingToHostHooksIsAFailureThatSaysSo() async {
    let admin = AdminHome()
    for verb in ["install", "uninstall", "status"] {
      admin.capture.reset()
      #expect(await admin.run(["hooks", verb]) == 1, "\(verb)")
      #expect(admin.capture.stderr.contains { $0.contains("no agent found under") }, "\(verb)")
    }
    #expect(await admin.run(["hooks", "install", "--agent", "gemini"]) == 1)
    #expect(admin.capture.stderr.contains { $0.contains("unknown agent `gemini`") && $0.contains("antigravity") })
  }

  @Test func usageErrorsAreExitTwoAndNothingIsTouched() async {
    let admin = AdminHome()
    admin.populateHooks()
    let before = admin.hookFiles()
    for arguments in [
      ["hooks"], ["hooks", "frobnicate"], ["hooks", "--dry-run"], ["hooks", "status", "--dry-run"],
      ["hooks", "install", "--bogus"], ["hooks", "install", "--agent"], ["hooks", "install", "extra"],
      ["hooks", "uninstall", "--dry-run=yes"],
    ] {
      #expect(await admin.run(arguments) == 2, "\(arguments)")
    }
    #expect(admin.hookFiles() == before && admin.backupFiles.isEmpty)
    #expect(admin.capture.stderr.contains("gnome-mcp: hooks needs install, uninstall or status"))
    #expect(admin.capture.stderr.contains("gnome-mcp: unknown hooks command 'frobnicate'"))
  }

  @Test func theProfilesOfT3sSettingsAreInstalledWithTheT3FlagAndNamedByStatus() async throws {
    let admin = AdminHome()
    admin.write(".taskboard/bin/gnome-mcp", "#!/bin/sh\nexit 0\n", mode: 0o755)  // the stable binary, in the temp home
    admin.write(
      ".t3/userdata/settings.json",
      #"{"providerInstances":{"codex":{"driver":"codex","enabled":false},"codex_coten":{"driver":"codex","enabled":true,"config":{"homePath":"~/.codex-t3/personal-standalone"}},"antigravity":{"driver":"antigravity"}}}"#
    )
    admin.write(".codex-t3/personal-standalone/config.toml", "")
    admin.write(".t3/userdata/providers/antigravity/3fa9/state.db", "x")
    let codex = admin.home + "/.codex-t3/personal-standalone"
    let profile = admin.home + "/.t3/userdata/providers/antigravity/3fa9"

    #expect(await admin.run(["hooks", "install"]) == 0)
    let out = admin.capture.stdout
    #expect(out.count == 3)
    #expect(out[0] == "codex:\(codex): hooks installed in \(codex)/hooks.json (backup: none, the file did not exist)")
    #expect(out[1].hasPrefix("codex:\(codex): note: ") && out[1].contains("CODEX_HOME=\(codex) codex"))
    #expect(
      out[2]
        == "antigravity:\(profile): hooks installed in \(profile)/config/hooks.json (backup: none, the file did not exist)"
    )
    #expect(admin.commands(".codex-t3/personal-standalone/hooks.json").count == 4)
    #expect(
      admin.commands(".codex-t3/personal-standalone/hooks.json").allSatisfy { $0.hasSuffix(" --agent codex --t3") })
    #expect(
      admin.commands(".t3/userdata/providers/antigravity/3fa9/config/hooks.json").allSatisfy {
        $0.hasSuffix(" --agent antigravity --t3")
      })
    #expect(!FileManager.default.fileExists(atPath: admin.home + "/.codex"))
    #expect(!FileManager.default.fileExists(atPath: admin.home + "/.gemini"))

    admin.capture.reset()
    #expect(await admin.run(["hooks", "status"]) == 0)
    #expect(
      admin.capture.stdout == [
        "codex:\(codex): installed (\(codex)/hooks.json)",
        "antigravity:\(profile): installed (\(profile)/config/hooks.json)",
      ])

    // one profile by its spelling
    admin.capture.reset()
    #expect(await admin.run(["hooks", "uninstall", "--agent", "codex:~/.codex-t3/personal-standalone"]) == 0)
    #expect(admin.capture.stdout.count == 1 && admin.capture.stdout[0].hasPrefix("codex:\(codex): hooks removed from "))
    #expect(admin.commands(".codex-t3/personal-standalone/hooks.json").isEmpty)
    #expect(!admin.commands(".t3/userdata/providers/antigravity/3fa9/config/hooks.json").isEmpty)
  }

  @Test func withoutAHomeTheVerbFailsInsteadOfGuessing() async {
    let admin = AdminHome()
    var context = admin.context()
    context.home = nil
    for verb in ["install", "uninstall", "status"] {
      #expect(await admin.run(["hooks", verb], context: context) == 1, "\(verb)")
    }
    #expect(admin.capture.stderr.allSatisfy { $0.hasPrefix("gnome-mcp: neither GNOME_HOME nor HOME") })
  }

  @Test func theUsageListsTheVerb() async {
    let admin = AdminHome()
    #expect(await admin.run(["--help"]) == 0)
    let text = admin.capture.stdout.joined(separator: "\n")
    #expect(
      text.contains(
        "gnome-mcp hooks install|uninstall [--agent claude|claude:<dir>|codex|codex:<home>|antigravity|antigravity:<dir>|all]"
      )
    )
    #expect(text.contains("gnome-mcp hooks status"))
  }
}
