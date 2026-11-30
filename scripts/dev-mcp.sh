#!/bin/sh
# `taskboard-dev` in .mcp.json: the development build of gnome-mcp on the DEV board, never the live one.
# Resolves the repo root from its own location, so it does not matter where the agent was started.
root=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$root/.gnome-dev"
export TASKBOARD_FILE="$root/.gnome-dev/board.json"
bin="$root/.build/debug/gnome-mcp"
if [ ! -x "$bin" ]; then
  echo "gnome-mcp is not built yet: run 'swift build --product gnome-mcp' in $root" >&2
  exit 1
fi
exec "$bin" "$@"
