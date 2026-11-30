#!/bin/sh
# Install a pinned scanner and a stable copy of the hooks shared by linked worktrees.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
common=$(git rev-parse --path-format=absolute --git-common-dir)
tools="$common/gnome-tools"
hooks="$common/gnome-hooks"
version=8.30.1
mkdir -p "$tools" "$hooks"
if [ ! -x "$tools/gitleaks-$version" ]; then
  case "$(uname -s)-$(uname -m)" in
    Darwin-arm64) platform=darwin_arm64; digest=b40ab0ae55c505963e365f271a8d3846efbc170aa17f2607f13df610a9aeb6a5 ;;
    Darwin-x86_64) platform=darwin_x64; digest=dfe101a4db2255fc85120ac7f3d25e4342c3c20cf749f2c20a18081af1952709 ;;
    Linux-x86_64) platform=linux_x64; digest=551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb ;;
    Linux-aarch64|Linux-arm64) platform=linux_arm64; digest=e4a487ee7ccd7d3a7f7ec08657610aa3606637dab924210b3aee62570fb4b080 ;;
    *) echo "Unsupported Gitleaks platform" >&2; exit 1 ;;
  esac
  tmp=$(mktemp -d "$tools/install.XXXXXX")
  trap 'rm -rf "$tmp"' EXIT
  asset="gitleaks_${version}_${platform}.tar.gz"
  curl --proto '=https' --fail --silent --show-error --location --retry 2 \
    "https://github.com/gitleaks/gitleaks/releases/download/v$version/$asset" -o "$tmp/archive"
  (cd "$tmp" && printf '%s  archive\n' "$digest" | shasum -a 256 -c - && tar -xzf archive gitleaks)
  chmod 755 "$tmp/gitleaks"
  mv "$tmp/gitleaks" "$tools/gitleaks-$version"
fi

case "${1:-}" in --scanner-only) exit 0 ;; '') ;; *) exit 2 ;; esac
chained=$(git config --local --bool --get gnome.chainedPushChecks || true)
if [ "$chained" != true ]; then
  previous=$(git config --get core.hooksPath || true)
  case "$previous" in
    ''|.githooks|"$hooks") ;;
    *) echo "Custom core.hooksPath is active. See the custom hook setup in README.md." >&2; exit 1 ;;
  esac
  if [ -z "$previous" ]; then
    for hook in "$common"/hooks/*; do
      case "$hook" in *.sample) continue ;; esac
      if [ -f "$hook" ] && [ -x "$hook" ]; then
        echo "An existing Git hook is installed. See the custom hook setup in README.md." >&2
        exit 1
      fi
    done
  fi
fi
for hook in "$root"/.githooks/*; do
  staged=$(mktemp "$hooks/install.XXXXXX")
  install -m 755 "$hook" "$staged"
  mv "$staged" "$hooks/${hook##*/}"
done
if [ "$chained" != true ]; then git config --local core.hooksPath "$hooks"; fi
