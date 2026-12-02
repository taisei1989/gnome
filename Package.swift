// swift-tools-version: 6.2
// THE module graph of the gnome monorepo: one manifest, one Package.resolved, one `swift test`.
// Directory convention: packages/<Module>/{Sources,Tests}, apps/<app>/..., conformance/{kit,testhost}.
// The macOS app (apps/macos/Gnome.xcodeproj, ADR 0002) consumes this package as a local package reference.
//
// Layering (enforced by this file, `swift build --explicit-target-dependency-import-check error`
// and `swift run repo-checks`; see AGENTS.md and tools/repo-checks):
//
//   JSCompat <- TaskboardCore <- TaskboardStore <- TaskboardMCP <- MCPCommand <- gnome-mcp
//                                      ^                              ^
//                      GnomeIntegrations                GnomeInstall -+
//   GnomeSessions (TaskboardStore, TaskboardCore, JSCompat; ADR 0005) -> MCPCommand, the `session-hook` verb
//   TaskboardParity (the comparator; Foundation only) <- GnomeInstall (`doctor --shadow`), ConformanceKit
//   ConformanceKit (dev only: frozen clock, scenario replay) <- taskboard-testhost, TaskboardMCPTests
//
//   app layer (ADR 0002):
//   GnomeModel (no SwiftUI/AppKit) -> TaskboardCore, TaskboardStore, GnomeIntegrations, GnomeInstall, JSCompat
//   GnomeDesign (domain-free)      -> nothing of ours
//   GnomeUI (views, scenes)        -> GnomeModel, GnomeDesign ONLY: a view cannot import the store or the core
//   Gnome.app (apps/macos, Xcode)  -> GnomeUI, GnomeModel, GnomeDesign
//
// Naming: `Taskboard*` modules own the frozen taskboard contract (wire names, ~/.taskboard files);
// `Gnome*` modules are the product. A change in a `Taskboard*` module is a compatibility change.
import PackageDescription

/// Every Swift target of ours: Swift 6 mode, the three import-hygiene features, warnings are errors
/// (zero warnings is a repo rule, so a warning never reaches review).
let swift6: [SwiftSetting] = [
  .swiftLanguageMode(.v6),
  .enableUpcomingFeature("ExistentialAny"),
  .enableUpcomingFeature("InternalImportsByDefault"),  // imports do not leak through public API
  .enableUpcomingFeature("MemberImportVisibility"),  // a member needs a direct import of its module
  .treatAllWarnings(as: .error),
]

/// The app layer: the same, plus every declaration is `@MainActor` unless it says `nonisolated` (UI and
/// view-model code; ADR 0002).
let appLayer: [SwiftSetting] = swift6 + [.defaultIsolation(MainActor.self)]

let orderedCollections: Target.Dependency = .product(name: "OrderedCollections", package: "swift-collections")
let webURL: Target.Dependency = .product(name: "WebURL", package: "swift-url")

let targets: [Target] = [
  // ---- portable, Foundation-free ---------------------------------------------------------
  .target(
    name: "JSCompat", dependencies: [webURL],
    path: "packages/JSCompat/Sources", swiftSettings: swift6),
  .target(
    name: "TaskboardCore", dependencies: ["JSCompat", orderedCollections],
    path: "packages/TaskboardCore/Sources", swiftSettings: swift6),
  // ---- the ~/.taskboard protocol (POSIX + Foundation) -------------------------------------
  .target(
    name: "TaskboardStore", dependencies: ["TaskboardCore", "JSCompat"],
    path: "packages/TaskboardStore/Sources", swiftSettings: swift6),
  // ---- MCP wire contract ------------------------------------------------------------------
  .target(
    name: "TaskboardMCP", dependencies: ["TaskboardStore", "TaskboardCore", "JSCompat"],
    path: "packages/TaskboardMCP/Sources", swiftSettings: swift6),
  // ---- product services -------------------------------------------------------------------
  .target(name: "CPinnedHTTPS", path: "packages/CPinnedHTTPS/Sources", linkerSettings: [.linkedLibrary("curl")]),
  .target(
    name: "GnomeIntegrations", dependencies: ["TaskboardStore", "TaskboardCore", "JSCompat", "CPinnedHTTPS"],
    path: "packages/GnomeIntegrations/Sources", swiftSettings: swift6),
  // The comparator `doctor --shadow` ships and ConformanceKit uses: independent of the code under test.
  .target(
    name: "TaskboardParity", dependencies: [],
    path: "packages/TaskboardParity/Sources", swiftSettings: swift6),
  .target(
    name: "GnomeInstall", dependencies: ["JSCompat", "TaskboardParity"],
    path: "packages/GnomeInstall/Sources", swiftSettings: swift6),
  // T3 Code sessions keep their ticket up to date (ADR 0005): hook payloads, session records, the planner, `gh`.
  .target(
    name: "GnomeSessions", dependencies: ["TaskboardStore", "TaskboardCore", "JSCompat"],
    path: "packages/GnomeSessions/Sources", swiftSettings: swift6),
  // ---- the app layer (ADR 0002) -------------------------------------------------------------
  .target(
    name: "GnomeDesign", dependencies: [],
    path: "packages/GnomeDesign/Sources",
    resources: [.copy("Glyphs"), .copy("GlyphsGnome"), .copy("ThirdPartyNotices.txt")],
    swiftSettings: appLayer),
  .target(
    name: "GnomeModel",
    dependencies: ["TaskboardCore", "TaskboardStore", "GnomeIntegrations", "GnomeInstall", "JSCompat"],
    path: "packages/GnomeModel/Sources", swiftSettings: appLayer),
  .target(
    name: "GnomeUI", dependencies: ["GnomeModel", "GnomeDesign"],
    path: "packages/GnomeUI/Sources", swiftSettings: appLayer),
  // ---- executables ------------------------------------------------------------------------
  .target(
    name: "MCPCommand",
    dependencies: ["TaskboardMCP", "TaskboardStore", "GnomeInstall", "GnomeSessions", "JSCompat"],
    path: "apps/mcp/Sources/MCPCommand", swiftSettings: swift6),
  .executableTarget(
    name: "gnome-mcp", dependencies: ["MCPCommand"],
    path: "apps/mcp/Sources/gnome-mcp", swiftSettings: swift6),
  // ---- conformance (dev / CI only, never shipped) -------------------------------------------
  .target(
    name: "ConformanceKit",
    dependencies: ["TaskboardMCP", "TaskboardStore", "TaskboardCore", "TaskboardParity", "JSCompat"],
    path: "conformance/kit", swiftSettings: swift6),
  .executableTarget(
    name: "taskboard-testhost",
    dependencies: ["ConformanceKit", "TaskboardMCP", "TaskboardStore", "GnomeIntegrations"],
    path: "conformance/testhost", swiftSettings: swift6),
  // ---- repo tooling (dev only) --------------------------------------------------------------
  .executableTarget(
    name: "repo-checks", dependencies: [],
    path: "tools/repo-checks", swiftSettings: swift6),
  // ---- tests: one target per package, Swift Testing -------------------------------------------
  .testTarget(
    name: "CPinnedHTTPSTests", dependencies: ["CPinnedHTTPS"], path: "packages/CPinnedHTTPS/Tests",
    swiftSettings: swift6),
  .testTarget(
    name: "JSCompatTests", dependencies: ["JSCompat"],
    path: "packages/JSCompat/Tests", resources: [.copy("Vectors")], swiftSettings: swift6),
  .testTarget(
    name: "TaskboardCoreTests", dependencies: ["TaskboardCore", "JSCompat"],
    path: "packages/TaskboardCore/Tests", swiftSettings: swift6),
  .testTarget(
    name: "TaskboardStoreTests", dependencies: ["TaskboardStore", "TaskboardCore", "JSCompat"],
    path: "packages/TaskboardStore/Tests", swiftSettings: swift6),
  .testTarget(
    name: "TaskboardMCPTests",
    dependencies: ["TaskboardMCP", "ConformanceKit", "TaskboardStore", "TaskboardCore", "JSCompat"],
    path: "packages/TaskboardMCP/Tests", swiftSettings: swift6),
  .testTarget(
    name: "GnomeIntegrationsTests",
    dependencies: ["GnomeIntegrations", "TaskboardStore", "TaskboardCore", "JSCompat"],
    path: "packages/GnomeIntegrations/Tests", resources: [.copy("Vectors")], swiftSettings: swift6),
  .testTarget(
    name: "TaskboardParityTests", dependencies: ["TaskboardParity"],
    path: "packages/TaskboardParity/Tests", swiftSettings: swift6),
  .testTarget(
    name: "GnomeInstallTests", dependencies: ["GnomeInstall"],
    path: "packages/GnomeInstall/Tests", swiftSettings: swift6),
  .testTarget(
    name: "GnomeSessionsTests",
    dependencies: ["GnomeSessions", "TaskboardStore", "TaskboardCore", "JSCompat"],
    path: "packages/GnomeSessions/Tests", swiftSettings: swift6),
  .testTarget(
    name: "GnomeDesignTests", dependencies: ["GnomeDesign"],
    path: "packages/GnomeDesign/Tests", swiftSettings: swift6),
  .testTarget(
    name: "GnomeModelTests",
    dependencies: ["GnomeModel", "TaskboardCore", "TaskboardStore", "GnomeIntegrations", "GnomeInstall", "JSCompat"],
    path: "packages/GnomeModel/Tests", swiftSettings: swift6),
  .testTarget(
    name: "GnomeUITests", dependencies: ["GnomeUI", "GnomeModel", "GnomeDesign"],
    path: "packages/GnomeUI/Tests", swiftSettings: swift6),
  .testTarget(
    name: "MCPCommandTests", dependencies: ["MCPCommand", "GnomeInstall"],
    path: "apps/mcp/Tests/MCPCommandTests", swiftSettings: swift6),
]

let package = Package(
  name: "gnome",
  platforms: [.macOS(.v26)],
  products: [
    .executable(name: "gnome-mcp", targets: ["gnome-mcp"]),
    // Linked by the Xcode `gnome-mcp` tool target that embeds the helper in Gnome.app (ADR 0002).
    .library(name: "MCPCommand", targets: ["MCPCommand"]),
    // Linked by the Xcode `Gnome` app target (apps/macos): the whole app layer, `GnomeScenes` is the entry point.
    .library(name: "GnomeUI", targets: ["GnomeUI"]),
    .library(name: "GnomeModel", targets: ["GnomeModel"]),
    .library(name: "GnomeDesign", targets: ["GnomeDesign"]),
  ],
  dependencies: [
    .package(url: "https://github.com/apple/swift-collections", from: "1.1.0"),
    // WHATWG URL + UTS46. Wrapped ONLY by JSCompat.JSURL (repo-checks `imports`).
    .package(url: "https://github.com/karwa/swift-url", exact: "0.4.2"),
  ],
  targets: targets
)
