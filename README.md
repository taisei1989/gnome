<img src="assets/icon.svg" width="64" height="64" alt="">

# gnome

A kanban board for humans and agents, with a native macOS 26 app (SwiftUI, [ADR 0002](docs/adr/0002-native-app-layer.md))
and an MCP server, `gnome-mcp`, that is a drop-in replacement for the reference `taskboard` server (v0.2.0), tested against recorded protocol transcripts. Both use the same Swift domain rules and local board files.

## Quickstart

Needs Xcode 26.x (Swift 6.3); `make test` also needs `jq` (macOS 26 ships `/usr/bin/jq`).

```sh
make bootstrap     # toolchain check, package resolve, git hooks, .gnome-dev/
make check         # format lint, repo-checks, build (zero warnings), tests: run before every commit
make conformance   # compare the release binary with recorded protocol transcripts
make run-dev       # the Debug app on the DEV board (.gnome-dev/board.json, seeded), never your live one
make run-fixture   # the app in inspect-only fixture mode (no store, no files)
make app           # Release Gnome.app with the embedded gnome-mcp helper
make install-app   # first install: the latest GitHub release, verified, into ~/Applications/Gnome.app (needs gh)
make release VERSION=1.0.1   # the owner cuts a release: bump, check, commit, tag, push (a workflow publishes it)
```

The app updates itself from GitHub Releases (Settings > 一般 > アップデート, or Gnome > アップデートを確認…); the updater uses an authenticated `gh` CLI. See [ADR 0003](docs/adr/0003-app-updates.md).

Try the server on a throwaway board:

```sh
swift build --product gnome-mcp
TASKBOARD_FILE=.gnome-dev/board.json .build/debug/gnome-mcp   # stdio MCP; .mcp.json wires it as `taskboard-dev`
```

Moving your agents (Claude Code ×2 profiles, Codex) from the legacy Node server is a human step:
`make migrate` (see [docs/MIGRATION.md](docs/MIGRATION.md); agents are denied it).

To have T3 Code threads keep their ticket up to date ([ADR 0005](docs/adr/0005-session-tracking.md)), the human then runs
`scripts/session-tracking.sh install` from this checkout. It installs the profile hooks and a per-user LaunchAgent
that checks for merges every 15 minutes. In each Codex home, trust the hooks once with `/hooks`
([docs/MIGRATION.md](docs/MIGRATION.md#session-hooks-optional-human-only-adr-0005)).

## Link previews and privacy

Board files stay on the local machine. When a link is present, the app can contact the linked site or its GitHub, Notion or Slack API to resolve a title. Connected account credentials are stored in the macOS Keychain. When Google is connected, the app sends the Drive file ids found in board links to the Google Drive API, with your token, to read the file names. For supported services, icon requests send Google only a fixed service domain. Other hosts use the local fallback icon. Starting an agent run sends the selected task prompt to the configured T3 provider.

## Layout

```
packages/   JSCompat  TaskboardCore  TaskboardStore  TaskboardMCP  TaskboardParity   (the frozen taskboard contract)
            GnomeIntegrations  GnomeInstall  GnomeDesign  GnomeModel  GnomeUI          (the product)
apps/mcp    the gnome-mcp process          apps/macos  the Xcode shell (Gnome.app)
conformance/  protocol recordings, replay kit, test host       tools/repo-checks  rules beyond the compiler
```

Third-party components and their notices are listed in [ThirdPartyNotices.txt](packages/GnomeDesign/Sources/ThirdPartyNotices.txt).

## Docs

- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md): modules, where things live, data flow
- [docs/adr/](docs/adr/): decisions ([0001](docs/adr/0001-monorepo-architecture.md) repo architecture,
  [0002](docs/adr/0002-native-app-layer.md) native app layer + [UI map](docs/adr/0002-ui-map.md),
  [0003](docs/adr/0003-app-updates.md) app updates and releases, and [0004](docs/adr/0004-public-link-transport.md) automatic link previews)
- [docs/spec/](docs/spec/00-overview.md): product and behaviour specification of the reference (v0.2.0), native UI guidelines
- [docs/DIVERGENCES.md](docs/DIVERGENCES.md): every deliberate difference from the reference
- [docs/MIGRATION.md](docs/MIGRATION.md): moving Claude Code (two profiles) and Codex to `gnome-mcp`
- [AGENTS.md](AGENTS.md): the rules for humans and agents (`CLAUDE.md` imports it)

Created in [T3 Code](https://t3.codes).

## Publishing changes safely

Run `make install-push-checks` once per clone, or use `make bootstrap`. This installs a checksum-verified Gitleaks 8.30.1 and a copy of the Git hooks shared by the clone's worktrees. Run it again after the hook changes. macOS and Linux on Intel/AMD or ARM64 are supported. Configure Git's `user.email` to the noreply address shown in your GitHub email settings, including for automated authors, committers, co-authors and annotated taggers.

If your clone has custom hooks, have its pre-push hook invoke `"$(git rev-parse --path-format=absolute --git-common-dir)/gnome-hooks/pre-push" "$@"`, forwarding the complete ref list on stdin and propagating failure. If two hooks read stdin, capture the list once and pass it to each. Set `git config --local gnome.chainedPushChecks true` after wiring the hook, then run `make install-push-checks`. Future bootstrap runs refresh the managed copy and preserve your hook configuration.

The pre-push hook scans the history reachable from **each outgoing ref**, including previous commits and merge changes. It rejects unrelated roots, private board and credential paths, non-noreply identities and detected secrets in patches or messages. Findings are redacted. Removing a secret in a later commit leaves it in history. If a credential has been disclosed, revoke it and remove it from the affected commits before publishing.

The `push-safety` job runs on branch pushes, tag pushes and pull requests. GitHub requires its success to update `main`. GitHub push protection also blocks supported token patterns on receipt. The custom CI checks run **after** a ref is uploaded. A fresh clone without hooks, a GitHub API write, or a client that skips hooks can therefore expose data on a topic branch before CI reports it. Run the hook before the first push from a new clone.

Release tags matching `v*` are created by the repository administrator and cannot be updated or deleted. The human release command sends its candidate commit through CI before updating main. The publish job requires the owner's approval in the tag-only `release` environment. Published releases are immutable.
