#!/usr/bin/env bash
# HUMAN ONLY. Moves the agents that run the legacy Node server (`node ~/.taskboard/mcp-server.mjs`) to the native
# `~/.taskboard/bin/gnome-mcp`, following docs/MIGRATION.md. Coding agents are denied this script and `make migrate`
# (.claude/settings.json, rule R6): it writes ~/.taskboard/bin and edits agent configs (Claude Code through its own CLI,
# Codex by an in-place edit of its one table; the real `codex mcp add|remove` would rewrite the whole config.toml).
#
# Which agents: every one `gnome-mcp agents` discovers (Codex, each ~/.claude_* profile with a config, the default Claude).
# Every step is idempotent and verified; nothing is deleted. If a step fails, the script says which agents it already
# moved and how to put them back. Rollback at any time:
#   ~/.taskboard/bin/gnome-mcp unregister --restore --agent all   # agents back to node + mcp-server.mjs
#   ~/.taskboard/bin/gnome-mcp rollback                           # previous gnome-mcp version
#
# Usage: scripts/migrate.sh [--yes] [--with-app]
#   --yes       do not ask before registering the agents (the dry run is still printed)
#   --with-app  also install the latest released Gnome.app into ~/Applications (Phase 4: scripts/install-app.sh = `make install-app`)
set -Eeuo pipefail

cd "$(dirname "$0")/.."
assume_yes=0
with_app=0
for arg in "$@"; do
  case "$arg" in
    --yes) assume_yes=1 ;;
    --with-app) with_app=1 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

bin="$HOME/.taskboard/bin/gnome-mcp"
agents=()     # filled after Phase 1 from `gnome-mcp agents` (the one discovery, same as `register --agent all`)
migrated=()   # the agents this run has already registered
current="starting"

step() { current="$*"; printf '\n\033[1m== %s\033[0m\n' "$*"; }
confirm() {
  [[ $assume_yes -eq 1 ]] && return 0
  read -r -p "$1 [y/N] " answer
  [[ "$answer" == "y" || "$answer" == "Y" ]]
}

# Any failing command ends the run here: say where it stopped, which agents are already on gnome-mcp, and the command
# that puts them (or the previous gnome-mcp build) back.
on_error() {
  local status=$?
  trap - ERR
  {
    printf '\n\033[1mmigrate.sh stopped (exit %s) during: %s\033[0m\n' "$status" "$current"
    if (( ${#migrated[@]} > 0 )); then
      echo "Agents already moved to gnome-mcp by this run: ${migrated[*]}"
      echo "Put them back (agents return to node + mcp-server.mjs; data is untouched):"
      for agent in "${migrated[@]}"; do echo "  $bin unregister --restore --agent $agent"; done
    else
      echo "No agent was moved by this run."
    fi
    echo "Back to the previous gnome-mcp build, if the new one is the problem: $bin rollback"
    echo "Then read the message above; every step can be run again (idempotent)."
  } >&2
  exit "$status"
}
trap on_error ERR

step "Phase 1: build and install gnome-mcp (agents are not affected yet)"
swift build -c release --product gnome-mcp
.build/release/gnome-mcp install
"$bin" --version

# The agents to move, in cut-over order (Codex, every Claude profile, the default Claude): discovered by gnome-mcp itself,
# so none is left on the Node server. Everything below (the prompt, the loop, the failure report) is derived from it.
# No `mapfile`: macOS ships bash 3.2.
while IFS= read -r line; do
  [[ -n "$line" ]] && agents+=("$line")
done < <("$bin" agents)
if (( ${#agents[@]} == 0 )); then
  echo "migrate.sh: '$bin agents' found no agent to move; nothing to register." >&2
  exit 1
fi

step "Phase 2: shadow-verify against a COPY of the live board (read-only)"
"$bin" doctor --shadow

step "Phase 3: register ${#agents[@]} agents (dry run first)"
"$bin" register --agent all --dry-run
if ! confirm "Register these ${#agents[@]} agents now (${agents[*]})?"; then
  echo "Stopped before registration. gnome-mcp is installed; agents still run the Node server."
  exit 0
fi

step "Phase 3: one global doctor before the first cut-over (install layout, data directory, locks)"
"$bin" doctor

for agent in "${agents[@]}"; do
  step "Phase 3: register $agent"
  "$bin" register --agent "$agent"
  migrated+=("$agent")
  step "Phase 3: doctor --agent $agent"
  "$bin" doctor --agent "$agent"
done

if [[ $with_app -eq 1 ]]; then
  step "Phase 4: install the native app (latest GitHub release, verified; ADR 0003)"
  scripts/install-app.sh --no-open
  echo "Installed ~/Applications/Gnome.app. Quit the claude.ai artifact app and keep it quit (docs/MIGRATION.md Phase 4)."
fi

step "Done"
cat <<EOF
New agent sessions now start $bin. Sessions that are already running keep their old server until they restart.
Re-run '$bin doctor' after your next Claude Code restart: a long-running session can rewrite ~/.claude.json from
memory; if an entry reverted, run this script again (it is idempotent).
Rollback: $bin unregister --restore --agent all
EOF
