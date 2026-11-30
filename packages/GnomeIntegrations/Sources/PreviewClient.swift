// Anonymous automatic previews. Resolve and authorize every hop, then connect to one of those exact addresses.
internal import CFNetwork
internal import CPinnedHTTPS
internal import Darwin
internal import Foundation

struct PreviewClient: Sendable {
  struct Reply: Sendable {
    let data: Data
    let response: HTTPURLResponse?
    static let empty = Reply(data: Data(), response: nil)
  }

  typealias Resolver = @Sendable (String, ContinuousClock.Instant) async -> [String]
  typealias Hop = @Sendable (URL, [String], Int, Duration) async -> Reply
  let resolve: Resolver
  let hop: Hop

  func get(_ start: URL, maxBytes: Int, within budget: Duration) async -> Reply {
    guard maxBytes > 0, budget > .zero else { return .empty }
    let deadline = ContinuousClock.now + budget
    var url = start
    var remaining = maxBytes
    for redirects in 0...3 {
      guard !Task.isCancelled, let host = Self.httpsHost(url), ContinuousClock.now < deadline else { return .empty }
      let addresses = await resolve(host, deadline)
      guard !Task.isCancelled, !addresses.isEmpty, addresses.allSatisfy(Self.isPublicAddress),
        ContinuousClock.now < deadline
      else { return .empty }
      let reply = await hop(url, addresses, remaining, ContinuousClock.now.duration(to: deadline))
      guard let status = reply.response?.statusCode, (300..<400).contains(status) else {
        return Reply(data: reply.data.prefix(remaining), response: reply.response)
      }
      remaining -= reply.data.count
      guard [301, 302, 303, 307, 308].contains(status), redirects < 3, remaining > 0,
        let location = reply.response?.value(forHTTPHeaderField: "Location"),
        let next = URL(string: location, relativeTo: url)?.absoluteURL
      else { return .empty }
      url = next
    }
    return .empty
  }

  private static func httpsHost(_ url: URL) -> String? {
    guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: true), parts.scheme?.lowercased() == "https",
      parts.user == nil, parts.password == nil, parts.port == nil || parts.port == 443,
      let raw = parts.encodedHost?.lowercased(), !raw.contains("%")
    else { return nil }
    let name = raw.hasSuffix(".") ? String(raw.dropLast()) : raw
    let host = name.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    var v4 = in_addr()
    if host.contains(":") || inet_aton(host, &v4) == 1 { return isPublicAddress(host) ? host : nil }
    let localSuffixes = ["localhost", "local", "localdomain", "internal", "home.arpa", "lan", "home", "corp"]
    guard !localSuffixes.contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { return nil }
    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    guard labels.count > 1, labels.allSatisfy({ !$0.isEmpty }),
      host.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46 })
    else { return nil }
    return host
  }

  // Conservative public unicast subset of the IANA special-purpose registries. A mapped or translated IPv6
  // address never grants access to an IPv4 destination. Reject a mixed DNS answer in its entirety.
  static func isPublicAddress(_ address: String) -> Bool {
    var ipv4 = in_addr()
    if inet_pton(AF_INET, address, &ipv4) == 1 {
      let ip = UInt32(bigEndian: ipv4.s_addr)
      let a = ip >> 24, b = (ip >> 16) & 255, c = (ip >> 8) & 255
      switch (a, b, c) {
      case (0, _, _), (10, _, _), (100, 64...127, _), (127, _, _), (169, 254, _), (172, 16...31, _),
        (192, 0, 0), (192, 0, 2), (192, 31, 196), (192, 52, 193), (192, 88, 99), (192, 168, _), (192, 175, 48),
        (198, 18...19, _), (198, 51, 100),
        (203, 0, 113), (224...255, _, _):
        return false
      default: return true
      }
    }
    var ipv6 = in6_addr()
    guard inet_pton(AF_INET6, address, &ipv6) == 1 else { return false }
    return withUnsafeBytes(of: ipv6) { b in
      guard b[0] & 0xe0 == 0x20 else { return false }
      if b.prefix(6).elementsEqual([0x26, 0x20, 0x00, 0x4f, 0x80, 0x00]) { return false }  // AS112
      switch (b[0], b[1], b[2], b[3]) {
      case (0x20, 0x01, 0...1, _), (0x20, 0x01, 0x0d, 0xb8), (0x20, 0x02, _, _),
        (0x3f, 0xfe, _, _), (0x3f, 0xff, 0...15, _):
        return false
      default: return true
      }
    }
  }

  // DNS and libcurl are blocking system calls. Cap worker concurrency even if a cancelled system lookup lingers.
  private static let workers: OperationQueue = {
    let queue = OperationQueue()
    queue.maxConcurrentOperationCount = 4
    return queue
  }()

  static let live = PreviewClient(
    resolve: { host, end in
      if isPublicAddress(host) { return [host] }
      return await blocking(until: end) { lookup(host) } ?? []
    },
    hop: { url, addresses, limit, budget in
      let end = ContinuousClock.now + budget
      return await blocking(until: end, timedTransfer: true) {
        guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue(),
          let proxies = CFNetworkCopyProxiesForURL(url as CFURL, settings).takeRetainedValue() as? [[String: Any]],
          proxies.first?[kCFProxyTypeKey as String] as? String == kCFProxyTypeNone as String
        else { return .empty }
        let time = ContinuousClock.now.duration(to: end).components
        let ms = Int(time.seconds * 1000 + time.attoseconds / 1_000_000_000_000_000)
        guard ms > 0 else { return .empty }
        let peers = addresses.map { $0.contains(":") ? "[\($0)]" : $0 }.joined(separator: ",")
        var data = Data(count: limit)
        let result = data.withUnsafeMutableBytes { buffer in
          gnome_https_get(
            url.absoluteString, peers, Int32(url.port ?? 443), ms, buffer.bindMemory(to: UInt8.self).baseAddress, limit)
        }
        defer { gnome_http_free(result) }
        guard result.status > 0 else { return .empty }
        var headers: [String: String] = [:]
        if let type = result.content_type { headers["Content-Type"] = String(cString: type) }
        if let redirect = result.redirect { headers["Location"] = String(cString: redirect) }
        return Reply(
          data: data.prefix(result.count),
          response: HTTPURLResponse(url: url, statusCode: result.status, httpVersion: nil, headerFields: headers))
      } ?? .empty
    })

  private static func blocking<T: Sendable>(
    until deadline: ContinuousClock.Instant, timedTransfer: Bool = false, _ work: @escaping @Sendable () -> T
  ) async -> T? {
    let (stream, continuation) = AsyncStream<T>.makeStream()
    let timer = Task {
      try await Task.sleep(until: deadline, clock: .continuous)
      continuation.finish()
    }
    let operation = BlockOperation {
      // Once libcurl starts, its deadline returns the bytes already received. While queued (or during
      // an uninterruptible system DNS lookup) the outer timer releases the caller.
      if timedTransfer { timer.cancel() }
      guard ContinuousClock.now < deadline else { continuation.finish(); return }
      continuation.yield(work())
      continuation.finish()
    }
    continuation.onTermination = { _ in operation.cancel() }
    defer { timer.cancel() }
    workers.addOperation(operation)
    for await value in stream { return value }
    return nil
  }

  private static func lookup(_ host: String) -> [String] {
    var hints = addrinfo()
    hints.ai_socktype = SOCK_STREAM
    var first: UnsafeMutablePointer<addrinfo>?
    // Absolute DNS name: do not append private search domains.
    guard getaddrinfo(host.contains(":") ? host : host + ".", nil, &hints, &first) == 0 else { return [] }
    defer { freeaddrinfo(first) }
    var cursor = first
    var addresses: [String] = []
    while let current = cursor {
      let info = current.pointee
      var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      guard getnameinfo(info.ai_addr, info.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0
      else { return [] }
      addresses.append(String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self))
      cursor = info.ai_next
    }
    return addresses
  }
}
