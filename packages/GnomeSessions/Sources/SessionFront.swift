// The front of `session-hook <event> --agent <agent>`: runs INSIDE the agent's turn, and Antigravity's hooks are
// synchronous (`PreInvocation` fires on every model call), so its synchronous work is a handful of syscalls:
//
//   off / disabled / unknown event / not a T3 Code session / a tool call that cannot mention a pull request -> return
//   otherwise: read stdin (300 ms monotonic deadline, 1 MiB), write the raw payload plus the identity of the hook's
//   environment to `<board dir>/sessions/spool/<ts>-<pid>-<rand>.json` (tmp + rename), start the detached
//   `session-hook --ingest <spool file>` and return
//
// It takes NO lock, reads NO record and NO config beyond `enabled`, runs no `gh`, git or model, prints nothing and fails
// quiet (a failure is a line in hook.log). The merge into the record, the worker and the sweep are the ingest's
// (SessionIngest), detached; everything slow is the worker's (SessionWorker).

internal import Foundation

struct FrontContext: Sendable {
  /// The hook's environment (`T3CODE_THREAD_ID`, `GNOME_SESSION_HOOK`, `TASKBOARD_FILE`, `HOME`, ...).
  var environment: [String: String]
  var home: String
  /// What the detached process is started with, as arguments after the executable (`["session-hook", "--ingest", path]`).
  var launch: @Sendable ([String]) -> Result<Void, SessionError>
  var now: @Sendable () -> Date
  /// The hook process's working directory (the agent's); tests pin it.
  var workingDirectory: @Sendable () -> String? = { FileManager.default.currentDirectoryPath }
}

enum SessionFront {
  static let environmentOff = "GNOME_SESSION_HOOK"

  /// `t3Profile`: the hook was installed with `--t3` (the agent's home is one only T3 Code uses).
  static func handle(
    kind: SessionEventKind, agent: SessionAgent, t3Profile: Bool = false, payload: () -> [UInt8],
    context: FrontContext
  ) {
    if context.environment[environmentOff] == "off" { return }
    let layout = SessionLayout(environment: context.environment)
    // Only what the reject needs: `enabled` (one small file; a bad part of it is the ingest's to report).
    guard SessionConfig.load(path: layout.configPath).config.enabled else { return }

    let threadId = SessionIdentity.threadId(environment: context.environment)
    let bytes = payload()
    guard !bytes.isEmpty else { return }
    let log = HookLog(layout: layout, now: context.now)
    // A T3 Code session is T3's by the thread environment, by `--t3`, or by a payload that names a T3 worktree; the
    // ingest decides the last one exactly (it parses the payload).
    guard t3Profile || threadId != nil || SessionSpool.mentionsWorktrees(bytes, home: context.home) else {
      if kind == .sessionStart {
        log.write(
          "not tracked: \(agent.rawValue) is not in a T3 Code session (cwd \(context.workingDirectory() ?? "?"))")
      }
      return
    }
    // An ordinary tool call returns before any file is touched.
    if kind == .tool, !SessionSpool.toolMayMentionPullRequest(bytes) { return }

    let now = context.now()
    let event = SpooledEvent(
      agent: agent, kind: kind, t3Profile: t3Profile, threadId: threadId, cwd: context.workingDirectory(),
      receivedAt: now, payload: bytes)
    let path: String
    do {
      path = try SessionSpool.write(event, layout: layout)
    } catch {
      log.write("\(kind.rawValue): cannot spool the event: \(error)")
      return
    }
    if case .failure(let error) = context.launch(["session-hook", "--ingest", path]) {
      // The spool file stays: the next sweep ingests it once it is old enough that no ingest can still be at it.
      log.write("could not start `session-hook --ingest`: \(error.message)")
    }
  }
}
