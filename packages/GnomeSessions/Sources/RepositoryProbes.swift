// What the worker asks the outside world, each with explicit argv, an explicit environment, a timeout and no shell:
//   git  rev-parse --abbrev-ref HEAD / config --get remote.origin.url   the session's branch and repository
//   gh   repo view --json nameWithOwner                                 the repository, when the remote says nothing
//   gh   pr list --repo <owner/repo> --head <branch> --state all ...    the session's pull requests, from any directory
//   gh   pr view <url> --json ...                                       one pull request by its URL

internal import Foundation
internal import JSCompat

struct PullRequestObservation: Equatable, Sendable {
  var url: String
  var number: Int
  var state: PullRequestState
  var title: String
  /// The branch the pull request is from (`headRefName`), when `gh` said.
  var head: String?
  var headRepository: String?
  /// When it was opened, when `gh` said.
  var createdAt: Date?

  var tracked: TrackedPullRequest { TrackedPullRequest(url: url, number: number, state: state, title: title) }
}

/// What a probe found.
enum ProbeResult<Value: Equatable & Sendable>: Equatable, Sendable {
  case found(Value)
  /// The command ran and there is nothing (no pull request for this branch).
  case absent
  /// The command could not answer (not installed, offline, timed out, unreadable output).
  case failed(String)
}

enum PullRequestProbe {
  static let fields = "number,url,state,isDraft,title,mergedAt,headRefName,headRepository,headRepositoryOwner,createdAt"
  /// `gh pr list` returns at most this many pull requests of a branch.
  static let listLimit = 5

  /// One pull request object of `gh ... --json` -> an observation. nil when it is not that.
  static func observation(_ value: JSONValue) -> PullRequestObservation? {
    guard case .object = value,
      let url = value["url"]?.stringValue?.string, !url.isEmpty,
      let numberValue = value["number"]?.numberValue, numberValue >= 0, let number = Int(exactly: numberValue),
      let stateText = value["state"]?.stringValue?.string
    else { return nil }
    let merged = (value["mergedAt"]?.stringValue?.isEmpty == false)
    let draft = value["isDraft"]?.boolValue ?? false
    let state: PullRequestState
    switch stateText.uppercased() {
    case "MERGED": state = .merged
    case "CLOSED": state = merged ? .merged : .closed
    case "OPEN": state = merged ? .merged : (draft ? .draft : .open)
    default: return nil
    }
    var result = PullRequestObservation(
      url: url, number: number, state: state, title: value["title"]?.stringValue?.string ?? "")
    if let head = value["headRefName"]?.stringValue?.string, !head.isEmpty { result.head = head }
    if let owner = value["headRepositoryOwner"]?["login"]?.stringValue?.string,
      let name = value["headRepository"]?["name"]?.stringValue?.string
    {
      result.headRepository = owner + "/" + name
    }
    if let created = value["createdAt"]?.stringValue?.string { result.createdAt = timestamp(created) }
    return result
  }

  /// `gh pr view --json ...` output -> an observation. nil when it is not that object.
  static func parse(_ stdout: String) -> PullRequestObservation? {
    guard let value = try? JSON.parse(JSString(stdout)) else { return nil }
    return observation(value)
  }

  /// `gh pr list --json ...` output -> the observations, in the order `gh` gave them. nil when it is not an array of them.
  static func parseList(_ stdout: String) -> [PullRequestObservation]? {
    guard let value = try? JSON.parse(JSString(stdout)), let items = value.arrayValue else { return nil }
    var found: [PullRequestObservation] = []
    for item in items {
      guard let pull = observation(item) else { return nil }
      found.append(pull)
    }
    return found
  }

  private static func timestamp(_ text: String) -> Date? {
    let plain = ISO8601DateFormatter()
    plain.formatOptions = [.withInternetDateTime]
    if let date = plain.date(from: text) { return date }
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return fractional.date(from: text)
  }

  /// The pull request of the branch checked out in `cwd` (`gh` works out the repository itself): the fallback for a
  /// session whose repository is not known.
  static func viewBranch(
    cwd: String, locator: ToolLocator, base: [String: String], timeout: TimeInterval = SessionLimits.ghTimeout
  ) async -> ProbeResult<PullRequestObservation> {
    await view(
      arguments: ["pr", "view", "--json", fields], directory: cwd, locator: locator, base: base, timeout: timeout)
  }

  /// One pull request by its URL (the sweep and a candidate: the session's directory may be gone).
  static func view(
    url: String, locator: ToolLocator, base: [String: String], timeout: TimeInterval = SessionLimits.ghTimeout
  ) async -> ProbeResult<PullRequestObservation> {
    await view(
      arguments: ["pr", "view", url, "--json", fields], directory: nil, locator: locator, base: base, timeout: timeout)
  }

  /// Every pull request (any state) whose head is `branch` in `repository` (`owner/name`). Needs no working directory,
  /// so it survives a deleted worktree. An empty list is `.found([])`: the command ran and there is none.
  static func list(
    repository: String, branch: String, locator: ToolLocator, base: [String: String],
    timeout: TimeInterval = SessionLimits.ghTimeout
  ) async -> ProbeResult<[PullRequestObservation]> {
    let result = await run(
      arguments: [
        "pr", "list", "--repo", repository, "--head", branch, "--state", "all", "--json", fields, "--limit",
        String(listLimit),
      ], directory: nil, locator: locator, base: base, timeout: timeout)
    switch result {
    case .failure(let error): return .failed(error.message)
    case .success(let stdout):
      guard let found = parseList(stdout) else { return .failed("gh printed something unexpected") }
      return .found(found)
    }
  }

  /// `owner/name` of the repository `gh` resolves in `cwd` (`gh repo view --json nameWithOwner`).
  static func repositoryName(
    cwd: String, locator: ToolLocator, base: [String: String], timeout: TimeInterval = SessionLimits.ghTimeout
  ) async -> String? {
    guard
      case .success(let stdout) = await run(
        arguments: ["repo", "view", "--json", "nameWithOwner"], directory: cwd, locator: locator, base: base,
        timeout: timeout),
      let value = try? JSON.parse(JSString(stdout)),
      let name = value["nameWithOwner"]?.stringValue?.string, name.split(separator: "/").count == 2
    else { return nil }
    return name
  }

  private static func view(
    arguments: [String], directory: String?, locator: ToolLocator, base: [String: String], timeout: TimeInterval
  ) async -> ProbeResult<PullRequestObservation> {
    switch await run(arguments: arguments, directory: directory, locator: locator, base: base, timeout: timeout) {
    case .failure(let error):
      return error.message.contains("no pull requests found") ? .absent : .failed(error.message)
    case .success(let stdout):
      guard let observation = parse(stdout) else { return .failed("gh printed something unexpected") }
      return .found(observation)
    }
  }

  /// `gh <arguments>`: its stdout, or why it could not answer.
  private static func run(
    arguments: [String], directory: String?, locator: ToolLocator, base: [String: String], timeout: TimeInterval
  ) async -> Result<String, SessionError> {
    guard let gh = locator.find("gh") else { return .failure(SessionError("gh not found")) }
    let environment = locator.environment(
      base: base,
      overrides: ["GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "NO_COLOR": "1", "GH_PAGER": "cat"])
    let result = await ChildRunner.runOffThread(
      executable: gh, arguments: arguments, environment: environment, directory: directory, timeout: timeout)
    if let error = result.launchError { return .failure(SessionError(error)) }
    if result.timedOut { return .failure(SessionError("gh timed out after \(Int(timeout)) s")) }
    guard result.status == 0 else {
      let message = result.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
      return .failure(SessionError("gh exited \(result.status): \(message.prefix(300))"))
    }
    return .success(result.stdoutText)
  }
}

/// A GitHub pull request URL, `https://github.com/<owner>/<repo>/pull/<number>`.
struct PullRequestURL: Equatable, Sendable {
  var repository: String
  var number: Int

  /// nil unless `text` is exactly such a URL.
  static func parse(_ text: String) -> PullRequestURL? {
    let prefix = "https://github.com/"
    guard text.hasPrefix(prefix) else { return nil }
    let parts = text.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 4, parts[2] == "pull", isName(parts[0]), isName(parts[1]),
      !parts[3].isEmpty, parts[3].count <= 9, parts[3].allSatisfy({ $0.isASCII && $0.isNumber }),
      let number = Int(parts[3])
    else { return nil }
    return PullRequestURL(repository: "\(parts[0])/\(parts[1])", number: number)
  }

  private static func isName(_ part: Substring) -> Bool {
    !part.isEmpty
      && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".") }
  }
}

enum GitProbe {
  struct Facts: Equatable, Sendable {
    var branch: String?
    var repository: String?
  }

  /// The branch checked out in `cwd` and `owner/name` of its `origin` (nil for what is not known). Detached HEAD has no branch.
  static func facts(cwd: String, locator: ToolLocator, base: [String: String]) async -> Facts {
    guard let git = locator.find("git") ?? (SessionFiles.isExecutable("/usr/bin/git") ? "/usr/bin/git" : nil) else {
      return Facts()
    }
    let environment = locator.environment(
      base: base, overrides: ["GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0"])
    async let branchResult = ChildRunner.runOffThread(
      executable: git, arguments: ["-C", cwd, "rev-parse", "--abbrev-ref", "HEAD"], environment: environment,
      timeout: SessionLimits.gitTimeout)
    async let remoteResult = ChildRunner.runOffThread(
      executable: git, arguments: ["-C", cwd, "config", "--get", "remote.origin.url"], environment: environment,
      timeout: SessionLimits.gitTimeout)
    var facts = Facts()
    let branch = await branchResult
    if branch.succeeded {
      let name = branch.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
      if !name.isEmpty, name != "HEAD" { facts.branch = name }
    }
    let remote = await remoteResult
    if remote.succeeded {
      facts.repository = repository(fromRemote: remote.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    return facts
  }

  /// `owner/name` of `https://github.com/owner/name.git`, `git@github.com:owner/name.git`, `ssh://git@host/owner/name`.
  static func repository(fromRemote remote: String) -> String? {
    var text = remote
    guard !text.isEmpty else { return nil }
    if text.hasSuffix("/") { text.removeLast() }
    if text.hasSuffix(".git") { text.removeLast(4) }
    let parts = text.split(whereSeparator: { $0 == "/" || $0 == ":" }).map(String.init)
    guard parts.count >= 2, let name = parts.last, let owner = parts.dropLast().last, !name.isEmpty, !owner.isEmpty
    else {
      return nil
    }
    return owner + "/" + name
  }

  /// Branches on which a pull request is never looked for (`gh pr view` there answers for an unrelated PR or none).
  static func isDefaultBranch(_ branch: String?) -> Bool {
    guard let branch else { return true }
    return branch == "main" || branch == "master"
  }
}
