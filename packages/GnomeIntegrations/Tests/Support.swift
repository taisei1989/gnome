import Foundation
import JSCompat
import Testing

@testable import GnomeIntegrations

// Shared by the test files: vectors generated from the oracle, golden-file readers, temp directories, and fake
// executables. Tests never touch the real network, the real Keychain service name, ~/.taskboard or the agents' configs.

extension Tag {
  /// Tests whose outcome depends on real elapsed time or scheduling latency. `make test` runs them alone, serially, after
  /// the parallel pass (scripts/test.sh), so nothing starves them.
  @Tag static var timing: Self
}

enum VectorError: Error { case missing(String), shape(String) }

enum LinkVectors {
  /// `Tests/Vectors/link-titles.json` (conformance/harness/link-vectors.mjs), parsed with JSCompat's own `JSON.parse`.
  static let file = Result<JSONValue, any Error> {
    guard let url = Bundle.module.url(forResource: "link-titles", withExtension: "json", subdirectory: "Vectors") else {
      throw VectorError.missing("link-titles.json")
    }
    return try JSON.parse(JSString(utf8Decoding: try Data(contentsOf: url)))
  }

  static func cases(_ key: String) throws -> [JSONValue] {
    guard let list = try file.get()[JSString(key)]?.arrayValue else { throw VectorError.shape(key) }
    return list
  }
}

/// `label => json` lines of a section of `conformance/goldens/40-core-probe.txt` (written by the oracle, never by hand).
struct CoreProbeGolden {
  let lines: [String: String]

  static func section(_ title: String) throws -> CoreProbeGolden {
    let path = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("conformance/goldens/40-core-probe.txt")
    let text = try String(contentsOf: path, encoding: .utf8)
    var inSection = false
    var found: [String: String] = [:]
    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
      if line.hasPrefix("## ") {
        inSection = line == "## \(title)"
        continue
      }
      // labels may contain " => " themselves, the value (JSON) never does: split at the LAST one
      guard inSection, let range = line.range(of: " => ", options: .backwards) else { continue }
      let label = line[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
      found[label] = String(line[range.upperBound...])
    }
    return CoreProbeGolden(lines: found)
  }
}

/// A fresh temp directory removed at the end of the scope (`defer`).
struct TempDirectory {
  let path: String

  init() throws {
    path = NSTemporaryDirectory() + "gnome-integrations-tests-" + UUID().uuidString
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
  }

  func remove() { try? FileManager.default.removeItem(atPath: path) }

  func file(_ name: String) -> String { path + "/" + name }

  func write(_ name: String, _ text: String) throws {
    let full = file(name)
    try FileManager.default.createDirectory(
      atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try text.write(toFile: full, atomically: true, encoding: .utf8)
  }

  /// An executable shell script (a FAKE tool: tests, not product code).
  @discardableResult
  func script(_ name: String, _ body: String) throws -> String {
    try write(name, "#!/bin/sh\n" + body + "\n")
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file(name))
    return file(name)
  }
}
