// The hook payloads of the three agents, normalized into one `SessionEvent` (ADR 0005 context table):
//
//   Claude Code / Codex  snake_case: session_id, cwd, prompt, tool_name, tool_input, tool_response
//   Antigravity          camelCase:  conversationId, cwd, lastUserInput, toolCall {name, args}, invocationNum
//
// Antigravity has no prompt event: `PreInvocation` fires per model call and carries the last user input, so the same
// text arrives again and again; the front de-duplicates on it (SessionFront).

internal import Foundation
internal import JSCompat

struct SessionEvent: Equatable, Sendable {
  var agent: SessionAgent
  var kind: SessionEventKind
  var sessionId: String?
  var cwd: String?
  var prompt: String?
  var toolName: String?
  /// A tool call that mentions a pull request (a PR URL in its output, `gh pr ...` in its input, a pull-request tool):
  /// the next worker checks `gh` at once instead of waiting for the periodic check.
  var mentionsPullRequest = false
  /// The GitHub pull request URLs (`https://github.com/<owner>/<repo>/pull/<n>`) the call mentions: candidates the worker
  /// probes by URL. A call that mentions more than `PullRequestMention.maxURLs` is a listing, not "the" pull request: none.
  var pullRequestURLs: [String] = []
  var invocation: Int?
}

enum PayloadNormalizer {
  /// How much of a tool's input and output is searched for a pull request.
  static let scanLimit = 64 * 1024

  /// nil when the bytes are not a JSON object.
  static func normalize(agent: SessionAgent, kind: SessionEventKind, payload: [UInt8]) -> SessionEvent? {
    guard let root = try? JSON.parse(JSString(utf8Decoding: payload)), case .object = root else { return nil }
    var event = SessionEvent(agent: agent, kind: kind)
    switch agent {
    case .claude, .codex:
      event.sessionId = text(root["session_id"])
      event.cwd = text(root["cwd"])
      event.prompt = text(root["prompt"])
      event.toolName = text(root["tool_name"])
      if kind == .tool {
        let input = json(root["tool_input"])
        let output = json(root["tool_response"])
        event.mentionsPullRequest = PullRequestMention.detect(toolName: event.toolName, input: input, output: output)
        event.pullRequestURLs = PullRequestMention.urls(in: [output, input])
      }
    case .antigravity:
      event.sessionId = text(root["conversationId"])
      event.cwd = text(root["cwd"])
      event.prompt = text(root["lastUserInput"])
      // Never a trapping conversion: a payload number that is not a small whole number is no invocation number.
      if let number = root["invocationNum"]?.numberValue { event.invocation = Int(exactly: number) }
      if let call = root["toolCall"], case .object = call {
        event.toolName = text(call["name"])
        if kind == .tool {
          let input = json(call["args"])
          let output = json(root["toolResult"] ?? root["result"])
          event.mentionsPullRequest = PullRequestMention.detect(toolName: event.toolName, input: input, output: output)
          event.pullRequestURLs = PullRequestMention.urls(in: [output, input])
        }
      }
    }
    // Only a prompt event carries a prompt, whatever else the payload happens to hold.
    if kind != .prompt { event.prompt = nil }
    return event
  }

  /// A non-empty trimmed string, or nil.
  private static func text(_ value: JSONValue?) -> String? {
    guard let string = value?.stringValue?.trim(), !string.isEmpty else { return nil }
    return string.string
  }

  /// Compact JSON of a value (a string stays itself), cut to the scan limit.
  private static func json(_ value: JSONValue?) -> String {
    guard let value else { return "" }
    let text: String
    switch value {
    case .string(let string): text = string.string
    default: text = JSON.stringify(value).string
    }
    return String(text.prefix(scanLimit))
  }
}

enum PullRequestMention {
  static func detect(toolName: String?, input: String, output: String) -> Bool {
    if let name = toolName?.lowercased() {
      for marker in ["pull_request", "pull-request", "pullrequest"] where name.contains(marker) { return true }
    }
    if input.contains("gh pr ") || input.contains("gh pr\"") || input.contains("gh pr\\n") { return true }
    return containsPullRequestURL(output) || containsPullRequestURL(input)
  }

  /// More distinct pull request URLs than this in one call: a listing (`gh pr list`, a search), not the session's own.
  static let maxURLs = 3

  /// The distinct `https://github.com/<owner>/<repo>/pull/<n>` URLs of `texts`, in order of appearance (the first text's
  /// first); none when there are more than `maxURLs`.
  static func urls(in texts: [String]) -> [String] {
    var found: [String] = []
    let prefix = "https://github.com/"
    for text in texts {
      var from = text.startIndex
      while let start = text.range(of: prefix, range: from..<text.endIndex) {
        from = start.upperBound
        // owner/repo/pull/<digits>: the characters a GitHub path may hold, cut at the first one that is not
        let tail = text[start.lowerBound...].prefix {
          $0.isASCII && ($0.isLetter || $0.isNumber || "-_./:".contains($0))
        }
        var candidate = String(tail)
        if let end = candidate.range(of: "/pull/") {
          let digits = candidate[end.upperBound...].prefix { $0.isASCII && $0.isNumber }
          candidate = String(candidate[..<end.upperBound]) + digits
        }
        if PullRequestURL.parse(candidate) != nil, !found.contains(candidate) { found.append(candidate) }
      }
    }
    return found.count > maxURLs ? [] : found
  }

  /// `.../pull/<digits>` anywhere in the text.
  static func containsPullRequestURL(_ text: String) -> Bool {
    var from = text.startIndex
    while let found = text.range(of: "/pull/", range: from..<text.endIndex) {
      if let next = text[found.upperBound...].first, next.isASCII, next.isNumber { return true }
      from = found.upperBound
    }
    return false
  }
}
