internal import Foundation

enum TargetKind: Sendable, Equatable {
  case regular
  case executable
  case test
  case other
}

/// A resolved dependency edge. `byName` entries of the manifest are resolved against the target list.
enum GraphDependency: Sendable, Hashable {
  case target(String)
  case product(String)
}

struct GraphTarget: Sendable, Equatable {
  let name: String
  let kind: TargetKind
  /// Repo-relative directory of the target's sources.
  let path: String
  let dependencies: [GraphDependency]

  var isTest: Bool { kind == .test }

  /// SwiftPM maps `-` in a target name to `_` for the module name.
  var moduleName: String { GraphTarget.moduleName(of: name) }

  var targetDependencies: [String] {
    dependencies.compactMap { if case .target(let name) = $0 { name } else { nil } }
  }

  /// Product dependencies; the product name equals the module name for every product this repo uses.
  var productDependencies: [String] {
    dependencies.compactMap { if case .product(let name) = $0 { name } else { nil } }
  }

  static func moduleName(of targetName: String) -> String {
    String(targetName.map { $0 == "-" ? Character("_") : $0 })
  }
}

struct PackageGraph: Sendable, Equatable {
  let targets: [GraphTarget]

  func target(named name: String) -> GraphTarget? {
    targets.first { $0.name == name }
  }
}

// MARK: - Loading from `swift package dump-package`

private enum LooseValue: Decodable {
  case string(String)
  case other

  init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    if let value = try? container.decode(String.self) {
      self = .string(value)
    } else {
      self = .other
    }
  }

  var string: String? {
    if case .string(let value) = self { value } else { nil }
  }
}

private struct DumpPackage: Decodable {
  let targets: [DumpTarget]
}

private struct DumpTarget: Decodable {
  let name: String
  let type: String
  let path: String?
  let dependencies: [DumpDependency]
}

private struct DumpDependency: Decodable {
  let byName: [LooseValue]?
  let target: [LooseValue]?
  let product: [LooseValue]?
}

enum GraphLoader {
  /// Runs `swift package dump-package` in `root` (explicit argv, no shell) and parses the target graph.
  static func load(root: URL) throws -> PackageGraph {
    let result = try Subprocess.run(["swift", "package", "dump-package"], in: root)
    guard result.status == 0 else {
      throw ToolError("`swift package dump-package` failed (exit \(result.status)): \(result.stderr)")
    }
    return try parse(json: result.stdout)
  }

  static func parse(json: Data) throws -> PackageGraph {
    let dump: DumpPackage
    do {
      dump = try JSONDecoder().decode(DumpPackage.self, from: json)
    } catch {
      throw ToolError("cannot parse dump-package output: \(error)")
    }
    let names = Set(dump.targets.map(\.name))
    let targets = dump.targets.map { target -> GraphTarget in
      let kind: TargetKind =
        switch target.type {
        case "regular": .regular
        case "executable": .executable
        case "test": .test
        default: .other
        }
      let dependencies = target.dependencies.compactMap { dependency -> GraphDependency? in
        if let name = dependency.byName?.first?.string {
          return names.contains(name) ? .target(name) : .product(name)
        }
        if let name = dependency.target?.first?.string { return .target(name) }
        if let name = dependency.product?.first?.string { return .product(name) }
        return nil
      }
      let defaultPath = kind == .test ? "Tests/\(target.name)" : "Sources/\(target.name)"
      return GraphTarget(
        name: target.name, kind: kind, path: target.path ?? defaultPath, dependencies: dependencies)
    }
    return PackageGraph(targets: targets)
  }
}

// MARK: - Subprocesses (explicit argv, never a shell)

struct ProcessResult {
  let status: Int32
  let stdout: Data
  let stderr: String
}

enum Subprocess {
  /// Runs `argv` (resolved through `/usr/bin/env`, which is not a shell) with `directory` as cwd.
  /// Output goes through temporary files so a large stream can never block the child.
  static func run(_ argv: [String], in directory: URL) throws -> ProcessResult {
    let scratch = FileManager.default.temporaryDirectory.appending(path: "repo-checks-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }

    let outURL = scratch.appending(path: "stdout")
    let errURL = scratch.appending(path: "stderr")
    guard FileManager.default.createFile(atPath: outURL.path(percentEncoded: false), contents: nil),
      FileManager.default.createFile(atPath: errURL.path(percentEncoded: false), contents: nil)
    else {
      throw ToolError("cannot create temporary output files")
    }
    let outHandle = try FileHandle(forWritingTo: outURL)
    let errHandle = try FileHandle(forWritingTo: errURL)
    defer {
      try? outHandle.close()
      try? errHandle.close()
    }

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = argv
    process.currentDirectoryURL = directory
    process.standardOutput = outHandle
    process.standardError = errHandle
    process.standardInput = FileHandle.nullDevice
    do {
      try process.run()
    } catch {
      throw ToolError("cannot run `\(argv.joined(separator: " "))`: \(error)")
    }
    process.waitUntilExit()

    let stdout = try Data(contentsOf: outURL)
    let stderr = String(decoding: try Data(contentsOf: errURL), as: UTF8.self)
    return ProcessResult(status: process.terminationStatus, stdout: stdout, stderr: stderr)
  }
}

enum GitProbe {
  /// Files changed between the merge base with `baseRef` and HEAD.
  static func changedFiles(root: URL, baseRef: String) throws -> [String] {
    guard !baseRef.hasPrefix("-") else {
      throw ToolError("REPO_CHECKS_BASE_REF must be a ref, not an option: \(baseRef)")
    }
    let result = try Subprocess.run(["git", "diff", "--name-only", "-z", "\(baseRef)...HEAD"], in: root)
    guard result.status == 0 else {
      throw ToolError("`git diff --name-only \(baseRef)...HEAD` failed (exit \(result.status)): \(result.stderr)")
    }
    return String(decoding: result.stdout, as: UTF8.self)
      .split(separator: "\0")
      .map(String.init)
  }
}
