// MARK: Usage
//
//   // normalizeUrl(raw) for a stored link that is already in href form (every link Gnome wrote):
//   if let same = JSURL.alreadyNormalizedHTTP(raw.trim()) { href = same.href; hostname = same.hostname }
//   else { /* new URL(raw.trim()) through JSURL */ }

extension JSURL {
  /// `new URL(input)` for the narrow family of http(s) URLs that the WHATWG basic URL parser and URL serializer
  /// return unchanged: the result is `input` itself and the host it names, with no WebURL parse. Links read back
  /// from a board file are in this family almost without exception, because `normalizeUrl` wrote them in href form.
  ///
  /// `input` must already be trimmed. The answer is `nil` (take the full parser) for everything outside the family:
  ///   - scheme: exactly `http://` or `https://` in lower case (other cases are lower-cased by the parser);
  ///   - host: a non-empty, plain ASCII domain of `[a-z0-9-]` labels joined by `.`, at most 253 units, each label
  ///     1...63 units, not starting or ending with `-` and without `--` anywhere (no `xn--` A-labels, so no IDNA
  ///     processing and none of the `JSURL.Delta` host patches), the last label starting with a letter (so the host is
  ///     not an IPv4 address, whose "ends in a number" check rewrites it); no userinfo, port, IPv6 or percent-escapes;
  ///   - path: present (the serializer adds `/` to an empty one) and made of `[A-Za-z0-9]` and `- . _ ~ /` only, with
  ///     no `.` or `..` segment (dot segments are resolved) and nothing the path percent-encode set touches
  ///     (space, `"`, `#`, `<`, `>`, `?`, `` ` ``, `{`, `}`, `^`, `%`);
  ///   - query and fragment: if present, non-empty and made of `[A-Za-z0-9]` and `- . _ ~ / = & + , : ; @`, which
  ///     no percent-encode set touches (the empty forms and `'` are left to the full parser);
  ///   - nothing else: no control or non-ASCII unit, no backslash, no second `?` or `#`.
  /// Every URL in the family serializes to the very text it was parsed from (`href == input`), and its `hostname`
  /// is the host as written. `JSURLCanonicalTests` checks this against `JSURL` on every zoo vector, on generated
  /// URLs of the family, and on mutations of them.
  public static func alreadyNormalizedHTTP(_ input: JSString) -> (href: JSString, hostname: JSString)? {
    input.units.withUnsafeBufferPointer { text -> (href: JSString, hostname: JSString)? in
      let count = text.count
      var index: Int
      if count > 8, text[0] == 0x68, text[1] == 0x74, text[2] == 0x74, text[3] == 0x70 {  // "http"
        if text[4] == 0x73 {  // "https://"
          guard text[5] == 0x3A, text[6] == 0x2F, text[7] == 0x2F else { return nil }
          index = 8
        } else {  // "http://"
          guard text[4] == 0x3A, text[5] == 0x2F, text[6] == 0x2F else { return nil }
          index = 7
        }
      } else {
        return nil
      }
      // host: labels of [a-z0-9-] separated by "."
      let hostStart = index
      var labelStart = index
      var previousWasHyphen = false
      while index < count {
        let unit = text[index]
        if unit == 0x2E {
          guard closesLabel(text, from: labelStart, to: index) else { return nil }
          labelStart = index + 1
          previousWasHyphen = false
        } else if unit == 0x2D {
          guard !previousWasHyphen else { return nil }  // "--"
          previousWasHyphen = true
        } else if (unit >= 0x61 && unit <= 0x7A) || (unit >= 0x30 && unit <= 0x39) {
          previousWasHyphen = false
        } else {
          break
        }
        index += 1
      }
      let hostEnd = index
      // the host ends at a "/", and its last label starts with a letter (it is not a number)
      guard hostEnd < count, text[hostEnd] == 0x2F, hostEnd - hostStart <= 253,
        closesLabel(text, from: labelStart, to: hostEnd), text[labelStart] >= 0x61
      else { return nil }
      // path: [A-Za-z0-9] and - . _ ~ /, no dot segments
      var segmentStart = index + 1
      index += 1
      while index < count {
        let unit = text[index]
        if unit == 0x2F {
          guard !isDotSegment(text, from: segmentStart, to: index) else { return nil }
          segmentStart = index + 1
        } else if !isPathUnit(unit) {
          break
        }
        index += 1
      }
      guard !isDotSegment(text, from: segmentStart, to: index) else { return nil }
      if index < count, text[index] == 0x3F {  // query
        index += 1
        let start = index
        while index < count, isQueryUnit(text[index]) { index += 1 }
        guard index > start else { return nil }
      }
      if index < count, text[index] == 0x23 {  // fragment
        index += 1
        let start = index
        while index < count, isQueryUnit(text[index]) { index += 1 }
        guard index > start else { return nil }
      }
      guard index == count else { return nil }
      return (input, JSString(units: Array(UnsafeBufferPointer(rebasing: text[hostStart..<hostEnd]))))
    }
  }

  /// A host label `text[from..<to]`: 1...63 units, neither first nor last unit `-`.
  private static func closesLabel(_ text: UnsafeBufferPointer<UInt16>, from: Int, to: Int) -> Bool {
    to > from && to - from <= 63 && text[from] != 0x2D && text[to - 1] != 0x2D
  }

  private static func isDotSegment(_ text: UnsafeBufferPointer<UInt16>, from: Int, to: Int) -> Bool {
    (to - from == 1 && text[from] == 0x2E) || (to - from == 2 && text[from] == 0x2E && text[from + 1] == 0x2E)
  }

  private static func isAlphanumeric(_ unit: UInt16) -> Bool {
    (unit >= 0x30 && unit <= 0x39) || (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A)
  }

  /// `[A-Za-z0-9]` and `- . _ ~` (the `/` separators are handled by the caller).
  private static func isPathUnit(_ unit: UInt16) -> Bool {
    isAlphanumeric(unit) || unit == 0x2D || unit == 0x2E || unit == 0x5F || unit == 0x7E
  }

  /// `[A-Za-z0-9]` and `- . _ ~ / = & + , : ; @`.
  private static func isQueryUnit(_ unit: UInt16) -> Bool {
    if isPathUnit(unit) { return true }
    switch unit {
    case 0x2F, 0x3D, 0x26, 0x2B, 0x2C, 0x3A, 0x3B, 0x40: return true
    default: return false
    }
  }
}
