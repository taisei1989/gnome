import Foundation
import Testing

@Suite struct PinnedHTTPSTests {
  @Test func systemTLSConnectsToApprovedPeersAndHonorsLimits() throws {
    let root = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let fixture = Process()
    fixture.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    fixture.arguments = [root.appendingPathComponent("conformance/pinned-https.py").path]
    try fixture.run()
    fixture.waitUntilExit()
    #expect(fixture.terminationStatus == 0)
  }
}
