// Rule `unsafe`: escape hatches of the type system. Each needs a justification: a `// SAFETY: <why>` comment on
// the same line or the line above, or `// repo-checks:allow unsafe - <reason>`. Applies to every non-test
// target, this tool included.

enum UnsafeKind: CaseIterable {
  case uncheckedSendable
  case nonisolatedUnsafe
  case tryBang
  case asBang
  case forceUnwrap

  var message: String {
    switch self {
    case .uncheckedSendable: "`@unchecked Sendable`"
    case .nonisolatedUnsafe: "`nonisolated(unsafe)`"
    case .tryBang: "`try!`"
    case .asBang: "`as!`"
    case .forceUnwrap: "force unwrap (or implicitly unwrapped optional)"
    }
  }
}

enum UnsafeRule {
  /// Which unsafe constructs appear in one line of the code view (strings and comments already blanked).
  static func kinds(inCodeLine line: String, regexes: [(UnsafeKind, Regex<AnyRegexOutput>)]) -> [UnsafeKind] {
    var found: [UnsafeKind] = []
    for (kind, regex) in regexes where line.contains(regex) { found.append(kind) }
    if containsForceUnwrap(line) { found.append(.forceUnwrap) }
    return found
  }

  static func makeRegexes() throws -> [(UnsafeKind, Regex<AnyRegexOutput>)] {
    [
      (.uncheckedSendable, try Rx.compile(#"@unchecked\s+Sendable"#)),
      (.nonisolatedUnsafe, try Rx.compile(#"nonisolated\s*\(\s*unsafe\s*\)"#)),
      (.tryBang, try Rx.compile(#"\btry!"#)),
      (.asBang, try Rx.compile(#"\bas!"#)),
    ]
  }

  private static func isIdentifierCharacter(_ character: Character) -> Bool {
    character.isLetter || character.isNumber || character == "_"
  }

  /// `!` directly after an identifier character, `)` or `]`, not followed by `=` or an identifier start.
  /// `try!` and `as!` are reported by their own patterns. `a != b`, `!flag`, `x?.y` and `"hi!"` (blanked in the
  /// code view) are not force unwraps; `a!.b`, `f()!`, `d["k"]!` and `a!` are.
  static func containsForceUnwrap(_ line: String) -> Bool {
    let characters = Array(line)
    for index in characters.indices where characters[index] == "!" && index > 0 {
      let previous = characters[index - 1]
      guard isIdentifierCharacter(previous) || previous == ")" || previous == "]" else { continue }
      if isIdentifierCharacter(previous) {
        var start = index - 1
        while start > 0 && isIdentifierCharacter(characters[start - 1]) { start -= 1 }
        let word = String(characters[start..<index])
        if word == "try" || word == "as" { continue }
      }
      if index + 1 < characters.count {
        let next = characters[index + 1]
        if next == "=" || isIdentifierCharacter(next) { continue }
      }
      return true
    }
    return false
  }

  static func check(_ context: RepoContext) throws -> [Violation] {
    let regexes = try makeRegexes()
    var violations: [Violation] = []
    for target in context.graph.targets where target.kind == .regular || target.kind == .executable {
      for file in try context.sourceFiles(of: target) {
        let directives = CommentDirectives(rule: "unsafe", comments: file.scanned.comments)
        for line in directives.reasonless {
          violations.append(
            Violation(
              rule: "unsafe", path: file.path, line: line,
              message: "`repo-checks:allow unsafe` needs a reason: `repo-checks:allow unsafe - <why>`"))
        }
        for (offset, codeLine) in file.scanned.code.enumerated() {
          let number = offset + 1
          let found = kinds(inCodeLine: codeLine, regexes: regexes)
          if found.isEmpty || directives.isSuppressed(line: number, acceptingSafety: true) { continue }
          for kind in found {
            violations.append(
              Violation(
                rule: "unsafe", path: file.path, line: number,
                message:
                  "\(kind.message) needs a `// SAFETY: <why>` comment on this line or the line above "
                  + "(or `// repo-checks:allow unsafe - <reason>`)"))
          }
        }
      }
    }
    return violations
  }
}
