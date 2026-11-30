#!/bin/sh
# PostToolUse (Edit|Write|MultiEdit): format the Swift file the agent just edited with the
# toolchain's swift-format and the repo's .swift-format. Never fails the tool call.
root=${CLAUDE_PROJECT_DIR:-$(cd "$(dirname "$0")/../.." && pwd)}
f=$(sed -n 's/.*"file_path"[[:space:]]*:[[:space:]]*"\([^"]*\.swift\)".*/\1/p' | head -1)
case "$f" in
  "$root"/*) [ -f "$f" ] && swift format --in-place --configuration "$root/.swift-format" "$f" >/dev/null 2>&1 ;;
esac
exit 0
