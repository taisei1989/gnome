internal import WebURL  // the ONLY importer of WebURL in the repo (repo-checks `layers` enforces)

// MARK: Usage
//
//   // normalizeUrl: new URL(raw.trim()), http(s) only, then href
//   guard let u = JSURL(raw.trim()), u.scheme == "http:" || u.scheme == "https:" else { return nil }
//   return u.href                                   // "HTTPS://EXAMPLE.COM/Path" -> "https://example.com/Path"
//   // hostPathLabel(url): `${u.hostname.replace(/^www\./, '')}${pathname+search}`
//   let label = u.hostname, tail = u.pathname + u.search

/// `new URL(input)` (no base) as Node 26.8.1 / ada computes it. Fields mirror the URL API getters.
///
/// Implementation: WebURL 0.4.2 (WHATWG URL Standard, UTS46 IDNA) plus the documented patch table
/// below for the spec revisions and ada behaviours WebURL 0.4.2 predates. Every patch is pinned by vectors
/// (`url-seed.json`'s `webURLDelta`, and the generated `url.json` zoo, where a test switches each patch off and
/// demands that a vector fails); a test fails when the table and the vectors disagree.
/// If drift grows, vendor-and-patch WebURL behind this type.
public struct JSURL: Hashable, Sendable {
  private let hrefString: String
  private let schemeString: String
  private let hostnameString: String
  private let pathnameString: String
  private let searchString: String

  /// Parses `input` (it must already be trimmed by the caller if the JS did `raw.trim()`): the WHATWG "basic URL
  /// parser" with no base, as `new URL(input)` runs it. `nil` is the `TypeError: Invalid URL` JS throws.
  public init?(_ input: JSString) { self.init(input, disabling: []) }

  /// The parse with some deltas switched off: tests use it to prove that every patch is required by a vector.
  init?(_ input: JSString, disabling disabled: Set<Delta>) {
    // Lone surrogates become U+FFFD, as the USVString conversion of the WebIDL constructor does.
    var text = input.string
    var standIn: [UInt16]?
    if !disabled.contains(.unicodeHostInvalidXNLabel), Delta.hasInvalidXNLabelInUnicodeHost(text) { return nil }
    if !disabled.contains(.asciiXNLabelsVerbatim), let substituted = Delta.substitutingXNLabels(in: text) {
      text = substituted.text
      standIn = substituted.standIn
    }
    guard var parsed = WebURL(text) else { return nil }
    if !disabled.contains(.caretInPath), let patched = Delta.encodingCaretInPath(of: parsed) { parsed = patched }
    if !disabled.contains(.opaquePathTrailingSpace), let patched = Delta.encodingOpaquePathTrailingSpace(of: parsed) {
      parsed = patched
    }
    let model = parsed.jsModel
    func restored(_ s: String) -> String {
      guard let standIn else { return s }
      return String(
        decoding: JSURL.replacingAll(standIn, with: Array("xn--".utf16), in: Array(s.utf16)), as: UTF16.self)
    }
    hrefString = restored(model.href)
    schemeString = model.scheme
    hostnameString = restored(model.hostname)
    pathnameString = restored(model.pathname)
    searchString = restored(model.search)
  }

  private static func replacingAll(_ pattern: [UInt16], with replacement: [UInt16], in units: [UInt16]) -> [UInt16] {
    var out: [UInt16] = []
    var index = 0
    while index < units.count {
      if index + pattern.count <= units.count, units[index..<index + pattern.count].elementsEqual(pattern) {
        out.append(contentsOf: replacement)
        index += pattern.count
      } else {
        out.append(units[index])
        index += 1
      }
    }
    return out
  }

  /// `url.href` (WHATWG "URL serializer").
  public var href: JSString { JSString(hrefString) }
  /// `url.protocol`, e.g. "https:" (the URL's scheme plus ":").
  public var scheme: JSString { JSString(schemeString) }
  /// `url.hostname` (punycode, IPv6 keeps brackets, no port).
  public var hostname: JSString { JSString(hostnameString) }
  /// `url.pathname`
  public var pathname: JSString { JSString(pathnameString) }
  /// `url.search` ("" or "?...").
  public var search: JSString { JSString(searchString) }
}

extension JSURL {
  /// The patch table: every observed difference between WebURL 0.4.2 and Node 26.8.1 (measured on the seed
  /// probes and on the generated zoo in `Tests/Vectors/url.json`). One entry, one vector set, one reason.
  /// Adding a delta means adding vectors first (rule J2).
  enum Delta: String, CaseIterable, Sendable {
    /// The path percent-encode set gained U+005E: node `https://a.com/a^b` -> `/a%5Eb`.
    /// Applied to the serialized path component only (query and fragment keep `^`, userinfo
    /// already encodes it; an opaque path uses the C0 control set and keeps it too).
    case caretInPath = "caret-in-path"
    /// Node accepts pure-ASCII hosts with `xn--` labels verbatim, whatever the label decodes to (`https://xn--a.com/`,
    /// `https://a.xn--/`, `https://xn--abc-.com/`) where WebURL rejects the host or decodes and rewrites the label.
    /// Re-run the ASCII-host path for that case only: the labels' `xn--` prefix is parked behind a stand-in WebURL
    /// leaves alone, and restored in the output.
    case asciiXNLabelsVerbatim = "ascii-xn-labels-verbatim"
    /// Node (ada) runs full UTS46 on a host that is not plain ASCII, and then rejects a label that starts with `xn--`
    /// but does not decode to a non-ASCII label (`https://xn--.c\u{AD}m/`, `https://xn--abc-.c\u{AD}m/`); WebURL
    /// decodes it to nothing or to ASCII and accepts the URL.
    case unicodeHostInvalidXNLabel = "unicode-host-invalid-xn-label"
    /// WHATWG "opaque path state": a space directly before `?` or `#` is percent-encoded (`about:a ?` ->
    /// `about:a%20?`); WebURL 0.4.2 keeps the space. Only non-special schemes without authority are affected
    /// (`about:`, `javascript:`, `data:`, `mailto:`), never http(s).
    case opaquePathTrailingSpace = "opaque-path-trailing-space"

    /// Why the delta exists (shown in test failures).
    var reason: String {
      switch self {
      case .caretInPath: "WHATWG path percent-encode set now includes ^ (WebURL 0.4.2 predates it)"
      case .asciiXNLabelsVerbatim:
        "ada keeps ASCII xn-- labels whatever they decode to; WebURL rejects the host or rewrites the label"
      case .unicodeHostInvalidXNLabel:
        "ada validates xn-- labels of Unicode hosts as A-labels (non-ASCII after decoding); WebURL only decodes them"
      case .opaquePathTrailingSpace:
        "WHATWG opaque path state encodes a trailing space before ? or # as %20 (WebURL 0.4.2 predates it)"
      }
    }

    /// The `input`s that fail without this patch (the JSCompat test checks that each one fails with the delta
    /// switched off and passes with it on; for the deltas tagged in url-seed.json it also cross-checks the tags
    /// in both directions).
    var requiredVectorInputs: [String] {
      switch self {
      case .caretInPath: ["https://a.com/<>\"`{}|^", "https://a.com/a^b/c^", "https://a.com/%5e^"]
      case .asciiXNLabelsVerbatim: ["https://xn--a.com/", "https://a.xn--/"]
      case .unicodeHostInvalidXNLabel: ["https://xn--.c\u{AD}m/", "https://xn--abc-.c\u{AD}m/"]
      case .opaquePathTrailingSpace: ["about:a ?", "javascript:a b #x"]
      }
    }

    // MARK: caret-in-path

    /// The URL with every `^` of its (hierarchical) path written as `%5E`, or nil when there is none.
    static func encodingCaretInPath(of url: WebURL) -> WebURL? {
      guard !url.hasOpaquePath, let range = pathByteRange(of: url) else { return nil }
      var bytes = Array(url.serialized().utf8)
      let path = bytes[range]
      guard path.contains(0x5E) else { return nil }
      var patched: [UInt8] = []
      for byte in path {
        if byte == 0x5E { patched.append(contentsOf: [0x25, 0x35, 0x45]) } else { patched.append(byte) }
      }
      bytes.replaceSubrange(range, with: patched)
      return WebURL(String(decoding: bytes, as: UTF8.self))
    }

    // MARK: opaque-path-trailing-space

    static func encodingOpaquePathTrailingSpace(of url: WebURL) -> WebURL? {
      guard url.hasOpaquePath, url.query != nil || url.fragment != nil, let range = pathByteRange(of: url) else {
        return nil
      }
      var bytes = Array(url.serialized().utf8)
      guard !range.isEmpty, bytes[range.upperBound - 1] == 0x20 else { return nil }
      bytes.replaceSubrange(range.upperBound - 1..<range.upperBound, with: [0x25, 0x32, 0x30])
      return WebURL(String(decoding: bytes, as: UTF8.self))
    }

    /// Where the path component sits in `url.serialized()`.
    private static func pathByteRange(of url: WebURL) -> Range<Int>? {
      let utf8 = url.utf8
      let path = utf8.path
      let start = utf8.distance(from: utf8.startIndex, to: path.startIndex)
      let end = utf8.distance(from: utf8.startIndex, to: path.endIndex)
      return start <= end ? start..<end : nil
    }

    // MARK: ascii-xn-labels-verbatim

    /// When the host is plain ASCII (after percent-decoding) and a label starts with `xn--`, replaces those
    /// prefixes by a stand-in (`xn-` + one host-legal character that occurs nowhere in the input), so that WebURL
    /// does not decode or reject the label. Returns nil when there is nothing to do.
    ///
    /// Percent-escapes of letters, digits, `-`, `.` and `_` in the host are written out first: the host parser
    /// percent-decodes before it looks at labels, so `%78n--a.com` is the label `xn--a` too.
    static func substitutingXNLabels(in input: String) -> (text: String, standIn: [UInt16])? {
      guard var scan = JSURLHostScan(input), scan.isASCIIAfterPercentDecoding else { return nil }
      scan.decodePlainEscapes()
      let starts = scan.labelStarts.filter { scan.hasXNPrefix(at: $0) }
      guard !starts.isEmpty else { return nil }
      let lowered = scan.units.map(JSURLHostScan.lower)
      let marks: [UInt16] = Array("_~!$&*+".utf16)  // unencoded in every URL component
      guard let mark = marks.first(where: { !contains(lowered, pattern: [0x78, 0x6E, 0x2D, $0]) }) else { return nil }
      for start in starts { scan.units[start + 3] = mark }
      return (String(decoding: scan.units, as: UTF16.self), [0x78, 0x6E, 0x2D, mark])
    }

    private static func contains(_ haystack: [UInt16], pattern: [UInt16]) -> Bool {
      guard haystack.count >= pattern.count else { return false }
      return (0...haystack.count - pattern.count).contains { haystack[$0..<$0 + pattern.count].elementsEqual(pattern) }
    }

    // MARK: unicode-host-invalid-xn-label

    /// True when the host is NOT plain ASCII and one of its labels starts with `xn--` but is not a valid A-label:
    /// the Punycode does not decode, or decodes to nothing or to ASCII only (ada runs full UTS46 on such hosts and
    /// rejects them; WebURL decodes the label and carries on). UTS46 mapping is approximated by dropping the
    /// default-ignorable code points (soft hyphen, zero-width space, variation selectors, ...) the label may hide
    /// its prefix or digits behind, and by ASCII case folding.
    static func hasInvalidXNLabelInUnicodeHost(_ input: String) -> Bool {
      guard let scan = JSURLHostScan(input), !scan.isASCIIAfterPercentDecoding else { return false }
      for rawLabel in scan.unicodeLabels {
        let label = rawLabel.compactMap { scalar -> UInt32? in
          guard let s = Unicode.Scalar(scalar) else { return scalar }
          if s.properties.isDefaultIgnorableCodePoint && scalar != 0x200C && scalar != 0x200D { return nil }
          return scalar >= 0x41 && scalar <= 0x5A ? scalar + 0x20 : scalar
        }
        guard label.count >= 4, label[0] == 0x78, label[1] == 0x6E, label[2] == 0x2D, label[3] == 0x2D else { continue }
        let rest = Array(label[4...])
        guard rest.allSatisfy({ $0 < 0x80 }) else { continue }  // not an A-label shape: WebURL decides
        guard let decoded = JSPunycode.decode(rest), !decoded.isEmpty, !decoded.allSatisfy({ $0 < 0x80 }) else {
          return true
        }
      }
      return false
    }
  }
}
