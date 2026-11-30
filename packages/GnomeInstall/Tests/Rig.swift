import Foundation

@testable import GnomeInstall

/// The machine of the owner in miniature: default Claude, a personal Claude profile and Codex, each with a legacy
/// `node mcp-server.mjs` taskboard entry and one other server that must never change; plus an installed stable
/// binary and the fake CLIs. Everything lives in a temp directory (rule R6).
struct Rig {
  let t = TempHome()
  let registry: AgentRegistry
  let claudeCLI: String
  let codexCLI: String

  var stable: String { t.layout.stableBinary }
  var node: String { t.home + "/.local/bin/node" }
  var mjs: String { t.home + "/.taskboard/mcp-server.mjs" }
  var personal: String { t.home + "/.claude_personal" }

  static func claudeConfig(node: String, mjs: String, taskboardEntry: String? = nil) -> String {
    let taskboard = taskboardEntry ?? #"{"type":"stdio","command":"\#(node)","args":["\#(mjs)"],"env":{}}"#
    return
      #"{"numStartups":3,"theme":"dark","mcpServers":{"other":{"type":"stdio","command":"/bin/other","args":["--x"],"env":{"A":"1"}},"taskboard":\#(taskboard)},"projects":{}}"#
  }

  /// A Codex config as people really have them: comments, an inline `env`, a `30` that the real CLI would write back
  /// as `30.0`, keys the CLI does not model, a remote server with headers, odd spacing, a multi-line array.
  static func codexConfig(node: String, mjs: String) -> String {
    #"""
    model = "o3"  # the preamble
    approval_policy = "never"

    # comment before docs
    [mcp_servers.docs]
    command = "docs-server"   # trailing comment
    args = ["--a", "[not-a-table]", """
      multi
      [line]
      """]
    env = { API_KEY = "sekrit", "X-Y" = "z" }
    startup_timeout_sec = 30
    some_future_key = "keep me"
    another_unknown = { nested = 1 }

    [mcp_servers.taskboard]  # the legacy entry
    command = "\#(node)"
    args = ["\#(mjs)"]

    [mcp_servers.web]
    url = "https://example.com/mcp"
    http_headers = { "X-Api-Key" = "sekrit-header" }

    [profiles.fast]
    model    =    "o4-mini"
    notes = ["x",
      "y"]
    """#
  }

  /// The legacy table exactly as `codexConfig` spells it: the byte range gnome-mcp replaces and later puts back.
  var legacyCodexTable: String {
    "[mcp_servers.taskboard]  # the legacy entry\ncommand = \"\(node)\"\nargs = [\"\(mjs)\"]\n\n"
  }

  /// The Codex config with the legacy table replaced by `replacement`: what a registration must produce, byte for byte.
  func codexConfig(replacing replacement: String) -> String {
    Self.codexConfig(node: node, mjs: mjs).replacingOccurrences(of: legacyCodexTable, with: replacement)
  }

  init(claudeMode: ClaudeMode = .normal, withPersonal: Bool = true) throws {
    claudeCLI = t.script("claude", Fakes.claude(log: t.logPath, mode: claudeMode))
    codexCLI = t.script("codex", Fakes.codex(log: t.logPath))
    try t.installFakeStableBinary()
    let node = t.home + "/.local/bin/node"
    let mjs = t.home + "/.taskboard/mcp-server.mjs"
    t.write(".claude.json", Self.claudeConfig(node: node, mjs: mjs))
    if withPersonal { t.write(".claude_personal/.claude.json", Self.claudeConfig(node: node, mjs: mjs)) }
    t.write(".codex/config.toml", Self.codexConfig(node: node, mjs: mjs))
    registry = AgentRegistry.discover(home: t.home, tools: AgentTools(claude: claudeCLI, codex: codexCLI))
  }

  /// `mcpServers` of a Claude config as Foundation objects.
  func servers(_ relative: String = ".claude.json") -> [String: Any] {
    jsonObject(t.read(relative))["mcpServers"] as? [String: Any] ?? [:]
  }

  func taskboardCommand(_ relative: String = ".claude.json") -> String? {
    (servers(relative)["taskboard"] as? [String: Any])?["command"] as? String
  }

  func taskboardArgs(_ relative: String = ".claude.json") -> [String]? {
    (servers(relative)["taskboard"] as? [String: Any])?["args"] as? [String]
  }

  func state() -> [String: Any] { jsonObject(t.read(".taskboard/bin/install-state.json")) }

  func registrations() -> [String: Any] { state()["registrations"] as? [String: Any] ?? [:] }

  /// The `mcpServers` entries other than `taskboard`, serialized for byte comparison.
  func otherServers(_ relative: String = ".claude.json") -> String {
    var others = servers(relative)
    others["taskboard"] = nil
    let data = (try? JSONSerialization.data(withJSONObject: others, options: [.sortedKeys])) ?? Data()
    return String(decoding: data, as: UTF8.self)
  }
}
