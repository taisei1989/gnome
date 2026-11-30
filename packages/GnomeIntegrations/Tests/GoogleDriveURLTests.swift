import JSCompat
import TaskboardCore
import Testing

@testable import GnomeIntegrations

@Suite("Google Drive urls")
struct GoogleDriveURLTests {
  private static let id = "1AbCdEfGhIjKlMnOpQrStUv_-9"

  private func fileID(_ raw: String) -> String? {
    HTTPURL(normalizing: JSString(raw)).flatMap { GoogleDriveURL.fileID(in: $0) }
  }

  @Test(arguments: [
    "https://docs.google.com/document/d/\(id)/edit",
    "https://docs.google.com/document/d/\(id)/edit?tab=t.0#heading=h.1",
    "https://docs.google.com/document/u/0/d/\(id)/edit",
    "https://docs.google.com/document/u/12/d/\(id)",
    "https://docs.google.com/spreadsheets/d/\(id)/edit#gid=0",
    "https://docs.google.com/presentation/d/\(id)/edit",
    "https://docs.google.com/drawings/d/\(id)/edit",
    "https://docs.google.com/file/d/\(id)/edit",
    "https://docs.google.com/forms/d/\(id)/edit",
    "https://drive.google.com/file/d/\(id)/view?usp=sharing",
    "https://drive.google.com/file/u/1/d/\(id)/view",
    "https://drive.google.com/drive/folders/\(id)",
    "https://drive.google.com/drive/folders/\(id)?usp=sharing",
    "https://drive.google.com/drive/u/0/folders/\(id)",
    "https://drive.google.com/open?id=\(id)",
    "https://drive.google.com/open?usp=sharing&id=\(id)",
    "https://drive.google.com/uc?id=\(id)&export=download",
    "https://DOCS.GOOGLE.COM/document/d/\(id)/edit",
  ])
  func recognisedForms(_ raw: String) {
    #expect(fileID(raw) == Self.id)
  }

  @Test(arguments: [
    "https://example.com/document/d/\(id)/edit",
    "https://www.google.com/document/d/\(id)/edit",
    "https://sheets.google.com/document/d/\(id)/edit",
    "https://docs.google.com/forms/d/e/1FAIpQLSdPublishedFormId/viewform",
    "https://docs.google.com/forms/u/0/d/e/1FAIpQLSdPublishedFormId/viewform",
    "https://docs.google.com/document/d/short/edit",
    "https://docs.google.com/document/d/",
    "https://docs.google.com/document/",
    "https://docs.google.com/",
    "https://docs.google.com",
    "https://docs.google.com/document/u/0/",
    "https://docs.google.com/unknown/d/\(id)/edit",
    "https://drive.google.com/",
    "https://drive.google.com/drive/my-drive",
    "https://drive.google.com/drive/folders/",
    "https://drive.google.com/open?id=short",
    "https://drive.google.com/open?other=\(id)",
    "https://drive.google.com/open",
    "https://drive.google.com/uc?id=bad%20id%20here",
  ])
  func rejectedForms(_ raw: String) {
    #expect(fileID(raw) == nil)
  }

  @Test func theRoutingFollowsTheFileId() throws {
    func source(_ raw: String) throws -> LinkSource {
      LinkSource(Link.new(try #require(HTTPURL(normalizing: JSString(raw)))))
    }
    #expect(try source("https://docs.google.com/document/d/\(Self.id)/edit") == .google)
    #expect(try source("https://docs.google.com/") == .web)
    #expect(try source("https://github.com/acme/repo") == .github)
    #expect(try source("https://www.notion.so/Roadmap-1") == .notion)
    #expect(try source("https://acme.slack.com/archives/C1/p1700000000123456") == .slack)
    #expect(try source("https://example.com/") == .web)
  }
}
