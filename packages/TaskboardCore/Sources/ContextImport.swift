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
  /// heading are its value, trimmed, with inner line breaks kept. Text before the first heading and ``` fence lines
  /// are dropped (models wrap their answer in a fence), and a section with no value is skipped. A key repeated later
  /// keeps its first position and takes the last value. Keys are not validated here: `ContextChange` does that.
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

    for raw in text.split("\n") {
      let line = raw.units.last == 0x0D ? raw.slice(0, raw.length - 1) : raw
      if line.trim().startsWith("```") { continue }
      if let heading = heading(line) {
        close()
        key = heading
      } else if key != nil {
        body.append(line)
      }
    }
    close()
    return order.compactMap { name in values[name].map { (key: name, value: $0) } }
  }

  /// `## key\nvalue` per entry in the context's order, separated by a blank line. `parse(render(c))` gives `c` back.
  public static func render(_ context: UserContext) -> JSString {
    render(context.entries.map { (key: $0.key.value, value: $0.value) })
  }

  public static func render(_ pairs: [(key: JSString, value: JSString)]) -> JSString {
    pairs.map { "## " + $0.key + "\n" + $0.value }.joined(separator: "\n\n")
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
