// Which sessions we track, and under which record key (ADR 1).
//
// A T3 Code session is one of these, and everything else is not ours (the hook does nothing):
//   - `T3CODE_THREAD_ID` in the environment (T3 Code sets it for Claude Code);
//   - the hook was installed with `--t3`: the agent's home is a profile that only T3 Code uses (a Codex home or an
//     Antigravity profile named in T3's settings), and Codex's hooks run from T3's app-server, which does not pass the
//     thread id on;
//   - a `cwd` under `<home>/.t3/worktrees/` (a provider that passes neither).
// The key is `t3:<thread id>`, else `<agent>:<session id>` (Codex `session_id`, Antigravity `conversationId`): the agent's
// own session id is stable across resumes of the same provider thread, and the thread id, when there is one, across
// provider restarts.

internal import Foundation

struct SessionIdentity: Equatable, Sendable {
  var key: String
  var threadId: String?

  static let threadEnvironmentKey = "T3CODE_THREAD_ID"

  /// nil: not a T3 Code session, or one we cannot key (no thread id and no session id). `t3Profile` is the hook's
  /// `--t3` flag: the session is T3's whatever the environment and the directory say.
  static func resolve(
    agent: SessionAgent, sessionId: String?, cwd: String?, environment: [String: String], home: String,
    t3Profile: Bool = false
  ) -> SessionIdentity? {
    resolve(
      agent: agent, sessionId: sessionId, cwd: cwd, threadId: threadId(environment: environment), home: home,
      t3Profile: t3Profile)
  }

  /// The same with the thread id already read from the hook's environment (the ingest gets it from the spool file).
  static func resolve(
    agent: SessionAgent, sessionId: String?, cwd: String?, threadId: String?, home: String, t3Profile: Bool = false
  ) -> SessionIdentity? {
    if let thread = threadId?.trimmingCharacters(in: .whitespacesAndNewlines), !thread.isEmpty {
      return SessionIdentity(key: "t3:" + thread, threadId: thread)
    }
    let underWorktrees = cwd.map { isUnderT3Worktrees($0, home: home) } ?? false
    guard t3Profile || underWorktrees, let sessionId, !sessionId.isEmpty else { return nil }
    return SessionIdentity(key: "\(agent.rawValue):\(sessionId)", threadId: nil)
  }

  /// Whether this is T3 Code's own thread (the environment names it), without needing a payload.
  static func threadId(environment: [String: String]) -> String? {
    guard let thread = environment[threadEnvironmentKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
      !thread.isEmpty
    else { return nil }
    return thread
  }

  /// `<home>/.t3/worktrees/...` (a path component boundary, not a string prefix: `.t3/worktrees-old` is not ours).
  static func isUnderT3Worktrees(_ cwd: String, home: String) -> Bool {
    guard !home.isEmpty else { return false }
    let root = (home.hasSuffix("/") ? String(home.dropLast()) : home) + "/.t3/worktrees"
    return cwd == root || cwd.hasPrefix(root + "/")
  }
}
