import JSCompat
import TaskboardCore
import Testing

@testable import GnomeIntegrations

@Suite("Favicon keys")
struct FaviconKeyTests {
  private static let id = "1AbCdEfGhIjKlMnOpQrStUv_-9"

  private func key(_ raw: String) throws -> String {
    FaviconKey.of(try #require(HTTPURL(normalizing: JSString(raw)))).string
  }

  @Test(arguments: [
    ("https://docs.google.com/document/d/\(id)/edit", "docs.google.com/document"),
    ("https://docs.google.com/document/u/0/d/\(id)/edit?tab=t.0#heading=h.1", "docs.google.com/document"),
    ("https://docs.google.com/document/", "docs.google.com/document"),
    ("https://docs.google.com/spreadsheets/d/\(id)/edit#gid=0", "docs.google.com/spreadsheets"),
    ("https://docs.google.com/spreadsheets/u/1/d/\(id)/edit", "docs.google.com/spreadsheets"),
    ("https://docs.google.com/presentation/d/\(id)/edit", "docs.google.com/presentation"),
    ("https://docs.google.com/presentation/u/0/d/\(id)/edit#slide=id.p", "docs.google.com/presentation"),
    ("https://DOCS.GOOGLE.COM/document/d/\(id)/edit", "docs.google.com/document"),
    ("https://drive.google.com/file/d/\(id)/view?usp=sharing", "drive.google.com/"),
    ("https://drive.google.com/drive/folders/\(id)", "drive.google.com/"),
    ("https://drive.google.com/", "drive.google.com/"),
  ])
  func anAppOnASharedHostIsKeyedByItsFirstPathSegment(raw: String, expected: String) throws {
    #expect(try key(raw) == expected)
  }

  @Test(arguments: [
    ("https://docs.google.com/forms/d/e/1FAIpQLSdPublishedFormId/viewform", "docs.google.com"),
    ("https://docs.google.com/forms/d/\(id)/edit", "docs.google.com"),
    ("https://docs.google.com/drawings/d/\(id)/edit", "docs.google.com"),
    ("https://docs.google.com/", "docs.google.com"),
    ("https://docs.google.com", "docs.google.com"),
    ("https://docs.google.com/documentation", "docs.google.com"),
    ("https://docs.google.com/Document/d/\(id)/edit", "docs.google.com"),
    ("https://docs.google.com/u/0/document/d/\(id)/edit", "docs.google.com"),
    ("https://docs.google.com/?next=/document/", "docs.google.com"),
    ("https://github.com/acme/repo/issues/7", "github.com"),
    ("https://acme.slack.com/archives/C0123456789/p1700000000123456", "acme.slack.com"),
    ("https://www.notion.so/Roadmap-1", "www.notion.so"),
    ("https://example.com/document/d/\(id)/edit", "example.com"),
    ("https://sheets.google.com/spreadsheets/d/\(id)/edit", "sheets.google.com"),
    ("http://[::1]/document/", "[::1]"),
  ])
  func everyOtherLinkKeepsItsLowercasedHostname(raw: String, expected: String) throws {
    #expect(try key(raw) == expected)
  }

  @Test(arguments: [
    ("docs.google.com/document", "https://docs.google.com/document/"),
    ("docs.google.com/spreadsheets", "https://docs.google.com/spreadsheets/"),
    ("docs.google.com/presentation", "https://docs.google.com/presentation/"),
    ("drive.google.com/", "https://drive.google.com/"),
  ])
  func eachTableKeyNamesItsOwnPage(key: String, page: String) {
    #expect(FaviconKey.page(for: JSString(key))?.string == page)
  }

  @Test(arguments: [
    "docs.google.com", "drive.google.com", "github.com", "acme.slack.com", "docs.google.com/forms", "", "[::1]",
  ])
  func aPlainHostNamesNoPage(key: String) {
    #expect(FaviconKey.page(for: JSString(key)) == nil)
  }

  @Test func aPageNeverCarriesADocumentIdOrAQuery() throws {
    for raw in [
      "https://docs.google.com/document/d/\(Self.id)/edit?tab=t.0",
      "https://docs.google.com/spreadsheets/u/0/d/\(Self.id)/edit#gid=7",
      "https://drive.google.com/file/d/\(Self.id)/view?resourcekey=0-abc",
    ] {
      let page = try #require(FaviconKey.page(for: JSString(try key(raw))))
      #expect(!page.string.contains(Self.id) && !page.string.contains("?") && !page.string.contains("#"), "\(page)")
    }
  }
}
