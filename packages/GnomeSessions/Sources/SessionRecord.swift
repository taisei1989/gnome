// One record per T3 thread (`<board dir>/sessions/<key>.json`): what the hooks saw and what the worker decided, so
// the worker acts on CHANGES (edges) it observes and an owner who moves a ticket by hand is not fought (ADR 3).

internal import Foundation

/// The ticket this session is tied to.
struct SessionLink: Codable, Equatable, Sendable {
  enum Via: String, Codable, Sendable {
    /// A task's timeline has a `run` with this thread id (started from Gnome's Run dialog).
    case run
    /// The prompt or the branch names exactly one open `TB-n`.
    case mention
    /// A task already carries this session's `source` (a worker that died after creating it).
    case source
    /// The classifier chose an existing task.
    case classifier
    /// The classifier asked for a new task and the worker created it.
    case created
    /// `session-hook link TB-n`.
    case manual
  }

  var taskId: String
  var via: Via
  /// False until the "linked" board change (move to In Progress, the comment) has been made.
  var applied: Bool
}

/// A pull request as `gh pr view` reports it, reduced to what the planner needs.
enum PullRequestState: String, Codable, Sendable {
  case draft
  case open
  case merged
  case closed

  var isOpen: Bool { self == .draft || self == .open }
}

struct TrackedPullRequest: Codable, Equatable, Sendable {
  var url: String
  var number: Int
  var state: PullRequestState
  var title: String
}

/// What a hook or the sweep asked the worker to look at, kept in the record until the worker has ANSWERED it, so a worker
/// that finds another one running leaves the kind behind (not just "something is dirty"):
///   `classify`        an unlinked prompt waits for the classifier
///   `probeBranch`     look for the session's pull requests by repository and branch
///   `recheckByURL`    look at the tracked open pull requests and the candidate URLs one by one, by URL
enum WorkRequest: String, Codable, CaseIterable, Sendable {
  case classify
  case probeBranch
  case recheckByURL

  var isPullRequestCheck: Bool { self != .classify }
}

struct SessionRecord: Codable, Equatable, Sendable {
  static let currentVersion = 1

  var v = SessionRecord.currentVersion
  /// `t3:<thread id>`, else `<agent>:<session id>`.
  var key: String
  /// `claude`, `codex`, `antigravity`, or `manual` (a record made by `session-hook link`).
  var agent: String
  var sessionId: String?
  var threadId: String?
  var cwd: String?
  /// `owner/name`, from the worker's `git`; nil until it ran.
  var repository: String?
  var branch: String?
  var createdAt: Date
  var updatedAt: Date
  /// Set by `session-end`, cleared by `session-start`.
  var endedAt: Date?

  // The ticket decision (ADR 2).
  var link: SessionLink?
  /// `session-hook ignore`: nothing is ever done for this thread.
  var ignored = false
  /// Prompts the classifier has been asked about (a skip or a failure counts; a link or a create ends the asking).
  var attempts = 0
  /// The last skip reason or failure, for `status`.
  var lastOutcome: String?
  /// The last prompt seen: Antigravity's `PreInvocation` repeats it on every model call, so it is de-duplicated here.
  var lastPrompt: String?
  var promptSeq = 0
  /// The prompt waiting for the classifier, and the `promptSeq` it came from (a newer prompt replaces it).
  var pendingPrompt: String?
  var pendingSeq = 0

  // Pull requests (ADR 3).
  var prs: [TrackedPullRequest] = []
  /// Pull request URLs a tool call mentioned and the worker has not resolved yet (probed by URL, then adopted or dropped).
  var candidateURLs: [String] = []
  /// The kinds of work waiting for a worker (sorted, no duplicates).
  var requests: [WorkRequest] = []
  /// Bumped by every request: a worker clears the kinds it answered only while this is still the number it started from,
  /// so a request that arrives during a `gh` call is never wiped by the answer to an older one.
  var requestSeq = 0
  var lastPRCheck: Date?

  /// A second worker found the first one running and left this for it. Set BEFORE the lock is tried again, and looked at
  /// by the holder while it still holds the lock and once more after it let go, so a wake-up is never lost.
  var dirty = false

  init(key: String, agent: String, now: Date) {
    self.key = key
    self.agent = agent
    createdAt = now
    updatedAt = now
  }

  init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    v = try c.decodeIfPresent(Int.self, forKey: .v) ?? SessionRecord.currentVersion
    key = try c.decode(String.self, forKey: .key)
    agent = try c.decodeIfPresent(String.self, forKey: .agent) ?? "manual"
    sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId)
    threadId = try c.decodeIfPresent(String.self, forKey: .threadId)
    cwd = try c.decodeIfPresent(String.self, forKey: .cwd)
    repository = try c.decodeIfPresent(String.self, forKey: .repository)
    branch = try c.decodeIfPresent(String.self, forKey: .branch)
    createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
    updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
    endedAt = try c.decodeIfPresent(Date.self, forKey: .endedAt)
    link = try c.decodeIfPresent(SessionLink.self, forKey: .link)
    ignored = try c.decodeIfPresent(Bool.self, forKey: .ignored) ?? false
    attempts = try c.decodeIfPresent(Int.self, forKey: .attempts) ?? 0
    lastOutcome = try c.decodeIfPresent(String.self, forKey: .lastOutcome)
    lastPrompt = try c.decodeIfPresent(String.self, forKey: .lastPrompt)
    promptSeq = try c.decodeIfPresent(Int.self, forKey: .promptSeq) ?? 0
    pendingPrompt = try c.decodeIfPresent(String.self, forKey: .pendingPrompt)
    pendingSeq = try c.decodeIfPresent(Int.self, forKey: .pendingSeq) ?? 0
    prs = try c.decodeIfPresent([TrackedPullRequest].self, forKey: .prs) ?? []
    candidateURLs = try c.decodeIfPresent([String].self, forKey: .candidateURLs) ?? []
    requests = try c.decodeIfPresent([WorkRequest].self, forKey: .requests) ?? []
    requestSeq = try c.decodeIfPresent(Int.self, forKey: .requestSeq) ?? 0
    lastPRCheck = try c.decodeIfPresent(Date.self, forKey: .lastPRCheck)
    dirty = try c.decodeIfPresent(Bool.self, forKey: .dirty) ?? false
  }

  /// `source` of a task this session creates (ADR 2): `t3-session:<thread id>` (or the record key's tail when there
  /// is no thread id), so a retried worker finds the task it already made.
  var taskSource: String {
    "t3-session:" + (key.hasPrefix("t3:") ? String(key.dropFirst(3)) : key)
  }

  /// A record the sweep still has to look at: linked and holding a pull request that is not finished.
  var hasOpenPullRequest: Bool { prs.contains { $0.state.isOpen } }

  /// A pull request check (by branch or by URL) is waiting for a worker.
  var prCheckRequested: Bool { requests.contains { $0.isPullRequestCheck } }

  static let maxCandidateURLs = 10

  /// Asks for `kind`. The sequence number moves every time, even when the kind is already there: a worker that is just
  /// about to answer the older request must not clear this one.
  mutating func request(_ kind: WorkRequest) {
    requestSeq &+= 1
    if !requests.contains(kind) {
      requests.append(kind)
      requests.sort { $0.rawValue < $1.rawValue }
    }
  }

  /// Remembers pull request URLs to probe by URL (the newest `maxCandidateURLs` are kept).
  mutating func addCandidates(_ urls: [String]) {
    for url in urls where !candidateURLs.contains(url) { candidateURLs.append(url) }
    if candidateURLs.count > Self.maxCandidateURLs {
      candidateURLs.removeFirst(candidateURLs.count - Self.maxCandidateURLs)
    }
  }

  /// The moment the thread was last known to be alive (`endedAt` counts: a finished session is "finished then").
  var lastActivity: Date { max(updatedAt, endedAt ?? updatedAt) }
}

/// What a pass changes in a record, as data: the planner returns it, the worker applies it to the FRESH record under
/// the record lock (the front may have changed other fields meanwhile, so a pass never writes a whole record back).
struct RecordUpdate: Equatable, Sendable {
  /// Replaces the link.
  var link: SessionLink?
  /// Set the link of the task the step's `addTask` created (the id exists only after the board write).
  var linkCreatedTask = false
  var markLinkApplied = false
  var attemptsDelta = 0
  /// Clears `pendingPrompt` when it still came from this `promptSeq`.
  var clearPending: Int?
  var lastOutcome: String?
  var upsertPullRequests: [TrackedPullRequest] = []
  /// Answers pull request checks: the kinds to clear, applied only while the record's `requestSeq` is still `atSeq`.
  var clearRequests: [WorkRequest] = []
  var clearRequestsAtSeq: Int?
  /// Candidate URLs the probe resolved (adopted, rejected or gone): forgotten. A URL `gh` could not answer for stays.
  var resolveCandidates: [String] = []
  var lastPRCheck: Date?
  var ignored: Bool?

  var isEmpty: Bool { self == RecordUpdate() }

  func apply(to record: inout SessionRecord, createdTaskID: String? = nil) {
    if var link {
      if linkCreatedTask, let createdTaskID { link.taskId = createdTaskID }
      record.link = link
      record.pendingPrompt = nil  // a linked thread is not classified again
    }
    if markLinkApplied { record.link?.applied = true }
    record.attempts &+= attemptsDelta
    if let clearPending, record.pendingSeq == clearPending { record.pendingPrompt = nil }
    if record.pendingPrompt == nil { record.requests.removeAll { $0 == .classify } }
    if let lastOutcome { record.lastOutcome = lastOutcome }
    for pr in upsertPullRequests {
      if let index = record.prs.firstIndex(where: { $0.url == pr.url }) {
        record.prs[index] = pr
      } else {
        record.prs.append(pr)
      }
    }
    if let seq = clearRequestsAtSeq, record.requestSeq == seq {
      record.requests.removeAll { clearRequests.contains($0) }
    }
    if !resolveCandidates.isEmpty { record.candidateURLs.removeAll { resolveCandidates.contains($0) } }
    if let lastPRCheck { record.lastPRCheck = lastPRCheck }
    if let ignored { record.ignored = ignored }
  }
}
