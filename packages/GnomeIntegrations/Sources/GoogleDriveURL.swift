// The Drive file id inside a Google Docs / Drive link, or nil when the url is not one the Drive API can name.
//
// MARK: Usage
//
//   GoogleDriveURL.file(in: url)    // File(id: "1AbC...", resourceKey: nil): docs.google.com/document/d/<id>/edit, ...

internal import JSCompat
internal import TaskboardCore

enum GoogleDriveURL {
  /// `resourceKey` is the `resourcekey` query parameter older link-shared files need next to their id.
  struct File: Equatable, Sendable {
    let id: String
    let resourceKey: String?
  }

  private static let docsKinds: Set<String> = [
    "document", "spreadsheets", "presentation", "drawings", "file", "forms",
  ]

  static func file(in url: HTTPURL) -> File? {
    guard let parsed = JSURL(url.href), let id = fileID(parsed) else { return nil }
    return File(id: id, resourceKey: query("resourcekey", in: parsed.search).flatMap(validKey))
  }

  /// The page the public fallback may fetch. A download link (`drive.usercontent.google.com/download|uc`,
  /// `drive.google.com/uc|open`) would stream the file's body, so it becomes the file's view page
  /// (`drive.google.com/file/d/<id>/view`, with `?resourcekey=` when the link had one); every other link is its own page.
  static func publicPage(for url: HTTPURL, file: File) -> HTTPURL {
    guard let parsed = JSURL(url.href) else { return url }
    let first = parsed.pathname.split("/").first { !$0.isEmpty }?.string
    let isDownload =
      switch parsed.hostname.string {
      case "drive.usercontent.google.com": true
      case "drive.google.com": first == "uc" || first == "open"
      default: false
      }
    guard isDownload else { return url }
    let key = file.resourceKey.map { "?resourcekey=\($0)" } ?? ""
    return HTTPURL(normalizing: JSString("https://drive.google.com/file/d/\(file.id)/view\(key)")) ?? url
  }

  private static func fileID(_ parsed: JSURL) -> String? {
    let segments = parsed.pathname.split("/").filter { !$0.isEmpty }.map(\.string)
    switch parsed.hostname.string {
    case "docs.google.com":
      guard let kind = segments.first, docsKinds.contains(kind) else { return nil }
      return dID(after: skippingUser(Array(segments.dropFirst())), isForm: kind == "forms")
    case "drive.google.com":
      guard let kind = segments.first else { return nil }
      let rest = skippingUser(Array(segments.dropFirst()))
      switch kind {
      case "file": return dID(after: rest, isForm: false)
      case "drive":
        guard rest.first == "folders", rest.count >= 2 else { return nil }
        return validID(rest[1])
      case "open", "uc": return segments.count == 1 ? query("id", in: parsed.search).flatMap(validID) : nil
      default: return nil
      }
    case "drive.usercontent.google.com":
      guard segments.count == 1, segments[0] == "download" || segments[0] == "uc" else { return nil }
      return query("id", in: parsed.search).flatMap(validID)
    default:
      return nil
    }
  }

  /// `/u/<n>/` selects the signed-in account and sits before the rest of the path.
  private static func skippingUser(_ segments: [String]) -> [String] {
    guard segments.count >= 2, segments.first == "u", segments.dropFirst().first.map(isDigits) == true else {
      return segments
    }
    return Array(segments.dropFirst(2))
  }

  /// `d/<id>`; a published form lives under `d/e/<publishedId>` and its id is not a Drive file id.
  private static func dID(after segments: [String], isForm: Bool) -> String? {
    guard segments.first == "d", segments.count >= 2 else { return nil }
    let second = segments[1]
    if isForm && second == "e" { return nil }
    return validID(second)
  }

  private static func query(_ name: String, in search: JSString) -> String? {
    for pair in search.slice(1).split("&") {
      let parts = pair.split("=")
      if parts.count == 2, parts[0] == JSString(name) { return parts[1].string }
    }
    return nil
  }

  private static func isDigits(_ text: String) -> Bool {
    !text.isEmpty && text.utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
  }

  /// `[A-Za-z0-9_-]{10,}`.
  private static func validID(_ text: String) -> String? {
    guard text.utf8.count >= 10, text.utf8.allSatisfy(isIDByte) else { return nil }
    return text
  }

  /// A resource key is `[A-Za-z0-9_-]+`; nothing else may reach a request header.
  private static func validKey(_ text: String) -> String? {
    guard !text.isEmpty, text.utf8.allSatisfy(isIDByte) else { return nil }
    return text
  }

  private static func isIDByte(_ byte: UInt8) -> Bool {
    (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
      || byte == 0x5F || byte == 0x2D
  }
}
