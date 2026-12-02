// `gnome-mcp session-hook ...` (ADR 0005): T3 Code sessions keep their Gnome ticket up to date. Every agent's hook file
// runs the first form; the others are the detached worker and the verbs for people (and for an agent that is asked).
//
// MARK: Usage
//
//   gnome-mcp session-hook <session-start|prompt|tool|stop|session-end> --agent <claude|codex|antigravity> [--t3]
//       The FRONT. Reads the agent's JSON payload on stdin (capped at 1 MiB, 300 ms), writes it with the identity of its
//       environment to `<board dir>/sessions/spool/` and starts `--ingest` detached: no lock, no record, no `gh`. ALWAYS
//       exits 0 and prints NOTHING: it runs inside the agent's turn (Antigravity's hooks are synchronous) and must never
//       add output the agent reads as context. Does nothing when `GNOME_SESSION_HOOK=off`, when
//       `<board dir>/sessions/config.json` says `"enabled": false`, or outside a T3 Code session. `--t3` marks the
//       session as T3's (the hook sits in an agent home only T3 Code uses; `hooks install` writes it there).
//   gnome-mcp session-hook --ingest <spool file>   the detached half of the front: merges the spooled event into the
//                                               thread's record and starts the worker (and the sweep when it is due)
//   gnome-mcp session-hook --worker <key>       the detached worker: classifier, `gh`, board writes (key: `t3:<thread id>`)
//   gnome-mcp session-hook --sweep [--force]    pull requests of finished sessions (10 minute throttle across all sessions);
//                                               also what the launchd agent `dev.gnome.session-sweep` runs every 15 minutes
//   gnome-mcp session-hook link TB-<n> [--key <key>]   tie this T3 thread to a ticket (T3CODE_THREAD_ID, or --key)
//   gnome-mcp session-hook unlink [--key <key>]        forget the decision; the next prompt is classified again
//   gnome-mcp session-hook ignore [--key <key>]        never do anything for this thread
//   gnome-mcp session-hook status [--json]             the session records, read-only
//
// The board is `TASKBOARD_FILE` (the dev board) or the owner's data directory; the records live in `<board dir>/sessions`.
// Spawning, `gh`, git, the classifier and every record write are GnomeSessions'; this file only parses arguments.

internal import Foundation
internal import GnomeSessions

extension AdminVerbs {
  static let sessionHookUsage = """
    usage: gnome-mcp session-hook <session-start|prompt|tool|stop|session-end> --agent <claude|codex|antigravity> [--t3]
           gnome-mcp session-hook --ingest <spool file>
           gnome-mcp session-hook --worker <key>
           gnome-mcp session-hook --sweep [--force]
           gnome-mcp session-hook link TB-<n> [--key <key>]
           gnome-mcp session-hook unlink [--key <key>]
           gnome-mcp session-hook ignore [--key <key>]
           gnome-mcp session-hook status [--json]
    """

  private static let sessionEvents: Set<String> = ["session-start", "prompt", "tool", "stop", "session-end"]

  /// `stdin`, `launcher` and `toolDirectories` are for tests: the descriptor the payload is read from, the detached spawn,
  /// and the places `gh` / `git` / the classifier are looked up.
  static func sessionHook(
    _ arguments: [String], _ context: AdminContext, stdin: Int32 = 0,
    launcher: (@Sendable ([String]) -> Void)? = nil, toolDirectories: [String]? = nil
  ) async -> Int32 {
    guard let first = arguments.first else {
      context.err(sessionHookUsage)
      return 2
    }
    let rest = Array(arguments.dropFirst())
    let hook = SessionHookContext(
      environment: context.environment, home: context.home ?? "", executable: context.executable,
      toolDirectories: toolDirectories, launcher: launcher)

    if sessionEvents.contains(first) {
      // The front: whatever happens, exit 0 and say nothing.
      SessionHooks.front(
        event: first, agent: sessionOption("--agent", in: rest) ?? "", t3: rest.contains("--t3"), stdin: stdin,
        context: hook)
      return 0
    }
    if first == "--ingest" || first.hasPrefix("--ingest=") {
      let path = first.hasPrefix("--ingest=") ? String(first.dropFirst("--ingest=".count)) : rest.first
      guard let path, !path.isEmpty else { return sessionUsageError("--ingest needs a spool file", context) }
      return SessionHooks.ingest(path: path, context: hook)
    }
    if first == "--worker" || first.hasPrefix("--worker=") {
      let key = first.hasPrefix("--worker=") ? String(first.dropFirst("--worker=".count)) : rest.first
      guard let key, !key.isEmpty else { return sessionUsageError("--worker needs a record key", context) }
      return await SessionHooks.worker(key: key, context: hook)
    }
    switch first {
    case "--sweep":
      guard Set(rest).isSubset(of: ["--force"]) else { return sessionUsageError("unknown option for --sweep", context) }
      return await SessionHooks.sweep(force: rest.contains("--force"), context: hook)
    case "link":
      guard let id = rest.first, !id.hasPrefix("--") else {
        return sessionUsageError("link needs a ticket id (TB-<n>)", context)
      }
      let result = await SessionHooks.link(
        taskID: id, key: sessionOption("--key", in: Array(rest.dropFirst())), context: hook)
      return sessionReport(result, context)
    case "unlink":
      return sessionReport(SessionHooks.forgetLink(key: sessionOption("--key", in: rest), context: hook), context)
    case "ignore":
      return sessionReport(SessionHooks.ignore(key: sessionOption("--key", in: rest), context: hook), context)
    case "status":
      return sessionReport(SessionHooks.status(json: rest.contains("--json"), context: hook), context)
    case "--help", "-h", "help":
      context.out(sessionHookUsage)
      return 0
    default:
      return sessionUsageError("unknown session-hook command '\(first)'", context)
    }
  }

  /// The value of `--name value` or `--name=value`.
  private static func sessionOption(_ name: String, in arguments: [String]) -> String? {
    for (index, argument) in arguments.enumerated() {
      if argument == name { return index + 1 < arguments.count ? arguments[index + 1] : nil }
      if argument.hasPrefix(name + "=") { return String(argument.dropFirst(name.count + 1)) }
    }
    return nil
  }

  private static func sessionReport(_ result: SessionCommandResult, _ context: AdminContext) -> Int32 {
    for line in result.lines { context.out(line) }
    for line in result.errors { context.err("gnome-mcp: \(line)") }
    return result.status
  }

  private static func sessionUsageError(_ message: String, _ context: AdminContext) -> Int32 {
    context.err("gnome-mcp: \(message)")
    context.err(sessionHookUsage)
    return 2
  }
}
