<img src="assets/icon.svg" width="64" height="64" alt="">

# gnome

A kanban board for humans and agents, with a native macOS 26 app (SwiftUI, [ADR 0002](docs/adr/0002-native-app-layer.md))
and an MCP server, `gnome-mcp`, that is a drop-in replacement for the reference `taskboard` server (v0.2.0), tested against recorded protocol transcripts. Both use the same Swift domain rules and local board files.

## Quickstart

Needs Xcode 26.x (Swift 6.3).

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
  [0003](docs/adr/0003-app-updates.md) app updates and releases)
- [docs/spec/](docs/spec/00-overview.md): product and behaviour specification of the reference (v0.2.0), native UI guidelines
- [docs/DIVERGENCES.md](docs/DIVERGENCES.md): every deliberate difference from the reference
- [docs/MIGRATION.md](docs/MIGRATION.md): moving Claude Code (two profiles) and Codex to `gnome-mcp`
- [AGENTS.md](AGENTS.md): the rules for humans and agents (`CLAUDE.md` imports it)

Created in [T3 Code](https://t3.codes).
