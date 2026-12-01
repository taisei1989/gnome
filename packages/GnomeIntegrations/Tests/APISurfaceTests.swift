import Foundation
import Testing

// Rule I6 / A13: wire types (OAuth metadata, tokens, MCP results, Slack envelopes, the connectors' stored credentials) are
// `internal`. The compiler enforces it for the app (it cannot name an internal type); this test makes a NEW public type
// a reviewed change: it reads the module's sources and fails when the set of public type declarations differs from the list
// below, or when a wire type is among them.
@Suite("Public API surface")
struct APISurfaceTests {
  /// Every public type declaration of GnomeIntegrations, nested ones included. A new public type means adding it here.
  static let expectedPublicTypes: Set<String> = [
    // T3 Code
    "T3Catalog", "Project", "Option", "Model", "Provider", "RunSelection", "RunOptionChoice", "StartRequest",
    "StartedThread",
    "BridgeError", "T3Bridging", "URLOpening", "T3Bridge", "T3BridgeCLI", "Result", "CommandURLOpener",
    // processes
    "ProcessRunner", "Outcome",
    // schedulers (docs/AUTOMATIONS.md), read-only
    "AutomationPrompt", "AutomationManifest", "AutomationBroken", "AutomationTouch", "AutomationRunRecord",
    "AutomationLaunchd", "AutomationFileInfo", "AutomationText", "AutomationScheduler", "AutomationSnapshot",
    "AutomationReader", "Launchctl", "State", "Role", "Reason", "Status",
    // links
    "LinkErrorCode", "NotionTitleResolver", "SlackTitleResolver", "GoogleTitleResolver",
    "LinkSource", "LinkEnricher", "FaviconKey",
    "GitHubStatus",
    // connectors
    "WebAuthorizer", "ConnectorStatus", "ConnectError", "LinkResolveError", "NotionConnector", "SlackConnector",
    "GoogleConnector",
    // secrets
    "SecretKey", "SecretStoreError", "SecretStore", "KeychainSecretStore", "InMemorySecretStore",
  ]

  /// Types that must never be public: the transport and persistence vocabulary.
  static let wireTypes: Set<String> = [
    "TokenSet", "TokenResponse", "PKCE", "MCPHTTPSession", "AuthorizationServerMetadata", "ProtectedResourceMetadata",
    "ClientRegistration", "OAuthTransport", "OAuthFlow", "OAuthErrorBody", "LoopbackListener", "NotionCredential",
    "SlackCredential", "GoogleCredential", "GoogleDriveURL", "T3Engine", "StartPlan", "PreviewClient", "LinkTitles",
    "HTMLTitle", "HTMLEntities", "Deadline",
    "Budget",
    "GithubTarget", "SlackTarget", "WebTitles", "GitHubTitles", "ToolResult", "Failure",
  ]

  private func sources() throws -> [(file: String, text: String)] {
    let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Sources")
    let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".swift") }
    return try names.sorted().map {
      ($0, try String(contentsOf: directory.appendingPathComponent($0), encoding: .utf8))
    }
  }

  private func publicTypes(in text: String) -> [String] {
    let pattern =
      #/^\s*public\s+(?:final\s+)?(?:struct|enum|class|actor|protocol|typealias)\s+([A-Za-z_][A-Za-z0-9_]*)/#
    return text.split(separator: "\n").compactMap { line in line.firstMatch(of: pattern).map { String($0.1) } }
  }

  @Test func thePublicTypesAreExactlyTheReviewedOnes() throws {
    var found = Set<String>()
    for (_, text) in try sources() { found.formUnion(publicTypes(in: text)) }
    #expect(
      found.subtracting(Self.expectedPublicTypes).isEmpty,
      "new public types need review: \(found.subtracting(Self.expectedPublicTypes).sorted())")
    #expect(
      Self.expectedPublicTypes.subtracting(found).isEmpty,
      "listed but no longer public: \(Self.expectedPublicTypes.subtracting(found).sorted())")
  }

  @Test func noWireTypeIsPublic() throws {
    for (file, text) in try sources() {
      let leaked = Set(publicTypes(in: text)).intersection(Self.wireTypes)
      #expect(leaked.isEmpty, "\(file) exposes wire types: \(leaked.sorted())")
    }
  }

  @Test func publicSignaturesNameNoWireType() throws {
    // a public member whose signature mentions a wire type would not compile (access control), but a `public typealias`
    // of one would: check the declaration lines directly
    for (file, text) in try sources() {
      for line in text.split(separator: "\n") where line.contains("public ") {
        for wire in Self.wireTypes
        where line.contains(": \(wire)") || line.contains("-> \(wire)") || line.contains("<\(wire)>") {
          Issue.record("\(file): `\(line.trimmingCharacters(in: .whitespaces))` mentions \(wire)")
        }
      }
    }
  }

  @Test func nothingOutsideKeychainSwiftCallsTheKeychain() throws {
    for (file, text) in try sources() where file != "Keychain.swift" {
      let code = text.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
      #expect(!code.contains { $0.contains("SecItem") }, "\(file) calls the Keychain API (rule A12)")
      #expect(!code.contains { $0.contains("UserDefaults") }, "\(file) touches UserDefaults (rule A12)")
    }
  }

  @Test func theModuleImportsNoUIFramework() throws {
    for (file, text) in try sources() {
      for framework in ["AppKit", "SwiftUI", "AuthenticationServices", "UIKit"] {
        #expect(!text.contains("import \(framework)"), "\(file) imports \(framework) (rule I5)")
      }
    }
  }
}
