#!/bin/sh
# Content key of one CI job: a hash of exactly the committed inputs it reads. A successful run proves every later run
# with the same key (.github/workflows/ci.yml: plan looks the key up, record saves it). Usage: ci-key.sh <job>
#
#   lint         the whole tree and $CI_KEY_EXTRA: repo-checks `pbxproj` also reads the PR base and the `xcodeproj` label.
#   swift,       the whole tree minus prose that no build, test or script opens (only comments and messages name it):
#   conformance  .claude/, docs/adr/, docs/ARCHITECTURE.md, docs/GOOGLE.md, and AGENTS.md, CLAUDE.md, README.md at any
#                depth. docs/MIGRATION.md, docs/DIVERGENCES.md, docs/spec/ and conformance/palette.json stay in: tests read
#                them. A test fixture must never be named like an excluded file.
#   app          what `xcodebuild -scheme Gnome` reads: apps/ (the project references only ../mcp/Sources/gnome-mcp and the
#                root package ../..), Package.swift and Package.resolved, every package's Sources/ (resources included),
#                the Makefile (the xcodebuild flags), ci.yml and this script. Package tests are not built; the swift job
#                covers them. Prose is excluded as above.
#
# Reads HEAD's git objects only (no mtimes, no working tree, no network). On any failure it prints no key.
set -eu

job=${1-}
tab=$(printf '\t')
q='"?' # git quotes a path with a quote, a backslash or a control character: still match it
prose="${tab}${q}(\.claude/|docs/adr/|docs/(ARCHITECTURE|GOOGLE)\.md\$|(.*/)?(AGENTS|CLAUDE|README)\.md\$)"
app="${tab}${q}(apps/|packages/[^/]+/Sources/|Package\.swift\$|Package\.resolved\$|Makefile\$|\.github/workflows/ci\.yml\$|scripts/ci-key\.sh\$)"

case $job in
lint | swift | conformance | app) ;;
*)
  echo "usage: ci-key.sh lint|swift|conformance|app" >&2
  exit 2
  ;;
esac

# Each git call is its own assignment: a failure inside a pipe or a list would not stop the script.
tree=$(git rev-parse --verify 'HEAD^{tree}')
listing=$(git -c core.quotePath=false ls-tree -r --full-tree HEAD)
[ -n "$listing" ] || { echo "ci-key.sh: HEAD has no files" >&2; exit 1; }

case $job in
lint) body="$tree
${CI_KEY_EXTRA-}" ;;
swift | conformance) body=$(printf '%s\n' "$listing" | grep -v -E "$prose" || true) ;;
app) body=$(printf '%s\n' "$listing" | grep -E "$app" | grep -v -E "$prose" || true) ;;
esac
[ -n "$body" ] || { echo "ci-key.sh: no inputs selected for $job" >&2; exit 1; }

printf '%s\n%s\n' "$job" "$body" | git hash-object --stdin
