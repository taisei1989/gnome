// Native Google Docs / Sheets / Slides / Drive link titles and previews: the user's own Google Cloud "Desktop app" OAuth
// client (pasted in Settings > 連携, or built into a local build) and the Drive API. Google has no dynamic client
// registration, and a published release carries no client, so no one signs in through another person's project. The pasted
// client mirrors the Slack connector's pasted credential, with the OAuth dance Notion's connector uses.
//
// MARK: Usage
//
//   // Settings > 連携 > Google: "Google でログイン" passes a local build's client; otherwise one is pasted. Both are the same call.
//   let status = try await google.connect(clientID: id, clientSecret: secret) { url, scheme in
//     try await webAuth.authenticate(using: url, callback: .customScheme(scheme), ...)
//   }                                                        // .connected(account: "me@example.com")
//   try await google.connect(clientID: nil, clientSecret: nil, authorize: browser)   // 再接続: the stored client is reused
//   let title = try await google.title(for: link.url)       // the Drive file name; throws LinkResolveError(code:)
//   let image = await google.thumbnail(for: link.url)       // the file's preview image bytes, nil on any trouble
//   let status = await google.disconnect()                   // .notConnected, or the unchanged status if the Keychain refused

public import Foundation
public import JSCompat
public import TaskboardCore

/// What the Keychain holds for Google: ONE item, so a half-written credential cannot exist.
struct GoogleCredential: Codable, Sendable, Equatable {
  /// The client the tokens were issued to: the app's built-in one or the user's own. Every refresh sends this pair, so a
  /// credential stored before the app had a client of its own keeps refreshing with the client it was created with.
  var clientID: String
  var clientSecret: String
  var tokens: TokenSet
  /// The loopback redirect the code was requested with (the token exchange must repeat it).
  var redirectURI: String
  /// The account email for the Settings row, when the Drive API told us.
  var account: String?
  /// A refresh was rejected: the user must connect again.
  var needsReauth: Bool
  /// The scopes Google granted, from the `scope` of the token endpoint's answers (exchange, and refresh when it names them).
  /// nil: stored by a version that did not record them (its token may hold only `drive.metadata.readonly`), so `status()`
  /// asks for a reconnect while titles keep working. Optional, so an older item still decodes.
  var grantedScopes: [String]?

  /// Previews need `drive.readonly` (`GoogleConnector.scope`): Drive fills in `thumbnailLink` only for a token that can read
  /// the file's content.
  var grantsDriveRead: Bool { grantedScopes?.contains(GoogleConnector.scope) == true }
}

/// Flow:
///  1. A loopback listener on `127.0.0.1:<port>` (the redirect Google's desktop clients accept) serves `/` and answers the
///     browser with a 302 to `dev.gnome.app:/oauth/google?<query>`, which the system web-authentication session
///     intercepts: the `WebAuthorizer` contract is the one Notion uses. Only a request whose query carries `state` and
///     `code` or `error` is served (any other request to `/` is a 404), so a stray probe cannot end the wait. If the
///     listener gives up (10 minutes, or the port dies) nothing reaches the sheet: it ends when the user closes it, which
///     is `ConnectError.cancelled`; the listener is shut down and its task cancelled on every exit.
///  2. Authorization: PKCE S256, `state`, `scope=drive.readonly`, `access_type=offline`, `prompt=consent` (a
///     refresh token is only issued on consent). No `resource`: Google does not implement RFC 8707.
///  3. Token exchange with the client secret (a Desktop client has one, and Google requires it); `invalid_client` is
///     `ConnectError.invalidClient`. The account email comes from `about.get`, best effort.
///  4. `title(for:)`: `files.get?fields=name` with the Bearer. A 401 refreshes once (single-flight) and retries; a
///     rejected refresh is `needs_reauth`; a refresh or a 401 only touches the credential it started with (a reconnect
///     in between wins). A 403 for a rate limit or quota is `fetch_failed` (no fallback); other 403s and 404 and a missing credential fall back to the public web page, which
///     still titles files shared with "anyone with the link" (never a sign-in or error page); the codes are `google_not_found` / `google_not_connected`.
///  5. `thumbnail(for:)`: `files.get?fields=thumbnailLink`, then that link (size suffix `=s640`) with the Bearer, only when it
///     is an https URL on `googleusercontent.com` and without following a redirect. The metadata request runs through the
///     same authorized loop as `title(for:)` (one refresh per epoch, a replaced or disconnected account's answer is dropped).
///     The image request does not: it is made once with the current token, only while the account that answered the
///     metadata request is still connected, and never refreshes, retries or marks the credential (any non-2xx is nil).
public actor GoogleConnector: GoogleTitleResolver, GoogleThumbnailResolver {
  public static let callbackScheme = "dev.gnome.app"
  static let callbackPath = "/oauth/google"
  /// Read-only access to the files the user can open. `drive.metadata.readonly` is not enough: Drive fills `thumbnailLink`
  /// only for an app that can access the file's content.
  static let scope = "https://www.googleapis.com/auth/drive.readonly"
  /// The thumbnail's longest side in pixels, and the most bytes of image the connector accepts.
  static let thumbnailSize = 640
  static let maxThumbnailBytes = 4_000_000

  /// Tests point the connector at a fake server.
  struct Endpoints: Sendable {
    var authorization = "https://accounts.google.com/o/oauth2/v2/auth"
    var token = "https://oauth2.googleapis.com/token"
    var revocation = "https://oauth2.googleapis.com/revoke"
    var api = "https://www.googleapis.com/drive/v3"
    /// RFC 9207: the `iss` of an authorization response.
    var issuer = "https://accounts.google.com"
    /// Seconds a Drive API request may take (tests hold answers back across a reconnect, so they raise it).
    var requestTimeout: TimeInterval = 15
  }

  typealias WebTitle = @Sendable (HTTPURL) async throws(LinkResolveError) -> JSString

  private let secrets: any SecretStore
  private let session: URLSession
  private let endpoints: Endpoints
  private let transport: OAuthTransport
  private let webTitle: WebTitle

  private var credential: GoogleCredential?
  private var loaded = false
  private var connecting = false
  /// Bumped on every credential change (connect, refresh, disconnect), so a caller that saw a 401 can tell whether
  /// someone already refreshed.
  private var generation = 0
  /// Bumped only when the credential's identity changes (a connect or a disconnect, not a refresh): a result obtained
  /// under an older epoch belongs to another (possibly disconnected) account, and the one-retry budget is per epoch.
  private var epoch = 0
  /// The refresh in flight and the generation it refreshes: only a caller of that same generation joins it.
  private var refreshTask: (generation: Int, serial: Int, task: Task<Void, any Error>)?
  private var refreshSerial = 0

  public init(secrets: any SecretStore, session: URLSession = .shared) {
    self.init(
      secrets: secrets, session: session, endpoints: Endpoints(),
      webTitle: { (url) async throws(LinkResolveError) in
        try await WebTitles.googlePublicTitle(href: url.href, client: .live)
      })
  }

  init(secrets: any SecretStore, session: URLSession, endpoints: Endpoints, webTitle: @escaping WebTitle) {
    self.secrets = secrets
    self.session = session
    self.endpoints = endpoints
    self.webTitle = webTitle
    transport = OAuthTransport(session: session)
  }

  // MARK: Status

  private func loadIfNeeded() {
    guard !loaded else { return }
    loaded = true
    if let data = try? secrets.read(.googleCredential),
      let stored = try? JSONDecoder().decode(GoogleCredential.self, from: data)
    {
      credential = stored
    }
  }

  public func status() -> ConnectorStatus {
    loadIfNeeded()
    guard let credential else { return .notConnected }
    // A token without `drive.readonly` (stored before the scope was recorded, or consent with the box unticked) still
    // titles files, so only the status asks for a reconnect: `needsReauth` stays false and `title(for:)` keeps using it.
    return credential.needsReauth || !credential.grantsDriveRead
      ? .needsReauth : .connected(account: credential.account)
  }

  /// A token answer's `scope` as a list; nil when the answer named none.
  private static func scopes(of granted: String?) -> [String]? {
    granted.map { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
  }

  // MARK: Connect

  /// Pasted client fields are trimmed; both nil or empty reuses the stored client (a reconnect), and none stored is
  /// `.invalidClient`. Idempotent: connecting while connected re-authorizes and replaces the stored credential.
  public func connect(
    clientID: String?, clientSecret: String?, authorize: WebAuthorizer
  ) async throws(ConnectError) -> ConnectorStatus {
    loadIfNeeded()
    guard !connecting else { throw .cancelled }
    connecting = true
    defer { connecting = false }

    let typedID = clientID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let typedSecret = clientSecret?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let id: String
    let secret: String
    if !typedID.isEmpty && !typedSecret.isEmpty {
      (id, secret) = (typedID, typedSecret)
    } else if typedID.isEmpty, typedSecret.isEmpty, let stored = credential {
      (id, secret) = (stored.clientID, stored.clientSecret)
    } else {
      throw .invalidClient
    }
    guard let tokenEndpoint = URL(string: endpoints.token) else { throw .discoveryFailed }
    guard let listener = LoopbackListener(path: "/") else { throw .network("127.0.0.1") }
    let redirectURI = listener.redirectURI

    let pkce = PKCE.make()
    let state = OAuthFlow.randomToken(byteCount: 16)
    guard
      let url = OAuthFlow.authorizationURL(
        endpoint: endpoints.authorization, clientID: id, redirectURI: redirectURI, state: state, pkce: pkce,
        resource: nil,
        extra: [("scope", Self.scope), ("access_type", "offline"), ("prompt", "consent")])
    else { throw .discoveryFailed }
    let scheme = Self.callbackScheme
    let served = Task {
      let accepts: @Sendable (String) -> Bool = { Self.isAuthorizationResponse(query: $0, expectedState: state) }
      _ = await listener.serveOnce(timeout: .seconds(600), accepts: accepts) { query in
        "\(scheme):\(Self.callbackPath)" + (query.isEmpty ? "" : "?\(query)")
      }
    }
    defer {
      listener.shutdown()
      served.cancel()
    }
    let callback: URL
    do {
      callback = try await authorize(url, scheme)
    } catch {
      throw ConnectError.fromAuthorizer(error)
    }
    let items = OAuthFlow.queryItems(of: callback)
    guard items["error"] == nil, items["state"] == state, let code = items["code"], !code.isEmpty else {
      throw .googleAuthorizationDenied
    }
    if let issuer = items["iss"], issuer != endpoints.issuer { throw .googleAuthorizationDenied }

    let tokens: TokenSet
    do {
      tokens = try await OAuthFlow.exchange(
        code: code, redirectURI: redirectURI, clientID: id, verifier: pkce.verifier, resource: nil,
        tokenEndpoint: tokenEndpoint, transport: transport, now: Date(), extra: [("client_secret", secret)])
    } catch {
      if case .rejected(let reason) = error, reason == "invalid_client" { throw .invalidClient }
      throw .googleTokenExchangeFailed
    }
    // RFC 6749 section 5.1: an answer without `scope` granted what was asked for.
    var stored = GoogleCredential(
      clientID: id, clientSecret: secret, tokens: tokens, redirectURI: redirectURI, account: nil, needsReauth: false,
      grantedScopes: Self.scopes(of: tokens.grantedScope) ?? [Self.scope])
    stored.account = await accountEmail(accessToken: tokens.accessToken)
    do {
      try persist(stored)
    } catch {
      throw .keychain(error.status)
    }
    credential = stored
    generation += 1
    epoch += 1
    return status()
  }

  /// The loopback serves only THIS connect's authorization response: exactly one `state` equal to `expectedState`, with a
  /// non-empty `code` or an `error`. The query is raw socket input: it is parsed through the failable
  /// `URLComponents(string:)` (malformed percent-encoding is a refusal, never a trap).
  static func isAuthorizationResponse(query: String, expectedState: String) -> Bool {
    guard hasValidPercentEncoding(query), let components = URLComponents(string: "http://x/?" + query) else {
      return false
    }
    let items = components.queryItems ?? []
    let states = items.filter { $0.name == "state" }
    guard states.count == 1, states[0].value == expectedState else { return false }
    let hasCode = items.contains { $0.name == "code" && !($0.value ?? "").isEmpty }
    return hasCode || items.contains { $0.name == "error" }
  }

  /// Every `%` is followed by two hex digits (`URLComponents(string:)` alone lets some bad escapes through).
  private static func hasValidPercentEncoding(_ text: String) -> Bool {
    let bytes = Array(text.utf8)
    func isHex(_ byte: UInt8) -> Bool {
      (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x46) || (byte >= 0x61 && byte <= 0x66)
    }
    var index = 0
    while index < bytes.count {
      if bytes[index] == 0x25 {
        guard index + 2 <= bytes.count - 1, isHex(bytes[index + 1]), isHex(bytes[index + 2]) else { return false }
        index += 3
      } else {
        index += 1
      }
    }
    return true
  }

  /// `about.get?fields=user(emailAddress)`; best effort, nil on any trouble.
  private func accountEmail(accessToken: String) async -> String? {
    guard
      let reply = try? await driveGET(
        "about", query: [("fields", "user(emailAddress)")], accessToken: accessToken),
      (200...299).contains(reply.status),
      let body = try? JSON.parse(JSString(utf8Decoding: reply.data)),
      let email = body["user"]?["emailAddress"]?.stringValue?.trim(), !email.isEmpty
    else { return nil }
    return email.string
  }

  private func persist(_ stored: GoogleCredential) throws(SecretStoreError) {
    guard let data = try? JSONEncoder().encode(stored) else { throw SecretStoreError(status: -50) }
    try secrets.write(data, for: .googleCredential)
  }

  // MARK: Disconnect

  /// The Keychain item goes first, then the snapshotted token is revoked at Google, best effort. Idempotent. The result is
  /// the status afterwards: when the Keychain refuses the delete the credential is still there and so is its status (no
  /// revoke is sent), never a false 未接続. Deleting first means a failed delete can never leave a revoked token stored, and
  /// a reconnect completing during the revoke is not deleted (the revoke names the old token, not whatever is stored now).
  /// While a `connect` is in progress this refuses and returns the current status unchanged: the connect's result must
  /// not be deleted by a click that raced it, and the user can disconnect once the connect has ended.
  public func disconnect() async -> ConnectorStatus {
    loadIfNeeded()
    guard !connecting else { return status() }
    let snapshot = credential
    do {
      try secrets.delete(.googleCredential)
    } catch {
      return status()
    }
    credential = nil
    generation += 1
    epoch += 1
    if let snapshot, let revocation = URL(string: endpoints.revocation) {
      _ = try? await transport.postForm(
        revocation, [("token", snapshot.tokens.refreshToken ?? snapshot.tokens.accessToken)])
    }
    return status()
  }

  // MARK: Titles

  public func title(for url: HTTPURL) async throws(LinkResolveError) -> JSString {
    guard let file = GoogleDriveURL.file(in: url) else { throw LinkResolveError(code: .unsupported) }
    loadIfNeeded()
    guard let current = credential else {
      return try await publicTitle(url, file: file, otherwise: .googleNotConnected)
    }
    guard !current.needsReauth else { return try await publicTitle(url, file: file, otherwise: .needsReauth) }
    let (reply, _) = try await authorized { [self] token in
      try await driveGET(
        "files/\(OAuthFlow.percentEncode(file.id))", query: [("fields", "name"), ("supportsAllDrives", "true")],
        accessToken: token, headers: Self.resourceKeyHeaders(file))
    }
    switch reply.status {
    case 200...299:
      guard let body = try? JSON.parse(JSString(utf8Decoding: reply.data)),
        let name = body["name"]?.stringValue?.trim(), !name.isEmpty
      else { throw LinkResolveError(code: .noTitle) }
      return name
    case 403 where Self.isRateLimit(reply.data):
      throw LinkResolveError(code: .fetchFailed)
    case 403, 404:
      return try await publicTitle(url, file: file, otherwise: .googleNotFound)
    default:
      throw LinkResolveError(code: .fetchFailed)
    }
  }

  /// The one authorized Drive API request loop (titles and the thumbnail's metadata): runs `send` with the current
  /// credential's Bearer until a reply counts. A 401 refreshes once per credential epoch (single flight), then asks
  /// again; a rejected refresh is `needs_reauth`. A 401 or a refresh only touches the credential it started with, and a
  /// 2xx obtained with a disconnected or replaced account's token is never returned (the epoch it started in is no
  /// longer the current one): the loop asks again as whoever is connected now. Any other status is the caller's to
  /// interpret. The epoch comes back so a caller that makes several requests can tell whether the account changed
  /// between them.
  private func authorized(
    _ send: (_ accessToken: String) async throws -> DriveReply
  ) async throws(LinkResolveError) -> (reply: DriveReply, epoch: Int) {
    var retriedInEpoch: Int?
    while true {
      let used: Int
      let startedEpoch: Int
      let reply: DriveReply
      do {
        let bearer = try await accessToken()
        used = bearer.generation
        startedEpoch = bearer.epoch
        reply = try await send(bearer.token)
      } catch let error as RefreshError {
        if credential == nil { throw LinkResolveError(code: .googleNotConnected) }  // disconnected meanwhile
        throw LinkResolveError(code: error == .unavailable ? .fetchFailed : .needsReauth)
      } catch {
        throw LinkResolveError(code: .fetchFailed)
      }
      switch reply.status {
      case 200...299:
        if epoch != startedEpoch { continue }
        return (reply, startedEpoch)
      case 401:
        if generation != used { continue }  // the credential changed while the request ran: ask again with the new one
        guard retriedInEpoch != startedEpoch else {
          markNeedsReauth(ifGenerationIs: used)
          throw LinkResolveError(code: .needsReauth)
        }
        retriedInEpoch = startedEpoch  // one refresh per credential epoch: a reconnect in between earns a new one
        do {
          try await refresh(ifGenerationIs: used)
        } catch {
          throw LinkResolveError(code: (error as? RefreshError) == .unavailable ? .fetchFailed : .needsReauth)
        }
      default:
        return (reply, startedEpoch)
      }
    }
  }

  private static func resourceKeyHeaders(_ file: GoogleDriveURL.File) -> [(String, String)] {
    file.resourceKey.map { [("X-Goog-Drive-Resource-Keys", "\(file.id)/\($0)")] } ?? []
  }

  /// A 403 that says "slow down" (not "no access"): `error.errors[].reason` or `error.status`.
  private static func isRateLimit(_ body: Data) -> Bool {
    let limited: Set<JSString> = ["rateLimitExceeded", "userRateLimitExceeded", "quotaExceeded", "RESOURCE_EXHAUSTED"]
    guard let parsed = try? JSON.parse(JSString(utf8Decoding: body)), let error = parsed["error"] else { return false }
    if let status = error["status"]?.stringValue, limited.contains(status) { return true }
    return (error["errors"]?.arrayValue ?? []).contains { entry in
      entry["reason"]?.stringValue.map(limited.contains) ?? false
    }
  }

  /// A file shared with "anyone with the link" still has a titled web page; a private one does not.
  private func publicTitle(
    _ url: HTTPURL, file: GoogleDriveURL.File, otherwise code: LinkErrorCode
  ) async throws(LinkResolveError) -> JSString {
    do {
      return try await webTitle(GoogleDriveURL.publicPage(for: url, file: file))
    } catch {
      throw LinkResolveError(code: code)
    }
  }

  struct DriveReply: Sendable {
    let status: Int
    let data: Data
    let contentType: String?
  }

  private func driveGET(
    _ path: String, query: [(String, String)], accessToken: String, headers: [(String, String)] = []
  ) async throws -> DriveReply {
    guard let url = URL(string: "\(endpoints.api)/\(path)?\(OAuthFlow.formEncoded(query))") else {
      throw URLError(.badURL)
    }
    var request = URLRequest(url: url)
    request.timeoutInterval = endpoints.requestTimeout
    request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "authorization")
    request.setValue("application/json", forHTTPHeaderField: "accept")
    for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
    let (data, response) = try await session.data(for: request, delegate: RefuseHTTPRedirects())
    guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
    return DriveReply(
      status: http.statusCode, data: data, contentType: http.value(forHTTPHeaderField: "content-type"))
  }

  // MARK: Thumbnails

  /// The file's preview image, best effort: nil without a usable credential (no public fallback: Drive gives no thumbnail
  /// to an anonymous caller), for a file without a thumbnail, for a link that is not on `googleusercontent.com`, and for any
  /// answer that is not a 2xx image of at most `maxThumbnailBytes`. Re-asking the Drive API for the link each time is
  /// deliberate: `thumbnailLink` is short-lived ("on the order of hours"), so the link is never stored.
  public func thumbnail(for url: HTTPURL) async -> Data? {
    guard let file = GoogleDriveURL.file(in: url) else { return nil }
    loadIfNeeded()
    guard let current = credential, !current.needsReauth, current.grantsDriveRead else { return nil }
    guard
      let metadata = try? await authorized({ [self] token in
        try await driveGET(
          "files/\(OAuthFlow.percentEncode(file.id))",
          query: [("fields", "thumbnailLink"), ("supportsAllDrives", "true")], accessToken: token,
          headers: Self.resourceKeyHeaders(file))
      }),
      (200...299).contains(metadata.reply.status),
      let body = try? JSON.parse(JSString(utf8Decoding: metadata.reply.data)),
      let link = body["thumbnailLink"]?.stringValue,
      let imageURL = Self.thumbnailURL(link.string, size: Self.thumbnailSize)
    else { return nil }
    // The image host is not the Drive API, so this request stays out of the `authorized` loop: no refresh, no needs_reauth,
    // no retry. It is made once, with the current token, and only while the account that answered the metadata request is
    // still the connected one (before the request and again when its answer arrives); anything but a 2xx image is nil.
    guard
      epoch == metadata.epoch, let bearer = credential, !bearer.needsReauth,
      let image = try? await fetchImage(imageURL, accessToken: bearer.tokens.accessToken),
      epoch == metadata.epoch,  // the account changed while the image came: not its file's preview
      (200...299).contains(image.status),
      Self.isRasterImage(contentType: image.contentType),
      !image.data.isEmpty, image.data.count <= Self.maxThumbnailBytes
    else { return nil }
    return image.data
  }

  /// The thumbnail link with its size suffix (`=s220`) set to `size`, or nil unless it is an https URL whose host is
  /// `googleusercontent.com` or one of its subdomains: the Bearer is sent only there, so a link that points anywhere else
  /// is refused before any request. The URL is parsed once, by `URL`, and that same URL is requested (no second parser
  /// to disagree about the host); user info, an explicit non-443 port and any host character outside `[a-z0-9.-]` (a `%`
  /// included) are refused too.
  static func thumbnailURL(_ link: String, size: Int) -> URL? {
    guard let url = URL(string: link), url.scheme?.lowercased() == "https", url.user() == nil, url.password() == nil,
      url.port == nil || url.port == 443, let host = url.host(percentEncoded: true)?.lowercased(),
      host.utf8.allSatisfy({ ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2E || $0 == 0x2D }),
      host == "googleusercontent.com" || host.hasSuffix(".googleusercontent.com")
    else { return nil }
    guard let marker = link.range(of: "=s", options: .backwards),
      case let digits = link[marker.upperBound...], !digits.isEmpty, digits.allSatisfy({ $0 >= "0" && $0 <= "9" })
    else { return url }
    return URL(string: String(link[..<marker.lowerBound]) + "=s\(size)")
  }

  /// `image/*` except SVG (a raster the system decoder takes; no document format).
  private static func isRasterImage(contentType: String?) -> Bool {
    guard let type = contentType?.lowercased().split(separator: ";").first?.trimmingCharacters(in: .whitespaces) else {
      return false
    }
    return type.hasPrefix("image/") && !type.hasPrefix("image/svg")
  }

  /// GET of the thumbnail with the Bearer. It is an authenticated request, so it follows ADR 0004's rule for those (not the
  /// anonymous `PreviewClient`, which carries no header): the session answers a redirect with the 3xx itself
  /// (`RefuseHTTPRedirects`), so the Bearer never leaves the host `thumbnailURL` checked; no cookies and no cached answer.
  /// The whole exchange has `requestTimeout` seconds. A status other than 2xx is the answer, without its body. A 2xx body
  /// stops at one byte over the cap (so the caller can tell), and one that ends short of its announced length, fails or
  /// is still coming when the time is up is a failure, not a partial image.
  private func fetchImage(_ url: URL, accessToken: String) async throws -> DriveReply {
    var draft = URLRequest(url: url)
    draft.timeoutInterval = endpoints.requestTimeout
    draft.setValue("Bearer \(accessToken)", forHTTPHeaderField: "authorization")
    draft.setValue("image/*", forHTTPHeaderField: "accept")
    draft.httpShouldHandleCookies = false
    draft.cachePolicy = .reloadIgnoringLocalCacheData
    let (session, request, budget) = (session, draft, Duration.seconds(endpoints.requestTimeout))
    let limit = Self.maxThumbnailBytes + 1
    return try await withThrowingTaskGroup(of: DriveReply.self) { group in
      defer { group.cancelAll() }
      group.addTask {
        let (bytes, response) = try await session.bytes(for: request, delegate: RefuseHTTPRedirects())
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        let contentType = http.value(forHTTPHeaderField: "content-type")
        guard (200...299).contains(http.statusCode) else {
          return DriveReply(status: http.statusCode, data: Data(), contentType: contentType)
        }
        var data = Data()
        for try await byte in bytes {
          data.append(byte)
          if data.count >= limit { break }
        }
        let announced = http.expectedContentLength
        if announced > 0, Int64(data.count) < min(announced, Int64(limit)) { throw URLError(.networkConnectionLost) }
        return DriveReply(status: http.statusCode, data: data, contentType: contentType)
      }
      group.addTask {
        try await Task.sleep(for: budget)
        throw URLError(.timedOut)
      }
      guard let first = try await group.next() else { throw URLError(.timedOut) }
      return first
    }
  }

  // MARK: Tokens

  enum RefreshError: Error, Sendable, Equatable { case rejected, unavailable }

  /// The Bearer for the next request: the stored access token, refreshed first when it has expired.
  /// With the generation it belongs to: a 401 for this token may only act on that generation.
  private func accessToken() async throws -> (token: String, generation: Int, epoch: Int) {
    loadIfNeeded()
    guard let stored = credential, !stored.needsReauth else { throw RefreshError.rejected }
    if let expiry = stored.tokens.expiresAt, expiry <= Date() { try await refresh(ifGenerationIs: generation) }
    guard let fresh = credential, !fresh.needsReauth else { throw RefreshError.rejected }
    return (fresh.tokens.accessToken, generation, epoch)
  }

  /// Single flight per generation: concurrent callers of the same generation share one refresh task; a caller whose token
  /// is already older than the current generation does not refresh again (someone just did), and a refresh still running
  /// for an older generation (another account's) is never joined.
  private func refresh(ifGenerationIs seen: Int) async throws {
    if generation != seen { return }
    if let running = refreshTask, running.generation == seen {
      try await running.task.value
      return
    }
    refreshSerial += 1
    let serial = refreshSerial
    let task = Task { try await self.performRefresh(started: seen) }
    refreshTask = (seen, serial, task)
    defer { if refreshTask?.serial == serial { refreshTask = nil } }
    try await task.value
  }

  /// A refresh answers for the credential it started with: if a connect or disconnect replaced it meanwhile, the
  /// answer (tokens or rejection) is dropped and the caller simply asks again with whatever is stored now.
  private func performRefresh(started: Int) async throws {
    guard generation == started else { return }
    guard let stored = credential, let refreshToken = stored.tokens.refreshToken,
      let tokenEndpoint = URL(string: endpoints.token)
    else {
      markNeedsReauth(ifGenerationIs: started)
      throw RefreshError.rejected
    }
    do {
      let tokens = try await OAuthFlow.refresh(
        refreshToken: refreshToken, clientID: stored.clientID, resource: nil, tokenEndpoint: tokenEndpoint,
        transport: transport, now: Date(), extra: [("client_secret", stored.clientSecret)])
      guard generation == started, var updated = credential else { return }
      updated.tokens = tokens
      // an answer that names no scope leaves the recorded one as it is
      if let granted = Self.scopes(of: tokens.grantedScope) { updated.grantedScopes = granted }
      updated.needsReauth = false
      credential = updated
      generation += 1
      try? persist(updated)
    } catch OAuthFlow.TokenFailure.rejected {
      guard generation == started else { return }
      markNeedsReauth(ifGenerationIs: started)
      throw RefreshError.rejected
    } catch {
      throw RefreshError.unavailable
    }
  }

  private func markNeedsReauth(ifGenerationIs seen: Int) {
    guard generation == seen, var stored = credential, !stored.needsReauth else { return }
    stored.needsReauth = true
    credential = stored
    try? persist(stored)
  }
}
