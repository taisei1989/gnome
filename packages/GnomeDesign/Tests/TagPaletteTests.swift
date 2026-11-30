import Testing

@testable import GnomeDesign

/// 02 section A.8: the 31-multiplier hash over lowercased scalars, UInt32 wrapping, modulo 8.
struct TagPaletteTests {
  /// Every test vector of A.8 (computed with the original JavaScript).
  @Test(
    arguments: [
      ("design", 6), ("search", 0), ("bug", 4), ("Bug", 4), ("BUG", 4), ("board", 6), ("docs", 3), ("mcp", 2),
      ("links", 1), ("feature", 6), ("バグ", 0), ("設計", 3), ("😀", 0), ("a", 1), ("ß", 7), ("", 0), ("mcp ", 6),
    ] as [(String, Int)])
  func specVector(tag: String, index: Int) {
    #expect(TagPalette.index(for: tag) == index, "\(tag.debugDescription)")
  }

  @Test func caseInsensitive() {
    #expect(TagPalette.index(for: "Bug") == TagPalette.index(for: "bug"))
    #expect(TagPalette.index(for: "BUG") == TagPalette.index(for: "bug"))
  }

  @Test func theHashWrapsAt32Bits() {
    // A long tag overflows UInt32 many times; the result is still a slot and equals the incremental wrapping hash.
    let tag = String(repeating: "overflow", count: 40)
    var hash: UInt32 = 0
    for scalar in tag.unicodeScalars { hash = hash &* 31 &+ scalar.value }
    #expect(TagPalette.index(for: tag) == Int(hash % 8))
  }

  @Test func indexIsAlwaysASwatch() {
    for tag in ["", "x", "日本語のタグ", "emoji 😀😀", "ΑΣ", "İ"] {
      #expect((0..<TagPalette.count).contains(TagPalette.index(for: tag)))
    }
  }
}
