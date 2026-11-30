#!/bin/sh
# make release VERSION=x.y.z: HUMAN ONLY (agents are denied; .claude/settings.json). Cut a release (ADR 0003):
#   1. bump MARKETING_VERSION (apps/macos/Config/Base.xcconfig) and MCPVersion.current (packages/GnomeInstall) together
#   2. run the fast checks (fmt-lint + repo-checks, which include version-sync)
#   3. commit "release: vX.Y.Z", tag vX.Y.Z (annotated), push the branch and the tag
# The pushed tag starts .github/workflows/release.yml, the only publisher: it builds Gnome.app, zips it, writes SHA256SUMS and
# creates the GitHub Release the in-app updater and `make install-app` read. Nothing here publishes anything itself.
#
# Refuses: a version that is not x.y.z or not newer than the current one, a branch other than main, a dirty tree, a branch
# that is not exactly origin's, a tag that exists. It asks before it commits (--yes skips the question).
#
# Usage:
#   scripts/release.sh [--dry-run] [--yes] <x.y.z>        (make release VERSION=x.y.z [DRY_RUN=1] [YES=1])
#
# Test hooks (not for people): RELEASE_BRANCH (default main), RELEASE_REMOTE (default origin), GNOME_RELEASE_CHECK (default
# `make fmt-lint lint`).
set -eu

cd "$(dirname "$0")/.."

xcconfig=apps/macos/Config/Base.xcconfig
installer=packages/GnomeInstall/Sources/GnomeInstall.swift
branch_wanted=${RELEASE_BRANCH:-main}
remote=${RELEASE_REMOTE:-origin}
checks=${GNOME_RELEASE_CHECK:-make fmt-lint lint}

usage() {
  echo "usage: scripts/release.sh [--dry-run] [--yes] <x.y.z>    (make release VERSION=x.y.z)" >&2
  exit 2
}

die() {
  echo "release: $*" >&2
  exit 1
}

dry=0
yes=0
version=""
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) dry=1 ;;
    --yes | -y) yes=1 ;;
    -h | --help) usage ;;
    -*) echo "release: unknown option $1" >&2; usage ;;
    *) [ -z "$version" ] || usage; version=$1 ;;
  esac
  shift
done
[ -n "$version" ] || { echo "release: VERSION is required (make release VERSION=1.0.1)" >&2; usage; }
version=${version#v}
printf '%s' "$version" | grep -Eq '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$' ||
  die "'$version' is not a plain x.y.z version (pre-release tags are ignored by the updater)"
tag="v$version"

current=$(sed -nE 's/^MARKETING_VERSION[[:space:]]*=[[:space:]]*([0-9]+\.[0-9]+\.[0-9]+)[[:space:]]*$/\1/p' "$xcconfig")
[ -n "$current" ] || die "no MARKETING_VERSION in $xcconfig"
grep -Eq "static let current = MCPVersion\(semver: \($(printf '%s' "$current" | sed 's/\./, /g')\)\)" "$installer" ||
  die "MCPVersion.current in $installer is not $current (the two places already disagree: fix that first)"

newer=$(awk -v a="$current" -v b="$version" 'BEGIN {
  split(a, x, "."); split(b, y, ".")
  for (i = 1; i <= 3; i++) { if (y[i] + 0 > x[i] + 0) { print "yes"; exit } if (y[i] + 0 < x[i] + 0) { print "no"; exit } }
  print "no" }')
[ "$newer" = yes ] || die "$version is not newer than the current version $current"

branch=$(git symbolic-ref --short -q HEAD || true)
[ "$branch" = "$branch_wanted" ] || die "on branch '${branch:-detached HEAD}'; releases are cut from $branch_wanted"
[ -z "$(git status --porcelain)" ] || die "the working tree is not clean; commit or stash first"
git rev-parse -q --verify "refs/tags/$tag" >/dev/null && die "tag $tag already exists locally"

git fetch --quiet "$remote" "+refs/heads/$branch_wanted:refs/remotes/$remote/$branch_wanted" ||
  die "cannot fetch $branch_wanted from $remote"
if git ls-remote --exit-code --tags "$remote" "refs/tags/$tag" >/dev/null 2>&1; then die "tag $tag already exists on $remote"; fi
local_head=$(git rev-parse HEAD)
remote_head=$(git rev-parse "refs/remotes/$remote/$branch_wanted")
[ "$local_head" = "$remote_head" ] ||
  die "$branch_wanted is not exactly $remote/$branch_wanted (pull or push first): a release publishes what is on $remote"

remote_url=$(git config --get "remote.$remote.url")
repo=$(printf '%s\n' "$remote_url" | sed -E 's#^(git@github.com:|https://github.com/|ssh://git@github.com/)##; s#\.git$##')

echo "release: $current -> $version"
echo "  edit   $xcconfig  MARKETING_VERSION = $version"
echo "  edit   $installer  MCPVersion.current = ($(printf '%s' "$version" | sed 's/\./, /g'))"
echo "  check  $checks"
echo "  commit release: $tag, tag $tag, push $branch_wanted and $tag to $remote ($repo)"
if [ "$dry" = 1 ]; then
  echo "release: --dry-run, nothing was changed"
  exit 0
fi
if [ "$yes" != 1 ]; then
  [ -t 0 ] || die "not a terminal: pass --yes to go ahead without the question"
  printf 'Continue? [y/N] '
  read -r answer
  [ "$answer" = y ] || [ "$answer" = Y ] || { echo "release: cancelled"; exit 1; }
fi

major=${version%%.*}
rest=${version#*.}
minor=${rest%%.*}
patch=${rest#*.}
sed -i '' -E "s/^(MARKETING_VERSION[[:space:]]*=[[:space:]]*).*/\1$version/" "$xcconfig"
sed -i '' -E "s/(static let current = MCPVersion\(semver: \()[0-9]+, [0-9]+, [0-9]+(\)\))/\1$major, $minor, $patch\2/" "$installer"
grep -q "^MARKETING_VERSION = $version\$" "$xcconfig" || die "could not edit $xcconfig (restore with git checkout -- $xcconfig $installer)"
grep -q "semver: ($major, $minor, $patch)" "$installer" || die "could not edit $installer (restore with git checkout -- $xcconfig $installer)"

if ! sh -c "$checks"; then
  git checkout -- "$xcconfig" "$installer"
  die "the checks failed; the version bump was reverted"
fi

git add "$xcconfig" "$installer"
git commit -q -m "release: $tag"
git tag -a "$tag" -m "Gnome $version"
echo "release: committed and tagged $tag"
# GitHub requires a successful push-safety check on this exact commit before accepting it on main.
# Local filesystem remotes used by the isolated release tests have no GitHub check service.
case "$remote_url" in
  https://github.com/*|git@github.com:*|ssh://git@github.com/*)
    candidate="release-check/$tag"
    revision=$(git rev-parse HEAD)
    git push "$remote" "HEAD:refs/heads/$candidate" || die "could not submit the release commit for checks"
    run_id=""
    for attempt in $(seq 1 30); do
      run_id=$(gh run list --repo "$repo" --workflow ci.yml --branch "$candidate" --event push --commit "$revision" \
        --limit 1 --json databaseId --jq '.[0].databaseId // empty') || die "could not look up the release check"
      [ -z "$run_id" ] || break
      sleep 4
    done
    [ -n "$run_id" ] || die "no CI run found for $candidate; main and the release tag have not been pushed"
    gh run watch "$run_id" --repo "$repo" --exit-status || die "CI did not pass; main and the release tag have not been pushed"
    ;;
esac
git push "$remote" "HEAD:refs/heads/$branch_wanted" ||
  die "pushing $branch_wanted failed (is it protected?). The commit and tag $tag exist locally; nothing was published."
git push "$remote" "refs/tags/$tag"
echo "release: pushed. The release workflow builds and publishes $tag: https://github.com/$repo/actions/workflows/release.yml"
