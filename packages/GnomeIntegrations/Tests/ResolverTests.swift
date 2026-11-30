import Foundation
import JSCompat
import Testing

@testable import GnomeIntegrations

@Suite("GitHub and web link titles")
struct ResolverTests {
  private func gh(_ body: String) throws -> (temp: TempDirectory, processes: ProcessRunner, log: String) {
    let temp = try TempDirectory()
    try temp.script(".local/bin/gh", "printf '%s\\n' \"$*\" >> \"\(temp.file("gh.log"))\"\n" + body)
    // the fake `gh` is the only one in reach: searchPrefix replaces /opt/homebrew/bin and /usr/local/bin
    let processes = ProcessRunner(
      environment: ["HOME": temp.path, "PATH": "/usr/bin:/bin"], searchPrefix: [temp.file(".local/bin")])
    return (temp, processes, temp.file("gh.log"))
  }

  private func web(_ href: JSString) -> (JSString) async throws(LinkResolveError) -> JSString {
    { _ in "WEB:" + href }
  }

  @Test func aRepositoryIsOwnerSlashRepoWithoutRunningAnything() async throws {
    let temp = try TempDirectory()
    defer { temp.remove() }
    let processes = ProcessRunner(environment: ["HOME": temp.path, "PATH": "/nonexistent"], searchPrefix: [])
    let title = try await GitHubTitles.title(href: "https://github.com/acme/repo/", processes: processes, web: web("x"))
    #expect(title == "acme/repo")
  }

  @Test func anIssueAndAPullRequestUseTheIssuesEndpoint() async throws {
    let (temp, processes, log) = try gh(#"echo "Fix the thing""#)
    defer { temp.remove() }
    let issue = try await GitHubTitles.title(
      href: "https://github.com/acme/repo/issues/42#c1", processes: processes, web: web("x"))
    let pull = try await GitHubTitles.title(
      href: "https://github.com/acme/repo/pull/007/files", processes: processes, web: web("x"))
    #expect(issue == "#42 Fix the thing" && pull == "#007 Fix the thing")
    let calls = try String(contentsOfFile: log, encoding: .utf8)
    #expect(calls == "api repos/acme/repo/issues/42 --jq .title\napi repos/acme/repo/issues/007 --jq .title\n")
  }

  @Test(arguments: [
    ("echo 'To get started with GitHub CLI, please run:  gh auth login' >&2; exit 4", LinkErrorCode.ghNotLoggedIn),
    // /not logged in/i matches "not logged into" too
    ("echo 'You are not logged into any GitHub hosts' >&2; exit 4", .ghNotLoggedIn),
    ("echo 'You are NOT LOGGED IN' >&2; exit 4", .ghNotLoggedIn),
    ("echo 'set GH_TOKEN to authenticate' >&2; exit 1", .ghNotLoggedIn),
    ("echo 'gh: Not Found (HTTP 404)' >&2; exit 1", .ghNotFound),
    ("echo 'boom' >&2; exit 1", .ghFailed),
    ("exit 0", .ghFailed),  // no title at all: the reference reads stderr (empty) for the code
    ("echo; exit 0", .ghFailed),
  ])
  func failuresMapToTheReferenceCodes(script: String, expected: LinkErrorCode) async throws {
    let (temp, processes, _) = try gh(script)
    defer { temp.remove() }
    await #expect(throws: LinkResolveError(code: expected)) {
      try await GitHubTitles.title(href: "https://github.com/a/b/issues/1", processes: processes, web: web("x"))
    }
  }

  /// The reference's quirk, kept: a missing `gh` ("command not found") matches /Not Found/i, so it reads `gh_not_found`.
  @Test func aMissingGhIsGhNotFound() async throws {
    let temp = try TempDirectory()
    defer { temp.remove() }
    let processes = ProcessRunner(environment: ["HOME": temp.path, "PATH": "/nonexistent"], searchPrefix: [])
    await #expect(throws: LinkResolveError(code: .ghNotFound)) {
      try await GitHubTitles.title(href: "https://github.com/a/b/issues/1", processes: processes, web: web("x"))
    }
  }

  @Test func otherGithubPagesAreOrdinaryWebPages() async throws {
    let temp = try TempDirectory()
    defer { temp.remove() }
    let processes = ProcessRunner(environment: ["HOME": temp.path, "PATH": "/nonexistent"], searchPrefix: [])
    let title = try await GitHubTitles.title(
      href: "https://github.com/a/b/tree/main", processes: processes, web: web("https://github.com/a/b/tree/main"))
    #expect(title == "WEB:https://github.com/a/b/tree/main")
  }

  @Test func ghAuthStatus() async throws {
    let cases: [(String, GitHubStatus)] = [
      ("echo '✓ Logged in to github.com account octocat (keyring)'; exit 0", .connected(account: "octocat")),
      (
        "echo 'github.com\\n  ✓ Logged in to github.com as old-style (oauth_token)' >&2; exit 0",
        .connected(account: "old-style")
      ),
      (
        "echo 'You are not logged into any GitHub hosts. To log in, run: gh auth login' >&2; exit 1",
        .needsLogin(hint: "gh auth login")
      ),
      ("exit 0", .needsLogin(hint: "gh auth login")),
      ("echo 'Logged in to github.com account x' >&2; exit 1", .needsLogin(hint: "gh auth login")),
    ]
    for (script, expected) in cases {
      let (temp, processes, _) = try gh(script)
      defer { temp.remove() }
      #expect(String(describing: await GitHubStatus.check(processes)) == String(describing: expected), "\(script)")
    }
    let temp = try TempDirectory()
    defer { temp.remove() }
    let missing = await GitHubStatus.check(
      ProcessRunner(environment: ["HOME": temp.path, "PATH": "/nonexistent"], searchPrefix: []))
    #expect(String(describing: missing) == String(describing: GitHubStatus.needsLogin(hint: "brew install gh")))
  }

  // MARK: web

  private func serve(_ response: FakeResponse) -> (FakeServer, URLSession, String) {
    let server = FakeServer { _ in response }
    return (server, FakeServer.session(for: [server]), "\(server.origin)/page")
  }

  @Test func aPageTitleWithTheReferenceRequestShape() async throws {
    let (server, session, href) = serve(.text("<html><head><title>  Hello &amp; \n goodbye </title></head></html>"))
    let title = try await WebTitles.title(href: JSString(href), session: session)
    #expect(title == "Hello & goodbye")
    let request = try #require(server.requests.first)
    #expect(request.method == "GET" && request.header("User-Agent") == "Mozilla/5.0 Gnome")
  }

  @Test func ogTitleWinsAndTheStatusIsNotLookedAt() async throws {
    let (_, session, href) = serve(
      .text("<meta property='og:title' content='Shared title'><title>t</title>", status: 404))
    #expect(try await WebTitles.title(href: JSString(href), session: session) == "Shared title")
  }

  @Test func theErrorCodesOfTheWebResolver() async throws {
    let (_, noTitle, noTitleURL) = serve(.text("<html><body>no title</body></html>"))
    await #expect(throws: LinkResolveError(code: .noTitle)) {
      try await WebTitles.title(href: JSString(noTitleURL), session: noTitle)
    }
    let (_, empty, emptyURL) = serve(.text(""))
    await #expect(throws: LinkResolveError(code: .fetchFailed)) {
      try await WebTitles.title(href: JSString(emptyURL), session: empty)
    }
    let unreachable = FakeServer.session()
    await #expect(throws: LinkResolveError(code: .fetchFailed)) {
      try await WebTitles.title(
        href: JSString("https://unregistered-\(UUID().uuidString.prefix(6)).test/"), session: unreachable)
    }
    await #expect(throws: LinkResolveError(code: .badURL)) {
      try await WebTitles.title(href: "ftp://example.com/", session: unreachable)
    }
  }

  @Test func aDeclaredCharsetIsHonoured() async throws {
    let title = "日本語のタイトル ｱｲｳ"
    let sjis = try #require(("<html><head><title>" + title + "</title></head>").data(using: .shiftJIS))
    // the HTTP header
    let (_, headerSession, headerURL) = serve(.bytes(sjis, contentType: "text/html; charset=Shift_JIS"))
    #expect(try await WebTitles.title(href: JSString(headerURL), session: headerSession) == JSString(title))
    // `<meta charset>` inside the first 1024 bytes, no header charset
    let meta = try #require(
      ("<html><head><meta charset=\"euc-jp\"><title>" + title + "</title></head>").data(using: .japaneseEUC))
    let (_, metaSession, metaURL) = serve(.bytes(meta, contentType: "text/html"))
    #expect(try await WebTitles.title(href: JSString(metaURL), session: metaSession) == JSString(title))
    // `<meta http-equiv>` with x-sjis
    let equiv = try #require(
      ("<meta http-equiv=\"Content-Type\" content=\"text/html; charset=x-sjis\"><title>" + title + "</title>").data(
        using: .shiftJIS))
    let (_, equivSession, equivURL) = serve(.bytes(equiv, contentType: "text/html"))
    #expect(try await WebTitles.title(href: JSString(equivURL), session: equivSession) == JSString(title))
    // UTF-8 stays UTF-8, with or without a declaration, and an unknown name falls back to it
    for declared in ["text/html; charset=utf-8", "text/html", "text/html; charset=no-such-charset"] {
      let (_, session, url) = serve(.bytes(Data("<title>\(title)</title>".utf8), contentType: declared))
      #expect(try await WebTitles.title(href: JSString(url), session: session) == JSString(title), "\(declared)")
    }
  }

  @Test func aBodyCutInTheMiddleOfAMultiByteCharacterStillDecodes() {
    let sjis = "<title>日本語</title>".data(using: .shiftJIS) ?? Data()
    let cut = sjis.dropLast(1)  // the closing `>` is gone
    #expect(WebTitles.text(of: cut, contentType: "text/html; charset=Shift_JIS").string.hasPrefix("<title>日本語</title"))
    let half = "あ".data(using: .shiftJIS).map { Data("<title>x".utf8) + $0.dropLast(1) } ?? Data()
    #expect(WebTitles.text(of: half, contentType: "text/html; charset=Shift_JIS").string == "<title>x")
  }

  @Test func onlyTheFirst300000BytesAreRead() async throws {
    let filler = String(repeating: "x", count: 299_990)
    let (_, session, href) = serve(.text("<title>early</title>" + filler))
    #expect(try await WebTitles.title(href: JSString(href), session: session) == "early")
    let (_, lateSession, lateHref) = serve(
      .text(filler + String(repeating: "y", count: 20) + "<title>too late</title>"))
    await #expect(throws: LinkResolveError(code: .noTitle)) {
      try await WebTitles.title(href: JSString(lateHref), session: lateSession)
    }
  }

  @Test func aSlowTransferKeepsWhatArrivedWithinTheBudget() async throws {
    let server = FakeServer { _ in
      var response = FakeResponse.text("<title>partial but enough</title>")
      response.trailingDelay = 30
      return response
    }
    let session = FakeServer.session(for: [server])
    let started = ContinuousClock.now
    var request = URLRequest(url: URL(string: "\(server.origin)/slow")!)
    request.httpShouldHandleCookies = false
    let fetched = await HTTPFetch.get(request, session: session, maxBytes: 300_000, within: .milliseconds(400))
    #expect(ContinuousClock.now - started < .seconds(5))
    #expect(String(decoding: fetched.data, as: UTF8.self) == "<title>partial but enough</title>")
    // nothing at all within the budget: no bytes
    server.setHandler { _ in
      var response = FakeResponse.text("late")
      response.initialDelay = 30
      return response
    }
    let none = await HTTPFetch.get(request, session: session, maxBytes: 300_000, within: .milliseconds(300))
    #expect(none.data.isEmpty)
  }

  // MARK: favicons (the Google endpoint is a fixed host, so the tests that fake it live in FaviconTests, serialized)

  @Test func theFaviconSizeLimitsAreThePersistedPattern() {
    let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    func png(_ count: Int) -> Data { Data(signature + Array(repeating: 1, count: count - 8)) }
    #expect(!WebTitles.validPNG(png(11)) && WebTitles.validPNG(png(12)))
    #expect(WebTitles.validPNG(png(75_000)) && !WebTitles.validPNG(png(75_001)))
    #expect(!WebTitles.validPNG(Data(repeating: 0x41, count: 100)))
    // base64 of a valid PNG is within [A-Za-z0-9+/=]{16,100000}
    #expect(WebTitles.dataURL(png(75_000)).length - "data:image/png;base64,".count <= 100_000)
    #expect(WebTitles.png(fromDataURL: WebTitles.dataURL(png(20))) == png(20))
  }

  @Test(arguments: ["example.com", "a-b.example.co.jp", "xn--wgv71a.jp", "127.0.0.1", "a"])
  func fetchableHosts(host: String) { #expect(LinkEnricher.isFetchableHost(JSString(host))) }

  @Test(arguments: ["", "[::1]", "日本.jp", "a_b.com", "UPPER.com", "a b", "a/b"])
  func unfetchableHosts(host: String) { #expect(!LinkEnricher.isFetchableHost(JSString(host))) }
}
