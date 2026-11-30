// A bounded GET: at most `maxBytes` of the (decoded) body and at most a total time, like `curl --max-time N | head -c M`.
// A transfer that ends early or fails after some bytes still returns those bytes (curl's exit status was never checked,
// so the reference parsed whatever arrived).
//
// MARK: Usage
//
//   var request = URLRequest(url: url)
//   request.setValue("Mozilla/5.0 Gnome", forHTTPHeaderField: "User-Agent")
//   let fetched = await HTTPFetch.get(request, session: session, maxBytes: 300_000, within: .seconds(8))
//   if fetched.data.isEmpty { /* fetch_failed */ }
//   // a request that carries a credential must not follow a redirect: a delegate that refuses them
//   await HTTPFetch.get(request, session: session, maxBytes: 4_000_000, within: .seconds(15), delegate: RefuseRedirects())

internal import Foundation
internal import Synchronization

enum HTTPFetch {
  struct Fetched: Sendable {
    let data: Data
    let response: HTTPURLResponse?
  }

  private final class Collector: Sendable {
    private let state = Mutex((data: Data(), response: HTTPURLResponse?.none))

    func set(response: HTTPURLResponse?) { state.withLock { $0.response = response } }
    func append(_ bytes: [UInt8]) { state.withLock { $0.data.append(contentsOf: bytes) } }
    func snapshot() -> Fetched { state.withLock { Fetched(data: $0.data, response: $0.response) } }
  }

  /// Answers every redirect with "no", so the 3xx itself is the reply. For a request that carries a credential.
  final class RefuseRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
      _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
      newRequest request: URLRequest
    ) async -> URLRequest? { nil }
  }

  static func get(
    _ request: URLRequest, session: URLSession, maxBytes: Int, within budget: Duration,
    delegate: (any URLSessionTaskDelegate)? = nil
  ) async -> Fetched {
    let collector = Collector()
    await withTaskGroup(of: Void.self) { group in
      group.addTask {
        var chunk: [UInt8] = []
        var total = 0
        do {
          let (bytes, response) = try await session.bytes(for: request, delegate: delegate)
          collector.set(response: response as? HTTPURLResponse)
          for try await byte in bytes {
            chunk.append(byte)
            total += 1
            if chunk.count >= 4096 {
              collector.append(chunk)
              chunk.removeAll(keepingCapacity: true)
            }
            if total >= maxBytes { break }
          }
        } catch {
          // keep what arrived
        }
        if !chunk.isEmpty { collector.append(chunk) }
      }
      group.addTask {
        try? await Task.sleep(for: budget)
      }
      await group.next()
      group.cancelAll()
    }
    return collector.snapshot()
  }
}
