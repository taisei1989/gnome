// A minimal stdio MCP client: just enough JSON-RPC to run `initialize`, `tools/list` and `tools/call` against a
// `taskboard` server and read the answers. Used by `install` (verify the copy before flipping the symlink), `doctor`
// (the exact configured command line) and `doctor --shadow` (reference server vs gnome-mcp on a copy).
// Requests go out one at a time and each waits for the reply with its own id, so reply i answers request i.

internal import Foundation
internal import JSCompat

struct MCPReply {
  /// The reply exactly as the server wrote it (one line, no newline).
  let line: String
  let value: JSONValue

  var result: JSONValue? { value.member("result") }
  var error: JSONValue? { value.member("error") }
}

struct MCPSession {
  let child: ChildProcess
  private var nextID = 1

  static let protocolVersion = "2025-06-18"

  init(child: ChildProcess) { self.child = child }

  static func start(
    executable: String, arguments: [String], environment: [String: String], directory: String?
  ) throws(InstallError) -> MCPSession {
    MCPSession(
      child: try ChildProcess(
        executable: executable, arguments: arguments, environment: environment, directory: directory))
  }

  /// One request, one reply (lines with another id, such as notifications, are skipped).
  mutating func request(_ method: String, _ params: JSONValue? = nil, timeout: TimeInterval = 20)
    throws(InstallError) -> MCPReply
  {
    let id = nextID
    nextID += 1
    var message: JSONValue = ["jsonrpc": "2.0", "id": .number(Double(id)), "method": .text(method)]
    if let params, case .object(var object) = message {
      object["params"] = params
      message = .object(object)
    }
    do {
      try child.send(JSONText.compact(message) + "\n")
    } catch {
      // The server closed its stdin: it is gone (a refused command line exits at once, so this write loses the race
      // against the exit). Its own last words are the reason, not the broken pipe.
      throw .io(failureReason(method, timeout: timeout, exitWait: 5, writeError: error.message))
    }
    let deadline = Date().addingTimeInterval(timeout)
    while true {
      let remaining = deadline.timeIntervalSinceNow
      guard remaining > 0, let line = child.readLine(timeout: remaining) else {
        // nil with time left means stdout closed: the process is exiting, wait for it (and its stderr) to finish
        throw .io(
          failureReason(
            method, timeout: timeout, exitWait: deadline.timeIntervalSinceNow > 0 ? 5 : 0.5, writeError: nil))
      }
      guard let value = JSONText.parse(line), value.member("id") == .number(Double(id)) else { continue }
      return MCPReply(line: line, value: value)
    }
  }

  /// Why a request got no answer: the exit status when the process is gone (waiting up to `exitWait` seconds for it,
  /// and for its pipes to drain, which makes stderr complete), else the timeout or the write error; plus its stderr.
  private func failureReason(_ method: String, timeout: TimeInterval, exitWait: TimeInterval, writeError: String?)
    -> String
  {
    var reason: String
    if let status = child.waitForExit(timeout: exitWait) {
      reason = "`\(child.command)` exited with status \(status) before answering `\(method)`"
    } else if let writeError {
      reason = writeError
    } else {
      reason = "no reply to `\(method)` within \(Int(timeout)) s from `\(child.command)`"
    }
    if !child.stderrText.isEmpty { reason += " (stderr: \(child.stderrText.prefix(300)))" }
    return reason
  }

  /// A notification (no id, no reply).
  func notify(_ method: String) throws(InstallError) {
    try child.send(JSONText.compact(["jsonrpc": "2.0", "method": .text(method)]) + "\n")
  }

  mutating func initialize(timeout: TimeInterval = 20) throws(InstallError) -> MCPReply {
    let params: JSONValue = [
      "protocolVersion": .text(Self.protocolVersion), "capabilities": [:],
      "clientInfo": ["name": "gnome-mcp", "version": "1"],
    ]
    let reply = try request("initialize", params, timeout: timeout)
    try notify("notifications/initialized")
    return reply
  }

  mutating func toolsList(timeout: TimeInterval = 20) throws(InstallError) -> MCPReply {
    try request("tools/list", nil, timeout: timeout)
  }

  mutating func callTool(_ name: String, _ arguments: JSONValue, timeout: TimeInterval = 20)
    throws(InstallError) -> MCPReply
  {
    try request("tools/call", ["name": .text(name), "arguments": arguments], timeout: timeout)
  }

  func close() { child.shutDown() }
}

/// SHA-256 of the canonical (`JSON.stringify`, compact) `result` of a `tools/list` reply: what `doctor` compares
/// with the golden, so a drift in any tool name, description or schema is a failed check.
public enum ToolsListDigest {
  /// nil when `line` is not a JSON object with a `result`.
  public static func sha256(ofReplyLine line: String) -> String? {
    guard let value = JSONText.parse(line), let result = value.member("result") else { return nil }
    return sha256(ofResult: result)
  }

  static func sha256(ofResult result: JSONValue) -> String {
    Digest.sha256Hex(Data(JSONText.compact(result).utf8))
  }
}
