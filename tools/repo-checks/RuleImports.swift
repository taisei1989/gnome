// Rules `imports` and `layers`: the module graph is enforced twice, once in what the sources import and once
// in what the manifest declares. SwiftPM itself lets a target import any transitive dependency, which is why
// the `imports` rule exists.

private let adr = "ADR docs/adr/0001-monorepo-architecture.md"

struct ImportStatement: Equatable {
  let module: String
  /// 1-based line.
  let line: Int
}

enum ImportParser {
  /// `[@attr...] [access] [@attr...] import [kind] Module[.Sub]`, several statements per line allowed.
  private static let pattern =
    #"^\s*(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|internal|package|fileprivate|private)\s+)?(?:@\w+(?:\([^)]*\))?\s+)*import\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?([A-Za-z_][A-Za-z0-9_]*)"#

  /// Import statements of a file, read from its code view (comments and strings never count).
  static func imports(inCodeLines lines: [String]) throws -> [ImportStatement] {
    let regex = try Rx.compile(pattern, as: (Substring, Substring).self)
    var found: [ImportStatement] = []
    for (offset, line) in lines.enumerated() {
      for piece in line.split(separator: ";", omittingEmptySubsequences: true) {
        if let match = piece.firstMatch(of: regex) {
          found.append(ImportStatement(module: String(match.output.1), line: offset + 1))
        }
      }
    }
    return found
  }
}

enum ImportsRule {
  /// Modules every test target may import in addition to its dependencies.
  static let testSystemModules: Set<String> = ["Testing", "Foundation", "Synchronization"]

  static func check(_ context: RepoContext) throws -> [Violation] {
    var violations: [Violation] = []
    for target in context.graph.targets where target.kind != .other {
      var allowed: Set<String> = [target.moduleName]
      allowed.formUnion(target.targetDependencies.map(GraphTarget.moduleName(of:)))
      allowed.formUnion(target.productDependencies)
      allowed.formUnion(context.layers[target.name]?.system ?? [])
      if target.isTest {
        allowed.formUnion(testSystemModules)
        // The frameworks a test needs to use the public API of a target it depends on (Layer.testSystem).
        for dependency in target.targetDependencies { allowed.formUnion(context.layers[dependency]?.testSystem ?? []) }
      }

      for file in try context.sourceFiles(of: target) {
        for statement in try ImportParser.imports(inCodeLines: file.scanned.code)
        where !allowed.contains(statement.module) {
          violations.append(
            Violation(
              rule: "imports", path: file.path, line: statement.line,
              message:
                "`\(statement.module)` is not a direct dependency of target \(target.name) and not an allowed "
                + "system import for it; SwiftPM permits transitive imports, this repo does not. Declare the "
                + "dependency in Package.swift and tools/repo-checks/Layers.swift or drop the import (\(adr))"))
        }
      }
    }
    return violations
  }
}

enum LayersRule {
  static func check(_ context: RepoContext) throws -> [Violation] {
    var violations: [Violation] = []
    let targetNames = Set(context.graph.targets.map(\.name))
    let layersFile = "tools/repo-checks/Layers.swift"

    // Every non-test target has a layer, and its edges stay inside it.
    for target in context.graph.targets where target.kind != .test && target.kind != .other {
      guard let layer = context.layers[target.name] else {
        violations.append(
          Violation(
            rule: "layers", path: "Package.swift", line: 0,
            message: "declare layer for target \(target.name) in \(layersFile) (\(adr))"))
        continue
      }
      for name in target.targetDependencies where !layer.dependencies.contains(name) {
        violations.append(
          Violation(
            rule: "layers", path: "Package.swift", line: 0,
            message:
              "target \(target.name) depends on \(name), which its layer does not allow; "
              + "a graph change is a reviewed change of \(layersFile) (\(adr))"))
      }
      for name in target.productDependencies where !layer.thirdParty.contains(name) {
        violations.append(
          Violation(
            rule: "layers", path: "Package.swift", line: 0,
            message:
              "target \(target.name) depends on third-party product \(name), which its layer does not "
              + "allow; a new third-party dependency is a reviewed change of \(layersFile) (\(adr))"))
      }
    }

    // A layer for a target that is gone is stale.
    for name in context.layers.keys.sorted() where !targetNames.contains(name) {
      violations.append(
        Violation(
          rule: "layers", path: layersFile, line: 0,
          message: "layer entry `\(name)` names a target that no longer exists; remove it (\(adr))"))
    }

    // A third-party module is imported only by the targets whose layer lists it (so `WebURL` only in
    // JSCompat and `OrderedCollections` only in TaskboardCore). Tests have no layer: they may import none.
    let thirdParty = Set(context.layers.values.flatMap(\.thirdParty))
    for target in context.graph.targets where target.kind != .other {
      let permitted = context.layers[target.name]?.thirdParty ?? []
      for file in try context.sourceFiles(of: target) {
        for statement in try ImportParser.imports(inCodeLines: file.scanned.code)
        where thirdParty.contains(statement.module) && !permitted.contains(statement.module) {
          let owners = context.layers.filter { $0.value.thirdParty.contains(statement.module) }.keys.sorted()
          violations.append(
            Violation(
              rule: "layers", path: file.path, line: statement.line,
              message:
                "`import \(statement.module)` may appear only under target \(owners.joined(separator: ", ")) "
                + "(\(adr))"))
        }
      }
    }
    return violations
  }
}
