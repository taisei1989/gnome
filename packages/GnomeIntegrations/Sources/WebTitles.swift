// Generic web link titles and favicons over pinned public HTTPS (curl in the reference).
//
// MARK: Usage
//
//   let title = try await WebTitles.title(href: link.url.href, client: client)       // throws LinkResolveError
//   let png = await WebTitles.favicon(key: FaviconKey.of(url), client: client)      // nil unless a PNG came back

internal import Foundation
internal import JSCompat

enum WebTitles {
  /// `curl -sL --compressed --max-time 8 -A 'Mozilla/5.0 Gnome' <url> | head -c 300000`, then `htmlTitle`. The HTTP status
  /// is not looked at (an error page with a `<title>` still gives its title); no bytes at all is `fetch_failed`, bytes
  /// without a title `no_title`, a non-http(s) url `bad_url`.
  static func title(href: JSString, client: PreviewClient) async throws(LinkResolveError) -> JSString {
    try await pageTitle(href: href, client: client, accepting: { _ in true })
  }

  /// The public-page fallback of a Google link: unlike `title`, a title counts only from a 2xx page that is not Google's
  /// sign-in. A private file redirects to `accounts.google.com` (200, `<title>Google Drive: Sign-in</title>`) and a
  /// missing one answers 404 with a titled error page; neither is the file's name, so both are `fetch_failed`.
  static func googlePublicTitle(href: JSString, client: PreviewClient) async throws(LinkResolveError) -> JSString {
    try await pageTitle(href: href, client: client) { response in
      guard let response, (200...299).contains(response.statusCode) else { return false }
      return response.url?.host?.lowercased() != "accounts.google.com"
    }
  }

  private static func pageTitle(
    href: JSString, client: PreviewClient, accepting: (HTTPURLResponse?) -> Bool
  ) async throws(LinkResolveError) -> JSString {
    guard href.startsWith("http://") || href.startsWith("https://") else { throw LinkResolveError(code: .badURL) }
    guard let url = URL(string: href.string) else { throw LinkResolveError(code: .fetchFailed) }
    let fetched = await client.get(url, maxBytes: 300_000, within: .seconds(8))
    guard accepting(fetched.response) else { throw LinkResolveError(code: .fetchFailed) }
    let contentType = fetched.response?.value(forHTTPHeaderField: "Content-Type")
    let title = HTMLTitle.title(in: text(of: fetched.data, contentType: contentType))
    guard !title.isEmpty else { throw LinkResolveError(code: fetched.data.isEmpty ? .fetchFailed : .noTitle) }
    return title
  }

  // MARK: Charset

  /// The page text: the charset the page declares (HTTP `Content-Type`, a byte order mark, or a `charset=` in the first
  /// 1024 bytes, which covers `<meta charset>` and `<meta http-equiv>`) when it names something other than UTF-8 that
  /// the system can decode; UTF-8 (WHATWG decoder, invalid bytes become U+FFFD) otherwise, which is all the reference
  /// did. Japanese sites that still serve Shift_JIS or EUC-JP read correctly instead of as mojibake.
  static func text(of data: Data, contentType: String?) -> JSString {
    guard let encoding = declaredEncoding(of: data, contentType: contentType), encoding != .utf8 else {
      return JSString(utf8Decoding: data)
    }
    // The 300 000-byte cap may cut a multi-byte character: drop up to three trailing bytes before giving up.
    for drop in 0...3 where data.count > drop {
      if let decoded = String(data: data.dropLast(drop), encoding: encoding) { return JSString(decoded) }
    }
    return JSString(utf8Decoding: data)
  }

  static func declaredEncoding(of data: Data, contentType: String?) -> String.Encoding? {
    if data.starts(with: [0xEF, 0xBB, 0xBF]) { return .utf8 }
    if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { return .utf16 }
    if let name = charsetName(inHeader: contentType) ?? charsetName(inBytes: data.prefix(1024)) {
      return encoding(forName: name)
    }
    return nil
  }

  private static func charsetName(inHeader value: String?) -> String? {
    guard let value, let range = value.range(of: "charset=", options: .caseInsensitive) else { return nil }
    let name = value[range.upperBound...].prefix { !$0.isWhitespace && $0 != ";" && $0 != "," }
    let trimmed = name.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
    return trimmed.isEmpty ? nil : trimmed
  }

  private static func charsetName(inBytes bytes: Data) -> String? {
    let text = String(decoding: bytes.map { $0 < 0x80 ? $0 : 0x3F }, as: UTF8.self)
    guard let range = text.range(of: "charset", options: .caseInsensitive) else { return nil }
    var rest = text[range.upperBound...].drop { $0 == " " || $0 == "=" || $0 == "\"" || $0 == "'" }
    rest = rest.prefix { $0.isLetter || $0.isNumber || "_-.:".contains($0) }
    return rest.isEmpty ? nil : String(rest)
  }

  /// WHATWG labels first (`iso-8859-1` and `ascii` are windows-1252 on the web; `x-sjis` is Shift_JIS), then the IANA
  /// names the system knows.
  private static func encoding(forName label: String) -> String.Encoding? {
    let aliases = [
      "iso-8859-1": "windows-1252", "latin1": "windows-1252", "us-ascii": "windows-1252", "ascii": "windows-1252",
      "x-sjis": "shift_jis", "shift-jis": "shift_jis", "sjis": "shift_jis", "windows-31j": "shift_jis",
      "ms932": "shift_jis", "cp932": "shift_jis", "x-euc-jp": "euc-jp", "ms_kanji": "shift_jis",
    ]
    let name = aliases[label.lowercased()] ?? label
    let converted = CFStringConvertIANACharSetNameToEncoding(name as CFString)
    guard converted != kCFStringEncodingInvalidId else { return nil }
    return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(converted))
  }

  /// `curl -sL --max-time 6 'https://www.google.com/s2/favicons?...&sz=64'`: the body when it is a PNG whose base64 form
  /// fits the persisted pattern (`[A-Za-z0-9+/=]{16,100000}`).
  static func favicon(key: JSString, client: PreviewClient) async -> Data? {
    guard let url = faviconURL(key: key) else { return nil }
    let fetched = await client.get(url, maxBytes: 75_001, within: .seconds(6))
    return validPNG(fetched.data) ? fetched.data : nil
  }

  /// A `FaviconKey` table key asks about its app's own page (`domain_url`): the icon service answers the bare host of a
  /// shared site such as docs.google.com with one icon for every app. Any other key is a host, asked about by a fixed
  /// service name (`domain`). Either way the request names a constant of ours: workspace subdomains, arbitrary board
  /// hosts and document ids stay off the icon service.
  private static func faviconURL(key: JSString) -> URL? {
    let base = "https://www.google.com/s2/favicons"
    if let page = FaviconKey.page(for: key) { return URL(string: "\(base)?domain_url=\(page.string)&sz=64") }
    let services: [JSString] = ["github.com", "slack.com", "notion.so", "notion.site", "notion.com"]
    guard let service = services.first(where: { key == $0 || key.endsWith("." + $0) }) else { return nil }
    return URL(string: "\(base)?domain=\(service.string)&sz=64")
  }

  private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

  /// A PNG (signature) of 12 to 75 000 bytes: its base64 text is 16 to 100 000 characters.
  static func validPNG(_ data: Data) -> Bool {
    data.count >= 12 && data.count <= 75_000 && data.starts(with: pngSignature)
  }

  /// `data:image/png;base64,<base64>` for the favicons file.
  static func dataURL(_ png: Data) -> JSString { JSString("data:image/png;base64," + png.base64EncodedString()) }

  /// The bytes of a stored `data:image/png;base64,...` url, nil when it does not decode.
  static func png(fromDataURL text: JSString) -> Data? {
    let prefix: JSString = "data:image/png;base64,"
    guard text.startsWith(prefix) else { return nil }
    return Data(base64Encoded: text.slice(prefix.length).string)
  }
}
