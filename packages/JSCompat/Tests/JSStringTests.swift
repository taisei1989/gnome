import Foundation
import Testing

@testable import JSCompat

@Suite("JSString")
struct JSStringTests {
  @Test func lengthCountsUTF16Units() {
    #expect(JSString("a").length == 1)
    #expect(JSString("😀").length == 2)  // validateNotice: 151 emoji = 302 units
  }

  @Test func loneSurrogatesSurvive() {
    let lone = JSString(units: [0xD83D])
    #expect(lone.length == 1)
    #expect(lone.units == [0xD83D])
    #expect(lone.string == "\u{FFFD}")  // lossy only at the UI boundary
  }

  @Test func orderIsCodeUnitOrder() {
    #expect(JSString("a") < JSString("b"))
    #expect(JSString("😀") < JSString("\u{FFFF}"))  // 0xD83D < 0xFFFF, not scalar order
    #expect(JSString("2026-01-01T00:00:00.000Z") < JSString("2026-01-01T00:00:01.000Z"))
  }

  @Test func concatenationAndPrefix() {
    #expect(JSString("TB-") + JSString("7") == "TB-7")
    #expect(JSString("gcal:evt").startsWith("gcal:"))
    #expect(!JSString("Gcal:evt").startsWith("gcal:"))  // case-sensitive
  }

  @Test func trimUsesECMAWhitespace() {
    #expect(JSString("\u{FEFF}\u{A0} x \u{2028}").trim() == "x")
    #expect(JSString("\u{200B}x").trim() == "\u{200B}x")  // U+200B is NOT whitespace in JS
  }

  @Test func toLowerCaseHasFinalSigma() {
    #expect(JSString("ΑΣ").toLowerCase() == "ας")
    #expect(JSString("İ").toLowerCase().length == 2)  // i + U+0307
  }

  @Test func spotChecks() {
    #expect(JSString("abc").slice(-2) == "bc")
    #expect(JSString("a😀b").slice(1, 2).units == [0xD83D])  // splits the pair, like JS
    #expect(JSString("7").padStart(2, "0") == "07")
    #expect(JSString("a\nb\n").split("\n") == ["a", "b", ""])
    #expect(JSString("").split("\n") == [""])
    #expect(JSString("abc").endsWith("bc"))
    #expect(JSString("abcabc").indexOf("c", from: 3) == 5)
    #expect([JSString("a"), JSString("b")].joined(separator: ", ") == "a, b")
    #expect(JSString("a😀").codePoints == [0x61, 0x1F600])
    #expect(JSString("a😀").codePointCount == 2)
  }
}

@Suite("JSString vs the oracle")
struct StringVectorTests {
  static let vectors = Vectors.string

  @Test func utf8DecodeMatchesNodeBufferToString() throws {
    var run = VectorRun("string/utf8Decode")
    for v in try Self.vectors.get().utf8Decode {
      let bytes = stride(from: 0, to: v.hex.count, by: 2).map { i -> UInt8 in
        let start = v.hex.index(v.hex.startIndex, offsetBy: i)
        return UInt8(v.hex[start..<v.hex.index(start, offsetBy: 2)], radix: 16) ?? 0
      }
      let got = JSString(utf8Decoding: bytes)
      run.check(got == v.out.js, "\(v.hex): got \(show(got)), want \(show(v.out.js))")
      // the same through a non-contiguous collection
      run.check(JSString(utf8Decoding: bytes.lazy.map { $0 }) == v.out.js, "\(v.hex) via lazy collection")
    }
    run.finish()
  }

  @Test func utf8EncodeMatchesNodeBufferFrom() throws {
    var run = VectorRun("string/utf8Encode")
    for v in try Self.vectors.get().utf8Encode {
      let got = v.in.js.utf8Bytes.map {
        String($0, radix: 16).count == 1 ? "0" + String($0, radix: 16) : String($0, radix: 16)
      }
      .joined()
      run.check(got == v.hex, "\(show(v.in.js)): got \(got), want \(v.hex)")
    }
    run.finish()
  }

  @Test func trimMatchesNode() throws {
    let vectors = try Self.vectors.get()
    var run = VectorRun("string/trim")
    // exhaustive over every UTF-16 code unit: the ECMA-262 WhiteSpace + LineTerminator set
    let whitespace = Set(vectors.trimUnits)
    for unit in UInt16.min...UInt16.max {
      run.check(JSString(units: [unit]).trim().isEmpty == whitespace.contains(unit), "unit \(String(unit, radix: 16))")
    }
    for v in vectors.trim {
      let got = v.in.js.trim()
      run.check(got == v.out.js, "\(show(v.in.js)): got \(show(got)), want \(show(v.out.js))")
    }
    run.finish()
  }

  @Test func toLowerCaseMatchesNode() throws {
    let vectors = try Self.vectors.get()
    var run = VectorRun("string/toLowerCase")
    // exhaustive over every scalar value: the full mapping (identity everywhere the oracle has none)
    var mapped: [UInt32: JSString] = [:]
    for entry in vectors.lowerScalars { mapped[entry.scalar] = entry.out }
    for value in 0...0x10FFFF {
      guard let scalar = Unicode.Scalar(UInt32(value)) else { continue }
      let input = JSString(String(Character(scalar)))
      let want = mapped[UInt32(value)] ?? input
      let got = input.toLowerCase()
      run.check(got == want, "U+\(String(value, radix: 16, uppercase: true)): got \(show(got)), want \(show(want))")
    }
    // contexts: Final_Sigma, lone surrogates, mixed text
    for v in vectors.toLowerCase {
      let got = v.in.js.toLowerCase()
      run.check(got == v.out.js, "\(show(v.in.js)): got \(show(got)), want \(show(v.out.js))")
    }
    run.finish()
  }

  @Test func sliceMatchesNode() throws {
    var run = VectorRun("string/slice")
    for v in try Self.vectors.get().slice {
      let got = v.in.js.slice(v.start, v.end)
      run.check(got == v.out.js, "\(show(v.in.js)).slice(\(v.start), \(String(describing: v.end))): got \(show(got))")
    }
    run.finish()
  }

  @Test func includesStartsWithEndsWithIndexOfMatchNode() throws {
    let vectors = try Self.vectors.get()
    var run = VectorRun("string/includes+startsWith+endsWith+indexOf")
    for v in vectors.includes {
      run.check(v.in.js.includes(v.needle.js) == v.out, "includes \(show(v.in.js)) \(show(v.needle.js))")
    }
    for v in vectors.startsWith {
      run.check(v.in.js.startsWith(v.needle.js) == v.out, "startsWith \(show(v.in.js)) \(show(v.needle.js))")
    }
    for v in vectors.endsWith {
      run.check(v.in.js.endsWith(v.needle.js) == v.out, "endsWith \(show(v.in.js)) \(show(v.needle.js))")
    }
    for v in vectors.indexOf {
      let got = v.in.js.indexOf(v.needle.js, from: v.from)
      run.check(got == v.out, "indexOf \(show(v.in.js)) \(show(v.needle.js)) from \(v.from): got \(got), want \(v.out)")
    }
    run.finish()
  }

  @Test func padStartMatchesNode() throws {
    var run = VectorRun("string/padStart")
    for v in try Self.vectors.get().padStart {
      let got = v.in.js.padStart(v.maxLength, v.fill.js)
      run.check(got == v.out.js, "\(show(v.in.js)).padStart(\(v.maxLength), \(show(v.fill.js))): got \(show(got))")
    }
    run.finish()
  }

  @Test func splitJoinAndCodePointsMatchNode() throws {
    let vectors = try Self.vectors.get()
    var run = VectorRun("string/split+join+codePoints")
    for v in vectors.split {
      let got = v.in.js.split(v.sep.js)
      run.check(got == v.out.map(\.js), "\(show(v.in.js)).split(\(show(v.sep.js)))")
    }
    for v in vectors.join {
      run.check(v.parts.map(\.js).joined(separator: v.sep.js) == v.out.js, "join \(v.parts.count) parts")
    }
    for v in vectors.codePoints {
      run.check(v.in.js.codePoints == v.out, "codePoints \(show(v.in.js))")
    }
    run.finish()
  }

  @Test func regexClassesMatchNodeForEveryCodeUnit() throws {
    let vectors = try Self.vectors.get()
    var run = VectorRun("string/regexClasses")
    let digit = Set(vectors.regexDigit)
    let word = Set(vectors.regexWord)
    let space = Set(vectors.regexSpace)
    for unit in UInt16.min...UInt16.max {
      run.check(JSRegexClass.isDigit(unit) == digit.contains(unit), "\\d \(unit)")
      run.check(JSRegexClass.isWord(unit) == word.contains(unit), "\\w \(unit)")
      run.check(JSRegexClass.isSpace(unit) == space.contains(unit), "\\s \(unit)")
    }
    run.finish()
  }
}
