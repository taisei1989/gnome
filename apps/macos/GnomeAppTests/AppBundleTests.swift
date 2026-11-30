// Black-box checks of the built bundle. NOT hosted: the test bundle sits in the same products directory as
// Gnome.app (the scheme builds the app before the tests), so these read files only and never launch anything.

import Foundation
import Testing

private final class BundleAnchor {}

@Suite struct AppBundleTests {
  /// `<products>/Gnome.app`, next to `GnomeAppTests.xctest`.
  private var app: URL {
    Bundle(for: BundleAnchor.self).bundleURL.deletingLastPathComponent().appendingPathComponent("Gnome.app")
  }

  private var infoPlist: NSDictionary? {
    NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
  }

  @Test func embedsTheMCPHelper() {
    let helper = app.appendingPathComponent("Contents/Helpers/gnome-mcp").path
    #expect(FileManager.default.isExecutableFile(atPath: helper), "Gnome.app must embed Contents/Helpers/gnome-mcp")
  }

  /// `GnomeDesign` loads its glyphs from `Bundle.module`: the package's resource bundle must ride along in the app.
  @Test func embedsTheDesignGlyphResources() throws {
    let glyphs = app.appendingPathComponent("Contents/Resources/gnome_GnomeDesign.bundle/Contents/Resources/Glyphs")
    let files = try FileManager.default.contentsOfDirectory(atPath: glyphs.path)
    #expect(files.contains("status-in_progress.svg"))
    #expect(files.contains("provider-claudeAgent.svg"))
  }

  @Test func shipsTheAppIconSet() throws {
    let set = "Contents/Resources/Assets.car"
    #expect(FileManager.default.fileExists(atPath: app.appendingPathComponent(set).path))
    let plist = try #require(infoPlist)
    #expect(plist["CFBundleIconName"] as? String == "AppIcon" || plist["CFBundleIconFile"] != nil)
  }

  @Test func registersTheOAuthRedirectScheme() throws {
    let plist = try #require(infoPlist)
    let types = try #require(plist["CFBundleURLTypes"] as? [[String: Any]])
    let schemes = types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
    #expect(schemes.contains("dev.gnome.app"))
  }

  @Test func exportsTheCardDragType() throws {
    let plist = try #require(infoPlist)
    let types = try #require(plist["UTExportedTypeDeclarations"] as? [[String: Any]])
    let card = types.first { $0["UTTypeIdentifier"] as? String == "dev.gnome.task-reference" }
    let conforms = card?["UTTypeConformsTo"] as? [String]
    #expect(conforms?.contains("public.data") == true)
  }

  /// The in-app updater reads its repository from here (ADR 0003); a bundle without it would silently use the default.
  @Test func namesTheUpdateRepository() throws {
    let plist = try #require(infoPlist)
    #expect(plist["GnomeUpdateRepository"] as? String == "taisei1989/gnome")
  }

  /// The Google OAuth client comes from build settings (Config/App.xcconfig, GoogleClient.xcconfig): both keys are always
  /// there, empty in a build without a client, and never the unexpanded `$(...)` of a build setting that did not resolve.
  @Test func carriesTheGoogleClientKeysExpandedOrEmpty() throws {
    let plist = try #require(infoPlist)
    let id = try #require(plist["GnomeGoogleClientID"] as? String)
    let secret = try #require(plist["GnomeGoogleClientSecret"] as? String)
    #expect(!id.contains("$(") && !secret.contains("$("))
    #expect(id.isEmpty == secret.isEmpty, "a client is both parts or nothing")
  }

  /// The release workflow zips THIS bundle and the updater validates it: the identity it checks must be the real one.
  @Test func hasTheIdentityTheUpdaterValidates() throws {
    let plist = try #require(infoPlist)
    #expect(plist["CFBundleIdentifier"] as? String == "dev.gnome.app")
    #expect((plist["CFBundleShortVersionString"] as? String)?.split(separator: ".").count == 3)
  }

  /// An instrumented binary writes `default.profraw` into the working directory of whoever runs it, and agents run the embedded
  /// helper from their project directories. `make` builds with coverage off (Makefile, `XCODEBUILD`); this fails the moment a
  /// bundle ships with it on, whatever built it.
  @Test func shipsNoCoverageInstrumentation() throws {
    for relative in ["Contents/Helpers/gnome-mcp", "Contents/MacOS/Gnome"] {
      let data = try Data(contentsOf: app.appendingPathComponent(relative))
      #expect(data.range(of: Data("__llvm_prf".utf8)) == nil, "\(relative) carries LLVM profiling sections")
    }
  }

  @Test func enforcesAppTransportSecurity() throws {
    let plist = try #require(infoPlist)
    #expect(plist["NSAppTransportSecurity"] == nil)
  }

  @Test func targetsMacOS26() throws {
    let plist = try #require(infoPlist)
    #expect(plist["LSMinimumSystemVersion"] as? String == "26.0")
  }
}
