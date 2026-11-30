import Foundation
import Synchronization
import Testing

@testable import GnomeIntegrations

@Suite struct PreviewClientTests {
  private let page = URL(string: "https://preview.example/start")!
  private let v4 = "93.184.216.34"
  private let v6 = "2606:4700:4700::1111"

  @Test(arguments: [
    "http://outside.example/", "https://outside.example:8000/", "https://name@outside.example/",
    "https://local/", "https://host.local/", "https://home.arpa/", "https://127.0.0.1/", "https://[::1]/",
  ])
  func disallowedURLsNeverReachTheResolverOrTransport(_ text: String) async throws {
    let client = PreviewClient(
      resolve: { _, _ in
        Issue.record("unexpected DNS lookup"); return []
      },
      hop: { _, _, _, _ in
        Issue.record("unexpected connection"); return .empty
      })
    let url = try #require(URL(string: text))
    #expect(await client.get(url, maxBytes: 40, within: .seconds(1)).response == nil)
  }

  @Test(arguments: [
    "0.0.0.0", "10.0.0.1", "100.64.0.1", "127.0.0.2", "169.254.1.1", "172.31.0.1",
    "192.168.1.1", "198.19.0.1", "224.0.0.1", "::1", "fc00::1", "fe80::1%en0", "::ffff:127.0.0.1",
    "64:ff9b::a00:1", "2002:a00:1::", "2001:db8::1", "3fff::1",
  ])
  func mixedAnswersPreventTheFirstConnection(_ privateAddress: String) async {
    let client = PreviewClient(
      resolve: { _, _ in [v4, privateAddress] },
      hop: { _, _, _, _ in
        Issue.record("unexpected connection"); return .empty
      })
    #expect(await client.get(page, maxBytes: 40, within: .seconds(1)).response == nil)
  }

  @Test(arguments: ["https://private.example/", "/next", "http://outside.example/"])
  func rechecksRedirectBeforeContactIncludingSameHostDNSChanges(_ location: String) async {
    let lookups = Mutex(0)
    let peers = Mutex<[String]>([])
    let client = PreviewClient(
      resolve: { _, _ in
        lookups.withLock { n in
          n += 1; return n == 1 ? [v6, v4] : ["::1"]
        }
      },
      hop: { url, peer, _, _ in
        peers.withLock { $0 += peer }
        return .init(
          data: Data(),
          response: HTTPURLResponse(
            url: url, statusCode: 302, httpVersion: nil,
            headerFields: ["Location": location]))
      })
    #expect(await client.get(page, maxBytes: 40, within: .seconds(1)).response == nil)
    #expect(peers.withLock { $0 } == [v6, v4])
  }

  @Test(.tags(.timing)) func resolvesInternationalizedFullyQualifiedHostAndRetainsTheOriginalURLForTLS() async throws {
    let url = try #require(URL(string: "https://例え.テスト./title"))
    let client = PreviewClient(
      resolve: { host, _ in
        #expect(host == "xn--r8jz45g.xn--zckzah")
        return [v4]
      },
      hop: { requested, peers, _, _ in
        #expect(requested == url && peers == [v4])
        return .init(
          data: Data([42]),
          response: HTTPURLResponse(url: requested, statusCode: 200, httpVersion: nil, headerFields: nil))
      })
    #expect(await client.get(url, maxBytes: 20, within: .seconds(1)).data == Data([42]))
  }

  @Test(.tags(.timing)) func limitsRedirectsAndSharesOneByteAndTimeBudget() async {
    let hops = Mutex<[(String, Int, Duration)]>([])
    let client = PreviewClient(
      resolve: { _, _ in [v4] },
      hop: { url, _, remaining, duration in
        hops.withLock { $0.append((url.path, remaining, duration)) }
        try? await Task.sleep(for: .milliseconds(5))
        return .init(
          data: Data([42]),
          response: HTTPURLResponse(
            url: url, statusCode: 307, httpVersion: nil,
            headerFields: ["Location": "next"]))
      })
    #expect(await client.get(page, maxBytes: 10, within: .seconds(1)).response == nil)
    let calls = hops.withLock { $0 }
    #expect(calls.map(\.0) == ["/start", "/next", "/next", "/next"])
    #expect(calls.map(\.1) == [10, 9, 8, 7])
    #expect(calls.map(\.2) == calls.map(\.2).sorted(by: >))
  }
}
