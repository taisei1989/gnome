#!/bin/sh
# make install-app: first install, or manual reinstall, of Gnome.app from the latest GitHub release into
# ~/Applications/Gnome.app, then open it (ADR 0003). Agents MAY run this: it writes only the destination folder (and the
# updater's own log, ~/Library/Logs/Gnome/update.log), never ~/.taskboard or any agent config. The app installs its own
# `gnome-mcp` into ~/.taskboard/bin when it first launches; registering agents stays `make migrate` (human only).
#
# What it does, with the same checks the in-app updater makes:
#   gh release download  ->  SHA-256 against SHA256SUMS  ->  ditto -x -k  ->  Info.plist identity + version, codesign
#   --verify --deep --strict, embedded `gnome-mcp --version`  ->  the staged bundle's OWN helper swaps it in
#   (`gnome-mcp app-update apply`: old bundle moved aside, rolled back on any failure)  ->  open.
# `gh` is the transport (no token is stored): `gh auth login` once.
#
# Usage:
#   scripts/install-app.sh [--dest <dir>] [--repo <owner/name>] [--tag vX.Y.Z] [--no-open] [--dry-run]
#     --dest      the Applications folder to install into (default ~/Applications)
#     --repo      default $GNOME_UPDATE_REPOSITORY, else taisei1989/gnome
#     --tag       a specific release instead of the latest
#     --no-open   install but do not launch
#     --dry-run   say which release would be installed where, download nothing
set -eu

repo=${GNOME_UPDATE_REPOSITORY:-taisei1989/gnome}
dest="$HOME/Applications"
tag=""
open_after=1
dry=0

usage() {
  echo "usage: scripts/install-app.sh [--dest <dir>] [--repo <owner/name>] [--tag vX.Y.Z] [--no-open] [--dry-run]" >&2
  exit 2
}

die() {
  echo "install-app: $*" >&2
  exit 1
}

while [ $# -gt 0 ]; do
  case "$1" in
    --dest) [ $# -ge 2 ] || usage; dest=$2; shift ;;
    --repo) [ $# -ge 2 ] || usage; repo=$2; shift ;;
    --tag) [ $# -ge 2 ] || usage; tag=$2; shift ;;
    --no-open) open_after=0 ;;
    --dry-run) dry=1 ;;
    -h | --help) usage ;;
    *) echo "install-app: unknown argument $1" >&2; usage ;;
  esac
  shift
done

printf '%s' "$repo" | grep -Eq '^[A-Za-z0-9_][A-Za-z0-9_.-]*/[A-Za-z0-9_][A-Za-z0-9_.-]*$' || die "'$repo' is not an owner/name repository"
case "$dest" in /*) ;; *) die "--dest must be an absolute path: $dest" ;; esac

# A GUI-less shell may not have Homebrew on its PATH.
PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
export PATH
command -v gh >/dev/null 2>&1 || die "the gh command was not found; install it with: brew install gh"
export GH_PROMPT_DISABLED=1

if [ -z "$tag" ]; then
  latest=$(gh api "repos/$repo/releases/latest") ||
    die "could not read the latest release of $repo (gh auth login? is there a release yet?)"
  tag=$(printf '%s' "$latest" | /usr/bin/plutil -extract tag_name raw -o - -) || die "the latest release of $repo has no tag"
fi
printf '%s' "$tag" | grep -Eq '^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$' ||
  die "release tag '$tag' is not vX.Y.Z"
version=${tag#v}
target="$dest/Gnome.app"

echo "install-app: $repo $tag -> $target"
if [ "$dry" = 1 ]; then
  echo "install-app: --dry-run, nothing was downloaded or changed"
  exit 0
fi

# The app must not be running from the place it is about to be replaced (the in-app updater is for that case).
if pgrep -f "$target/Contents/MacOS/" >/dev/null 2>&1; then
  die "Gnome is running from $target: quit it first (a running app updates itself from Settings > アップデート)"
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/gnome-install-app.XXXXXX")
trap 'rm -rf "$work"' EXIT INT TERM

mkdir "$work/download"
gh release download "$tag" --repo "$repo" --pattern "Gnome-$version.zip" --pattern SHA256SUMS --dir "$work/download" --clobber ||
  die "gh release download $tag failed"
[ -f "$work/download/Gnome-$version.zip" ] || die "the release has no Gnome-$version.zip"
[ -f "$work/download/SHA256SUMS" ] || die "the release has no SHA256SUMS"

line=$(grep -E "^[0-9a-fA-F]{64}[[:space:]]+\*?(\./)?Gnome-$(printf '%s' "$version" | sed 's/\./\\./g')\.zip\$" "$work/download/SHA256SUMS" | head -1 || true)
[ -n "$line" ] || die "SHA256SUMS lists no Gnome-$version.zip"
(cd "$work/download" && printf '%s\n' "$line" | shasum -a 256 -c - >/dev/null 2>&1) || die "Gnome-$version.zip does not match SHA256SUMS: not installing"
echo "install-app: SHA-256 ok"

/usr/bin/ditto -x -k "$work/download/Gnome-$version.zip" "$work"
staged="$work/Gnome.app"
[ -d "$staged" ] && [ ! -L "$staged" ] || die "the archive did not unpack to Gnome.app"
plist="$staged/Contents/Info.plist"
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist" 2>/dev/null)" = dev.gnome.app ] || die "the bundle is not dev.gnome.app"
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist" 2>/dev/null)" = "$version" ] || die "the bundle is not version $version"
codesign --verify --deep --strict "$staged" 2>/dev/null || die "codesign --verify --deep --strict failed on the downloaded bundle"
helper="$staged/Contents/Helpers/gnome-mcp"
[ "$("$helper" --version 2>/dev/null)" = "$version" ] || die "the embedded gnome-mcp does not report $version"
echo "install-app: bundle ok ($version)"

if [ "$open_after" = 1 ]; then
  "$helper" app-update apply --staged "$staged" --target "$target" --wait-pid 0 --relaunch
else
  "$helper" app-update apply --staged "$staged" --target "$target" --wait-pid 0
fi
echo "install-app: done. Gnome installs its gnome-mcp on first launch; agents are registered by 'make migrate' (you)."
