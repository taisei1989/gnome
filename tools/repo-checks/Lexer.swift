/// Three same-shaped views of one Swift source file. Every view has exactly the lines (and, per line, the
/// columns) of the original: blanked characters become spaces, so a match in any view points at the right
/// place in the file.
struct ScannedSource: Equatable, Sendable {
  /// Comments and string-literal contents blanked (quotes and `#` delimiters stay; interpolated expressions
  /// are code and stay).
  let code: [String]
  /// Comments blanked, string contents kept.
  let text: [String]
  /// Only comments kept, delimiters included. Used for `SAFETY:` and `repo-checks:allow` markers.
  let comments: [String]
}

/// A small Swift scanner: `//`, nested `/* */`, escaped strings, raw strings with any number of `#`,
/// multi-line `"""` strings and string interpolation (which may itself contain strings and comments).
enum SourceScanner {
  private enum Mode {
    /// File level (stack depth 1) or the inside of a `\( ... )` interpolation; `parens` counts the open
    /// parentheses of the interpolation.
    case code(parens: Int)
    case lineComment
    case blockComment(depth: Int)
    case string(hashes: Int, multiline: Bool)
  }

  private enum Kind {
    case code
    case comment
    case content
  }

  private struct Output {
    var code: [Unicode.Scalar] = []
    var text: [Unicode.Scalar] = []
    var comments: [Unicode.Scalar] = []

    mutating func put(_ scalar: Unicode.Scalar, _ kind: Kind) {
      if scalar == "\n" || scalar == "\r" {
        code.append(scalar)
        text.append(scalar)
        comments.append(scalar)
        return
      }
      switch kind {
      case .code:
        code.append(scalar)
        text.append(scalar)
        comments.append(" ")
      case .comment:
        code.append(" ")
        text.append(" ")
        comments.append(scalar)
      case .content:
        code.append(" ")
        text.append(scalar)
        comments.append(" ")
      }
    }
  }

  static func scan(_ source: String) -> ScannedSource {
    let scalars = Array(source.unicodeScalars)
    let count = scalars.count
    var output = Output()
    var stack: [Mode] = [.code(parens: 0)]
    var index = 0

    func at(_ position: Int) -> Unicode.Scalar? {
      position >= 0 && position < count ? scalars[position] : nil
    }
    func hashRun(from position: Int) -> Int {
      var length = 0
      while at(position + length) == "#" { length += 1 }
      return length
    }
    func hashes(at position: Int, count wanted: Int) -> Bool {
      hashRun(from: position) >= wanted
    }

    while index < count, let mode = stack.last {
      let current = scalars[index]
      switch mode {
      case .lineComment:
        if current == "\n" {
          output.put(current, .code)
          stack.removeLast()
        } else {
          output.put(current, .comment)
        }
        index += 1

      case .blockComment(let depth):
        if current == "/", at(index + 1) == "*" {
          output.put("/", .comment)
          output.put("*", .comment)
          stack[stack.count - 1] = .blockComment(depth: depth + 1)
          index += 2
        } else if current == "*", at(index + 1) == "/" {
          output.put("*", .comment)
          output.put("/", .comment)
          if depth <= 1 {
            stack.removeLast()
          } else {
            stack[stack.count - 1] = .blockComment(depth: depth - 1)
          }
          index += 2
        } else {
          output.put(current, .comment)
          index += 1
        }

      case .code(let parens):
        if current == "/", at(index + 1) == "/" {
          stack.append(.lineComment)
          output.put("/", .comment)
          output.put("/", .comment)
          index += 2
        } else if current == "/", at(index + 1) == "*" {
          stack.append(.blockComment(depth: 1))
          output.put("/", .comment)
          output.put("*", .comment)
          index += 2
        } else if current == "\"" || current == "#" {
          let run = hashRun(from: index)
          if at(index + run) == "\"" {
            let multiline = at(index + run + 1) == "\"" && at(index + run + 2) == "\""
            let width = run + (multiline ? 3 : 1)
            for offset in 0..<width { output.put(scalars[index + offset], .code) }
            stack.append(.string(hashes: run, multiline: multiline))
            index += width
          } else {
            output.put(current, .code)
            index += 1
          }
        } else if stack.count > 1, current == "(" {
          stack[stack.count - 1] = .code(parens: parens + 1)
          output.put(current, .code)
          index += 1
        } else if stack.count > 1, current == ")" {
          if parens <= 1 {
            stack.removeLast()
            output.put(current, .content)
          } else {
            stack[stack.count - 1] = .code(parens: parens - 1)
            output.put(current, .code)
          }
          index += 1
        } else {
          output.put(current, .code)
          index += 1
        }

      case .string(let rawHashes, let multiline):
        if current == "\\", hashes(at: index + 1, count: rawHashes) {
          let after = index + 1 + rawHashes
          for offset in 0...rawHashes { output.put(scalars[index + offset], .content) }
          if at(after) == "(" {
            output.put("(", .content)
            stack.append(.code(parens: 1))
            index = after + 1
          } else if let next = at(after) {
            output.put(next, .content)
            index = after + 1
          } else {
            index = after
          }
        } else if multiline, current == "\"", at(index + 1) == "\"", at(index + 2) == "\"",
          hashes(at: index + 3, count: rawHashes)
        {
          for offset in 0..<(3 + rawHashes) { output.put(scalars[index + offset], .code) }
          stack.removeLast()
          index += 3 + rawHashes
        } else if !multiline, current == "\"", hashes(at: index + 1, count: rawHashes) {
          for offset in 0..<(1 + rawHashes) { output.put(scalars[index + offset], .code) }
          stack.removeLast()
          index += 1 + rawHashes
        } else if !multiline, current == "\n" {
          // Unterminated single-line string: end it here so one typo does not blank the rest of the file.
          output.put(current, .code)
          stack.removeLast()
          index += 1
        } else {
          output.put(current, .content)
          index += 1
        }
      }
    }

    return ScannedSource(
      code: TextLines.split(output.code),
      text: TextLines.split(output.text),
      comments: TextLines.split(output.comments))
  }
}

enum TextLines {
  /// Splits on `\n` at the scalar level (a Swift `Character` would glue `\r\n` together) and drops a trailing
  /// `\r`. A final newline does not produce an extra empty line.
  static func split(_ scalars: [Unicode.Scalar]) -> [String] {
    var lines: [String] = []
    var current = String.UnicodeScalarView()
    func finish() {
      if current.last == "\r" { current.removeLast() }
      lines.append(String(current))
      current = String.UnicodeScalarView()
    }
    for scalar in scalars {
      if scalar == "\n" { finish() } else { current.append(scalar) }
    }
    if !current.isEmpty || (scalars.last != "\n" && !scalars.isEmpty) { finish() }
    return lines
  }

  static func split(_ string: String) -> [String] {
    split(Array(string.unicodeScalars))
  }
}
