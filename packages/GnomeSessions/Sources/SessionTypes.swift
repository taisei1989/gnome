// GnomeSessions: T3 Code sessions keep their Gnome ticket up to date (ADR 0005).
// Owns: hook payload normalization (Claude Code, Codex, Antigravity), the per-thread session record store beside the
// board, the pure planner (record + board + observation -> board commands + record update), the classifier / `gh` /
// git probes, the detached worker spawn, the hook log and the automation report.
// Does NOT own: the board protocol (TaskboardStore: every board change is `TaskboardStore.apply(BoardCommand)`, R1),
// the verb's argument parsing (MCPCommand `session-hook`), the hook files of the agents (GnomeInstall).
//
// MARK: Usage
//
//   // gnome-mcp session-hook prompt --agent claude   (the front: milliseconds, never blocks the agent)
//   SessionHooks.front(event: "prompt", agent: "claude", stdin: 0, context: context)
//   // gnome-mcp session-hook --worker t3:<thread id>  (detached: classifier, gh, board writes)
//   _ = await SessionHooks.worker(key: key, context: context)
//   // gnome-mcp session-hook --sweep                   (merges after the session is over)
//   _ = await SessionHooks.sweep(force: false, context: context)

internal import Foundation

/// The three agents whose hooks feed us (ADR 0005 context table).
enum SessionAgent: String, Codable, CaseIterable, Sendable {
  case claude
  case codex
  case antigravity
}

/// The hook events, as the `session-hook <event>` argument spells them.
enum SessionEventKind: String, CaseIterable, Sendable {
  case sessionStart = "session-start"
  case prompt
  case tool
  case stop
  case sessionEnd = "session-end"
}

/// Why something in this module failed. The message is what `hook.log` records.
struct SessionError: Error, CustomStringConvertible, Sendable, Equatable {
  let message: String
  init(_ message: String) { self.message = message }
  var description: String { message }
}

/// Tunable numbers of the ADR, in one place.
enum SessionLimits {
  /// stdin of a hook, capped (ADR 1.2).
  static let stdinBytes = 1 << 20
  /// How long the front waits for the agent to finish writing its payload (a monotonic deadline). The front runs inside
  /// the agent's turn (Antigravity's hooks are synchronous and `PreInvocation` fires on every model call).
  static let stdinSeconds = 0.3
  /// A spool file this old was not ingested by the process that was started for it: the sweep ingests it (until
  /// `spoolDropAfter`, then it is dropped).
  static let spoolStaleAfter: TimeInterval = 3600
  static let spoolDropAfter: TimeInterval = 24 * 3600
  /// The detached ingest may wait for the record's lock this long (the front itself never takes it).
  static let ingestLockTimeout = 5.0
  /// The prompt kept for the classifier and the record (ADR 2.4: the first 4000 characters).
  static let promptCharacters = 4000
  /// A prompt quoted in a comment or description.
  static let quotedPromptCharacters = 400
  static let descriptionPromptCharacters = 1500
  /// Prompts per record that may be classified (ADR 2: "up to three prompts per record").
  static let maxClassifierAttempts = 3
  /// A PR check on `stop` happens at most this often per record (ADR 3).
  static let prCheckInterval: TimeInterval = 120
  /// `--sweep` at most this often across all sessions (ADR 3).
  static let sweepInterval: TimeInterval = 600
  /// Records untouched this long are pruned (ADR 3), unless a pull request of theirs is still open or a draft.
  static let pruneAfter: TimeInterval = 30 * 24 * 3600
  /// The sweep looks for a pull request, by repository and branch, of a linked record that has none yet and was active
  /// within this long (a PR opened after the last `stop`, or from the T3 UI).
  static let discoveryWindow: TimeInterval = 14 * 24 * 3600
  /// Gnome's Run dialog starts the T3 thread first and records the `run` right after: the worker waits this long, once,
  /// before it spends a classifier call on a thread whose ticket may be about to appear.
  static let runDialogGrace: TimeInterval = 8
  /// `runs-v1.jsonl` is cut back to its last `runsKeepLines` lines once it passes `runsRotateBytes`.
  static let runsRotateBytes = 1 << 20
  static let runsKeepLines = 2000
  static let classifierTimeout: TimeInterval = 90
  static let ghTimeout: TimeInterval = 20
  static let gitTimeout: TimeInterval = 5
  /// `hook.log` is rotated past this size.
  static let logRotateBytes = 1 << 20
  /// The record lock the front takes: short, so a stuck holder cannot slow an agent turn.
  static let frontLockTimeout = 0.5
  /// Open tasks shown to the classifier.
  static let classifierTaskLimit = 200
  static let classifierDescriptionCharacters = 160
}
