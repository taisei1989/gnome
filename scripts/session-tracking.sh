#!/bin/sh
# Human-only setup. Install profile hooks and track merges between sessions.
set -eu
label=dev.gnome.session-sweep
domain="gui/$(id -u)"
directory="$HOME/Library/LaunchAgents"
plist="$directory/$label.plist"
template="$(dirname "$0")/launchd/$label.plist"
binary="$HOME/.taskboard/bin/gnome-mcp"

case "${1:-}" in
  install|uninstall) ;;
  *) echo "usage: $0 install|uninstall" >&2; exit 2 ;;
esac
if [ -e "$plist" ] && ! cmp -s "$template" "$plist"; then
  echo "Existing launch agent differs from $template: $plist" >&2
  exit 1
fi
"$binary" hooks "$1"
if [ "$1" = install ]; then
  mkdir -p "$directory"
  if [ ! -e "$plist" ]; then install -m 644 "$template" "$plist"; fi
  if ! launchctl print "$domain/$label" >/dev/null 2>&1; then
    launchctl bootstrap "$domain" "$plist"
  fi
elif [ -f "$plist" ]; then
  if launchctl print "$domain/$label" >/dev/null 2>&1; then
    launchctl bootout "$domain/$label"
  fi
  rm "$plist"
fi
