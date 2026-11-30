// GnomeIntegrations: native replacements for the artifact's host capabilities that talk to the
// outside world: `t3` (T3 Code), `gh`, the web (curl -> URLSession), favicons, child processes.
// Node is NOT a runtime dependency: t3-bridge.mjs is ported here with its CLI contract intact
// (catalog/start JSON, first-line-of-error, every Japanese error string), and proven by running
// the reference bridge-probe.mjs against `taskboard-testhost t3-bridge catalog|start`.
//
// UI-free on purpose: opening a URL (NSWorkspace) goes through the injected `URLOpening` seam, so
// this module never imports AppKit and the testhost can record instead of opening.
//
// MARK: Usage
//
//   // Run dialog
//   let catalog = try await bridge.catalog()                                  // 30s budget
//   let selection = reconcileRun(catalog, wanted: prefs.savedRunSelection)     // always valid or nil
//   let started = try await bridge.start(.init(selection: selection!, title: "TB-12 Fix", message: text))  // 90s
//   try await store.apply(.recordRun("TB-12", started.runRecord(selection: selection!, at: now)))
//   // Link titles + favicons: fed every board snapshot; writes back through the store
//   await enricher.consider(board)

public import Foundation
public import JSCompat
public import TaskboardCore

// MARK: - Links and favicons

/// Codes persisted in `link.error` (`^[a-z_]{2,40}$`, else "failed"). Help text lives in the app's L10n.
public enum LinkErrorCode: String, Sendable, CaseIterable {
  case ghNotLoggedIn = "gh_not_logged_in"
  case ghNotFound = "gh_not_found"
  case ghFailed = "gh_failed"
  case noTitle = "no_title"
  case fetchFailed = "fetch_failed"
  case badURL = "bad_url"
  case unsupported
  case failed
  // Round 2 (native connectors, ADR 0002): help text in the app's L10n.linkErrorHelp.
  case notionNotConnected = "notion_not_connected"
  case slackNotConnected = "slack_not_connected"
  case slackNotFound = "slack_not_found"
  case googleNotConnected = "google_not_connected"
  case googleNotFound = "google_not_found"
  // Reference-only codes (claude.ai connectors) are still DISPLAYED if present in old data:
  case noChildprocess = "no_childprocess"
  case noMCP = "no_mcp"
  case serverNotConnected = "server_not_connected"
  case needsReauth = "needs_reauth"
  case notInManifest = "not_in_manifest"
  case approvalRequired = "approval_required"
}

/// Native Notion link-title resolution (divergence D9 is withdrawn). Implemented by `NotionConnector` (Connectors.swift:
/// OAuth 2.1 public client against Notion's hosted MCP, `notion-fetch`); a fake in tests.
public protocol NotionTitleResolver: Sendable {
  func title(for url: HTTPURL) async throws -> JSString
}

/// Native Slack link-title resolution. Implemented by `SlackConnector` (a pasted User OAuth Token, `conversations.replies`);
/// the reference's `slackTitleFromResult` rules (first message line, mentions flattened, 80 code points, fallback
/// "Slackメッセージ") are the behaviour to keep.
public protocol SlackTitleResolver: Sendable {
  func title(for url: HTTPURL) async throws -> JSString
}

/// Native Google Docs / Sheets / Slides / Drive link-title resolution. Implemented by `GoogleConnector` (the Drive API
/// `files.get` name); a fake in tests.
public protocol GoogleTitleResolver: Sendable {
  func title(for url: HTTPURL) async throws -> JSString
}

/// The preview image of a Google link (Gnome only, on top of D15): the encoded thumbnail of the file, nil on any trouble
/// (no connection, no thumbnail, an unexpected answer). Implemented by `GoogleConnector`; a fake in tests.
public protocol GoogleThumbnailResolver: Sendable {
  func thumbnail(for url: HTTPURL) async -> Data?
}

/// Which resolver a link goes to. `LinkKind` is persisted in `board.json` and frozen (R4), so a Google link stays
/// `kind: web` on disk; the routing is derived here, from the url, and only inside the enricher.
public enum LinkSource: Sendable, Hashable {
  case github, notion, slack, google, web

  public init(_ link: Link) {
    switch link.kind {
    case .github: self = .github
    case .notion: self = .notion
    case .slack: self = .slack
    case .web: self = GoogleDriveURL.file(in: link.url) == nil ? .web : .google
    }
  }
}
