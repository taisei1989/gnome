// The text form of the user context: what another AI model writes for the owner to paste in, and what the app embeds
// in the prompt that asks that model for an update. Pure; the pairs go to `ContextChange.merge`, which validates them.
//
// MARK: Usage
//
//   // Paste box -> entries (a heading line starts an entry, the lines below it are its value)
//   let pairs = ContextText.parse(pasted)
//   try await store.applyContext(.merge(pairs, by: .you))
//   // Entries -> the same format, for the discovery prompt
//   let text = ContextText.render(context)

public import JSCompat

public enum ContextText {
  /// Markdown sections: a line `## key` (one to three `#`, then a space) starts an entry, and the lines up to the next
  /// heading are its value, trimmed, with inner line breaks kept. Text before the first heading is dropped, and so is a
  /// WRAPPING ``` fence (models wrap their answer in one): a fence line before the first heading, and then the last
  /// non-empty line if it is a fence too. Fences anywhere else are value text. A value line `\## x` (backslashes, then
  /// `#`) loses one backslash: that is how `render` keeps such a line from becoming a key. A section with no value is
  /// skipped. A key repeated later keeps its first position and takes the last value. Keys are not validated here:
  /// `ContextChange` does that.
  public static func parse(_ text: JSString) -> [(key: JSString, value: JSString)] {
    var order: [JSString] = []
    var values: [JSString: JSString] = [:]
    var key: JSString?
    var body: [JSString] = []

    func close() {
      guard let open = key else { return }
      let value = body.joined(separator: "\n").trim()
      key = nil
      body = []
      guard !value.isEmpty else { return }
      if values.updateValue(value, forKey: open) == nil { order.append(open) }
    }

    let lines = text.split("\n").map { $0.units.last == 0x0D ? $0.slice(0, $0.length - 1) : $0 }
    var wrapped = false
    var seenHeading = false
    for line in lines {
      if heading(line) != nil { seenHeading = true }
      if !seenHeading, line.trim().startsWith("```") { wrapped = true }
    }
    let closing = wrapped ? lines.lastIndex { !$0.trim().isEmpty } : nil

    for (index, line) in lines.enumerated() {
      if let heading = heading(line) {
        close()
        key = heading
      } else if key != nil {
        if index == closing, line.trim().startsWith("```") { continue }
        body.append(unescaped(line))
      }
    }
    close()
    return order.compactMap { name in values[name].map { (key: name, value: $0) } }
  }

  /// `## key\nvalue` per entry in the context's order, separated by a blank line. A value line that would read as a
  /// heading (or as an escaped one) gets a backslash. `parse(render(c))` gives `c` back.
  public static func render(_ context: UserContext) -> JSString {
    render(context.entries.map { (key: $0.key.value, value: $0.value) })
  }

  public static func render(_ pairs: [(key: JSString, value: JSString)]) -> JSString {
    pairs.map { "## " + $0.key + "\n" + escaped($0.value) }.joined(separator: "\n\n")
  }

  private static let backslash: UInt16 = 0x5C
  private static let hash: UInt16 = 0x23

  /// Index of the first non-blank unit of `line`, and whether it is `\`* followed by `#`.
  private static func escapeSite(_ line: JSString) -> (index: Int, isHashLine: Bool) {
    let trimmed = line.trim().units
    guard let first = trimmed.first else { return (0, false) }
    let lead = line.units.firstIndex(of: first) ?? 0  // trim() only removes whitespace, so this is the first kept unit
    var i = lead
    while i < line.units.count, line.units[i] == backslash { i += 1 }
    return (lead, i < line.units.count && line.units[i] == hash)
  }

  private static func escaped(_ value: JSString) -> JSString {
    value.split("\n").map { line in
      let site = escapeSite(line)
      guard site.isHashLine else { return line }
      return JSString(units: Array(line.units[..<site.index]) + [backslash] + Array(line.units[site.index...]))
    }.joined(separator: "\n")
  }

  private static func unescaped(_ line: JSString) -> JSString {
    let site = escapeSite(line)
    guard site.isHashLine, line.units[site.index] == backslash else { return line }
    var units = line.units
    units.remove(at: site.index)
    return JSString(units: units)
  }

  /// The key of a heading line (`#`, `##` or `###`, a space or tab, then the key), nil for any other line. Four or
  /// more `#` is not a heading: it stays in the value of the section above.
  private static func heading(_ line: JSString) -> JSString? {
    let units = line.trim().units
    var hashes = 0
    while hashes < units.count, units[hashes] == 0x23 { hashes += 1 }
    guard (1...3).contains(hashes), hashes < units.count, units[hashes] == 0x20 || units[hashes] == 0x09 else {
      return nil
    }
    let key = JSString(units: units[hashes...]).trim()
    return key.isEmpty ? nil : key
  }
}
