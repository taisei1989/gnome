import Testing

@testable import JSCompat

/// `JSString(utf8Decoding:)` decodes well-formed text in a fast loop and hands the first byte that is not the start
/// of a well-formed sequence to the original state machine (`decodeUTF8General`); `utf8Bytes` counts, then writes.
/// The Node vectors pin both against `Buffer`; this pins the fast loop to the state machine on arbitrary bytes, and
/// the writer to the previous per-unit implementation (`referenceUTF8Bytes`) on arbitrary units.
@Suite("UTF-8 transcoding differential")
struct UTF8DifferentialTests {
  /// The `utf8Bytes` of the previous implementation.
  static func referenceUTF8Bytes(_ units: [UInt16]) -> [UInt8] {
    var out: [UInt8] = []
    var index = 0
    while index < units.count {
      let unit = units[index]
      index += 1
      var scalar = UInt32(unit)
      if unit >= 0xD800 && unit <= 0xDBFF, index < units.count, units[index] >= 0xDC00, units[index] <= 0xDFFF {
        scalar = 0x10000 + ((UInt32(unit) - 0xD800) << 10) + (UInt32(units[index]) - 0xDC00)
        index += 1
      } else if unit >= 0xD800 && unit <= 0xDFFF {
        scalar = 0xFFFD
      }
      switch scalar {
      case 0..<0x80: out.append(UInt8(truncatingIfNeeded: scalar))
      case 0x80..<0x800:
        out.append(UInt8(truncatingIfNeeded: 0xC0 | (scalar >> 6)))
        out.append(UInt8(truncatingIfNeeded: 0x80 | (scalar & 0x3F)))
      case 0x800..<0x10000:
        out.append(UInt8(truncatingIfNeeded: 0xE0 | (scalar >> 12)))
        out.append(UInt8(truncatingIfNeeded: 0x80 | ((scalar >> 6) & 0x3F)))
        out.append(UInt8(truncatingIfNeeded: 0x80 | (scalar & 0x3F)))
      default:
        out.append(UInt8(truncatingIfNeeded: 0xF0 | (scalar >> 18)))
        out.append(UInt8(truncatingIfNeeded: 0x80 | ((scalar >> 12) & 0x3F)))
        out.append(UInt8(truncatingIfNeeded: 0x80 | ((scalar >> 6) & 0x3F)))
        out.append(UInt8(truncatingIfNeeded: 0x80 | (scalar & 0x3F)))
      }
    }
    return out
  }

  static func decodeBoth(_ bytes: [UInt8], _ note: @autoclosure () -> String) {
    let fast = bytes.withUnsafeBufferPointer { JSString.decodeUTF8($0) }
    let general = bytes.withUnsafeBufferPointer { JSString.decodeUTF8General($0) }
    #expect(fast == general, "\(note()): \(bytes.map { String($0, radix: 16) })")
  }

  /// Bytes that matter to the decoder: boundaries of every lead range and of the E0 / ED / F0 / F4 second-byte rules.
  static let interesting: [UInt8] = [
    0x00, 0x41, 0x7F, 0x80, 0x8F, 0x90, 0x9F, 0xA0, 0xBF, 0xC0, 0xC1, 0xC2, 0xDF, 0xE0, 0xE1, 0xEC, 0xED, 0xEE, 0xEF,
    0xF0,
    0xF1, 0xF3, 0xF4, 0xF5, 0xF8, 0xFF,
  ]

  /// Every BMP code point, every 13th supplementary one and the plane edges: the lead-byte ranges and the E0 / ED /
  /// F0 / F4 limits are all crossed, in a fraction of the time of all 1.1 million.
  static let sampledCodePoints: [UInt32] =
    Array(0..<0x10000) + Array(stride(from: 0x10000, through: 0x10FFFF, by: 13)) + [
      0x1FFFF, 0x20000, 0x10FFFE, 0x10FFFF,
    ]

  @Test func decoderMatchesTheStateMachineOnArbitraryBytes() {
    var rng = JSONDifferentialTests.Random(state: 51)
    for round in 0..<60_000 {
      let bytes = (0..<rng.next(14)).map { _ in
        rng.next(3) == 0 ? UInt8(rng.next(256)) : rng.pick(Self.interesting)
      }
      Self.decodeBoth(bytes, "round \(round)")
    }
  }

  @Test func decoderMatchesTheStateMachineOnMostlyValidText() {
    var rng = JSONDifferentialTests.Random(state: 52)
    let scalars: [Unicode.Scalar] = [
      "a", "\u{7F}", "é", "\u{7FF}", "\u{800}", "日", "\u{D7FF}", "\u{E000}", "\u{FFFF}", "😀", "\u{10000}", "\u{10FFFF}",
    ]
    for round in 0..<6000 {
      var bytes: [UInt8] = []
      for _ in 0..<rng.next(40) { bytes += Array(String(rng.pick(scalars)).utf8) }
      Self.decodeBoth(bytes, "valid round \(round)")
      guard !bytes.isEmpty else { continue }
      var damaged = bytes
      for _ in 0..<(1 + rng.next(2)) {
        switch rng.next(3) {
        case 0: damaged[rng.next(damaged.count)] = rng.pick(Self.interesting)
        case 1: damaged.removeLast(rng.next(damaged.count))
        default: damaged.insert(rng.pick(Self.interesting), at: rng.next(damaged.count + 1))
        }
        if damaged.isEmpty { break }
      }
      Self.decodeBoth(damaged, "damaged round \(round)")
    }
  }

  @Test func decoderHandlesEverySingleScalarAndSurrogateEncoding() {
    for value in Self.sampledCodePoints {
      if let scalar = Unicode.Scalar(value) {
        Self.decodeBoth(Array(String(scalar).utf8), "U+\(String(value, radix: 16))")
      } else {  // a surrogate: its (invalid) three-byte form
        Self.decodeBoth(
          [0xE0 | UInt8(value >> 12), 0x80 | UInt8((value >> 6) & 0x3F), 0x80 | UInt8(value & 0x3F)], "surrogate")
      }
    }
  }

  @Test func publicInitializerDecodesLikeTheStateMachine() {
    let samples: [[UInt8]] = [
      [], [0x61], Array("日本語😀 text".utf8), [0xEF, 0xBB, 0xBF, 0x7B, 0x7D], [0xED, 0xA0, 0x80], [0xF0, 0x9F, 0x98],
    ]
    for bytes in samples {
      let expected = bytes.withUnsafeBufferPointer { JSString.decodeUTF8General($0) }
      #expect(JSString(utf8Decoding: bytes).units == expected)
      #expect(JSString(utf8Decoding: ArraySlice(bytes)).units == expected)
    }
  }

  @Test func encoderMatchesThePreviousImplementation() {
    var rng = JSONDifferentialTests.Random(state: 53)
    let pool: [UInt16] = [
      0x00, 0x41, 0x7F, 0x80, 0x7FF, 0x800, 0xD7FF, 0xD800, 0xD83D, 0xDBFF, 0xDC00, 0xDE00, 0xDFFF, 0xE000, 0xFFFD,
      0xFFFF,
    ]
    for round in 0..<30_000 {
      let units = (0..<rng.next(12)).map { _ in rng.next(3) == 0 ? UInt16(rng.next(0x10000)) : rng.pick(pool) }
      #expect(JSString(units: units).utf8Bytes == Self.referenceUTF8Bytes(units), "round \(round): \(units)")
    }
    for value in Self.sampledCodePoints where !(0xD800...0xDFFF).contains(value) {
      let units: [UInt16] =
        value < 0x10000
        ? [UInt16(value)] : [UInt16(0xD800 + ((value - 0x10000) >> 10)), UInt16(0xDC00 + ((value - 0x10000) & 0x3FF))]
      #expect(JSString(units: units).utf8Bytes == Self.referenceUTF8Bytes(units), "U+\(String(value, radix: 16))")
    }
  }

  @Test func roundTripOfWellFormedText() {
    var rng = JSONDifferentialTests.Random(state: 54)
    let scalars: [Unicode.Scalar] = ["a", "é", "日", "😀", "\u{0}", "\u{10FFFF}"]
    for _ in 0..<2000 {
      var text = ""
      for _ in 0..<rng.next(60) { text.unicodeScalars.append(rng.pick(scalars)) }
      let js = JSString(text)
      #expect(JSString(utf8Decoding: js.utf8Bytes) == js)
      #expect(js.utf8Bytes == Array(text.utf8))
    }
  }
}
