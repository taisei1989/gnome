// Rule `banned`: APIs that are forbidden in some modules because they would silently change behaviour the
// frozen taskboard contract pins down (`coreGroups`) or because they break an app-layer rule of AGENTS.md
// (`AppLayerBans.groups`, ADR docs/adr/0002-native-app-layer.md). Scoped by target (and file). Escape hatch
// (same line or the line above):
//   // repo-checks:allow banned - <non-empty reason>

enum SourceView: Sendable {
  /// Comments and string contents blanked.
  case code
  /// Comments blanked, string contents kept (for rules about string literals).
  case text
}

enum BannedScope: Sendable {
  /// Exactly these targets.
  case targets(Set<String>)
  /// Every non-test target except these.
  case allNonTestTargetsExcept(Set<String>)
  /// Every non-test file whose repo-relative path starts with one of these prefixes, whatever its target.
  case pathPrefixes([String])
}

struct BannedPattern: Sendable {
  let pattern: String
  let view: SourceView
  /// The match may continue on the next line: the line is joined with the next one (leading blanks dropped) and
  /// a match that STARTS on this line counts. swift-format keeps an existing break after `Text(`, so a literal
  /// first argument is not always on the line of the opening parenthesis.
  let spansLines: Bool

  init(_ pattern: String, view: SourceView = .code, spansLines: Bool = false) {
    self.pattern = pattern
    self.view = view
    self.spansLines = spansLines
  }
}

struct BannedGroup: Sendable {
  let name: String
  let scope: BannedScope
  let patterns: [BannedPattern]
  let message: String
  /// Repo-relative files the group does not apply to: the one place where the banned thing is allowed to live.
  let exceptFiles: Set<String>

  init(
    name: String, scope: BannedScope, patterns: [BannedPattern], message: String, exceptFiles: Set<String> = []
  ) {
    self.name = name
    self.scope = scope
    self.patterns = patterns
    self.message = message
    self.exceptFiles = exceptFiles
  }

  func applies(to target: GraphTarget, file path: String) -> Bool {
    if exceptFiles.contains(path) { return false }
    return switch scope {
    case .targets(let names): names.contains(target.name)
    case .allNonTestTargetsExcept(let names): !target.isTest && !names.contains(target.name)
    case .pathPrefixes(let prefixes): !target.isTest && prefixes.contains { path.hasPrefix($0) }
    }
  }
}

enum BannedRule {
  /// Modules whose text is wire text: the frozen contract is JavaScript string semantics, never Foundation's.
  static let wireModules: Set<String> = ["JSCompat", "TaskboardCore", "TaskboardStore", "TaskboardMCP"]

  /// Only these targets mutate files: the board protocol, the install layout and the session records beside the board
  /// (`<board dir>/sessions`, ADR 0005; never board.json, which only `TaskboardStore.apply` writes), plus dev tooling that
  /// works in temporary directories.
  static let fileMutators: Set<String> = [
    "TaskboardStore", "GnomeInstall", "GnomeSessions", "ConformanceKit", "taskboard-testhost", "repo-checks",
  ]

  /// The targets of the app layer: no file mutation, no processes, no shells (the product's intents are named like
  /// POSIX calls sometimes, hence the separate `rename` group).
  static let appLayerTargets: Set<String> = ["GnomeDesign", "GnomeModel", "GnomeUI"]

  static let groups: [BannedGroup] = coreGroups + AppLayerBans.groups

  static let coreGroups: [BannedGroup] = [
    BannedGroup(
      name: "wire-text",
      scope: .targets(wireModules),
      patterns: [
        BannedPattern(#"trimmingCharacters"#),
        BannedPattern(#"\.lowercased\("#),
        BannedPattern(#"\.uppercased\("#),
        BannedPattern(#"\.capitalized"#),
        BannedPattern(#"JSONSerialization"#),
        BannedPattern(#"JSONEncoder"#),
        BannedPattern(#"JSONDecoder"#),
        BannedPattern(#"URL\(string:"#),
        BannedPattern(#"URLComponents"#),
        BannedPattern(#"ISO8601DateFormatter"#),
        BannedPattern(#"DateFormatter"#),
        BannedPattern(#"\.components\(separatedBy"#),
        BannedPattern(#"\.replacingOccurrences"#),
        BannedPattern(#"NSRegularExpression"#),
        BannedPattern(#"NSString"#),
      ],
      message:
        "wire text is JSString; use its JS-named API (trim/toLowerCase/slice/...) or JSON/JSURL/JSDate from JSCompat"
    ),
    BannedGroup(
      name: "file-mutation",
      scope: .allNonTestTargetsExcept(fileMutators),
      patterns: [
        BannedPattern(#"\bmkdir\("#),
        BannedPattern(#"\bDarwin\.rename\("#),
        BannedPattern(#"\brenameat\("#),
        BannedPattern(#"\brmdir\("#),
        BannedPattern(#"\bunlink\("#),
        BannedPattern(#"\bfopen\("#),
        BannedPattern(
          #"FileManager\.default\.(createDirectory|removeItem|moveItem|copyItem|createFile|replaceItem|createSymbolicLink|setAttributes)"#
        ),
        BannedPattern(#"\.write\(to:"#),
        BannedPattern(#"\.write\(toFile"#),
      ],
      message:
        "only TaskboardStore (board protocol), GnomeInstall (install layout) and GnomeSessions (session records) "
        + "mutate files; go through them instead of touching the file system here"
    ),
    // A bare `rename(` is the POSIX call, except in the app layer, where `Gnome.rename(_:to:)` is the title intent
    // (the app layer is still covered by `Darwin.rename(` above and by every other file-mutation pattern).
    BannedGroup(
      name: "file-mutation-rename",
      scope: .allNonTestTargetsExcept(fileMutators.union(appLayerTargets)),
      patterns: [BannedPattern(#"\brename\("#)],
      message:
        "only TaskboardStore (board protocol), GnomeInstall (install layout) and GnomeSessions (session records) "
        + "mutate files"
    ),
    BannedGroup(
      name: "shell",
      scope: .targets([
        "GnomeIntegrations", "GnomeInstall", "GnomeSessions", "MCPCommand", "TaskboardStore", "TaskboardMCP",
        "GnomeModel", "GnomeUI", "GnomeDesign",
      ]),
      patterns: [BannedPattern(#""/bin/(sh|bash|zsh|dash)""#, view: .text)],
      message: "spawn with explicit argv through ProcessRunner (GnomeIntegrations), never a shell string"
    ),
    BannedGroup(
      name: "process-spawn",
      scope: .targets(["TaskboardStore", "TaskboardMCP", "MCPCommand", "GnomeModel", "GnomeUI", "GnomeDesign"]),
      patterns: [BannedPattern(#"\bProcess\(\)"#), BannedPattern(#"posix_spawn"#)],
      message: "this module never spawns processes; process launching lives in GnomeIntegrations (ProcessRunner)"
    ),
  ]

  static func check(_ context: RepoContext) throws -> [Violation] {
    var compiled: [(group: BannedGroup, regex: Regex<AnyRegexOutput>, view: SourceView, spansLines: Bool)] = []
    for group in groups {
      for pattern in group.patterns {
        compiled.append((group, try Rx.compile(pattern.pattern), pattern.view, pattern.spansLines))
      }
    }

    var violations: [Violation] = []
    for target in context.graph.targets where target.kind == .regular || target.kind == .executable {
      for file in try context.sourceFiles(of: target) {
        let directives = CommentDirectives(rule: "banned", comments: file.scanned.comments)
        for line in directives.reasonless {
          violations.append(
            Violation(
              rule: "banned", path: file.path, line: line,
              message: "`repo-checks:allow banned` needs a reason: `repo-checks:allow banned - <why>`"))
        }
        let applicable = compiled.filter { $0.group.applies(to: target, file: file.path) }
        guard !applicable.isEmpty else { continue }
        for offset in file.scanned.code.indices {
          let number = offset + 1
          if directives.isSuppressed(line: number, acceptingSafety: false) { continue }
          for entry in applicable {
            let lines = entry.view == .code ? file.scanned.code : file.scanned.text
            var subject = lines[offset]
            if entry.spansLines, offset + 1 < lines.count {
              subject += " " + lines[offset + 1].drop { $0 == " " || $0 == "\t" }
            }
            guard let match = subject.firstMatch(of: entry.regex) else { continue }
            // A match that starts on the next line is that line's own finding.
            if entry.spansLines,
              subject.distance(from: subject.startIndex, to: match.range.lowerBound) >= lines[offset].count
            {
              continue
            }
            violations.append(
              Violation(
                rule: "banned", path: file.path, line: number,
                message: "`\(subject[match.range])` is banned here: \(entry.group.message)"))
          }
        }
      }
    }
    return violations
  }
}
