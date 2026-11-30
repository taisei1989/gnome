internal import Foundation

// Rules `pbxproj` (the Xcode project file changes only on purpose) and `version-sync` (one wire version, one
// product version, no drift between the places that state them). The app's MARKETING_VERSION lives in
// apps/macos/Config/Base.xcconfig; the pbxproj must not override it with a different value.

enum PbxprojRule {
  static func check(_ context: RepoContext) throws -> [Violation] {
    guard let base = context.environment["REPO_CHECKS_BASE_REF"], !base.isEmpty else { return [] }
    let labels = (context.environment["REPO_CHECKS_PR_LABELS"] ?? "")
      .split(separator: ",")
      .map { $0.trimmingCharacters(in: .whitespaces) }
    if labels.contains("xcodeproj") { return [] }
    return try context.changedFiles(context.root, base)
      .filter { $0.hasSuffix(".pbxproj") }
      .sorted()
      .map { path in
        Violation(
          rule: "pbxproj", path: path, line: 0,
          message:
            "a *.pbxproj changed since \(base): Xcode project edits are deliberate, label the pull request "
            + "`xcodeproj` (REPO_CHECKS_PR_LABELS) or revert it")
      }
  }
}

enum VersionSyncRule {
  static let referenceFile = "conformance/wire-version.txt"
  static let toolSpecsFile = "packages/TaskboardMCP/Sources/ToolSpecs.swift"
  static let installSources = "packages/GnomeInstall/Sources"
  static let pbxprojFile = "apps/macos/Gnome.xcodeproj/project.pbxproj"
  /// Where the app's version is declared (`MARKETING_VERSION = 1.0.0`); the project's build settings include it.
  static let xcconfigFile = "apps/macos/Config/Base.xcconfig"

  /// The version recorded alongside the protocol fixtures.
  static func referenceVersion(in text: String) throws -> String? {
    let version = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return version.wholeMatch(of: /[0-9]+[.][0-9]+[.][0-9]+/) == nil ? nil : version
  }

  /// The `static let wireVersion: JSString = "<x>"` of the Swift wire contract (text view: the literal is the
  /// subject).
  static func swiftWireVersion(inTextLines lines: [String]) throws -> String? {
    let regex = try Rx.compile(
      #"static\s+let\s+wireVersion\s*:\s*JSString\s*=\s*"([^"]*)""#, as: (Substring, Substring).self)
    for line in lines {
      if let match = line.firstMatch(of: regex) { return String(match.output.1) }
    }
    return nil
  }

  /// `semver: (a, b, c)` as `a.b.c`, taken from the first one after `static let current` in a file (any
  /// `MCPVersion` file as a fallback).
  static func installVersion(inCodeLines lines: [String]) throws -> String? {
    let source = lines.joined(separator: "\n")
    let semver = try Rx.compile(
      #"semver:\s*\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*\)"#, as: (Substring, Substring, Substring, Substring).self)
    let current = try Rx.compile(#"static\s+let\s+current\b"#)
    guard let start = source.firstMatch(of: current)?.range.upperBound else { return nil }
    guard let match = source[start...].firstMatch(of: semver) else { return nil }
    return "\(match.output.1).\(match.output.2).\(match.output.3)"
  }

  /// `MARKETING_VERSION = <v>` lines of an xcconfig (no semicolon; `//` comments ignored).
  static func xcconfigMarketingVersions(in text: String) throws -> [(version: String, line: Int)] {
    let regex = try Rx.compile(#"^\s*MARKETING_VERSION\s*=\s*(\S+)"#, as: (Substring, Substring).self)
    var versions: [(version: String, line: Int)] = []
    for (offset, line) in TextLines.split(text).enumerated() where !line.drop(while: \.isWhitespace).hasPrefix("//") {
      if let match = line.firstMatch(of: regex) { versions.append((String(match.output.1), offset + 1)) }
    }
    return versions
  }

  static func marketingVersions(in text: String) throws -> [(version: String, line: Int)] {
    let regex = try Rx.compile(#"MARKETING_VERSION\s*=\s*"?([^;"\s]+)"?\s*;"#, as: (Substring, Substring).self)
    var versions: [(version: String, line: Int)] = []
    for (offset, line) in TextLines.split(text).enumerated() {
      for match in line.matches(of: regex) { versions.append((String(match.output.1), offset + 1)) }
    }
    return versions
  }

  static func check(_ context: RepoContext) throws -> [Violation] {
    var violations: [Violation] = []

    // (a) the wire version: reference server and Swift contract agree.
    let reference = try context.readText(referenceFile).flatMap(referenceVersion(in:))
    let swiftSide: String? = try {
      guard let text = context.readText(toolSpecsFile) else { return nil }
      return try swiftWireVersion(inTextLines: SourceScanner.scan(text).text)
    }()
    if reference == nil {
      violations.append(
        Violation(
          rule: "version-sync", path: referenceFile, line: 0,
          message: "cannot read the wire version from conformance/wire-version.txt"))
    }
    if swiftSide == nil {
      violations.append(
        Violation(
          rule: "version-sync", path: toolSpecsFile, line: 0,
          message: "cannot find `static let wireVersion: JSString = \"<x>\"`"))
    }
    if let reference, let swiftSide, reference != swiftSide {
      violations.append(
        Violation(
          rule: "version-sync", path: toolSpecsFile, line: 0,
          message:
            "wireVersion \"\(swiftSide)\" differs from the reference server VERSION '\(reference)'; the wire "
            + "version is frozen with the reference"))
    }

    // (b) the product version: MARKETING_VERSION (xcconfig, and any literal override in the pbxproj) matches
    // MCPVersion.current.
    let xcconfig = context.readText(xcconfigFile)
    let pbxproj = context.readText(pbxprojFile)
    if xcconfig == nil && pbxproj == nil {
      violations.append(
        .note(rule: "version-sync", path: "apps/macos", message: "apps/macos has no Xcode project yet"))
      return violations
    }
    var install: String?
    for file in try context.sourceFiles(below: installSources, skippingTestsDirectories: true) {
      if let version = try installVersion(inCodeLines: file.scanned.code) {
        install = version
        break
      }
    }
    guard let install else {
      violations.append(
        Violation(
          rule: "version-sync", path: installSources, line: 0,
          message: "cannot find the `semver: (a, b, c)` literal of `MCPVersion.current` in \(installSources)"))
      return violations
    }

    var declared: [(path: String, version: String, line: Int)] = []
    if let xcconfig {
      declared += try xcconfigMarketingVersions(in: xcconfig).map { (xcconfigFile, $0.version, $0.line) }
    }
    if let pbxproj {
      // `$(MARKETING_VERSION)` is a reference to the xcconfig, not a second declaration.
      declared += try marketingVersions(in: pbxproj).filter { !$0.version.hasPrefix("$(") }
        .map { (pbxprojFile, $0.version, $0.line) }
    }
    if declared.isEmpty {
      violations.append(
        Violation(
          rule: "version-sync", path: xcconfig != nil ? xcconfigFile : pbxprojFile, line: 0,
          message: "no `MARKETING_VERSION = <v>` found to compare with MCPVersion.current \(install)"))
    }
    for entry in declared where entry.version != install {
      violations.append(
        Violation(
          rule: "version-sync", path: entry.path, line: entry.line,
          message: "MARKETING_VERSION \(entry.version) differs from MCPVersion.current \(install)"))
    }
    return violations
  }
}
