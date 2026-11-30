internal import Foundation

/// Self-test cases for the pieces rules are built from: the lexer, the graph loader, the CLI.
enum HelperCases {
  static func all() -> [SelfTestCase] {
    lexer() + graph() + cli()
  }

  private static func tokens(_ line: String) -> [String] {
    line.split(separator: " ").map(String.init)
  }

  private static func firstFailure(_ results: [String?]) -> String? {
    results.compactMap { $0 }.first
  }

  /// Every view has the original's lines and, per line, the original's length.
  private static func shape(_ source: String, _ scanned: ScannedSource) -> String? {
    let original = TextLines.split(source)
    for (name, view) in [("code", scanned.code), ("text", scanned.text), ("comments", scanned.comments)] {
      if view.count != original.count { return "\(name) view has \(view.count) lines, source has \(original.count)" }
      for (index, line) in view.enumerated() where line.unicodeScalars.count != original[index].unicodeScalars.count {
        return "\(name) view line \(index + 1) changed length"
      }
    }
    return nil
  }

  private static func lexCase(_ name: String, _ source: String, _ check: @escaping (ScannedSource) -> [String?])
    -> SelfTestCase
  {
    Check.unit("lexer", name) {
      let scanned = SourceScanner.scan(source)
      return firstFailure([shape(source, scanned)] + check(scanned))
    }
  }

  private static func lexer() -> [SelfTestCase] {
    [
      lexCase("line comments are blanked and columns stay", #"let a = 1 // trailing "str""# + "\nlet b = 2\n") { s in
        [
          Check.expect(tokens(s.code[0]), ["let", "a", "=", "1"], "code[0]"),
          Check.expect(s.comments[0].trimmingCharacters(in: .whitespaces), #"// trailing "str""#, "comments[0]"),
          Check.expect(Array(s.comments[0].prefix(11)), Array(String(repeating: " ", count: 10) + "/"), "column"),
          Check.expect(s.text[1], "let b = 2", "text[1]"),
        ]
      },
      lexCase("block comments nest", "a /* x /* y */ still comment */ b\n") { s in
        [
          Check.expect(tokens(s.code[0]), ["a", "b"], "code[0]"),
          Check.expect(
            s.comments[0].trimmingCharacters(in: .whitespaces), "/* x /* y */ still comment */", "comments[0]"),
        ]
      },
      lexCase("a block comment spanning lines keeps line numbers", "a /* one\ntwo */ b\nc\n") { s in
        [
          Check.expect(s.code.count, 3, "line count"),
          Check.expect(tokens(s.code[0]), ["a"], "code[0]"),
          Check.expect(tokens(s.code[1]), ["b"], "code[1]"),
          Check.expect(tokens(s.code[2]), ["c"], "code[2]"),
          Check.expect(s.comments[1].trimmingCharacters(in: .whitespaces), "two */", "comments[1]"),
        ]
      },
      lexCase(
        "escaped quotes and comment markers inside a string are string content",
        #"let s = "he said \"hi\" // not a comment /* nor this */" + y"#
      ) { s in
        [
          Check.expect(tokens(s.code[0]), ["let", "s", "=", "\"", "\"", "+", "y"], "code[0]"),
          Check.expect(s.comments[0].allSatisfy(\.isWhitespace), true, "comments blank"),
          Check.expect(s.text[0].contains("// not a comment"), true, "text keeps the content"),
        ]
      },
      lexCase("raw strings with hashes", ###"let r = ##"say "hi"# and "## // tail"###) { s in
        [
          Check.expect(tokens(s.code[0]), ["let", "r", "=", "##\"", "\"##"], "code[0]"),
          Check.expect(s.comments[0].trimmingCharacters(in: .whitespaces), "// tail", "comments[0]"),
          Check.expect(s.text[0].contains(##"say "hi"#"##), true, "text keeps the content"),
        ]
      },
      lexCase(
        "multi-line strings blank their content but interpolation stays code",
        [
          #"let m = """"#,
          #"  // inside "quotes" and \(value!)"#,
          #"  """"#,
          "let after = 1 // c",
        ].joined(separator: "\n") + "\n"
      ) { s in
        [
          Check.expect(s.code[1].contains("value!"), true, "interpolation is code"),
          Check.expect(s.code[1].contains("inside"), false, "content is blanked"),
          Check.expect(s.text[1].contains("inside"), true, "text keeps content"),
          Check.expect(s.comments[1].allSatisfy(\.isWhitespace), true, "// inside a string is no comment"),
          Check.expect(tokens(s.code[2]), ["\"\"\""], "closing delimiter"),
          Check.expect(tokens(s.code[3]), ["let", "after", "=", "1"], "code[3]"),
          Check.expect(s.comments[3].contains("// c"), true, "comments[3]"),
        ]
      },
      lexCase("interpolation may contain strings and comments", #"let t = "a \("b \(c)" /* z */) d" + e!"#) { s in
        [
          Check.expect(s.code[0].filter(\.isLetter), "lettce", "only code letters remain"),
          Check.expect(s.code[0].contains("e!"), true, "code after the string"),
          Check.expect(s.comments[0].contains("/* z */"), true, "comment inside interpolation"),
        ]
      },
      lexCase("# directives are not strings", "#if DEBUG\nlet x = 1\n#endif\n") { s in
        [Check.expect(s.code, ["#if DEBUG", "let x = 1", "#endif"], "code")]
      },
      lexCase("an unterminated string ends at the line end", "let bad = \"oops\nlet x = y!\n") { s in
        [
          Check.expect(s.code[0].contains("oops"), false, "code[0]"),
          Check.expect(s.code[1].contains("y!"), true, "code[1]"),
        ]
      },
      lexCase("CRLF line endings", "let a = 1\r\nlet b = 2\r\n") { s in
        [Check.expect(s.code, ["let a = 1", "let b = 2"], "code")]
      },
      lexCase("non-ASCII text keeps the shape", "let é = \"ü😀\" // ñ🙂\nlet z = 1\n") { s in
        [Check.expect(s.code.count, 2, "line count")]
      },
    ]
  }

  private static func graph() -> [SelfTestCase] {
    let json = """
      {"targets":[
        {"name":"A","type":"regular","path":"p/A","dependencies":[
          {"byName":["B",null]},
          {"product":["WebURL","swift-url",null,null]},
          {"target":["C",{"platformNames":["macos"]}]},
          {"byName":["Ext",null]}]},
        {"name":"B","type":"executable","dependencies":[]},
        {"name":"C","type":"test","dependencies":[]},
        {"name":"M","type":"macro","dependencies":[]}]}
      """
    return [
      Check.unit("graph", "dump-package JSON resolves byName, target and product dependencies") {
        let graph = try GraphLoader.parse(json: Data(json.utf8))
        guard let target = graph.target(named: "A"), let tests = graph.target(named: "C") else {
          return "targets missing"
        }
        return firstFailure([
          Check.expect(
            target.dependencies,
            [.target("B"), .product("WebURL"), .target("C"), .product("Ext")], "dependencies of A"),
          Check.expect(target.path, "p/A", "path of A"),
          Check.expect(graph.target(named: "B")?.kind, .executable, "kind of B"),
          Check.expect(graph.target(named: "B")?.path, "Sources/B", "default path of B"),
          Check.expect(tests.kind, .test, "kind of C"),
          Check.expect(tests.path, "Tests/C", "default test path of C"),
          Check.expect(graph.target(named: "M")?.kind, .other, "kind of M"),
        ])
      },
      Check.unit("graph", "hyphenated target names map to underscored module names") {
        Check.expect(GraphTarget.moduleName(of: "gnome-mcp"), "gnome_mcp", "module name")
      },
      Check.unit("graph", "garbage dump-package output is an error, not an empty graph") {
        do {
          _ = try GraphLoader.parse(json: Data("not json".utf8))
          return "parse accepted garbage"
        } catch {
          return nil
        }
      },
      Check.unit("graph", "a subprocess runs with explicit argv and reports its exit status") {
        let directory = FileManager.default.temporaryDirectory
        let echo = try Subprocess.run(["echo", "hi there"], in: directory)
        let failing = try Subprocess.run(["false"], in: directory)
        return firstFailure([
          Check.expect(String(decoding: echo.stdout, as: UTF8.self), "hi there\n", "stdout"),
          Check.expect(echo.status, 0, "echo status"),
          Check.expect(failing.status, 1, "false status"),
        ])
      },
    ]
  }

  private static func cli() -> [SelfTestCase] {
    [
      Check.unit("cli", "options are parsed in both spellings") {
        let options = try Cli.parse(["--root", "/r", "--rule", "imports", "--rule=unsafe", "--list", "--self-test"])
        return firstFailure([
          Check.expect(options.root, "/r", "root"),
          Check.expect(options.rules, ["imports", "unsafe"], "rules"),
          Check.expect(options.list, true, "list"),
          Check.expect(options.selfTest, true, "selfTest"),
        ])
      },
      Check.unit("cli", "unknown flags and missing values are errors") {
        for arguments in [["--bogus"], ["--rule"], ["positional"]] {
          do {
            _ = try Cli.parse(arguments)
            return "accepted \(arguments)"
          } catch {
            continue
          }
        }
        return nil
      },
      Check.unit("cli", "a rule that throws is reported as a violation, never as a pass") {
        let rule = Rule(id: "broken", summary: "", check: { _ in throw ToolError("boom") })
        let context = RepoContext(root: URL(fileURLWithPath: "/"), graph: PackageGraph(targets: []))
        let results = Cli.run([rule], in: context)
        return firstFailure([
          Check.expect(results.first?.findings.count, 1, "findings"),
          Check.expect(results.first?.findings.first?.severity, .error, "severity"),
        ])
      },
      Check.unit("cli", "every rule id is unique and listed") {
        let ids = Rules.all.map(\.id)
        return Check.expect(Set(ids).count, ids.count, "unique rule ids")
      },
    ]
  }
}
