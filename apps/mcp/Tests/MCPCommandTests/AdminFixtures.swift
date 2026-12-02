import Foundation
import GnomeInstall

@testable import MCPCommand

// Fixtures for the admin-verb tests: a temp home, FAKE `claude` / `codex` executables (small `#!/bin/sh` scripts that
// record their argv and edit a config file the way the real CLIs do) and an output capture. Never the live
// ~/.taskboard or the agents' real configs (rule R6); the real CLIs are never run.

/// What a verb printed, in order, per stream.
final class Capture: @unchecked Sendable {  // SAFETY: every access goes through `lock`
  private let lock = NSLock()
  private var out: [String] = []
  private var err: [String] = []

  func writeOut(_ line: String) { lock.withLock { out.append(line) } }
  func writeErr(_ line: String) { lock.withLock { err.append(line) } }
  func reset() {
    lock.withLock {
      out = []
      err = []
    }
  }
  var stdout: [String] { lock.withLock { out } }
  var stderr: [String] { lock.withLock { err } }
}

final class AdminHome {
  let root: String
  let home: String
  let log: String
  let capture = Capture()

  init() {
    root = NSTemporaryDirectory() + "gnome-admin-test-" + UUID().uuidString
    home = root + "/home"
    log = root + "/cli.log"
    try? FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
  }

  deinit { try? FileManager.default.removeItem(atPath: root) }

  @discardableResult
  func write(_ relative: String, _ text: String, mode: Int = 0o644) -> String {
    let path = home + "/" + relative
    try? FileManager.default.createDirectory(
      atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: path, contents: Data(text.utf8), attributes: [.posixPermissions: mode])
    return path
  }

  func read(_ relative: String) -> String? {
    FileManager.default.contents(atPath: home + "/" + relative).map { String(decoding: $0, as: UTF8.self) }
  }

  /// `mcpServers` of a Claude config as objects (the fake CLI rewrites the file, escaping slashes and reordering keys).
  func servers(_ relative: String = ".claude.json") -> [String: Any] {
    let text = read(relative) ?? "{}"
    let root = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    return root?["mcpServers"] as? [String: Any] ?? [:]
  }

  func serverNames(_ relative: String = ".claude.json") -> [String] { servers(relative).keys.sorted() }

  func taskboardCommand(_ relative: String = ".claude.json") -> String? {
    (servers(relative)["taskboard"] as? [String: Any])?["command"] as? String
  }

  var cliLog: [String] {
    ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
  }

  var stable: String { home + "/.taskboard/bin/gnome-mcp" }
  var personal: String { home + "/.claude_personal" }
  var node: String { home + "/.local/bin/node" }
  var mjs: String { home + "/.taskboard/mcp-server.mjs" }

  /// Default Claude, a personal Claude profile and Codex, each with the legacy node entry and one other server; plus an
  /// executable at the stable path (register only requires that it exists).
  func populate() {
    let entry = #"{"type":"stdio","command":"\#(node)","args":["\#(mjs)"],"env":{}}"#
    let claude =
      #"{"numStartups":3,"mcpServers":{"other":{"type":"stdio","command":"/bin/other","args":[],"env":{}},"taskboard":\#(entry)}}"#
    write(".claude.json", claude)
    write(".claude_personal/.claude.json", claude)
    write(
      ".codex/config.toml",
      "model = \"o3\"\n\n[mcp_servers.taskboard]\ncommand = \"\(node)\"\nargs = [\"\(mjs)\"]\n\n[profiles.fast]\nmodel = \"o4-mini\"\n"
    )
    write(".taskboard/bin/gnome-mcp", "#!/bin/sh\nexit 0\n", mode: 0o755)
  }

  func tools() -> (claude: String, codex: String) {
    func script(_ name: String, _ text: String) -> String {
      let path = root + "/bin/" + name
      try? FileManager.default.createDirectory(atPath: root + "/bin", withIntermediateDirectories: true)
      FileManager.default.createFile(atPath: path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o755])
      return path
    }
    let claude = #"""
      #!/bin/sh
      PLUTIL=/usr/bin/plutil
      CFG="${CLAUDE_CONFIG_DIR:-$HOME}/.claude.json"
      printf '%s|%s\n' "${CLAUDE_CONFIG_DIR-unset}" "$*" >> '\#(log)'
      case "$2" in
        remove)
          $PLUTIL -extract mcpServers.taskboard json -o - "$CFG" >/dev/null 2>&1 || { echo "No MCP server found" >&2; exit 1; }
          $PLUTIL -remove mcpServers.taskboard "$CFG" ;;
        add-json)
          $PLUTIL -insert mcpServers.taskboard -json "$6" "$CFG" 2>/dev/null || { echo "already exists" >&2; exit 1; } ;;
        *) exit 2 ;;
      esac
      $PLUTIL -replace numStartups -integer "$(date +%s)" "$CFG" 2>/dev/null
      exit 0
      """#
    let codex = #"""
      #!/bin/sh
      CFG="${CODEX_HOME:-$HOME/.codex}/config.toml"
      printf '%s|%s\n' "${CODEX_HOME-unset}" "$*" >> '\#(log)'
      case "$2" in
        remove)
          grep -q '^\[mcp_servers\.taskboard\]' "$CFG" 2>/dev/null || { echo "No MCP server named 'taskboard'" >&2; exit 1; }
          awk '/^\[/ { skip = ($0 ~ /^\[mcp_servers\.taskboard(\]|\.)/) } !skip { print }' "$CFG" > "$CFG.new" && mv "$CFG.new" "$CFG" ;;
        add)
          shift 4
          cmd=$1; shift
          { printf '\n[mcp_servers.taskboard]\ncommand = "%s"\n' "$cmd"
            if [ $# -gt 0 ]; then printf 'args = ['; first=1; for a in "$@"; do [ $first = 1 ] || printf ', '; printf '"%s"' "$a"; first=0; done; printf ']\n'; fi
          } >> "$CFG" ;;
        *) exit 2 ;;
      esac
      """#
    return (script("claude", claude), script("codex", codex))
  }

  /// A stand-in `gnome-mcp` that passes `install`'s verification (`--version`, `initialize` as `taskboard`, `tools/list`);
  /// a different `build` is a different file, so a different content address.
  func fakeGnomeMCP(build: Int) -> String {
    let path = root + "/bin/gnome-mcp-build-\(build)"
    try? FileManager.default.createDirectory(atPath: root + "/bin", withIntermediateDirectories: true)
    let script = #"""
      #!/bin/sh
      # build \#(build)
      if [ "$1" = "--version" ]; then echo "1.0.0"; exit 0; fi
      while IFS= read -r line; do
        case "$line" in *'"id":'*) id=${line#*\"id\":}; id=${id%%,*} ;; *) id=null ;; esac
        case "$line" in
          *'"method":"initialize"'*) printf '{"jsonrpc":"2.0","id":%s,"result":{"serverInfo":{"name":"taskboard","version":"0.2.0"}}}\n' "$id" ;;
          *'"method":"tools/list"'*) printf '{"jsonrpc":"2.0","id":%s,"result":{"tools":[{"name":"list_tasks"}]}}\n' "$id" ;;
        esac
      done
      """#
    FileManager.default.createFile(atPath: path, contents: Data(script.utf8), attributes: [.posixPermissions: 0o755])
    return path
  }

  /// A context that writes to `capture`, with the fake CLIs and a reference server that does not exist.
  func context(tools: Bool = true, referenceServer: [String]? = nil) -> AdminContext {
    let capture = self.capture
    let fakes = tools ? self.tools() : nil
    return AdminContext(
      home: home, executable: "/unused/gnome-mcp", tools: fakes.map { AgentTools(claude: $0.claude, codex: $0.codex) },
      referenceServer: referenceServer, out: { capture.writeOut($0) }, err: { capture.writeErr($0) })
  }

  func run(_ arguments: [String], context: AdminContext? = nil) async -> Int32 {
    await AdminVerbs.run(arguments, context: context ?? self.context())
  }
}
