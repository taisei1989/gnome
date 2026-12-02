/// What one target may use. The ceiling of the module graph, as a reviewed table (ADR
/// docs/adr/0001-monorepo-architecture.md): a new import, a new dependency edge or a new third-party
/// product is a deliberate change of THIS file in the same pull request as the manifest change.
struct Layer: Sendable {
  /// System modules it may import (`Foundation`, `Darwin`, ...). Empty means nothing at all.
  let system: Set<String>
  /// Direct dependencies on targets of this package.
  let dependencies: Set<String>
  /// Direct dependencies on third-party products (the product name is the module name).
  let thirdParty: Set<String>
  /// System modules the TEST targets that depend directly on this target may import on top of the shared test
  /// modules (`Testing`, `Foundation`, `Synchronization`): the frameworks a test needs to touch this target's
  /// public API (for example `AppKit` to read a `GnomeColor.nsColor`).
  let testSystem: Set<String>

  init(
    system: Set<String> = [], dependencies: Set<String> = [], thirdParty: Set<String> = [],
    testSystem: Set<String> = []
  ) {
    self.system = system
    self.dependencies = dependencies
    self.thirdParty = thirdParty
    self.testSystem = testSystem
  }
}

enum Layers {
  /// Keyed by target name. Test targets have no entry: they are checked by `imports` only (they may import
  /// `Testing`, `Foundation`, `Synchronization` and their direct dependencies).
  static let table: [String: Layer] = [
    // Portable, Foundation-free. The only place WebURL may be imported (wrapped by JSCompat.JSURL).
    "JSCompat": Layer(thirdParty: ["WebURL"]),
    // Domain: no system module at all. The only place OrderedCollections may be imported.
    "TaskboardCore": Layer(dependencies: ["JSCompat"], thirdParty: ["OrderedCollections"]),
    // The ~/.taskboard protocol: POSIX + Foundation.
    "TaskboardStore": Layer(
      system: ["Foundation", "Synchronization", "Darwin", "Dispatch"],
      dependencies: ["TaskboardCore", "JSCompat"]),
    // MCP wire contract.
    "TaskboardMCP": Layer(
      system: ["Foundation", "Synchronization"],
      dependencies: ["TaskboardStore", "TaskboardCore", "JSCompat"]),
    // No AppKit, SwiftUI or AuthenticationServices: opening a URL and the OAuth browser sheet are injected
    // (`URLOpening`, `WebAuthorizer`). `Security` (Keychain, only in Keychain.swift) and `CryptoKit` (PKCE).
    "CPinnedHTTPS": Layer(),
    "GnomeIntegrations": Layer(
      system: ["Foundation", "Synchronization", "Darwin", "Dispatch", "Security", "CryptoKit", "CFNetwork"],
      dependencies: ["TaskboardStore", "TaskboardCore", "JSCompat", "CPinnedHTTPS"],
      testSystem: ["CryptoKit"]),  // the fake authorization server verifies PKCE S256
    // The comparator `doctor --shadow` ships and ConformanceKit uses. Independent of the code under test: no
    // JSCompat, no TaskboardCore (a comparator built from what it judges can agree with it for the wrong reason).
    "TaskboardParity": Layer(system: ["Foundation"]),
    // `CryptoKit`: SHA-256 for the content-addressed versions and the `tools/list` golden.
    "GnomeInstall": Layer(
      system: ["Foundation", "Synchronization", "Darwin", "CryptoKit"],
      dependencies: ["JSCompat", "TaskboardParity"],
      testSystem: ["CryptoKit"]),
    // T3 Code session tracking (ADR docs/adr/0005-session-tracking.md): hook payloads, per-thread records beside the
    // board, the planner, `gh` / git / classifier children (explicit argv, no shell), the detached worker spawn.
    "GnomeSessions": Layer(
      system: ["Foundation", "Darwin", "Dispatch", "Synchronization"],
      dependencies: ["TaskboardStore", "TaskboardCore", "JSCompat"]),
    "MCPCommand": Layer(
      system: ["Foundation", "Synchronization", "Darwin"],
      dependencies: ["TaskboardMCP", "TaskboardStore", "GnomeInstall", "GnomeSessions", "JSCompat"],
      testSystem: ["CryptoKit"]),
    "gnome-mcp": Layer(
      system: ["Foundation", "Darwin"],
      dependencies: ["MCPCommand"]),
    // The app layer (ADR docs/adr/0002-native-app-layer.md). The design system is domain-free: it sees no module
    // of ours and draws only the content layer (chrome is system-drawn).
    "GnomeDesign": Layer(
      system: ["SwiftUI", "AppKit", "Foundation"],
      testSystem: ["SwiftUI", "AppKit"]),
    // All app state and policy. NO SwiftUI and NO AppKit (rule A16): it stays headless-testable and the shell
    // can change without touching it. Its public API is presentation values only (rule A20).
    "GnomeModel": Layer(
      system: ["Foundation", "Observation", "UserNotifications", "Dispatch", "Darwin", "Synchronization", "os"],
      dependencies: ["TaskboardCore", "TaskboardStore", "GnomeIntegrations", "GnomeInstall", "JSCompat"],
      testSystem: ["Observation"]),
    // The views. Depends on GnomeModel and GnomeDesign ONLY: a view cannot import the core, the store, the
    // integrations or the installer (rules A1 and A20). AppKit appears only in KeyboardRouter.
    "GnomeUI": Layer(
      system: ["SwiftUI", "AppKit", "AuthenticationServices", "UniformTypeIdentifiers", "Foundation"],
      dependencies: ["GnomeModel", "GnomeDesign"],
      testSystem: ["SwiftUI", "AppKit"]),
    "ConformanceKit": Layer(
      system: ["Foundation", "Synchronization", "Darwin"],
      dependencies: ["TaskboardMCP", "TaskboardStore", "TaskboardCore", "TaskboardParity", "JSCompat"]),
    "taskboard-testhost": Layer(
      system: ["Foundation", "Synchronization", "Darwin"],
      dependencies: ["ConformanceKit", "TaskboardMCP", "TaskboardStore", "GnomeIntegrations"]),
    "repo-checks": Layer(system: ["Foundation", "CryptoKit", "Darwin"]),
  ]
}
