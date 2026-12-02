// The admin verbs of `gnome-mcp`: everything except the stdio server. Hand-rolled argument parsing (no
// ArgumentParser in the binary agents spawn), every verb takes `home:` and writes through an output sink, so tests run
// them against a temp home and fake agent CLIs and read what they printed (rules R6, N3).
//
// MARK: Usage
//
//   gnome-mcp --version                                   prints MCPVersion.current (the product version, NOT the wire 0.2.0)
//   gnome-mcp install [--if-newer] [--binary <path>]      copy to ~/.taskboard/bin/versions/<sha12>/, verify, flip the symlink
//   gnome-mcp register [--agent claude|claude:<dir>|codex|all] [--dry-run] [--force]
//   gnome-mcp unregister --restore [--agent ...] [--dry-run]
//   gnome-mcp doctor [--json] [--shadow] [--agent ...]
//   gnome-mcp agents                                      the discovered agent keys, one per line, in cut-over order (read-only)
//   gnome-mcp rollback [--to <sha12>]
//   gnome-mcp hooks install|uninstall|status [--agent ...] [--dry-run]   session hooks in each agent's hook file (HookVerbs.swift)
//   gnome-mcp app-update check [--json] [--repo <owner/name>]          latest GitHub release vs this binary's version
//   gnome-mcp app-update fetch --to <dir> [--version <x.y.z>] [--repo ...]   download + verify + unpack; prints the bundle path
//   gnome-mcp app-update apply --staged <app> --target <app> [--wait-pid <pid>] [--relaunch] [--wait-timeout <s>]
//   gnome-mcp session-hook <event> --agent <agent> | --worker <key> | --sweep | link|unlink|ignore|status   (SessionVerbs.swift)
//
// Exit codes: 0 ok / unchanged, 1 failure, 2 usage. `--dry-run` prints ONLY the commands to stdout (copy-pasteable,
// exactly as docs/MIGRATION.md Phase 3 has them) and its commentary to stderr.
//
// Home is `$GNOME_HOME` (tests, rehearsals), else `$HOME`. If neither is set the verb fails: nothing guesses a user.

internal import Foundation
internal import GnomeInstall

/// What a verb needs from its surroundings.
struct AdminContext: Sendable {
  /// The home directory every path derives from; nil when the process has none (verbs that need it fail).
  var home: String?
  /// The running binary: the default source of `install`.
  var executable: String
  /// The agents' CLIs; nil = look them up (PATH, ~/.local/bin, /opt/homebrew/bin, /usr/local/bin).
  var tools: AgentTools?
  /// The reference server argv for `doctor --shadow`; nil = `node <data dir>/mcp-server.mjs`.
  var referenceServer: [String]?
  /// One call per line (the newline is added by the sink).
  var out: @Sendable (String) -> Void
  var err: @Sendable (String) -> Void
  /// The process environment (`GNOME_UPDATE_REPOSITORY`, `PATH` for `gh`); empty in tests unless they set it.
  var environment: [String: String] = [:]
  /// Where `app-update` looks for `gh` before `$PATH`; nil = `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`.
  var updateToolDirectories: [String]?

  static func process(executable: String, environment: [String: String]) -> AdminContext {
    let home =
      environment["GNOME_HOME"].flatMap { $0.isEmpty ? nil : $0 }
      ?? environment["HOME"].flatMap { $0.isEmpty ? nil : $0 }
    let running = Bundle.main.executablePath ?? executable
    return AdminContext(
      home: home, executable: URL(fileURLWithPath: running).resolvingSymlinksInPath().path, tools: nil,
      referenceServer: nil,
      out: { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) },
      err: { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }, environment: environment)
  }
}

struct UsageError: Error {
  let message: String
}

enum AdminVerbs {
  /// SHA-256 of the canonical (`JSON.stringify`, compact) `result` of `tools/list`: the one place this constant
  /// lives. Computed from `conformance/goldens/01-initialize-and-protocol.out.jsonl`; a test recomputes it from that
  /// file, so a refresh of the oracle (R15) that changes a tool fails here until this is updated in the same PR.
  static let goldenToolsListSHA256 = "3f80353e896e8423f9d555ff369625c53567d26b0e0d9c85ff3a796ca7215f2c"

  static let usage = """
    usage: gnome-mcp [--version]
           gnome-mcp install [--if-newer] [--binary <path>]
           gnome-mcp register [--agent claude|claude:<dir>|codex|all] [--dry-run] [--force]
           gnome-mcp unregister --restore [--agent claude|claude:<dir>|codex|all] [--dry-run]
           gnome-mcp doctor [--json] [--shadow] [--agent claude|claude:<dir>|codex|all]
           gnome-mcp agents
           gnome-mcp rollback [--to <sha12>]
           gnome-mcp hooks install|uninstall [--agent claude|claude:<dir>|codex|codex:<home>|antigravity|antigravity:<dir>|all] [--dry-run]
           gnome-mcp hooks status [--agent claude|claude:<dir>|codex|codex:<home>|antigravity|antigravity:<dir>|all]
           gnome-mcp app-update check [--json] [--repo <owner/name>]
           gnome-mcp app-update fetch --to <dir> [--version <x.y.z>] [--repo <owner/name>]
           gnome-mcp app-update apply --staged <app> --target <app> [--wait-pid <pid>] [--relaunch] [--wait-timeout <seconds>]
    With no arguments gnome-mcp is the stdio MCP server `taskboard` (what agents run).
    """

  /// `arguments` are the command-line arguments after the program name (at least one).
  static func run(_ arguments: [String], context: AdminContext) async -> Int32 {
    guard let verb = arguments.first else {
      context.err(usage)
      return 2
    }
    let rest = Array(arguments.dropFirst())
    do {
      switch verb {
      case "--version", "-v", "version":
        try parse(rest, flags: [], valued: [])
        context.out(MCPVersion.current.description)
        return 0
      case "--help", "-h", "help":
        context.out(usage)
        return 0
      case "install": return try install(rest, context)
      case "register": return try register(rest, context)
      case "unregister": return try unregister(rest, context)
      case "doctor": return try await doctor(rest, context)
      case "agents": return try agents(rest, context)
      case "rollback": return try rollback(rest, context)
      case "hooks": return try hooks(rest, context)
      case "app-update": return try appUpdate(rest, context)
      case "session-hook": return await sessionHook(rest, context)
      default: throw UsageError(message: "unknown command '\(verb)'")
      }
    } catch let error as UsageError {
      context.err("gnome-mcp: \(error.message)")
      context.err(usage)
      return 2
    } catch {
      context.err("gnome-mcp: \(error)")
      return 1
    }
  }

  // MARK: parsing

  struct Options {
    var flags: Set<String> = []
    var values: [String: String] = [:]
  }

  /// `--flag`, `--option value` and `--option=value`; anything else is a usage error.
  @discardableResult
  static func parse(_ arguments: [String], flags: Set<String>, valued: Set<String>) throws(UsageError) -> Options {
    var options = Options()
    var index = 0
    while index < arguments.count {
      let argument = arguments[index]
      index += 1
      guard argument.hasPrefix("--") else { throw UsageError(message: "unexpected argument '\(argument)'") }
      let name: String
      var inline: String?
      if let equals = argument.firstIndex(of: "=") {
        name = String(argument[..<equals])
        inline = String(argument[argument.index(after: equals)...])
      } else {
        name = argument
      }
      if flags.contains(name) {
        guard inline == nil else { throw UsageError(message: "\(name) takes no value") }
        options.flags.insert(name)
      } else if valued.contains(name) {
        if let inline {
          options.values[name] = inline
        } else {
          guard index < arguments.count, !arguments[index].hasPrefix("--") else {
            throw UsageError(message: "\(name) needs a value")
          }
          options.values[name] = arguments[index]
          index += 1
        }
      } else {
        throw UsageError(message: "unknown option '\(name)'")
      }
    }
    return options
  }

  static func requireHome(_ context: AdminContext) throws -> String {
    guard let home = context.home else {
      throw InstallError.io("neither GNOME_HOME nor HOME is set; cannot tell whose ~/.taskboard to use")
    }
    return home
  }

  private static func registry(_ context: AdminContext, home: String) -> AgentRegistry {
    AgentRegistry.discover(home: home, tools: context.tools)
  }

  // MARK: install / rollback

  private static func install(_ arguments: [String], _ context: AdminContext) throws -> Int32 {
    let options = try parse(arguments, flags: ["--if-newer"], valued: ["--binary"])
    let home = try requireHome(context)
    let layout = InstallLayout.standard(home: home)
    let binary = options.values["--binary"].map(absolute) ?? context.executable
    let policy: InstallPolicy = options.flags.contains("--if-newer") ? .onlyIfNewer : .always
    switch try Installer(layout: layout).install(binaryPath: binary, version: .current, policy: policy) {
    case .installed(let sha12):
      context.out("installed gnome-mcp \(MCPVersion.current) (\(sha12)) at \(layout.stableBinary)")
    case .unchanged:
      context.out("unchanged: \(layout.stableBinary) already runs this build")
    case .refusedDowngrade(let installed):
      context.out("refused: version \(installed) is installed and this is \(MCPVersion.current) (--if-newer)")
    case .notNewer(let installed):
      context.out("unchanged: version \(installed) is installed and this build is not newer (--if-newer)")
    case .pinnedByRollback(let installed):
      context.out(
        "skipped: rolled back to version \(installed) (--if-newer); run `gnome-mcp install` without it to leave the rollback"
      )
    }
    return 0
  }

  private static func rollback(_ arguments: [String], _ context: AdminContext) throws -> Int32 {
    let options = try parse(arguments, flags: [], valued: ["--to"])
    let layout = InstallLayout.standard(home: try requireHome(context))
    let sha12 = try Installer(layout: layout).rollback(to: options.values["--to"])
    context.out("rolled back: \(layout.stableBinary) now runs \(sha12)")
    return 0
  }

  static func absolute(_ path: String) -> String {
    URL(fileURLWithPath: path).standardizedFileURL.path
  }

  // MARK: agents

  /// Read-only: the `--agent` key of every discovered target, one per line, in cut-over order. The migration script
  /// derives its list from this, so it can never differ from what `register --agent all` touches.
  private static func agents(_ arguments: [String], _ context: AdminContext) throws -> Int32 {
    try parse(arguments, flags: [], valued: [])
    let home = try requireHome(context)
    let targets = registry(context, home: home).targets
    if targets.isEmpty {
      context.err("gnome-mcp: no agent configuration found under \(home)")
      return 1
    }
    for target in targets { context.out(target.key) }
    return 0
  }

  // MARK: register / unregister

  private static func register(_ arguments: [String], _ context: AdminContext) throws -> Int32 {
    let options = try parse(arguments, flags: ["--dry-run", "--force"], valued: ["--agent"])
    let home = try requireHome(context)
    let registry = registry(context, home: home)
    let targets = try targets(options, registry, context, home: home)
    guard !targets.isEmpty else { return 1 }
    let command = registry.layout.stableBinary
    let force = options.flags.contains("--force")
    var failed = false

    for target in targets {
      if options.flags.contains("--dry-run") {
        do {
          switch try registry.status(target) {
          case .native(let entry) where entry.command == command:
            context.err("# \(target.key): unchanged (already \(command))")
            continue
          case .other(let entry) where !force:
            context.err(
              "# \(target.key): has a custom entry (\(entry.commandLine)); register would refuse without --force")
            failed = true
            continue
          case let status:
            context.err(
              "# \(target.key): \(describe(status)) -> \(command) (config backup first, previous entry recorded)")
          }
        } catch {
          context.err("# \(target.key): \(error)")
          failed = true
          continue
        }
        for line in registry.registrationPlan(for: target, command: command).lines { context.out(line) }
        continue
      }
      do {
        switch try registry.register(target, command: command, force: force) {
        case .unchanged: context.out("\(target.key): unchanged")
        case .changed(let backup):
          context.out("\(target.key): registered (config backup: \(backup ?? "none, no config existed"))")
        }
      } catch {
        context.err("gnome-mcp: \(error)")
        return 1  // one agent at a time: stop at the first failure
      }
    }
    return failed ? 1 : 0
  }

  private static func unregister(_ arguments: [String], _ context: AdminContext) throws -> Int32 {
    let options = try parse(arguments, flags: ["--restore", "--dry-run"], valued: ["--agent"])
    guard options.flags.contains("--restore") else {
      throw UsageError(message: "unregister needs --restore (it puts the recorded previous entry back)")
    }
    let home = try requireHome(context)
    let registry = registry(context, home: home)
    let targets = try targets(options, registry, context, home: home)
    guard !targets.isEmpty else { return 1 }
    let everyAgent = (options.values["--agent"] ?? "all") == "all"
    var failed = false

    for target in targets {
      do {
        if options.flags.contains("--dry-run") {
          context.err("# \(target.key): restore the recorded previous entry")
          for line in try registry.restorePlan(for: target).lines { context.out(line) }
        } else {
          switch try registry.restorePrevious(target) {
          case .unchanged: context.out("\(target.key): unchanged (already the recorded entry)")
          case .changed(let backup): context.out("\(target.key): restored (config backup: \(backup ?? "none"))")
          }
        }
      } catch InstallError.nothingRecorded(let agent) where everyAgent {
        context.err("# \(agent): nothing recorded (gnome-mcp never registered it); skipped")
      } catch {
        context.err("gnome-mcp: \(error)")
        failed = true
        if !options.flags.contains("--dry-run") { return 1 }
      }
    }
    return failed ? 1 : 0
  }

  /// `--agent` (default `all`) resolved against what exists; says so when nothing is there.
  private static func targets(_ options: Options, _ registry: AgentRegistry, _ context: AdminContext, home: String)
    throws
    -> [AgentTarget]
  {
    let targets = try registry.resolve(agent: options.values["--agent"] ?? "all")
    if targets.isEmpty { context.err("gnome-mcp: no agent configuration found under \(home)") }
    return targets
  }

  private static func describe(_ status: RegistrationStatus) -> String {
    switch status {
    case .notRegistered: "not registered"
    case .legacyNode(let entry): "legacy node server (\(entry.commandLine))"
    case .native(let entry): "gnome-mcp at \(entry.command)"
    case .other(let entry): "custom entry (\(entry.commandLine))"
    }
  }

  // MARK: doctor

  private static func doctor(_ arguments: [String], _ context: AdminContext) async throws -> Int32 {
    let options = try parse(arguments, flags: ["--json", "--shadow"], valued: ["--agent"])
    let home = try requireHome(context)
    let layout = InstallLayout.standard(home: home)
    let report: DoctorReport
    if options.flags.contains("--shadow") {
      guard options.values["--agent"] == nil else {
        throw UsageError(message: "--agent does not apply to --shadow (it compares the reference with gnome-mcp)")
      }
      let reference =
        context.referenceServer ?? [
          ToolLookup.find("node", home: home) ?? "node", layout.dataDirectory + "/mcp-server.mjs",
        ]
      report = await Doctor.shadow(layout: layout, liveDirectory: layout.dataDirectory, referenceServer: reference)
    } else {
      var registry = registry(context, home: home)
      let spec = options.values["--agent"]
      if let spec { registry = registry.restricting(to: try registry.resolve(agent: spec)) }
      // `--agent X` is about X alone; the machine-wide checks run once, without it (docs/MIGRATION.md Phase 3)
      report = await Doctor.run(
        layout: layout, registry: registry, goldenToolsSHA256: goldenToolsListSHA256, includeGlobalChecks: spec == nil)
    }
    context.out(options.flags.contains("--json") ? report.json : report.text)
    return report.passed ? 0 : 1
  }
}
