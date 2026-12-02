// `gnome-mcp hooks ...` (ADR 0005, rule N15): puts the session hooks into each agent's own hook file, so a T3 Code thread
// keeps its Gnome ticket up to date. The hook command is `<stable binary> session-hook <event> --agent <agent>` (plus
// `--t3` for a Codex home or Antigravity profile only T3 Code uses); the `session-hook` verb itself is SessionVerbs.swift.
// Like `register`, this is for the human (rule R6): it writes the agents' real config files, so tests run it against a
// temp `GNOME_HOME`.
//
// MARK: Usage
//
//   gnome-mcp hooks install   [--agent claude|claude:<dir>|codex|codex:<home>|antigravity|antigravity:<dir>|all] [--dry-run]
//   gnome-mcp hooks uninstall [--agent ...] [--dry-run]
//   gnome-mcp hooks status    [--agent ...]
//
//   Claude Code   <config dir>/settings.json   (`~/.claude`, or each `~/.claude_*` profile that `agents` lists or T3 runs)
//   Codex         <CODEX_HOME>/hooks.json      (`~/.codex`, or each `homePath` of an enabled Codex instance of T3's settings;
//                                               runs them only after the owner trusts them once: /hooks in Codex)
//   Antigravity   <profile>/config/hooks.json  (`~/.gemini`, or each private profile T3 keeps under
//                                               `~/.t3/userdata/providers/antigravity/`; the definition `gnome-session-tracking`)
//
// `--agent all` is every one of those that exists. Our entries are recognized by their exact command shape
// (`<binary> session-hook <event> --agent <agent> [--t3]`); every other entry and key is kept (deep equality is verified
// after the write), a byte backup goes to ~/.taskboard/bin/backups/<ISO>/ first, a file that is not JSON or whose `hooks`
// is not an object is refused untouched, and a second run says `unchanged` and writes nothing. `--dry-run` prints per
// file what would change (`+` an entry of ours, `-` one that goes) and writes nothing.
//
// Exit codes: 0 ok / unchanged, 1 failure (or, for `status`, anything but "installed" for some target), 2 usage.

internal import Foundation
internal import GnomeInstall

extension AdminVerbs {
  static func hooks(_ arguments: [String], _ context: AdminContext) throws -> Int32 {
    guard let verb = arguments.first, !verb.hasPrefix("--") else {
      throw UsageError(message: "hooks needs install, uninstall or status")
    }
    let rest = Array(arguments.dropFirst())
    switch verb {
    case "install": return try hooksChange(.install, rest, context)
    case "uninstall": return try hooksChange(.uninstall, rest, context)
    case "status": return try hooksStatus(rest, context)
    default: throw UsageError(message: "unknown hooks command '\(verb)'")
    }
  }

  /// `--agent` (default `all`) resolved against what exists; says so when nothing is there.
  private static func hookTargets(_ options: Options, _ registry: HookRegistry, _ context: AdminContext) throws
    -> [HookTarget]
  {
    let targets = try registry.resolve(agent: options.values["--agent"] ?? "all")
    if targets.isEmpty {
      context.err(
        "gnome-mcp: no agent found under \(registry.home) that can host hooks (looked for ~/.claude, ~/.claude_* profiles, ~/.codex, ~/.gemini, `agy` and the profiles of T3 Code's own settings)"
      )
    }
    return targets
  }

  private static func hooksChange(_ action: HookAction, _ arguments: [String], _ context: AdminContext) throws -> Int32
  {
    let options = try parse(arguments, flags: ["--dry-run"], valued: ["--agent"])
    let home = try requireHome(context)
    let registry = HookRegistry.discover(home: home, tools: context.tools)
    let targets = try hookTargets(options, registry, context)
    guard !targets.isEmpty else { return 1 }
    let dryRun = options.flags.contains("--dry-run")
    var failed = false

    for target in targets {
      let path = registry.hookFile(target)
      var changed = false
      do {
        if dryRun {
          let plan = try registry.plan(action, target)
          changed = !plan.isUnchanged
          if plan.isUnchanged {
            context.out("\(target.key): unchanged (\(path))")
          } else {
            context.out("\(target.key): \(path): would \(plan.fileExists ? "change" : "create")")
            for line in plan.changes { context.out("  \(line)") }
          }
        } else {
          switch action {
          case .install:
            switch try registry.install(target) {
            case .unchanged: context.out("\(target.key): unchanged (\(path))")
            case .changed(let backup, _):
              changed = true
              context.out(
                "\(target.key): hooks installed in \(path) (backup: \(backup ?? "none, the file did not exist"))")
            }
          case .uninstall:
            switch try registry.uninstall(target) {
            case .unchanged: context.out("\(target.key): unchanged (no gnome hooks in \(path))")
            case .changed(let backup, _):
              context.out(
                "\(target.key): hooks removed from \(path) (backup: \(backup ?? "none, the file did not exist"))")
            }
          }
        }
        // what the human still has to do (Codex: trust the new hooks once); not repeated on a run that changed nothing
        if changed, action == .install, let notice = target.installNotice {
          context.out("\(target.key): note: \(notice)")
        }
      } catch {
        context.err("gnome-mcp: \(error)")
        failed = true
        // the lock and the binary are shared by every target: the next one would fail the same way
        if case InstallError.lockBusy = error { break }
        if case InstallError.notInstalled = error { break }
      }
    }
    if dryRun, action == .install, !FileManager.default.isExecutableFile(atPath: registry.layout.stableBinary) {
      context.err(
        "# note: \(registry.layout.stableBinary) is not installed; `hooks install` would refuse (run `gnome-mcp install` first)"
      )
    }
    return failed ? 1 : 0
  }

  private static func hooksStatus(_ arguments: [String], _ context: AdminContext) throws -> Int32 {
    let options = try parse(arguments, flags: [], valued: ["--agent"])
    let home = try requireHome(context)
    let registry = HookRegistry.discover(home: home, tools: context.tools)
    let targets = try hookTargets(options, registry, context)
    guard !targets.isEmpty else { return 1 }
    var allInstalled = true

    for target in targets {
      let path = registry.hookFile(target)
      switch registry.status(target) {
      case .installed:
        context.out("\(target.key): installed (\(path))")
      case .partial(let missing, let outdated):
        allInstalled = false
        context.out("\(target.key): partial (\(path))")
        for line in missing { context.out("  missing: \(line)") }
        for line in outdated { context.out("  outdated: \(line)") }
      case .notInstalled:
        allInstalled = false
        context.out("\(target.key): not installed (\(path))")
      case .unreadable(let reason):
        allInstalled = false
        context.out("\(target.key): file unreadable (\(reason))")
      }
    }
    return allInstalled ? 0 : 1
  }
}
