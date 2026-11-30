// The key a link's favicon is cached and drawn under, and the page the icon service is asked about for it.
//
// A link's icon is keyed by its lowercased hostname, except on the sites below: several apps with icons of their own
// share one host there (Docs, Sheets and Slides all live on docs.google.com, and the icon service answers the bare host
// with Google's "G"). Such an app is keyed `<host>/<first path segment>` (`docs.google.com/document`) and the icon service
// is asked about that app's own page; an app that owns its whole host is keyed `<host>/` (`drive.google.com/`). A table key
// is never a bare hostname, so it lives in memory for the session (`favicons.json` keeps host-shaped keys only) and an
// older host-keyed icon cached under the same host (the icon service's generic globe for drive.google.com) never hides it.
// Google Forms and Drawings get the same icon from either request, so they stay on the host.
//
// MARK: Usage
//
//   FaviconKey.of(url)                  // "docs.google.com/spreadsheets" for docs.google.com/spreadsheets/u/0/d/<id>/edit
//   FaviconKey.of(url)                  // "github.com" for every other link: the lowercased hostname
//   FaviconKey.page(for: key)           // "https://docs.google.com/document/"; nil for a plain host key

public import JSCompat
public import TaskboardCore

public enum FaviconKey {
  /// One app that has its own icon: `segment` is the first path segment that names it on a shared host (nil: every path
  /// on the host). Its key and the page the icon service is asked about are both derived from these two fields, so the
  /// page can never name a host other than the key's.
  private struct App: Sendable {
    let host: JSString
    let segment: JSString?

    var key: JSString { host + "/" + (segment ?? "") }
    var page: JSString { JSString("https://") + host + "/" + (segment.map { $0 + "/" } ?? "") }
  }

  private static let apps: [App] = [
    App(host: "docs.google.com", segment: "document"),
    App(host: "docs.google.com", segment: "spreadsheets"),
    App(host: "docs.google.com", segment: "presentation"),
    App(host: "drive.google.com", segment: nil),
  ]

  /// The key of `url`: its app's key when it is one of the table's, else its lowercased hostname.
  public static func of(_ url: HTTPURL) -> JSString {
    let host = url.hostname
    let onHost = apps.filter { $0.host == host }
    guard !onHost.isEmpty else { return host }
    let segment = JSURL(url.href)?.pathname.split("/").first { !$0.isEmpty }
    return onHost.first { $0.segment == nil || $0.segment == segment }?.key ?? host
  }

  /// The page the icon service is asked about for a table key; nil for any other key (a plain host).
  static func page(for key: JSString) -> JSString? { apps.first { $0.key == key }?.page }
}
