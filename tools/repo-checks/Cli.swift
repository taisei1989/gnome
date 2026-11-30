internal import Foundation

struct CliOptions: Equatable {
  var root: String?
  var rules: [String] = []
  var list = false
  var selfTest = false
  var help = false
}

enum Cli {
  static let usage = """
    usage: repo-checks [--root <path>] [--rule <id>]... [--list] [--self-test]

      --root <path>   repository root (default: the directory with Package.swift at or above the cwd)
      --rule <id>     run only this rule; repeatable
      --list          print the rule ids with a one-line description
      --self-test     run every rule against planted fixtures; needs no repository
      --help          this text

    environment: REPO_CHECKS_BASE_REF and REPO_CHECKS_PR_LABELS (rule `pbxproj`)
    exit status: 0 clean, 1 violations found (or a failed self-test), 2 usage or setup error
    """

  static func parse(_ arguments: [String]) throws -> CliOptions {
    var options = CliOptions()
    var index = 0
    func value(for flag: String, inline: String?) throws -> String {
      if let inline { return inline }
      index += 1
      guard index < arguments.count else { throw ToolError("\(flag) needs a value") }
      return arguments[index]
    }
    while index < arguments.count {
      let argument = arguments[index]
      let parts = argument.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      let flag = String(parts[0])
      let inline = parts.count > 1 ? String(parts[1]) : nil
      switch flag {
      case "--root": options.root = try value(for: flag, inline: inline)
      case "--rule": options.rules.append(try value(for: flag, inline: inline))
      case "--list": options.list = true
      case "--self-test": options.selfTest = true
      case "--help", "-h": options.help = true
      default: throw ToolError("unknown argument `\(argument)`")
      }
      index += 1
    }
    return options
  }

  static func run(arguments: [String]) -> Int32 {
    let options: CliOptions
    do {
      options = try parse(arguments)
    } catch {
      printError("repo-checks: \(error)\n\n\(usage)")
      return 2
    }
    if options.help {
      print(usage)
      return 0
    }
    if options.list {
      let width = Rules.all.map(\.id.count).max() ?? 0
      for rule in Rules.all {
        print(rule.id + String(repeating: " ", count: width - rule.id.count) + "  " + rule.summary)
      }
      return 0
    }
    if options.selfTest {
      return SelfTest.run()
    }

    var selected = Rules.all
    if !options.rules.isEmpty {
      for id in options.rules where Rules.rule(id: id) == nil {
        printError("repo-checks: unknown rule `\(id)` (see --list)")
        return 2
      }
      selected = Rules.all.filter { options.rules.contains($0.id) }
    }

    let context: RepoContext
    do {
      let root = try resolveRoot(options.root)
      context = RepoContext(root: root, graph: try GraphLoader.load(root: root))
    } catch {
      printError("repo-checks: \(error)")
      return 2
    }
    return report(run(selected, in: context), ruleCount: selected.count)
  }

  /// `--root` as given, else the nearest directory at or above the cwd that holds a Package.swift.
  static func resolveRoot(_ explicit: String?) throws -> URL {
    if let explicit {
      let url = URL(fileURLWithPath: explicit).standardizedFileURL
      guard FileManager.default.fileExists(atPath: url.appending(path: "Package.swift").path(percentEncoded: false))
      else {
        throw ToolError("no Package.swift in --root \(explicit)")
      }
      return url
    }
    var directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).standardizedFileURL
    while true {
      if FileManager.default.fileExists(atPath: directory.appending(path: "Package.swift").path(percentEncoded: false))
      {
        return directory
      }
      let parent = directory.deletingLastPathComponent().standardizedFileURL
      if parent == directory { throw ToolError("no Package.swift at or above the current directory (use --root)") }
      directory = parent
    }
  }

  /// Runs rules; a rule that throws is reported as a violation of that rule (a broken check never passes).
  static func run(_ rules: [Rule], in context: RepoContext) -> [(rule: Rule, findings: [Violation])] {
    rules.map { rule in
      do {
        return (rule, try rule.check(context).sortedForReport())
      } catch {
        return (rule, [Violation(rule: rule.id, path: ".", line: 0, message: "the rule could not run: \(error)")])
      }
    }
  }

  static func report(_ results: [(rule: Rule, findings: [Violation])], ruleCount: Int) -> Int32 {
    var failing: [String] = []
    var total = 0
    for result in results {
      var errors = 0
      for finding in result.findings {
        print(finding.rendered)
        if finding.severity == .error { errors += 1 }
      }
      total += errors
      if errors > 0 { failing.append(result.rule.id) }
    }
    if total == 0 {
      print("repo-checks: ok, \(ruleCount) rule(s) passed")
      return 0
    }
    print(
      "repo-checks: \(total) violation(s) in \(failing.count) of \(ruleCount) rule(s): \(failing.joined(separator: ", "))"
    )
    return 1
  }

  static func printError(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
  }
}
