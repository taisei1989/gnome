/// Every pattern in this tool is compiled here. Swift's default `\b` follows Unicode word segmentation, under
/// which `x.deleteTask(` is one word; the rules want the classic `\w`-based boundary, so `.simple` is set.
enum Rx {
  static func compile(_ pattern: String) throws -> Regex<AnyRegexOutput> {
    try Regex(pattern).wordBoundaryKind(.simple)
  }

  static func compile<Output>(_ pattern: String, as outputType: Output.Type) throws -> Regex<Output> {
    try Regex(pattern, as: outputType).wordBoundaryKind(.simple)
  }
}
