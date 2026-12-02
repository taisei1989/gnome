# GnomeIntegrations

The product's contact with the outside world: the T3 Code bridge (ported from `t3-bridge.mjs`, CLI contract intact),
`gh`, web titles, favicons, child processes. UI-free: no AppKit; opening a URL goes through `URLOpening`.
Root rules ([AGENTS.md](../../AGENTS.md)) apply; these add to them.

- **I1** Error strings shown to users are verbatim from the reference bridge and app, and the bridge CLI contract is
  checked by `bridge-probe.mjs` against `taskboard-testhost t3-bridge`. **[tool]** (conformance)
- **I2** Spawn processes with explicit argv and an explicit PATH through `ProcessRunner`. Never a shell string; the
  reference's `shellQuote` existed only because it had no argv API. **[tool]** (repo-checks `banned` bans shell paths)
- **I3** Results go back through the store as commands (`.setLinkMeta`, `.recordRun`); this module never writes a file.
  **[tool]** (repo-checks `banned`)
- **I4** Notion, Slack and Google link titles resolve natively (ADR 0002; divergence D9 is withdrawn, D15 is Google):
  `NotionConnector` (hosted MCP, OAuth 2.1 public client), `SlackConnector` (a pasted User OAuth Token) and
  `GoogleConnector` (a Google "Desktop app" OAuth client: the app's own, from its bundle, or one the user pastes; the Drive API
  with the `drive.readonly` scope; [docs/GOOGLE.md](../../docs/GOOGLE.md)), four verbs each (`status`, `connect`, `disconnect`,
  `title`). OAuth always uses PKCE S256 and `state` validation; `resource` (RFC 8707) is sent only to servers that implement it (Notion,
  not Google). A refresh is single-flight per connector, and a rejected refresh means `needsReauth`, never a silent
  disconnect. Every authorized Google Drive API request (a title) goes through the one `authorized`
  loop (one refresh per credential epoch; an answer obtained under a replaced or disconnected account is dropped). The credential
  records the scopes the token endpoint granted (`GoogleCredential.grantedScopes`); `status()` is `.needsReauth` when
  `drive.readonly` is not among them (a legacy item has none), while `title(for:)` keys off the stored `needsReauth` flag
  alone, so titles keep working until the user reconnects. Google's Bearer goes only to the
  Drive API, with no redirect followed (an authenticated
  request through the connector's own session and `RefuseHTTPRedirects`, as [ADR 0004](../../docs/adr/0004-public-link-transport.md)
  keeps for Drive, Slack and Notion; never the anonymous `PreviewClient`, which carries no header). A Google link keeps
  `kind: web` on disk (R4); `LinkSource` routes it by its Drive file id. **[test]** (a fake authorization server)
- **I5** The browser is injected (`WebAuthorizer`, `URLOpening`). Never import `AuthenticationServices`, `AppKit` or
  `SwiftUI` here; `Security` and `CryptoKit` are allowed (Keychain, PKCE). **[tool]** (repo-checks `imports`, `layers`)
- **I6** Wire types (OAuth metadata, token sets, MCP results, Slack envelopes) are `internal`. Connectors expose only
  domain verbs and `LinkErrorCode`s, so the app cannot depend on a transport type. **[build]** (access control) +
  **[test]** (an API-surface test fails on a public wire type)
- **I7** A new `LinkErrorCode` needs a help text in `L10n.linkErrorHelp` (GnomeModel). That function parses the persisted
  string with `LinkErrorCode(rawValue:)`, falls back to `failed`, then runs an exhaustive `switch`, so a missing text does
  not compile. **[build]**
- **I8** Secrets live only in the Keychain, through `SecretStore`. `SecItem*` is called only in `Keychain.swift`
  (`KeychainSecretStore`); `UserDefaults` and `@AppStorage` never hold a key containing token, secret, credential or
  password. **[tool]** (repo-checks `banned` `secitem-only-in-keychain`, `secrets-in-keychain-only`)
- **I9** Tests never reach the real network, a real `gh` or `t3`, or the real Keychain service. HTTP is a `FakeServer`
  (`Tests/FakeNetwork.swift`: a `URLProtocol` that claims every request of its session, so an unknown host fails instead of going
  out), tools are scripts in a temp `HOME` with `ProcessRunner(searchPrefix:)` replacing `~/.local/bin:/opt/homebrew/bin:/usr/local/bin`
  (a developer's own `gh` is otherwise found first), secrets are `InMemorySecretStore`, and the one Keychain test uses a service
  name of its own. **[test]**
- **I10** Where this module re-implements a JS regular expression (`LinkTitles.swift`) it is matched by hand on UTF-16 units and pinned
  by `Tests/Vectors/link-titles.json`, generated from the oracle by `conformance/harness/link-vectors.mjs` (never edited by hand).
  **[test]**
- **I11** `AutomationReader` is read-only (rule I3): manifests in `<board dir>/automations`, run records (last 500 lines, bad lines
  counted), `launchctl print gui/<uid>/<label>` through `ProcessRunner` (a non-zero exit or "Could not find service" is not loaded;
  anything unparsable is unknown), heartbeat mtime, log tail, prompt text capped at 256 KB. Unknown fields are ignored; a broken
  manifest is listed, never fatal. Tests use temp directories and a canned `Launchctl`. **[test]** (`AutomationReaderTests`)
- **I12** `discoverSkills` (`SkillDirectory.swift`) is read-only (rule I3): a skill is a directory (or a link to one) holding a `SKILL.md`,
  under `<home>/.agents/skills`, `<home>/.claude/skills` and, for a project, `<root>/.claude/skills` and `<root>/.agents/skills`; a
  dot-named entry, a plain file and a missing directory are not skills. The result is unique and sorted. The `async` overload over
  several project roots is `@concurrent` (the reads never run on the caller's main actor). Tests use temp directories, never the
  real `~/.claude` or `~/.agents`. **[test]** (`SkillDirectoryTests`)
