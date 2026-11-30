// Rule `mcp-commands`: the MCP layer builds only the agent-facing `BoardCommand` cases; the reference server
// exposes no other mutation over MCP, so neither may TaskboardMCP.

enum MCPCommandsRule {
  /// Adding an agent-facing command is a reviewed change of THIS list.
  static let agentFacing: [String] = ["addTask", "updateTask", "completeTask"]

  static let commandsFile = "packages/TaskboardCore/Sources/Commands.swift"
  static let mcpSources = "packages/TaskboardMCP/Sources"

  static func check(_ context: RepoContext) throws -> [Violation] {
    guard let text = context.readText(commandsFile) else {
      return [
        Violation(
          rule: "mcp-commands", path: commandsFile, line: 0,
          message: "cannot find \(commandsFile): the BoardCommand cases are the source of truth for this rule")
      ]
    }
    let scanned = SourceScanner.scan(text)
    guard let declared = try BoardCommandParser.caseNames(inCodeLines: scanned.code) else {
      return [
        Violation(
          rule: "mcp-commands", path: commandsFile, line: 0,
          message: "cannot find `enum BoardCommand` in \(commandsFile)")
      ]
    }

    var violations: [Violation] = []
    for name in agentFacing where !declared.contains(name) {
      violations.append(
        Violation(
          rule: "mcp-commands", path: "tools/repo-checks/RuleMCPCommands.swift", line: 0,
          message: "agent-facing command `\(name)` is not a case of BoardCommand (stale allowed list)"))
    }

    let forbidden = declared.filter { !agentFacing.contains($0) }
    guard context.directoryExists(mcpSources) else {
      return violations + [
        .note(rule: "mcp-commands", path: mcpSources, message: "\(mcpSources) missing, nothing to scan")
      ]
    }
    let regexes = try forbidden.map { name in (name, try Rx.compile(#"\b"# + name + #"\b"#)) }
    let allowedList = agentFacing.joined(separator: "/")
    for file in try context.sourceFiles(below: mcpSources) {
      for (offset, line) in file.scanned.code.enumerated() {
        for (name, regex) in regexes where line.contains(regex) {
          violations.append(
            Violation(
              rule: "mcp-commands", path: file.path, line: offset + 1,
              message:
                "TaskboardMCP may construct only \(allowedList); the reference exposes no `\(name)` over MCP "
                + "(ADR 0001, synthesis graft)"))
        }
      }
    }
    return violations
  }
}

enum BoardCommandParser {
  /// Case names declared directly in the body of `enum BoardCommand` (nested types and method bodies are
  /// skipped by brace matching on the code view), in declaration order. nil when the enum is not found.
  static func caseNames(inCodeLines lines: [String]) throws -> [String]? {
    let source = lines.joined(separator: "\n")
    guard let declaration = source.firstMatch(of: try Rx.compile(#"\benum\s+BoardCommand\b"#)),
      let open = source[declaration.range.upperBound...].firstIndex(of: "{")
    else { return nil }

    // Keep only what sits at brace depth 1; a nested block collapses into a `;` separator.
    var flat = ""
    var depth = 1
    var closed = false
    for character in source[source.index(after: open)...] {
      if character == "{" {
        depth += 1
        if depth == 2 { flat.append(";") }
      } else if character == "}" {
        depth -= 1
        if depth == 0 {
          closed = true
          break
        }
      } else if depth == 1 {
        flat.append(character)
      }
    }
    guard closed else { return nil }

    let characters = Array(flat)
    var names: [String] = []
    var index = 0
    while index < characters.count {
      let isKeyword =
        characters[index...].starts(with: "case")
        && (index == 0 || !isIdentifierCharacter(characters[index - 1]))
        && index + 4 < characters.count && !isIdentifierCharacter(characters[index + 4])
      guard isKeyword else {
        index += 1
        continue
      }
      // The clause runs to the next newline or `;` outside parentheses and brackets.
      var cursor = index + 4
      var nesting = 0
      var pieces: [String] = []
      var piece = ""
      while cursor < characters.count {
        let character = characters[cursor]
        if character == "(" || character == "[" { nesting += 1 }
        if character == ")" || character == "]" { nesting -= 1 }
        if nesting <= 0 && (character == "\n" || character == ";") { break }
        if nesting == 0 && character == "," {
          pieces.append(piece)
          piece = ""
        } else {
          piece.append(character)
        }
        cursor += 1
      }
      pieces.append(piece)
      for candidate in pieces {
        let trimmed = candidate.drop { $0 == " " || $0 == "\t" || $0 == "`" }
        let name = String(trimmed.prefix { isIdentifierCharacter($0) })
        if !name.isEmpty { names.append(name) }
      }
      index = cursor
    }
    return names
  }

  private static func isIdentifierCharacter(_ character: Character) -> Bool {
    character.isLetter || character.isNumber || character == "_"
  }
}
