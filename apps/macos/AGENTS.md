# apps/macos: the Xcode shell

`Gnome.app` is a thin Xcode shell around the Swift package at the repo root (ADR [0002](../../docs/adr/0002-native-app-layer.md)).
The app target contains ONE file, `Gnome/GnomeMain.swift` (`@main`, `AppLifecycle`, the NSApp mirrors: appearance, Dock
icon, Dock badge, Dock reopen, wake-from-sleep clock refresh, the notification-centre delegate, and the `GNOME_FIXTURE=1`
switch that swaps `Gnome.live()` for the model's fixture board). Every view, model and rule lives in `packages/` (`GnomeUI`, `GnomeModel`,
`GnomeDesign`, ...). Do not add code here that a package could own.
Root rules ([AGENTS.md](../../AGENTS.md)) apply; these add to them.

## Layout

| Path | What |
|---|---|
| `Gnome.xcodeproj` | Hand-authored, never hand-edited (X1). Targets: `Gnome` (app), `gnome-mcp` (tool), `GnomeAppTests` |
| `Gnome/` | App target (file-system synchronized folder): `GnomeMain.swift`, `Info.plist`, `Gnome.entitlements`, `Assets.xcassets` |
| `GnomeAppTests/` | Swift Testing, not hosted: reads the built `Gnome.app` next to the test bundle |
| `Config/` | ALL build settings: `Base` (shared), `Debug`, `Release`, and one file per target (`App`, `Helper`, `Tests`) |
| `../mcp/Sources/gnome-mcp/main.swift` | Compiled by the `gnome-mcp` tool target (and by the SwiftPM executable of the same name) |

## Commands

```sh
make app        # Release Gnome.app + embedded helper -> .build/xcode/Build/Products/Release/Gnome.app
make app-test   # GnomeAppTests (scheme Gnome, Release bundle)
make run-dev    # Debug build, opened with TASKBOARD_FILE=.gnome-dev/board.json (never the live data, rule R6);
                # first seeds that file with the reference seed board (scripts/seed-dev-board.sh, only if missing)
make run-fixture  # Debug build, GNOME_FIXTURE=1: inspect-only window on hand-made presentation values, no store, no files
open apps/macos/Gnome.xcodeproj   # schemes: `Gnome` (Release, tests the shipping bundle), `GnomeDebug` (Debug, dev board)
```

`make` passes `CODE_SIGN_IDENTITY=-` (ad-hoc, no team needed) and `SWIFT_SUPPRESS_WARNINGS=NO`. The second one matters:
Xcode adds `-suppress-warnings` to package targets, which conflicts with the `-warnings-as-errors` that `Package.swift`
gives every target. Project settings cannot reach package targets (verified: `SWIFT_SUPPRESS_WARNINGS = NO` in
`Config/Base.xcconfig` still fails with "conflicting options '-warnings-as-errors' and '-suppress-warnings'"), so use
`make` (or pass the flag to `xcodebuild` yourself). A plain Xcode GUI build therefore fails on the package targets
until Xcode stops adding the flag; run the app from `make run-dev` / `make run-fixture`.

## Rules

- **X1** Never edit `Gnome.xcodeproj/project.pbxproj` by hand (this is R11). Put build settings in `Config/*.xcconfig`
  and code in `packages/`. Adding or removing a TARGET is the only reason to change the project: a human does it in
  Xcode and labels the pull request `xcodeproj` (repo-checks `pbxproj`). The project was generated once by a throwaway
  script, which is not kept in the repo. `Gnome/` and `GnomeAppTests/` are synchronized folders, so adding
  a Swift file, asset or resource there never touches the pbxproj. **[tool]** (repo-checks `pbxproj`, a Claude Code
  `deny` rule on `*.pbxproj`)
- **X2** One version: `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` are set only in `Config/Base.xcconfig`, and
  `MARKETING_VERSION` must equal `MCPVersion.current` (`packages/GnomeInstall`): the app and the helper it embeds ship
  in lockstep. **[tool]** (repo-checks `version-sync`)
- **X3** The shell holds no logic. It mirrors model state into `NSApp` and forwards lifecycle events; a decision
  (what the badge says, which theme is on) belongs to `GnomeModel`. **[prose]**
- **X4** Not sandboxed, Hardened Runtime on (`Gnome.entitlements`, `Config/Base.xcconfig`): the app runs `gh` and `t3`
  and writes the `~/.taskboard` files. Do not add entitlements casually; each one is a reviewed change. **[prose]**
- **X5** Development never touches live data: run the app through the `GnomeDebug` scheme or `make run-dev`
  (`TASKBOARD_FILE=.gnome-dev/board.json`). `make install` is a human-only stub. **[tool]** (Claude Code `deny` rules,
  guard hook)

## The embedded helper

`gnome-mcp` is a command-line tool target that links the package product `MCPCommand`. The app target depends on it
and a Copy Files phase ("Embed Helper (gnome-mcp)", destination Wrapper, subpath `Contents/Helpers`, Code Sign On
Copy) puts it at `Gnome.app/Contents/Helpers/gnome-mcp`, re-signed with the app's identity. The Release app installs
that copy to `~/.taskboard/bin` on launch when it is newer (the lockstep rule; `GnomeInstall`). `GnomeAppTests` and CI
check that the file exists and CI runs `gnome-mcp --version` from inside the bundle. There are two build definitions of
the same binary (this Xcode target and the SwiftPM executable); both compile the same one-line `main.swift`.

## Signing

Development and CI are ad-hoc signed (`CODE_SIGN_IDENTITY=-`). A Developer ID signature and notarization are a human
step: pass `CODE_SIGN_IDENTITY="Developer ID Application" DEVELOPMENT_TEAM=<team>` to `xcodebuild`; the helper is
re-signed through Code Sign On Copy with the same identity.

## Info.plist keys, and why

| Key | Why |
|---|---|
| `CFBundleDevelopmentRegion` `ja`, `CFBundleLocalizations` `ja` + `en` | System menu items and dialogs follow the UI language (mixed Japanese / English strings, R13) |
| `LSMinimumSystemVersion` `$(MACOSX_DEPLOYMENT_TARGET)` (26.0) | Liquid Glass, `.inspector`, `dragContainer` need macOS 26 |
| `CFBundleURLTypes` scheme `dev.gnome.app` | OAuth redirect of the Notion connector (`dev.gnome.app:/oauth/notion`, RFC 8252). ADR 0002 section 6 says `ASWebAuthenticationSession` intercepts the scheme itself, so this is a defensive fallback and may be removed once the OAuth spike confirms it |
| `UTExportedTypeDeclarations` `dev.gnome.task-reference` (conforms to `public.data`) | The drag payload of a board card; exported so a drag stays inside the app |
| `GnomeGoogleClientID` / `GnomeGoogleClientSecret` `$(GNOME_GOOGLE_CLIENT_ID)` / `$(GNOME_GOOGLE_CLIENT_SECRET)` | The Google OAuth client Settings > 連携 > Google signs in with (read by `GnomeModel.GoogleClient`). Empty in the repository: `Config/App.xcconfig` defines both empty and includes the gitignored `Config/GoogleClient.xcconfig`, which only a local build has: a published release carries no client, so no one else signs in through the owner's Google Cloud project (the release workflow's "Verify the bundle" step fails when either key is non-empty). A bundle without a client shows the paste-your-own-client fields ([docs/GOOGLE.md](../../docs/GOOGLE.md)) |
| `LSApplicationCategoryType` | Productivity |

The shipping app uses default ATS. T3 accepts local loopback runtime origins. Automatic previews use pinned public HTTPS ([ADR 0004](../../docs/adr/0004-public-link-transport.md)).

No `NSUserNotificationsUsageDescription` is needed (`UNUserNotificationCenter` asks at runtime). The app icon in
`Assets.xcassets/AppIcon.appiconset` (the dark variant) is GENERATED from `GnomeDesign.AppIconArtwork`: run
`scripts/generate-app-icon.sh` after changing the artwork (a GnomeDesign test fails when the committed PNGs drift from
a fresh render). An Icon Composer `AppIcon.icon` built from `AppIconArtwork.iconComposerLayers()` is the optional next
step for the macOS 26 tinted and clear looks. The accent colour is `#5e6ad2` (`AccentColor.colorset`).
- **X6** Updates ([ADR 0003](../../docs/adr/0003-app-updates.md)): the shell does one thing about them, quits when the model says
  `.readyToRelaunch` (the staged helper is waiting for this pid). `GnomeUpdateRepository` in `Info.plist` names the repository the
  updater reads (`AppBundleTests`). The bundle that ships is the one `.github/workflows/release.yml` builds with `make app`:
  ad-hoc signed unless the `GNOME_SIGN_IDENTITY` secret switches `SIGN_IDENTITY`; after a Developer ID signature the Keychain
  prompt that an ad-hoc update causes goes away. **[test]** + **[prose]**
