// MARK: URL host scanning for the JSURL patch table
//
// Two patches of `JSURL.Delta` need to know where the host of a special-scheme URL sits in the raw input and
// what it contains (ada treats an ASCII host and a Unicode host differently when a label starts with `xn--`).
// This is a scan of the WHATWG basic URL parser's first states, not a URL parser: it answers only "where is the
// host" for http / https / ws / wss / ftp / file inputs, and gives up (nil) on anything unusual so that WebURL
// alone decides.

/// The host of a special-scheme URL as it appears in the (preprocessed) raw input.
struct JSURLHostScan {
  /// The input after "remove leading and trailing C0 control or space, remove all ASCII tab or newline".
  var units: [UInt16]
  /// The host's range in `units` (never empty).
  var host: Range<Int>

  /// The host after percent-decoding (WHATWG "host parser" step 1), as UTF-8 bytes.
  var decodedHostBytes: [UInt8] {
    var out: [UInt8] = []
    var index = host.lowerBound
    while index < host.upperBound {
      let unit = units[index]
      if unit == 0x25, index + 2 < host.upperBound, let high = JSURLHostScan.hex(units[index + 1]),
        let low = JSURLHostScan.hex(units[index + 2])
      {
        out.append(UInt8(high << 4 | low))
        index += 3
        continue
      }
      out.append(contentsOf: JSString(units: [unit]).utf8Bytes)
      index += 1
    }
    return out
  }

  var isASCIIAfterPercentDecoding: Bool { decodedHostBytes.allSatisfy { $0 < 0x80 } }

  /// Raw labels of the host (split on the ASCII dot only; the Unicode full stops are handled by `unicodeLabels`).
  var labelStarts: [Int] {
    var starts: [Int] = []
    var start = host.lowerBound
    for position in host {
      if units[position] == 0x2E {
        starts.append(start)
        start = position + 1
      }
    }
    starts.append(start)
    return starts
  }

  /// `xn--` (ASCII case-insensitive) starts a label at `index`.
  func hasXNPrefix(at index: Int) -> Bool {
    guard index + 4 <= host.upperBound else { return false }
    return JSURLHostScan.lower(units[index]) == 0x78 && JSURLHostScan.lower(units[index + 1]) == 0x6E
      && units[index + 2] == 0x2D && units[index + 3] == 0x2D
  }

  /// Writes out the percent-escapes of ASCII letters, digits, `-`, `.` and `_` inside the host (the host parser
  /// percent-decodes first, so this changes nothing but the spelling; other escapes stay, they are not label text).
  mutating func decodePlainEscapes() {
    var out: [UInt16] = []
    var index = host.lowerBound
    while index < host.upperBound {
      if units[index] == 0x25, index + 2 < host.upperBound, let high = JSURLHostScan.hex(units[index + 1]),
        let low = JSURLHostScan.hex(units[index + 2])
      {
        let byte = UInt16(high << 4 | low)
        let plain =
          (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
          || byte == 0x2D || byte == 0x2E || byte == 0x5F
        if plain {
          out.append(byte)
          index += 3
          continue
        }
      }
      out.append(units[index])
      index += 1
    }
    units.replaceSubrange(host, with: out)
    host = host.lowerBound..<host.lowerBound + out.count
  }

  /// Locates the host; nil when the input has no domain host this scan understands.
  init?(_ input: String) {
    var u = Array(input.utf16)
    // "Remove any leading and trailing C0 control or space from input. Remove all ASCII tab or newline."
    while let first = u.first, first <= 0x20 { u.removeFirst() }
    while let last = u.last, last <= 0x20 { u.removeLast() }
    u.removeAll { $0 == 0x09 || $0 == 0x0A || $0 == 0x0D }
    guard let colon = u.firstIndex(of: 0x3A), colon > 0 else { return nil }
    let scheme = u[..<colon].map(JSURLHostScan.lower)
    func isScheme(_ name: String) -> Bool { scheme == Array(name.utf16) }
    var hostStart = colon + 1
    var hostEnd: Int
    if ["http", "https", "ws", "wss", "ftp"].contains(where: isScheme) {
      // special authority: any number of slashes or backslashes, then up to the next / \ ? #
      while hostStart < u.count, u[hostStart] == 0x2F || u[hostStart] == 0x5C { hostStart += 1 }
      var authorityEnd = hostStart
      while authorityEnd < u.count, ![0x2F, 0x5C, 0x3F, 0x23].contains(u[authorityEnd]) { authorityEnd += 1 }
      if let at = u[hostStart..<authorityEnd].lastIndex(of: 0x40) { hostStart = at + 1 }
      hostEnd = hostStart
      while hostEnd < authorityEnd, u[hostEnd] != 0x3A { hostEnd += 1 }
      if hostStart < hostEnd, u[hostStart] == 0x5B { return nil }  // an IPv6 literal
    } else if isScheme("file") {
      // file host: exactly two slashes (or backslashes) after the colon, then up to the next / \ ? #
      guard hostStart + 1 < u.count, [0x2F, 0x5C].contains(u[hostStart]), [0x2F, 0x5C].contains(u[hostStart + 1]) else {
        return nil
      }
      hostStart += 2
      hostEnd = hostStart
      while hostEnd < u.count, ![0x2F, 0x5C, 0x3F, 0x23].contains(u[hostEnd]) { hostEnd += 1 }
    } else {
      return nil
    }
    guard hostStart < hostEnd else { return nil }
    units = u
    host = hostStart..<hostEnd
  }

  static func lower(_ unit: UInt16) -> UInt16 { unit >= 0x41 && unit <= 0x5A ? unit + 0x20 : unit }

  private static func hex(_ unit: UInt16) -> UInt16? {
    switch unit {
    case 0x30...0x39: unit - 0x30
    case 0x41...0x46: unit - 0x41 + 10
    case 0x61...0x66: unit - 0x61 + 10
    default: nil
    }
  }

  /// The decoded host's labels as scalar values, split on the dot and the UTS46 full stops U+3002 U+FF0E U+FF61.
  var unicodeLabels: [[UInt32]] {
    let text = JSString(utf8Decoding: decodedHostBytes).codePoints
    var labels: [[UInt32]] = [[]]
    for scalar in text {
      if scalar == 0x2E || scalar == 0x3002 || scalar == 0xFF0E || scalar == 0xFF61 {
        labels.append([])
      } else {
        labels[labels.count - 1].append(scalar)
      }
    }
    return labels
  }
}

/// RFC 3492 Punycode decoding, only to validate `xn--` labels.
enum JSPunycode {
  /// The code points `label` (without its `xn--` prefix) decodes to; nil on a malformed label.
  static func decode(_ label: [UInt32]) -> [UInt32]? {
    guard label.allSatisfy({ $0 < 0x80 }) else { return nil }
    var output: [UInt32] = []
    var cursor = 0
    if let delimiter = label.lastIndex(of: 0x2D) {
      output = Array(label[..<delimiter])
      cursor = delimiter + 1
    }
    var n: UInt32 = 128
    var i: UInt32 = 0
    var bias: UInt32 = 72
    while cursor < label.count {
      let oldI = i
      var weight: UInt32 = 1
      var k: UInt32 = 36
      while true {
        guard cursor < label.count, let digit = digitValue(label[cursor]) else { return nil }
        cursor += 1
        let (product, overflowedProduct) = digit.multipliedReportingOverflow(by: weight)
        let (sum, overflowedSum) = i.addingReportingOverflow(product)
        if overflowedProduct || overflowedSum { return nil }
        i = sum
        let threshold: UInt32 = k <= bias ? 1 : (k >= bias + 26 ? 26 : k - bias)
        if digit < threshold { break }
        let (nextWeight, overflowedWeight) = weight.multipliedReportingOverflow(by: 36 - threshold)
        if overflowedWeight { return nil }
        weight = nextWeight
        k += 36
      }
      let count = UInt32(output.count + 1)
      bias = adapt(delta: i - oldI, count: count, first: oldI == 0)
      let (nextN, overflowedN) = n.addingReportingOverflow(i / count)
      if overflowedN { return nil }
      n = nextN
      i %= count
      guard n <= 0x10FFFF else { return nil }
      output.insert(n, at: Int(i))
      i += 1
    }
    return output
  }

  private static func digitValue(_ c: UInt32) -> UInt32? {
    switch c {
    case 0x30...0x39: c - 0x30 + 26
    case 0x41...0x5A: c - 0x41
    case 0x61...0x7A: c - 0x61
    default: nil
    }
  }

  private static func adapt(delta: UInt32, count: UInt32, first: Bool) -> UInt32 {
    var d = first ? delta / 700 : delta / 2
    d += d / count
    var k: UInt32 = 0
    while d > (35 * 26) / 2 {
      d /= 35
      k += 36
    }
    return k + (36 * d) / (d + 38)
  }
}
