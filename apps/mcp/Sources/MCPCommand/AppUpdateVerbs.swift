// `gnome-mcp app-update ...` (ADR 0003): the debug / CI verbs and the swap step of the in-app updater. No UI, so the whole
// path (check, fetch, apply) can be driven and tested from a terminal.
//
// MARK: Usage
//
//   gnome-mcp app-update check [--json] [--repo <owner/name>]
//       latest GitHub release vs this binary's version. `--json`: {"current","available","latest","tag","published","notes",
//       "assets"} or {"error":{"code","message"}}. Exit 0 whether or not an update exists, 1 when it could not be checked.
//   gnome-mcp app-update fetch --to <dir> [--version <x.y.z>] [--repo <owner/name>]
//       download (gh release download), verify (SHA-256, codesign, embedded helper) and unpack the latest (or the given)
//       release into <dir>; prints <dir>/Gnome.app. Applies to any release, newer or not (first install, debugging).
//   gnome-mcp app-update apply --staged <Gnome.app> --target <Gnome.app> [--wait-pid <pid>] [--relaunch] [--wait-timeout <s>]
//       what the app starts, detached, from the NEW bundle after it quits: wait for the pid, move the target aside, move the
//       staged bundle in, open it, remove the old one; any failure puts the old bundle back (and reopens it).
//
// The repository is `--repo`, else $GNOME_UPDATE_REPOSITORY, else taisei1989/gnome. `gh` is the transport.
// It is looked up in ~/.local/bin, /opt/homebrew/bin, /usr/local/bin and $PATH. Every step is logged to
// ~/Library/Logs/Gnome/update.log. Tests point all of this at a temp home and a fake `gh` (`AdminContext.updateToolDirectories`).

internal import Foundation
internal import GnomeInstall

extension AdminVerbs {
  static func appUpdate(_ arguments: [String], _ context: AdminContext) throws -> Int32 {
    guard let verb = arguments.first, !verb.hasPrefix("--") else {
      throw UsageError(message: "app-update needs check, fetch or apply")
    }
    let rest = Array(arguments.dropFirst())
    switch verb {
    case "check": return try appUpdateCheck(rest, context)
    case "fetch": return try appUpdateFetch(rest, context)
    case "apply": return try appUpdateApply(rest, context)
    default: throw UsageError(message: "unknown app-update command '\(verb)'")
    }
  }

  private static func updater(_ options: Options, _ context: AdminContext) throws -> AppUpdater {
    let home = try requireHome(context)
    let configured = context.environment["GNOME_UPDATE_REPOSITORY"].flatMap { $0.isEmpty ? nil : $0 }
    var configuration = UpdateConfiguration.standard(
      home: home, repository: options.values["--repo"] ?? configured ?? UpdateConfiguration.defaultRepository,
      environment: context.environment)
    if let directories = context.updateToolDirectories { configuration.toolDirectories = directories }
    return AppUpdater(configuration)
  }

  private static func appUpdateCheck(_ arguments: [String], _ context: AdminContext) throws -> Int32 {
    let options = try parse(arguments, flags: ["--json"], valued: ["--repo"])
    let updater = try updater(options, context)
    let json = options.flags.contains("--json")
    do {
      let result = try updater.check(current: .current)
      if json {
        context.out(result.json(current: .current))
      } else {
        for line in result.lines(current: .current) { context.out(line) }
      }
      return 0
    } catch {
      if json {
        context.out(error.json)
      } else {
        context.err("gnome-mcp: \(error)")
      }
      return 1
    }
  }

  private static func appUpdateFetch(_ arguments: [String], _ context: AdminContext) throws -> Int32 {
    let options = try parse(arguments, flags: [], valued: ["--to", "--version", "--repo"])
    guard let destination = options.values["--to"] else {
      throw UsageError(message: "app-update fetch needs --to <dir>")
    }
    var wanted: MCPVersion?
    if let text = options.values["--version"] {
      guard let version = MCPVersion(text) else {
        throw UsageError(message: "--version takes x.y.z, not '\(text)'")
      }
      wanted = version
    }
    let updater = try updater(options, context)
    do {
      let offer: UpdateOffer
      if let wanted {
        offer = try updater.offer(version: wanted)
      } else if let latest = try updater.latestOffer() {
        offer = latest
      } else {
        throw UpdateError(.noRelease, "the latest release is a draft, a pre-release or has no vX.Y.Z tag")
      }
      let staged = try updater.fetch(offer, into: absolute(destination))
      context.err("fetched \(offer.tag) and verified it (SHA-256, codesign, embedded gnome-mcp \(staged.version))")
      context.out(staged.bundlePath)
      return 0
    } catch {
      context.err("gnome-mcp: \(error)")
      return 1
    }
  }

  private static func appUpdateApply(_ arguments: [String], _ context: AdminContext) throws -> Int32 {
    let options = try parse(
      arguments, flags: ["--relaunch"], valued: ["--staged", "--target", "--wait-pid", "--wait-timeout", "--repo"])
    guard let staged = options.values["--staged"], let target = options.values["--target"] else {
      throw UsageError(message: "app-update apply needs --staged <Gnome.app> and --target <Gnome.app>")
    }
    var pid: Int32?
    if let text = options.values["--wait-pid"] {
      guard let value = Int32(text), value >= 0 else {
        throw UsageError(message: "--wait-pid takes a pid, not '\(text)'")
      }
      pid = value
    }
    let updater = try updater(options, context)
    var configuration = updater.configuration
    if let text = options.values["--wait-timeout"] {
      guard let seconds = Double(text), seconds >= 0 else {
        throw UsageError(message: "--wait-timeout takes seconds, not '\(text)'")
      }
      configuration.timeouts.quit = seconds
    }
    do {
      let outcome = try AppUpdater(configuration).apply(
        ApplyRequest(
          staged: absolute(staged), target: absolute(target), waitPID: pid,
          relaunch: options.flags.contains("--relaunch")))
      let was = outcome.replacedVersion.map { " (was \($0))" } ?? " (fresh install)"
      context.out("installed \(outcome.installedVersion ?? "unknown") at \(absolute(target))\(was)")
      return 0
    } catch {
      context.err("gnome-mcp: \(error)")
      return 1
    }
  }
}
