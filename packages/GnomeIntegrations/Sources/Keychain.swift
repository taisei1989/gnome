// The ONLY file that may call `SecItem*` (rule A12): secrets live in the Keychain and nowhere else (never in
// `~/.taskboard`, UserDefaults, logs or a link's error text).
//
// MARK: Usage
//
//   let secrets = KeychainSecretStore()
//   try secrets.write(credentialJSON, for: .notionCredential)        // upsert: SecItemUpdate, then SecItemAdd
//   let data = try secrets.read(.slackUserToken)                     // nil when absent
//   try secrets.delete(.notionCredential)                            // deleting a missing item is success

public import Foundation
internal import Security
internal import Synchronization

public enum SecretKey: String, Sendable, CaseIterable {
  /// JSON: client registration + token set + endpoints + workspace.
  case notionCredential = "notion.oauth"
  /// JSON: token + team name.
  case slackUserToken = "slack.user-token"
  /// JSON: the user's OAuth client id and secret + token set + account email.
  case googleCredential = "google.oauth"
}

public struct SecretStoreError: Error, Sendable {
  public let status: Int32

  public init(status: Int32) { self.status = status }
}

public protocol SecretStore: Sendable {
  func read(_ key: SecretKey) throws(SecretStoreError) -> Data?
  func write(_ data: Data, for key: SecretKey) throws(SecretStoreError)
  func delete(_ key: SecretKey) throws(SecretStoreError)
}

/// kSecClassGenericPassword, service "dev.gnome.Gnome", account = key, accessible AfterFirstUnlockThisDeviceOnly, not
/// synchronizable. Writes are upserts; a delete of a missing item is success, so every verb is idempotent.
public struct KeychainSecretStore: SecretStore {
  private let service: String

  public init(service: String = "dev.gnome.Gnome") { self.service = service }

  private func query(_ key: SecretKey) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: key.rawValue,
    ]
  }

  public func read(_ key: SecretKey) throws(SecretStoreError) -> Data? {
    var request = query(key)
    request[kSecReturnData as String] = true
    request[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = SecItemCopyMatching(request as CFDictionary, &result)
    switch status {
    case errSecSuccess: return result as? Data
    case errSecItemNotFound: return nil
    default: throw SecretStoreError(status: status)
    }
  }

  public func write(_ data: Data, for key: SecretKey) throws(SecretStoreError) {
    // Update first: an existing item keeps its access control; add only when there is none (a concurrent add that wins
    // the race shows up as a duplicate, and the update is tried once more).
    let update = [kSecValueData as String: data] as CFDictionary
    var status = SecItemUpdate(query(key) as CFDictionary, update)
    if status == errSecItemNotFound {
      var item = query(key)
      item[kSecValueData as String] = data
      item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      item[kSecAttrSynchronizable as String] = false
      status = SecItemAdd(item as CFDictionary, nil)
      if status == errSecDuplicateItem { status = SecItemUpdate(query(key) as CFDictionary, update) }
    }
    guard status == errSecSuccess else { throw SecretStoreError(status: status) }
  }

  public func delete(_ key: SecretKey) throws(SecretStoreError) {
    let status = SecItemDelete(query(key) as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else { throw SecretStoreError(status: status) }
  }
}

/// A `SecretStore` in memory, for tests and previews: nothing touches the Keychain.
public final class InMemorySecretStore: SecretStore {
  private let items = Mutex<[SecretKey: Data]>([:])

  public init() {}

  public func read(_ key: SecretKey) throws(SecretStoreError) -> Data? { items.withLock { $0[key] } }

  public func write(_ data: Data, for key: SecretKey) throws(SecretStoreError) {
    items.withLock { $0[key] = data }
  }

  public func delete(_ key: SecretKey) throws(SecretStoreError) {
    items.withLock { $0[key] = nil }
  }
}
