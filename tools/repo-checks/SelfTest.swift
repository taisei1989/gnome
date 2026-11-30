internal import Foundation

struct SelfTestCase {
  enum Polarity {
    /// A planted violation: the case passes when the rule reports it.
    case mustFail
    /// A clean tree: the case passes when the rule reports nothing.
    case mustPass
  }

  /// A rule id, or the name of a helper under test (`lexer`, `graph`, ...).
  let group: String
  let name: String
  let polarity: Polarity
  /// nil when the case holds, else the reason it does not.
  let body: () throws -> String?
}

/// What one planted violation must look like: the message contains `contains`; `path` and `line` when given.
struct Expect {
  let contains: String
  let path: String?
  let line: Int?

  init(_ contains: String, path: String? = nil, line: Int? = nil) {
    self.contains = contains
    self.path = path
    self.line = line
  }

  func matches(_ violation: Violation) -> Bool {
    violation.message.contains(contains) && (path == nil || violation.path == path)
      && (line == nil || violation.line == line)
  }
}

enum Check {
  /// The planted fixture must make `rule` report exactly the `expected` violations.
  static func fails(
    _ rule: String, _ name: String, expect expected: [Expect], _ plant: @escaping (inout Fixture) -> Void
  ) -> SelfTestCase {
    SelfTestCase(group: rule, name: name, polarity: .mustFail) {
      var fixture = Fixture.clean()
      plant(&fixture)
      let errors = try fixture.run(rule: rule).filter { $0.severity == .error }
      var unused = errors
      for want in expected {
        guard let index = unused.firstIndex(where: want.matches) else {
          return "missing violation containing `\(want.contains)` (path \(want.path ?? "any"), line "
            + "\(want.line.map(String.init) ?? "any")); got:\n\(describe(errors))"
        }
        unused.remove(at: index)
      }
      return unused.isEmpty ? nil : "unexpected extra violation(s):\n\(describe(unused))"
    }
  }

  /// The fixture must pass `rule`; every `notes` entry must appear among its notes.
  static func clean(
    _ rule: String, _ name: String, notes: [String] = [], _ edit: @escaping (inout Fixture) -> Void = { _ in }
  ) -> SelfTestCase {
    SelfTestCase(group: rule, name: name, polarity: .mustPass) {
      var fixture = Fixture.clean()
      edit(&fixture)
      let findings = try fixture.run(rule: rule)
      let errors = findings.filter { $0.severity == .error }
      if !errors.isEmpty { return "expected no violations, got:\n\(describe(errors))" }
      for note in notes where !findings.contains(where: { $0.severity == .note && $0.message.contains(note) }) {
        return "missing note containing `\(note)`"
      }
      return nil
    }
  }

  /// A check of a helper that is not a rule.
  static func unit(_ group: String, _ name: String, _ body: @escaping () throws -> String?) -> SelfTestCase {
    SelfTestCase(group: group, name: name, polarity: .mustPass, body: body)
  }

  static func describe(_ violations: [Violation]) -> String {
    violations.map { "    " + $0.rendered }.joined(separator: "\n")
  }

  static func expect<T: Equatable>(_ actual: T, _ expected: T, _ what: String) -> String? {
    actual == expected ? nil : "\(what): expected \(expected), got \(actual)"
  }
}

enum SelfTest {
  static func allCases() -> [SelfTestCase] {
    var cases: [SelfTestCase] = []
    for rule in Rules.all {
      // Every rule accepts the clean repository, whatever else its cases plant.
      cases.append(Check.clean(rule.id, "the clean fixture repository passes"))
    }
    cases += RuleCases.all()
    cases += HelperCases.all()
    return cases
  }

  static func run() -> Int32 {
    let cases = allCases()
    let ruleIDs = Rules.all.map(\.id)
    let helperGroups = ["lexer", "graph", "cli"]
    var failed = false

    for group in ruleIDs + helperGroups {
      let members = cases.filter { $0.group == group }
      var failures: [String] = []
      for member in members {
        do {
          if let reason = try member.body() { failures.append("  FAIL \(member.name): \(reason)") }
        } catch {
          failures.append("  FAIL \(member.name): threw \(error)")
        }
      }
      if ruleIDs.contains(group) {
        let plants = members.filter { $0.polarity == .mustFail }.count
        let cleans = members.filter { $0.polarity == .mustPass }.count
        if plants == 0 { failures.append("  FAIL coverage: no planted-violation case for `\(group)`") }
        if cleans == 0 { failures.append("  FAIL coverage: no clean case for `\(group)`") }
      }
      if members.isEmpty { failures.append("  FAIL coverage: no cases for `\(group)`") }
      let verdict = failures.isEmpty ? "PASS" : "FAIL"
      print("\(verdict) \(group) (\(members.count) cases)")
      for line in failures { print(line) }
      if !failures.isEmpty { failed = true }
    }

    print(failed ? "repo-checks self-test: FAILED" : "repo-checks self-test: ok (\(cases.count) cases)")
    return failed ? 1 : 0
  }
}
