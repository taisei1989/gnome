import AppKit
import Foundation
import Testing

@testable import GnomeDesign

/// Checks the native colors against the recorded taskboard design palette.
@MainActor
struct StylesheetParityTests {
  private struct Palette: Decodable {
    let light: [String: String]
    let dark: [String: String]
    let tags: [String]

    static func load() throws -> Self {
      try JSONDecoder().decode(Self.self, from: Data(contentsOf: Repo.file("conformance/palette.json")))
    }
  }

  private static let cssNames: [GnomeColor: String] = [
    .bg: "bg", .card: "card", .cardHover: "card-hover", .raised: "raised", .border: "border",
    .borderStrong: "border-strong", .text: "text", .muted: "muted", .secondary: "secondary", .tertiary: "tertiary",
    .accent: "accent", .accentHover: "accent-hover", .onAccent: "on-accent", .danger: "danger", .ok: "ok",
    .warn: "warn",
  ]

  @Test func everyTokenHasAStylesheetName() {
    #expect(Set(Self.cssNames.keys) == Set(GnomeColor.allCases))
  }

  @Test func lightValuesMatchTheRootBlock() throws {
    let palette = try Palette.load()
    let root = palette.light.compactMapValues { UInt32($0, radix: 16) }
    for token in GnomeColor.allCases {
      let name = try #require(Self.cssNames[token])
      let expected = try #require(root[name], "--\(name) in :root")
      #expect(token.values.light == expected, "\(token) light: \(String(token.values.light, radix: 16)) vs css")
    }
  }

  @Test func darkValuesMatchTheDarkThemeBlock() throws {
    let palette = try Palette.load()
    let root = palette.light.compactMapValues { UInt32($0, radix: 16) }
    let dark = palette.dark.compactMapValues { UInt32($0, radix: 16) }

    var redefined: Set<String> = []
    for token in GnomeColor.allCases {
      let name = try #require(Self.cssNames[token])
      if let value = dark[name] {
        redefined.insert(name)
        #expect(token.values.dark == value, "\(token) dark")
      } else {
        // Not overridden in dark: identical in both themes (accent, on-accent, ok, warn).
        #expect(token.values.dark == token.values.light, "\(token) is not redefined in dark")
        #expect(token.values.dark == root[name], "\(token) dark falls back to the root value")
      }
    }
    #expect(
      redefined.isSuperset(of: ["bg", "card", "card-hover", "raised", "border", "border-strong", "text", "muted"]))
    #expect(!redefined.isDisjoint(with: ["accent-hover", "danger"]))
    for name in ["accent", "on-accent", "ok", "warn"] { #expect(dark[name] == nil, "--\(name) stays constant") }
    for token in [GnomeColor.accent, .onAccent, .ok, .warn] {
      #expect(token.values.light == token.values.dark && token.values.highContrastLight == nil)
    }
  }

  @Test func retiredTokensDoNotExist() throws {
    // `--sidebar`, `--scrim` and `--ring` are chrome (system-drawn): no case for them.
    let names = Set(Self.cssNames.values)
    #expect(names.isDisjoint(with: ["sidebar", "scrim", "ring"]))
  }

  @Test func tagSwatchesMatchTAG_COLORS() throws {
    let hexes = try Palette.load().tags.compactMap { UInt32($0, radix: 16) }
    #expect(hexes.count == 8)
    #expect(TagPalette.swatches == hexes)
    #expect(TagPalette.count == 8)
  }

  @Test func resolvedColoursMatchTheStylesheetUnderBothAppearances() throws {
    let palette = try Palette.load()
    let root = palette.light.compactMapValues { UInt32($0, radix: 16) }
    let dark = palette.dark.compactMapValues { UInt32($0, radix: 16) }
    for token in GnomeColor.allCases {
      let name = try #require(Self.cssNames[token])
      #expect(resolve(token.nsColor, in: Appearances.aqua) == RGBA(hex: try #require(root[name])), "\(token)")
      #expect(
        resolve(token.nsColor, in: Appearances.darkAqua) == RGBA(hex: try #require(dark[name] ?? root[name])),
        "\(token)")
    }
  }
}
