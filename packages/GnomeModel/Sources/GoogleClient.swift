// The Google OAuth client this build signs in with, from the app bundle: Settings > 連携 > Google is one button when there
// is one, and the paste-your-own-client fields when there is not (a fork or a dev build).
//
// It is a "Desktop app" client of the project that ships Gnome. Google documents that an installed application's client
// secret "is obviously not treated as a secret", so it travels in the bundle: `apps/macos/Config/App.xcconfig` defines
// `GNOME_GOOGLE_CLIENT_ID` / `GNOME_GOOGLE_CLIENT_SECRET` (empty in the repository, filled from the gitignored
// `GoogleClient.xcconfig`), and Info.plist copies them to `GnomeGoogleClientID` / `GnomeGoogleClientSecret`.
//
// MARK: Usage
//
//   GoogleClient(bundle: .main)                       // nil when either Info.plist value is empty or missing
//   GoogleClient(id: " 123.apps... ", secret: "GOCSPX-x")?.id   // trimmed

internal import Foundation

struct GoogleClient: Sendable, Equatable {
  let id: String
  let secret: String

  /// Both parts trimmed; nil when either is missing or empty afterwards.
  init?(id: String?, secret: String?) {
    let id = id?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let secret = secret?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard !id.isEmpty, !secret.isEmpty else { return nil }
    self.id = id
    self.secret = secret
  }

  init?(bundle: Bundle) {
    self.init(
      id: bundle.object(forInfoDictionaryKey: "GnomeGoogleClientID") as? String,
      secret: bundle.object(forInfoDictionaryKey: "GnomeGoogleClientSecret") as? String)
  }
}
