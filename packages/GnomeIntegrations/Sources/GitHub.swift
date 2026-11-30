// GitHub through the `gh` CLI (the user's own login): link titles and the Settings status row.
//
// MARK: Usage
//
//   // LinkEnricher: `gh api repos/<owner>/<repo>/issues/<n> --jq .title` -> "#<n> <title>"
//   let title = try await GitHubTitles.title(href: link.url.href, processes: processes, web: web)
//   // Settings > 連携 > GitHub
//   switch await GitHubStatus.check(processes) { case .connected(let account): ...; case .needsLogin(let hint): ... }

internal import Foundation
internal import JSCompat

/// `gh auth status`: connected(account) / needs login / gh missing (Settings > 連携 > GitHub).
public enum GitHubStatus: Sendable {
  case connected(account: String?)
  case needsLogin(hint: String)
  case unavailable

  /// `gh auth status` (15 s): `Logged in to <host> (account|as) <name>` and exit 0 is connected; anything else needs a
  /// login, with the command to copy: `brew install gh` when the output says "not found" (gh is not installed),
  /// else `gh auth login`. A timeout is `unavailable`.
  public static func check(_ processes: ProcessRunner) async -> GitHubStatus {
    let outcome = await processes.run("gh", ["auth", "status"], timeout: .seconds(15))
    if outcome.timedOut { return .unavailable }
    let output = JSString(outcome.stdout) + "\n" + JSString(outcome.stderr)
    if outcome.code == 0, let account = loggedInAccount(in: output) { return .connected(account: account.string) }
    return .needsLogin(hint: JS.containsIgnoringASCIICase(output, "not found") ? "brew install gh" : "gh auth login")
  }

  /// `/Logged in to \S+ (?:account|as) (\S+)/.exec(out)?.[1]`
  static func loggedInAccount(in output: JSString) -> JSString? {
    let units = output.units
    let prefix = Array("Logged in to ".utf16)
    var start = 0
    while start + prefix.count <= units.count {
      defer { start += 1 }
      guard units[start..<start + prefix.count].elementsEqual(prefix) else { continue }
      var index = start + prefix.count
      let hostStart = index
      while index < units.count && !JSRegexClass.isSpace(units[index]) { index += 1 }
      guard index > hostStart, index < units.count, units[index] == 0x20 else { continue }
      index += 1
      for word in ["account", "as"] where units[index...].starts(with: word.utf16) {
        let after = index + word.utf16.count
        guard after < units.count, units[after] == 0x20 else { continue }
        var end = after + 1
        while end < units.count && !JSRegexClass.isSpace(units[end]) { end += 1 }
        if end > after + 1 { return JSString(units: units[(after + 1)..<end]) }
      }
    }
    return nil
  }
}

enum GitHubTitles {
  /// The reference's `github` resolver: a repository url is `owner/repo` without any network; an issue or pull request is
  /// `#<n> <title>` from `gh api repos/<owner>/<repo>/issues/<n> --jq .title` (20 s; the same endpoint serves pull
  /// requests); anything else on github.com is an ordinary web page.
  static func title(
    href: JSString, processes: ProcessRunner, web: (JSString) async throws(LinkResolveError) -> JSString
  ) async throws(LinkResolveError) -> JSString {
    guard let target = LinkTitles.parseGithubTarget(href) else { return try await web(href) }
    guard target.kind != .repo, let number = target.number else { return target.owner + "/" + target.repo }
    let outcome = await processes.run(
      "gh", ["api", "repos/\(target.owner.string)/\(target.repo.string)/issues/\(number.string)", "--jq", ".title"],
      timeout: .seconds(20))
    // `r.stdout.trim().split('\n')[0]`: the first line of the trimmed output, not trimmed again.
    let title = JSString(outcome.stdout).trim().split("\n").first ?? ""
    if outcome.code != 0 || title.isEmpty {
      throw LinkResolveError(code: failureCode(stderr: JSString(outcome.stderr)))
    }
    return "#" + number + " " + title
  }

  /// `ghFailureCode(stderr)`. A missing `gh` reads "…: command not found", which matches `/Not Found/i` and so is
  /// `gh_not_found` (the reference's quirk, kept: its shell printed the same words).
  static func failureCode(stderr: JSString) -> LinkErrorCode {
    if ["gh auth login", "not logged in", "GH_TOKEN"].contains(where: {
      JS.containsIgnoringASCIICase(stderr, JSString($0))
    }) {
      return .ghNotLoggedIn
    }
    if ["404", "Not Found"].contains(where: { JS.containsIgnoringASCIICase(stderr, JSString($0)) }) {
      return .ghNotFound
    }
    return .ghFailed
  }
}
