import Foundation

@testable import GnomeInstall

// Everything the install tests share: a temp home, and FAKE agent CLIs and a FAKE gnome-mcp / reference server,
// small `#!/bin/sh` scripts written into the temp home by the test (rule R6: the live ~/.taskboard and the agents'
// real configs are never touched; the real `claude` / `codex` are never run).
//
//   - fake `claude`: records argv, edits `<CLAUDE_CONFIG_DIR or HOME>/.claude.json` through /usr/bin/plutil (so the file
//     is rewritten in a different format and key order, like Claude Code does), and bumps an unrelated key each time.
//   - fake `codex`: records argv and, like the REAL `codex mcp add|remove` (probed against codex 0.172.0), REWRITES THE
//     WHOLE `<CODEX_HOME>/config.toml`: it drops comments, collapses spacing, turns `30` into `30.0`, drops keys it does
//     not know. gnome-mcp must never call it (rule N1): every test that registers Codex also expects an empty CLI log.
//   - fake server: `--version`, and a stdio MCP server over a board FILE (`TASKBOARD_FILE`).

final class TempHome: Sendable {
  let root: String
  /// The home directory everything derives from.
  let home: String

  init() {
    root = NSTemporaryDirectory() + "gnome-install-test-" + UUID().uuidString
    home = root + "/home"
    try? FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
  }

  deinit { try? FileManager.default.removeItem(atPath: root) }

  func path(_ relative: String) -> String { relative.hasPrefix("/") ? relative : home + "/" + relative }

  @discardableResult
  func write(_ relative: String, _ text: String, mode: Int = 0o644) -> String {
    let target = path(relative)
    try? FileManager.default.createDirectory(
      atPath: (target as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: target, contents: Data(text.utf8), attributes: [.posixPermissions: mode])
    return target
  }

  func read(_ relative: String) -> String? {
    FileManager.default.contents(atPath: path(relative)).map { String(decoding: $0, as: UTF8.self) }
  }

  func exists(_ relative: String) -> Bool { FileManager.default.fileExists(atPath: path(relative)) }

  /// An executable script outside `home` (so it is not mistaken for part of the layout).
  @discardableResult
  func script(_ name: String, _ text: String) -> String {
    let target = root + "/bin/" + name
    try? FileManager.default.createDirectory(atPath: root + "/bin", withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: target, contents: Data(text.utf8), attributes: [.posixPermissions: 0o755])
    return target
  }

  func permissions(_ relative: String) -> Int {
    ((try? FileManager.default.attributesOfItem(atPath: path(relative))[.posixPermissions]) as? Int) ?? -1
  }

  func listing(_ relative: String) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: path(relative))) ?? []).sorted()
  }

  var layout: InstallLayout { .standard(home: home) }
  var logPath: String { root + "/cli.log" }

  /// What the fake CLIs recorded, one `<env>|<argv>` line per call.
  var cliLog: [String] {
    guard let text = try? String(contentsOfFile: logPath, encoding: .utf8) else { return [] }
    return text.split(separator: "\n").map(String.init)
  }

  func installFakeStableBinary(version: String = "1.0.0") throws {
    let binary = script("gnome-mcp-src", Fakes.server(productVersion: version, toolsFile: toolsFile))
    try Installer(layout: layout).install(binaryPath: binary, version: MCPVersion(version) ?? .current)
  }

  /// A tiny `tools/list` result the fake servers serve (and the tests hash).
  static let toolsResult =
    #"{"tools":[{"name":"list_tasks","description":"List","inputSchema":{"type":"object","properties":{"status":{"type":"string","enum":["backlog","todo","in_progress","done"]}}}},{"name":"get_task","inputSchema":{"type":"object"}},{"name":"add_task","inputSchema":{"type":"object"}},{"name":"update_task","inputSchema":{"type":"object"}},{"name":"complete_task","inputSchema":{"type":"object"}}]}"#

  var toolsFile: String {
    let target = root + "/tools.json"
    if !FileManager.default.fileExists(atPath: target) {
      FileManager.default.createFile(atPath: target, contents: Data(Self.toolsResult.utf8))
    }
    return target
  }
}

enum ClaudeMode { case normal, failAddOnce, failAddAlways, failRemove, clobberOtherServer }

enum Fakes {
  static func claude(log: String, mode: ClaudeMode = .normal) -> String {
    let failOnce =
      mode == .failAddOnce
      ? #"""
      if [ ! -f "$HOME/.fake-add-failed" ]; then touch "$HOME/.fake-add-failed"; echo "boom: cannot write config" >&2; exit 1; fi
      """# : ""
    let failAlways =
      mode == .failAddAlways
      ? #"""
      echo "boom: add-json always fails" >&2; exit 1
      """# : ""
    let failRemove =
      mode == .failRemove
      ? #"""
      echo "boom: cannot lock config" >&2; exit 1
      """# : ""
    let clobber =
      mode == .clobberOtherServer
      ? #"""
      $PLUTIL -replace mcpServers.other.command -string clobbered "$CFG" 2>/dev/null
      """# : ""
    return #"""
      #!/bin/sh
      PLUTIL=/usr/bin/plutil
      CFG="${CLAUDE_CONFIG_DIR:-$HOME}/.claude.json"
      printf '%s|%s\n' "${CLAUDE_CONFIG_DIR-unset}" "$*" >> '\#(log)'
      [ "$1" = mcp ] || { echo "unexpected: $*" >&2; exit 2; }
      bump() { [ -f "$CFG" ] && $PLUTIL -replace numStartups -integer "$(date +%s)" "$CFG" 2>/dev/null; return 0; }
      case "$2" in
        remove)
          [ "$3" = taskboard ] && [ "$4" = -s ] && [ "$5" = user ] || { echo "bad remove argv: $*" >&2; exit 2; }
          \#(failRemove)
          $PLUTIL -extract mcpServers.taskboard json -o - "$CFG" >/dev/null 2>&1 || { echo "No MCP server found with name: taskboard" >&2; exit 1; }
          $PLUTIL -remove mcpServers.taskboard "$CFG" || exit 1
          bump ;;
        add-json)
          [ "$3" = -s ] && [ "$4" = user ] && [ "$5" = taskboard ] || { echo "bad add-json argv: $*" >&2; exit 2; }
          \#(failOnce)
          \#(failAlways)
          if [ ! -f "$CFG" ]; then
            printf '{"mcpServers":{"taskboard":%s}}' "$6" > "$CFG"
          elif $PLUTIL -extract mcpServers json -o - "$CFG" >/dev/null 2>&1; then
            $PLUTIL -insert mcpServers.taskboard -json "$6" "$CFG" 2>/dev/null || { echo "MCP server taskboard already exists" >&2; exit 1; }
          else
            $PLUTIL -insert mcpServers -json "{\"taskboard\":$6}" "$CFG" || exit 1
          fi
          \#(clobber)
          bump ;;
        *) echo "unsupported: $*" >&2; exit 2 ;;
      esac
      """#
  }

  /// Behaves like the REAL `codex mcp add|remove` (probed against codex 0.172.0): it re-serializes the WHOLE config,
  /// not just the taskboard table. `normalize` reproduces what the probes saw: comments gone, `key   =   value`
  /// collapsed, an integer written back as a float, keys the CLI does not model dropped.
  static func codex(log: String) -> String {
    #"""
    #!/bin/sh
    CFG="${CODEX_HOME:-$HOME/.codex}/config.toml"
    printf '%s|%s\n' "${CODEX_HOME-unset}" "$*" >> '\#(log)'
    [ "$1" = mcp ] || { echo "unexpected: $*" >&2; exit 2; }
    normalize() {
      [ -f "$CFG" ] || return 0
      sed -e '/^[[:space:]]*#/d' -e 's/[[:space:]][[:space:]]*#.*$//' \
          -e 's/^\([A-Za-z_."-]*\)[[:space:]]*=[[:space:]]*/\1 = /' \
          -e 's/^\(.*_sec = [0-9][0-9]*\)$/\1.0/' \
          -e '/^some_future_key/d' -e '/^another_unknown/d' "$CFG" > "$CFG.new" && mv "$CFG.new" "$CFG"
    }
    case "$2" in
      remove)
        [ "$3" = taskboard ] || exit 2
        grep -q '^\[mcp_servers\.taskboard\]' "$CFG" 2>/dev/null || { echo "No MCP server named 'taskboard' found." >&2; exit 1; }
        awk '/^\[/ { skip = ($0 ~ /^\[mcp_servers\.taskboard(\]|\.)/) } !skip { print }' "$CFG" > "$CFG.new" && mv "$CFG.new" "$CFG"
        normalize ;;
      add)
        shift 2
        name=$1; shift
        [ "$name" = taskboard ] || { echo "bad name" >&2; exit 2; }
        envs=""
        while [ "$1" = --env ]; do envs="$envs $2"; shift 2; done
        [ "$1" = -- ] || { echo "expected -- before the command" >&2; exit 2; }
        shift
        cmd=$1; shift
        {
          printf '\n[mcp_servers.taskboard]\ncommand = "%s"\n' "$cmd"
          if [ $# -gt 0 ]; then
            printf 'args = ['; first=1
            for a in "$@"; do [ $first = 1 ] || printf ', '; printf '"%s"' "$a"; first=0; done
            printf ']\n'
          fi
          if [ -n "$envs" ]; then
            printf '\n[mcp_servers.taskboard.env]\n'
            for kv in $envs; do printf '%s = "%s"\n' "${kv%%=*}" "${kv#*=}"; done
          fi
        } >> "$CFG"
        normalize ;;
      *) echo "unsupported: $*" >&2; exit 2 ;;
    esac
    """#
  }

  /// A stand-in for `gnome-mcp` AND for the Node reference server: `--version`, and a stdio MCP server over a board
  /// FILE. `toolsFile` holds the exact `tools/list` result text. `quirk` makes one server differ from another.
  static func server(
    productVersion: String = "1.0.0", wireVersion: String = "0.2.0", toolsFile: String, quirk: String = "",
    listTasksError: Bool = false, requireFlag: Bool = false, build: Int = 0
  ) -> String {
    let strict =
      requireFlag
      ? #"""
      [ "$1" = "--flag" ] && [ "$2" = "x" ] && [ "$FAKE_MODE" = "strict" ] || { echo "wrong command line: $*" >&2; exit 3; }
      """# : ""
    return #"""
      #!/bin/sh
      # build \#(build)
      if [ "$1" = "--version" ]; then echo "\#(productVersion)"; exit 0; fi
      \#(strict)
      BOARD="${TASKBOARD_FILE:-$HOME/.taskboard/board.json}"
      DIR=$(dirname "$BOARD")
      esc() { sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr '\n' ' '; }
      while IFS= read -r line; do
        case "$line" in *'"id":'*) id=${line#*\"id\":}; id=${id%%,*} ;; *) id=null ;; esac
        case "$line" in
          *'"method":"initialize"'*)
            printf '{"jsonrpc":"2.0","id":%s,"result":{"protocolVersion":"2025-06-18","capabilities":{"tools":{}},"serverInfo":{"name":"taskboard","version":"\#(wireVersion)"},"instructions":"Kanban board stored at %s."}}\n' "$id" "$BOARD" ;;
          *'"method":"tools/list"'*)
            printf '{"jsonrpc":"2.0","id":%s,"result":' "$id"; cat '\#(toolsFile)'; printf '}\n' ;;
          *'"method":"tools/call"'*)
            args=${line#*\"arguments\":}; args=${args%\}}
            tid=${line#*\"arguments\":\{\"id\":\"}; tid=${tid%%\"*}
            if grep -q '"enabled": *false' "$DIR/config.json" 2>/dev/null; then
              printf '{"jsonrpc":"2.0","id":%s,"result":{"content":[{"type":"text","text":"Gnome MCP is off"}],"isError":true}}\n' "$id"
              continue
            fi
            case "$line" in
              *'"name":"list_tasks"'*)
                if [ "\#(listTasksError)" = "true" ]; then
                  printf '{"jsonrpc":"2.0","id":%s,"result":{"content":[{"type":"text","text":"Gnome MCP is off"}],"isError":true}}\n' "$id"
                else
                  text=$(printf 'args=%s board=%s' "$args" "$(cat "$BOARD" 2>/dev/null)" | esc)
                  printf '{"jsonrpc":"2.0","id":%s,"result":{"content":[{"type":"text","text":"%s"}]}}\n' "$id" "$text"
                fi ;;
              *'"name":"get_task"'*)
                t="task $tid"; [ "\#(quirk)" = "get_task_lower" ] && t=$(printf 'task %s' "$tid" | tr 'A-Z' 'a-z')
                [ "\#(quirk)" = "missing_differs" ] && [ "$tid" = "shadow-missing-id" ] && t="other"
                printf '{"jsonrpc":"2.0","id":%s,"result":{"content":[{"type":"text","text":"%s"}]}}\n' "$id" "$t" ;;
              *'"name":"add_task"'*)
                n=$(cat "$DIR/.counter" 2>/dev/null || echo 100); n=$((n+1)); echo $n > "$DIR/.counter"
                ms=$(printf '%03d' $(( $$ % 1000 )))
                now="$(date -u +%Y-%m-%dT%H:%M:%S.)${ms}Z"
                extra=""; [ "\#(quirk)" = "add_extra" ] && extra=',"extra":true'
                printf '{"added":"TB-%s","createdAt":"%s","updatedAt":"%s"%s}\n' "$n" "$now" "$now" "$extra" >> "$BOARD"
                if [ "\#(quirk)" = "add_no_id" ]; then
                  printf '{"jsonrpc":"2.0","id":%s,"result":{"content":[{"type":"text","text":"added at %s"}]}}\n' "$id" "$now"
                else
                  printf '{"jsonrpc":"2.0","id":%s,"result":{"content":[{"type":"text","text":"added TB-%s at %s"}],"structuredContent":{"id":"TB-%s"}}}\n' "$id" "$n" "$now" "$n"
                fi ;;
              *'"name":"update_task"'*)
                printf '{"updated":"%s"}\n' "$tid" >> "$BOARD"
                u="updated $tid"; [ "\#(quirk)" = "update_task_differs" ] && [ "$tid" = "TB-1" ] && u="UPDATED $tid"
                printf '{"jsonrpc":"2.0","id":%s,"result":{"content":[{"type":"text","text":"%s"}]}}\n' "$id" "$u" ;;
              *'"name":"complete_task"'*)
                printf '{"completed":"%s"}\n' "$tid" >> "$BOARD"
                printf '{"jsonrpc":"2.0","id":%s,"result":{"content":[{"type":"text","text":"completed %s"}]}}\n' "$id" "$tid" ;;
              *'"name":"notify"'*)
                # the reference waits TASKBOARD_NOTIFY_WAIT_MS for the app; no app: the "queued" text. Without the
                # variable it would wait four seconds, which a shadow run must not do.
                # like the real servers: queue a notice whose id is `n-<time36>-<random>` (the random part differs per server)
                printf '{"id":"n-%08x-%05x","message":"probe"}\n' "$(date +%s)" $(( ($$ * 7919 + ${RANDOM:-1}) % 1048575 )) >> "$DIR/notifications.json"
                if [ "$TASKBOARD_NOTIFY_WAIT_MS" != "300" ]; then
                  printf '{"jsonrpc":"2.0","id":%s,"result":{"content":[{"type":"text","text":"waited too long: %s"}],"isError":true}}\n' "$id" "${TASKBOARD_NOTIFY_WAIT_MS-unset}"
                elif [ "\#(quirk)" = "notify_other" ]; then
                  printf '{"jsonrpc":"2.0","id":%s,"result":{"content":[{"type":"text","text":"delivered"}]}}\n' "$id"
                else
                  printf '{"jsonrpc":"2.0","id":%s,"result":{"content":[{"type":"text","text":"queued until the app opens"}]}}\n' "$id"
                fi ;;
              *) printf '{"jsonrpc":"2.0","id":%s,"error":{"code":-32602,"message":"Unknown tool"}}\n' "$id" ;;
            esac ;;
        esac
      done
      """#
  }
}
