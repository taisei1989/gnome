import Foundation
import JSCompat
import Testing

@testable import GnomeIntegrations

@Suite("Slack connector")
struct SlackConnectorTests {
  struct Rig {
    let server: FakeServer
    let secrets = InMemorySecretStore()
    let connector: SlackConnector

    init(
      replies: @escaping @Sendable (FakeRequest) -> FakeResponse = { _ in
        .json(["ok": true, "messages": [["text": "Hello"]]])
      }
    ) {
      server = FakeServer { request in
        switch request.path {
        case "/api/auth.test":
          return request.header("authorization") == "Bearer xoxp-good"
            ? .json(["ok": true, "team": "Acme", "user": "me", "team_id": "T1"])
            : .json(["ok": false, "error": "invalid_auth"])
        case "/api/conversations.replies": return replies(request)
        default: return .notFound
        }
      }
      connector = SlackConnector(
        secrets: secrets, session: FakeServer.session(for: [server]), apiBase: "\(server.origin)/api",
        requestTimeout: 300)
    }
  }

  private let permalink: JSString = "https://acme.slack.com/archives/C0123456789/p1700000000123456"

  @Test func aValidTokenIsStoredAndNamesTheTeam() async throws {
    let rig = Rig()
    #expect(await rig.connector.status() == .notConnected)
    let status = try await rig.connector.connect(userToken: "  xoxp-good \n")
    #expect(status == .connected(account: "Acme"))
    let stored = try #require(try rig.secrets.read(.slackUserToken))
    #expect(try JSONDecoder().decode(SlackCredential.self, from: stored).token == "xoxp-good")
    // auth.test is the only call, with the token as a Bearer
    #expect(rig.server.requests.count == 1 && rig.server.requests[0].header("authorization") == "Bearer xoxp-good")
    // a relaunch finds it
    let again = SlackConnector(secrets: rig.secrets, session: FakeServer.session(), apiBase: "\(rig.server.origin)/api")
    #expect(await again.status() == .connected(account: "Acme"))
  }

  @Test func anInvalidTokenIsRefusedAndNothingIsStored() async throws {
    let rig = Rig()
    await #expect(throws: ConnectError.invalidToken) { try await rig.connector.connect(userToken: "xoxp-bad") }
    await #expect(throws: ConnectError.invalidToken) { try await rig.connector.connect(userToken: "   ") }
    await #expect(throws: ConnectError.invalidToken) { try await rig.connector.connect(userToken: "xoxp with space") }
    #expect(try rig.secrets.read(.slackUserToken) == nil)
    #expect(await rig.connector.status() == .notConnected)
    #expect(ConnectError.invalidToken.message != nil)
  }

  @Test func aNetworkFailureIsReported() async throws {
    let connector = SlackConnector(
      secrets: InMemorySecretStore(), session: FakeServer.session(),
      apiBase: "https://unregistered-\(UUID().uuidString.prefix(6)).test/api")
    await #expect(throws: ConnectError.self) { try await connector.connect(userToken: "xoxp-good") }
  }

  @Test func aTitleFromConversationsReplies() async throws {
    let rig = Rig { _ in
      .json([
        "ok": true,
        "messages": [
          [
            "type": "message", "text": "Release <@U1|bob> in <#C1|general> <!here> <https://a.com|notes>",
            "ts": "1700000000.123456",
          ]
        ],
      ])
    }
    _ = try await rig.connector.connect(userToken: "xoxp-good")
    let title = try await rig.connector.title(href: permalink)
    #expect(title == "Release @bob in #general @here notes")
    let call = try #require(rig.server.requests(path: "/api/conversations.replies").first)
    #expect(call.query == ["channel": "C0123456789", "ts": "1700000000.123456", "limit": "1"])
    #expect(call.header("authorization") == "Bearer xoxp-good")
  }

  @Test func anEmptyMessageIsTheFallbackAndALongOneIsCut() async throws {
    let rig = Rig { request in
      request.query["ts"] == "1700000000.123456"
        ? .json(["ok": true, "messages": [["text": "   "]]])
        : .json(["ok": true, "messages": [["text": String(repeating: "あ", count: 90)]]])
    }
    _ = try await rig.connector.connect(userToken: "xoxp-good")
    #expect(try await rig.connector.title(href: permalink) == "Slackメッセージ")
    let long = try await rig.connector.title(href: "https://acme.slack.com/archives/C1/p1700000000999999")
    #expect(long == JSString(String(repeating: "あ", count: 80) + "…"))
  }

  @Test(arguments: [
    ("channel_not_found", LinkErrorCode.slackNotFound), ("thread_not_found", .slackNotFound),
    ("message_not_found", .slackNotFound),
    ("not_in_channel", .slackNotFound), ("invalid_auth", .needsReauth), ("token_revoked", .needsReauth),
    ("missing_scope", .needsReauth), ("ratelimited", .fetchFailed), ("internal_error", .fetchFailed),
  ])
  func slackErrorsMapToLinkErrorCodes(error: String, expected: LinkErrorCode) async throws {
    let rig = Rig { _ in .json(["ok": false, "error": error]) }
    _ = try await rig.connector.connect(userToken: "xoxp-good")
    await #expect(throws: LinkResolveError(code: expected)) { try await rig.connector.title(href: permalink) }
    // a dead token flips the status (the credential stays, marked); other errors leave it connected
    let dead: Bool = expected == .needsReauth
    #expect(await rig.connector.status() == (dead ? .needsReauth : .connected(account: "Acme")))
  }

  @Test func rateLimitingAndServerErrorsAreFetchFailed() async throws {
    let rig = Rig { _ in FakeResponse(status: 429, headers: ["retry-after": "30"]) }
    _ = try await rig.connector.connect(userToken: "xoxp-good")
    await #expect(throws: LinkResolveError(code: .fetchFailed)) { try await rig.connector.title(href: permalink) }
    #expect(await rig.connector.status() == .connected(account: "Acme"))
  }

  @Test func unsupportedUrlsComeBeforeAMissingToken() async throws {
    let rig = Rig()
    await #expect(throws: LinkResolveError(code: .unsupported)) {
      try await rig.connector.title(href: "https://acme.slack.com/team/U1")
    }
    await #expect(throws: LinkResolveError(code: .slackNotConnected)) { try await rig.connector.title(href: permalink) }
    #expect(rig.server.requests.isEmpty)
  }

  @Test func aDeadTokenCostsNoNetworkUntilReconnected() async throws {
    let rig = Rig { _ in .json(["ok": false, "error": "token_revoked"]) }
    _ = try await rig.connector.connect(userToken: "xoxp-good")
    await #expect(throws: LinkResolveError(code: .needsReauth)) { try await rig.connector.title(href: permalink) }
    let calls = rig.server.requests.count
    await #expect(throws: LinkResolveError(code: .needsReauth)) { try await rig.connector.title(href: permalink) }
    #expect(rig.server.requests.count == calls)
    let status = try await rig.connector.connect(userToken: "xoxp-good")
    #expect(status == .connected(account: "Acme"))
  }

  @Test func disconnectIsIdempotent() async throws {
    let rig = Rig()
    _ = try await rig.connector.connect(userToken: "xoxp-good")
    await rig.connector.disconnect()
    await rig.connector.disconnect()
    #expect(await rig.connector.status() == .notConnected)
    #expect(try rig.secrets.read(.slackUserToken) == nil)
  }

  @Test func theCreateAppLinkCarriesTheManifestWithTheFourScopes() throws {
    let url = SlackConnector.createAppURL
    #expect(url.host == "api.slack.com" && url.path == "/apps")
    let items = FakeRequest(method: "GET", url: url, headers: [:], body: Data()).query
    #expect(items["new_app"] == "1")
    let manifest = try #require(items["manifest_json"])
    let parsed = try #require(try JSONSerialization.jsonObject(with: Data(manifest.utf8)) as? [String: Any])
    let scopes = ((parsed["oauth_config"] as? [String: Any])?["scopes"] as? [String: Any])?["user"] as? [String]
    #expect(scopes == ["channels:history", "groups:history", "im:history", "mpim:history"])
    #expect(scopes == SlackConnector.userScopes)
    #expect((parsed["display_information"] as? [String: Any])?["name"] as? String != nil)
  }
}
