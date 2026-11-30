#!/bin/sh
# PreToolUse: agents working ON this repo never touch the owner's live board or agent configs (rule R6).
# Reads the tool call JSON on stdin; exit 2 blocks the call and shows stderr to the agent.
#   Bash:                                 judged by `command`.
#   Read / Edit / Write / MultiEdit etc.: judged by `file_path` only (file CONTENT may mention these paths).
input=$(cat)

field() {
  printf '%s' "$input" | sed -En 's/.*"'"$1"'"[[:space:]]*:[[:space:]]*"(([^"\\]|\\.)*)".*/\1/p' | head -1
}

block() {
  echo "Blocked: $1 is live data or an agent config; it is off-limits in this repo (AGENTS.md R6)." >&2
  echo "Use the dev board instead: TASKBOARD_FILE=.gnome-dev/board.json (.mcp.json 'taskboard-dev', scripts/dev-mcp.sh)." >&2
  exit 2
}

is_live_path() {
  case "$1" in
    */.taskboard/*|*/.claude.json|*/.claude.json.*|*/.claude_personal/*|*/.codex/*) return 0 ;;
    "~/.taskboard"*|"~/.claude.json"*|"~/.claude_personal"*|"~/.codex"*) return 0 ;;
  esac
  return 1
}

case "$input" in
  *'"tool_name":"Bash"'*|*'"tool_name": "Bash"'*)
    cmd=$(field command)
    case "$cmd" in
      *'.taskboard/board.json'*|*'.taskboard/notifications.json'*|*'.taskboard/config.json'*|*'.taskboard/favicons.json'* \
        |*'.taskboard/bin'*|*'.claude.json'*|*'.claude_personal'*|*'.codex/'*)
        block "that command's target" ;;
    esac
    ;;
  *)
    path=$(field file_path)
    if [ -n "$path" ] && is_live_path "$path"; then block "$path"; fi
    ;;
esac
exit 0
