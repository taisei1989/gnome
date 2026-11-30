import Testing

@testable import JSCompat

/// The fast paths of `JSString` against the plain definition they shortcut.
@Suite("JSString fast paths")
struct JSStringFastPathTests {
  static let samples: [String] = [
    "", "a", "TB-1", "in_progress", "https://example.com/a/b?c=d#e", String(repeating: "x", count: 15),
    String(repeating: "y", count: 16), String(repeating: "z", count: 300), "a\u{0}b", "\u{7F}", "\u{80}", "é",
    "日本語のタイトル", "😀", "x😀y", "ASCII then 日本", "\n\t\r", "Mixed Case 123", "ΑΣ", "İ",
  ]

  @Test func initFromStringIsItsUTF16() {
    for sample in Self.samples {
      #expect(JSString(sample).units == Array(sample.utf16), "\(sample.debugDescription)")
      #expect(JSString(stringLiteral: sample).units == Array(sample.utf16), "\(sample.debugDescription)")
    }
    // a bridged / non-contiguous String still converts
    let bridged = String(decoding: Array("héllo wörld".utf16), as: UTF16.self)
    #expect(JSString(bridged).units == Array(bridged.utf16))
    var built = ""
    for scalar in "built piece by piece 日本".unicodeScalars { built.unicodeScalars.append(scalar) }
    #expect(JSString(built).units == Array(built.utf16))
  }

  @Test func asciiToLowerCaseIsUnchangedOrMapped() {
    for sample in Self.samples where sample.utf16.allSatisfy({ $0 < 0x80 }) {
      let expected = Array(sample.utf16).map { $0 >= 0x41 && $0 <= 0x5A ? $0 | 0x20 : $0 }
      #expect(JSString(sample).toLowerCase().units == expected, "\(sample.debugDescription)")
    }
  }
}
