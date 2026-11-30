import Foundation
import Testing

@testable import GnomeIntegrations

/// The real Keychain, under a service name of its own (never `dev.gnome.Gnome`, never the user's items), cleaned up at
/// the end. Skipped where the Keychain cannot be used (a locked or absent login keychain on a CI runner): the probe
/// writes and deletes one item and says why when it cannot.
enum KeychainAvailability {
  static let failure: Int32? = {
    let store = KeychainSecretStore(service: "dev.gnome.tests.probe." + UUID().uuidString)
    do {
      try store.write(Data("probe".utf8), for: .slackUserToken)
      try store.delete(.slackUserToken)
      return nil
    } catch {
      return (error as? SecretStoreError)?.status ?? -1
    }
  }()
}

@Suite("Keychain secret store", .enabled(if: KeychainAvailability.failure == nil, "the Keychain is not usable here"))
struct KeychainTests {
  private func store() -> (KeychainSecretStore, String) {
    let service = "dev.gnome.tests." + UUID().uuidString
    return (KeychainSecretStore(service: service), service)
  }

  @Test func writeReadOverwriteDeleteAreIdempotent() throws {
    let (store, _) = store()
    defer { try? store.delete(.notionCredential); try? store.delete(.slackUserToken) }
    #expect(try store.read(.notionCredential) == nil)
    try store.delete(.notionCredential)  // deleting a missing item is success

    try store.write(Data("one".utf8), for: .notionCredential)
    #expect(try store.read(.notionCredential) == Data("one".utf8))
    try store.write(Data("two".utf8), for: .notionCredential)  // an upsert, not an error
    try store.write(Data("two".utf8), for: .notionCredential)
    #expect(try store.read(.notionCredential) == Data("two".utf8))
    // keys are independent
    #expect(try store.read(.slackUserToken) == nil)
    try store.write(Data("slack".utf8), for: .slackUserToken)
    #expect(try store.read(.slackUserToken) == Data("slack".utf8) && store.read(.notionCredential) == Data("two".utf8))

    try store.delete(.notionCredential)
    try store.delete(.notionCredential)
    #expect(try store.read(.notionCredential) == nil && store.read(.slackUserToken) != nil)
  }

  @Test func servicesAreSeparateNamespaces() throws {
    let (first, _) = store()
    let (second, _) = store()
    defer { try? first.delete(.slackUserToken); try? second.delete(.slackUserToken) }
    try first.write(Data("a".utf8), for: .slackUserToken)
    #expect(try second.read(.slackUserToken) == nil)
  }

  @Test func theBytesAreBinarySafe() throws {
    let (store, _) = store()
    defer { try? store.delete(.notionCredential) }
    let payload = Data((0...255).map { UInt8($0) } + Array("日本語".utf8))
    try store.write(payload, for: .notionCredential)
    #expect(try store.read(.notionCredential) == payload)
  }
}

@Suite("In-memory secret store")
struct InMemorySecretStoreTests {
  @Test func behavesLikeTheKeychainStore() throws {
    let store = InMemorySecretStore()
    #expect(try store.read(.slackUserToken) == nil)
    try store.write(Data("x".utf8), for: .slackUserToken)
    try store.write(Data("y".utf8), for: .slackUserToken)
    #expect(try store.read(.slackUserToken) == Data("y".utf8))
    try store.delete(.slackUserToken)
    try store.delete(.slackUserToken)
    #expect(try store.read(.slackUserToken) == nil)
  }
}
