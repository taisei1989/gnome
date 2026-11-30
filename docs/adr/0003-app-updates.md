# ADR 0003: App updates — GitHub Releases, detected and applied from inside the app

- Status: accepted (2026-11-30); implemented the same day. "Implementation notes" at the end lists where the code differs from
  the first draft (the text above them is updated to what shipped).
- Extends [ADR 0001](0001-monorepo-architecture.md) (install layout, lockstep helper) and
  [ADR 0002](0002-native-app-layer.md) (app layer, command table, Settings).

## Problem

The owner wants a new version to be detected and installed from inside Gnome.app, and the first install to come
from the same channel. Constraints that shape it:

- The updater uses the locally authenticated GitHub CLI to download releases. Gnome stores no GitHub token.
- There is **no Developer ID certificate** today (only an Apple Distribution identity). Builds are ad-hoc signed and not
  notarized. Files downloaded by `gh` (a CLI) carry no quarantine attribute, so an ad-hoc app installed this way launches.
  An ad-hoc designated requirement is the cdhash, so after an update the Keychain may ask once to let the new build read
  the Notion/Slack tokens. Moving to a Developer ID later is a configuration change (signing identity + notarization in
  the release workflow), not a design change.
- The app and the agents' `gnome-mcp` must stay in lockstep (ADR 0001): the app installs its embedded helper into
  `~/.taskboard/bin` on launch when strictly newer, and a rollback pin is respected (safety review finding 3).
- A running app cannot safely overwrite its own bundle; the swap must happen after it exits, with a rollback if the new
  bundle cannot be put in place.

## Usage (caller's view)

```sh
make release VERSION=1.0.1     # bumps MARKETING_VERSION + MCPVersion (repo-checks version-sync), commits, tags v1.0.1, pushes
                               # → .github/workflows/release.yml builds Gnome.app (Release, embedded gnome-mcp), zips it,
                               #   writes SHA256SUMS, and publishes the GitHub Release v1.0.1
make install-app               # first install / manual reinstall: latest release → verify → ~/Applications/Gnome.app → open
```

In the app: a background check (10 s after launch, then every 6 h, only if 「自動的に確認する」 is on) or
「アップデートを確認…」 (Gnome menu, ⌘-less; and Settings › 一般 › アップデート). When a newer release exists, a sidebar
footer row 「新しいバージョン 1.0.1」 appears; clicking it (or the Settings button) shows the release notes and
「アップデートして再起動」. The app downloads, verifies, stages, hands the swap to the NEW bundle's helper, and quits;
the helper replaces the bundle and relaunches it. On first launch the new app installs its `gnome-mcp` (lockstep).

```swift
// GnomeModel (intents; the table entry AppCommand.checkForUpdates drives the menu item)
gnome.checkForUpdates(userInitiated: true)        // → gnome.update: .idle / .checking / .upToDate(v) / .available(UpdateOffer) / .failed(code)
gnome.installUpdate()                             // .available → .downloading → .verifying → .readyToRelaunch → app terminates
```

```sh
# The swap step, run by the staged (new) bundle's own helper after the old app exits:
<staged>/Gnome.app/Contents/Helpers/gnome-mcp app-update apply --staged <staged>/Gnome.app --target ~/Applications/Gnome.app --wait-pid <pid> --relaunch
# Debug / CI verbs (no UI): check and download+verify without applying
gnome-mcp app-update check [--json]          # latest release vs this binary's version
gnome-mcp app-update fetch --to <dir>        # download + verify into <dir>, print the staged bundle path
```

## Shape

- **Version**: one product version, `MARKETING_VERSION` (xcconfig) == `MCPVersion.current` (repo-checks `version-sync`);
  tags are `v<semver>`. Comparison is strict semver; pre-release tags are ignored. `make release` is the only bump path.
- **`GnomeInstall.AppUpdates`** (new, UI-free, beside the installer that already owns install layout and helper
  lockstep): `UpdateSource` (the repo slug from Info.plist `GnomeUpdateRepository`, default `taisei1989/gnome`) checks
  `gh api repos/<slug>/releases/latest` through `GnomeInstall`'s own `Spawner` (explicit argv and PATH, a timeout, no shell;
  `ProcessRunner` lives in `GnomeIntegrations`, which `gnome-mcp` must not link), parses into a domain `UpdateOffer` (version,
  tag, notes, published date, asset names) — wire JSON stays internal. `fetch` runs `gh release download v<x> --pattern
  'Gnome-<x>.zip' --pattern SHA256SUMS --dir <staging>`, verifies the SHA-256, extracts with `ditto -x -k`, and validates
  the bundle (CFBundleIdentifier `dev.gnome.app`, CFBundleShortVersionString == x, `codesign --verify --deep --strict`,
  embedded `gnome-mcp --version` == x). `apply` (the helper verb) waits for the pid to exit, moves the target aside
  (`Gnome.app.old-<ts>`, same volume), moves the staged bundle in (copying next to the target first if staging is on
  another volume), relaunches with `/usr/bin/open`, removes the old bundle; on any failure it moves the old bundle back
  and relaunches it. Every step logs to `~/Library/Logs/Gnome/update.log`. Staging: `~/Library/Caches/dev.gnome.app/Updates/<x>/`.
  Error codes: `gh_not_found`, `gh_not_logged_in`, `no_release`, `network`, `checksum_mismatch`, `invalid_bundle`,
  `not_installed` (running from a build directory: updates are disabled with an explanation), `apply_failed`.
- **Eligibility**: install/apply only when the running bundle lives in `/Applications` or `~/Applications` and is a
  Release build; a Debug/dev build can still *check* (shows the result, button disabled with the reason).
- **GnomeModel**: `UpdateState` (closed enum above) owned by `Gnome`, written only by the update intents; the periodic
  check is scheduled through `Gnome.spawn` with the injectable clock; the auto-check preference is UserDefaults
  `gnome-update-auto` (default on). `AppCommand.checkForUpdates` (Gnome menu) and `AppCommand.installUpdate`
  (enabled iff `.available` and eligible) are table entries (A19). New user-visible strings go into `L10n` (they are
  product strings, not reference text; list them, rule R13).
- **GnomeUI**: Settings › 一般 gets an 「アップデート」 section (current version, status line, 「アップデートを確認」,
  「アップデートして再起動」, 「自動的に確認する」 toggle); the sidebar footer shows the offer row only while `.available`;
  the confirmation is a native sheet/dialog with the release notes as plain text.
- **Release workflow** (`.github/workflows/release.yml`, on `push: tags: ['v*']`): macOS runner, newest Xcode 26.x,
  assert tag == MARKETING_VERSION, `make app` (Release, ad-hoc by default; a `GNOME_SIGN_IDENTITY` secret switches to a
  real identity later), `ditto -c -k --keepParent` → `Gnome-<x>.zip`, `SHA256SUMS`, `gh release create v<x>
  --generate-notes --verify-tag` with `contents: write`. CI on PRs does not publish.
- **First install**: `scripts/install-app.sh` (`make install-app`): a release-asset-only path (a fresh machine has no built
  `gnome-mcp`): `gh release download`, `shasum` against SHA256SUMS, `ditto -x -k`, the same identity / version / `codesign` /
  helper checks, then the downloaded bundle's own `gnome-mcp app-update apply` (the one swap, with rollback) into
  `~/Applications/Gnome.app` and `open`. It never touches agent configs; the app's own launch installs `gnome-mcp` into `~/.taskboard/bin`
  (lockstep). Agent registration stays `make migrate` (human only).

## Tradeoffs accepted

- We accept `gh` as a hard dependency of updates in exchange for zero stored credentials and private-repo support; when
  `gh` is missing or logged out the app says so and links the fix.
- We accept SHA-256 from the same release as an integrity (not authenticity) check, because the channel is an
  authenticated TLS download from the configured release repository. A Developer ID + notarization upgrade adds authenticity.
- We accept a one-time Keychain prompt after each ad-hoc update in exchange for not managing a self-signed certificate.
- We accept a custom updater instead of Sparkle: Sparkle assumes a public appcast and code-signing identity checks that
  ad-hoc builds do not satisfy; ours reuses the module's `Spawner`, the installer's verify-then-swap pattern
  and the helper we already ship.

## Alternatives considered

- **Sparkle 2 with an appcast** — the standard for Developer ID apps; rejected now for the private-repo authentication
  and ad-hoc identity checks, reconsider after a Developer ID exists.
- **Rebuild from source in the app** (`git pull && make app`) — needs the full toolchain at update time, minutes of
  build, and fails on any local change; release artifacts are reproducible and fast.
- **The old app swaps itself before quitting** — replaces the bundle of a running process and cannot roll back if the
  move fails halfway; the new bundle's helper doing it after exit is the safe order.

## Implementation notes (2026-11-30)

What the code does that the first draft did not say, and why.

- **`gh` through `Spawner`, not `ProcessRunner`.** `GnomeInstall` may depend only on `JSCompat` and `TaskboardParity` (the layer
  table), and the `gnome-mcp` binary agents spawn links `GnomeInstall` but must not link `GnomeIntegrations`
  (`ProcessRunner`'s own header says so). `AppUpdater` therefore spawns `gh` with the module's `Spawner`: the same explicit argv
  and PATH (`~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, then `$PATH`), a timeout, no shell, and a replaceable tool
  directory list for tests. An unrecognised `gh` failure is `network` (there is no catch-all code).
- **Two-step fetch.** `download` and `stage` are separate calls (`fetch` is both), so the model can show 「ダウンロード中…」 and
  「検証中…」 as separate states without a callback. `UpdateState` is `.idle .checking .upToDate(v) .available(UpdateOfferFacts)
  .downloading .verifying .readyToRelaunch .failed(code:)`; the model exposes `UpdateOfferFacts` (strings only), not
  `GnomeInstall.UpdateOffer` (rule M6).
- **Where the confirmation lives.** The sidebar row opens a sheet (`Sheet.update`: the notes, 「キャンセル」,
  「アップデートして再起動」). Settings shows the same notes inline with the same button instead of a second sheet: Settings is its
  own window, and a sheet hosted by the main window would open behind it.
- **The shell quits.** `AppLifecycle` mirrors `.readyToRelaunch` into `NSApp.terminate` (the one thing it does about updates); the
  model has already started the staged helper by then (`AppUpdater.launchApply`: `posix_spawn` with `POSIX_SPAWN_SETSID`, output
  to `update.log`).
- **Polling needs installability.** The 10 s / 6 h check runs only for a bundle that could install the result (a Release build in
  an Applications folder, not run against `TASKBOARD_FILE`). A Debug build, a build directory or a `make run-dev` run never reaches
  out on its own; the menu item and Settings still check on demand and say why the install button is off.
- **CLI.** `check [--json] [--repo]`, `fetch --to <dir> [--version x.y.z] [--repo]` (any release, newer or not), `apply --staged
  --target [--wait-pid] [--relaunch] [--wait-timeout]`. `apply` refuses to replace a bundle that is not `dev.gnome.app`, refuses
  relative paths (it runs detached, with an unrelated working directory), and removes the staging directory only when it is inside
  `~/Library/Caches/dev.gnome.app/Updates`.
- **Release hygiene.** `make release` cuts only from `main`, on a clean tree equal to `origin/main`, and asks before it commits
  (`--yes`, `--dry-run`). The workflow also runs `make app-test`, verifies the bundle the way the updater will (identity, version,
  `codesign`, helper) before packaging, and smoke-tests the published release with `gnome-mcp app-update fetch`. The repo's tests
  derive versions from `MCPVersion.current` (none spells `1.0.0`), so the release commit stays green.
- **Still open.** No Developer ID yet: an ad-hoc update may raise the Keychain prompt once. `GNOME_SIGN_IDENTITY` only switches
  the identity `xcodebuild` signs with; importing the certificate and notarizing are the next change. No update lock: two helpers
  started at once would both try the swap (the model never starts two).

## New user-visible strings (rule R13)

Product strings, not reference text; all in `GnomeModel/L10n.swift`.

| Constant | Text |
|---|---|
| `updates` | アップデート |
| `currentVersion` | 現在のバージョン |
| `checkForUpdates` | アップデートを確認 |
| `checkForUpdatesMenu` | アップデートを確認… |
| `installUpdate` | アップデートして再起動 |
| `autoCheckForUpdates` | 自動的に確認する |
| `updateNotChecked` | まだ確認していません |
| `updateUpToDate(v)` | 最新です (v) |
| `updateAvailable(v)` | 新しいバージョン v |
| `updateAvailableToast(v)` | 新しいバージョン v があります |
| `updateDownloading` / `updateVerifying` / `updateRestarting` | ダウンロード中… / 検証中… / 再起動しています… |
| `updateReleaseNotes` / `updateNoNotes` | リリースノート / リリースノートはありません |
| `updatePublished(day)` | day 公開 |
| `updatePromptTitle(v)` | Gnome v にアップデートしますか? |
| `updatePromptMessage` | ダウンロードして検証したあと、Gnome を終了して入れ替え、自動的に開き直します。 |
| `updateBlockedDebug` | 開発ビルドではアップデートをインストールできません。 |
| `updateBlockedNotInApplications` | Gnome を「アプリケーション」フォルダに移すとアップデートできます。 |
| `updateBlockedNotWritable` | インストール先のフォルダに書き込めないため、アップデートできません。 |
| `updateFailure(gh_not_found)` | gh が見つかりません。brew install gh を実行してください。 |
| `updateFailure(gh_not_logged_in)` | gh にログインしていません。gh auth login を実行してください。 |
| `updateFailure(no_release)` | 公開されているリリースが見つかりません。 |
| `updateFailure(network)` | GitHub に接続できません。ネットワークを確認してください。 |
| `updateFailure(checksum_mismatch)` | ダウンロードしたファイルの検証に失敗しました。 |
| `updateFailure(invalid_bundle)` | ダウンロードしたアプリが正しくありません。 |
| `updateFailure(not_installed)` | the `updateBlockedNotInApplications` text |
| `updateFailure(apply_failed)` | アップデートを適用できませんでした。 |
| `updateFailure(other)` | アップデートに失敗しました。 |
