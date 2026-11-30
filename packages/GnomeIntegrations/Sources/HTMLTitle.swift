// `htmlTitle(text)` of the reference without a DOM: `og:title` of the first `meta[property="og:title"]`, else the text of
// the first HTML `<title>`, whitespace collapsed, trimmed, cut to 200 UTF-16 units. The reference parsed the page with
// `DOMParser`; this is a tolerant scanner that follows the WHATWG tokenizer where it matters for those two lookups:
//
//  - comments (`<!-- -->`, `<!-->`, bogus `<! >` / `<? >` / `</ >` comments) hide tags;
//  - `<title>` and `<textarea>` are RCDATA, `<style> <xmp> <iframe> <noembed> <noframes> <script>` RAWTEXT, and
//    `<plaintext>` swallows the rest: tags inside them are text, and an unterminated `<title>` runs to the end;
//  - tags are tokenized with quoted attribute values (a `>` inside quotes does not end the tag), duplicate attributes
//    keep the first, an unterminated tag at the end of the input is dropped;
//  - `<title>` and `<meta>` inside `<svg>` / `<math>` (foreign content) or `<template>` contents are not the
//    document's (`document.title` is the first HTML `title` element);
//  - character references decode with the full WHATWG named table (names without `;` match by longest prefix, and an
//    attribute value keeps `&amp=x` / `&ampx` undecoded) and the numeric rules (NUL, surrogates, out of range -> U+FFFD,
//    the C1 range maps through windows-1252).
//
// Not modelled (the first title still comes out right for real pages): insertion-mode quirks such as `<select>`,
// misnested foreign-content breakouts, the script `<!--` double-escape states, charset decoding (the body is read as
// UTF-8, like the reference's stdout).
//
// MARK: Usage
//
//   let title = HTMLTitle.title(in: JSString(utf8Decoding: bodyBytes))     // "" when the page has none

internal import JSCompat

enum HTMLTitle {
  /// `(og || doc.title || '').replace(/\s+/g, ' ').trim().slice(0, 200)`
  static func title(in html: JSString) -> JSString {
    var scanner = Scanner(html.units)
    let scan = scanner.run()
    var chosen: JSString = ""
    if let og = scan.ogContent, !og.isEmpty {
      chosen = og
    } else if let title = scan.title {
      chosen = title
    }
    return JS.collapseWhitespace(chosen).trim().slice(0, 200)
  }

  // MARK: Character references

  /// The windows-1252 replacements of the C1 range (WHATWG "numeric character reference end state").
  private static let c1: [UInt32: UInt32] = [
    0x80: 0x20AC, 0x82: 0x201A, 0x83: 0x0192, 0x84: 0x201E, 0x85: 0x2026, 0x86: 0x2020, 0x87: 0x2021, 0x88: 0x02C6,
    0x89: 0x2030, 0x8A: 0x0160, 0x8B: 0x2039, 0x8C: 0x0152, 0x8E: 0x017D, 0x91: 0x2018, 0x92: 0x2019, 0x93: 0x201C,
    0x94: 0x201D, 0x95: 0x2022, 0x96: 0x2013, 0x97: 0x2014, 0x98: 0x02DC, 0x99: 0x2122, 0x9A: 0x0161, 0x9B: 0x203A,
    0x9C: 0x0153, 0x9E: 0x017E, 0x9F: 0x0178,
  ]

  private static func isAlphanumeric(_ unit: UInt16) -> Bool {
    (unit >= 0x30 && unit <= 0x39) || (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A)
  }

  private static func hexValue(_ unit: UInt16) -> UInt32? {
    switch unit {
    case 0x30...0x39: UInt32(unit - 0x30)
    case 0x41...0x46: UInt32(unit - 0x41 + 10)
    case 0x61...0x66: UInt32(unit - 0x61 + 10)
    default: nil
    }
  }

  private static func append(scalar value: UInt32, to out: inout [UInt16]) {
    if value < 0x10000 {
      out.append(UInt16(value))
    } else {
      let v = value - 0x10000
      out.append(UInt16(0xD800 + (v >> 10)))
      out.append(UInt16(0xDC00 + (v & 0x3FF)))
    }
  }

  /// Decodes the character references of `units` (text of an RCDATA element, or an attribute value when `inAttribute`),
  /// and turns NUL into U+FFFD.
  static func decode(_ units: [UInt16], inAttribute: Bool) -> [UInt16] {
    var out: [UInt16] = []
    out.reserveCapacity(units.count)
    var index = 0
    while index < units.count {
      let unit = units[index]
      if unit == 0 {
        out.append(0xFFFD)
        index += 1
        continue
      }
      guard unit == 0x26 else {
        out.append(unit)
        index += 1
        continue
      }
      let next = index + 1 < units.count ? units[index + 1] : 0
      if next == 0x23 {  // numeric
        var position = index + 2
        var radix: UInt32 = 10
        if position < units.count, units[position] == 0x78 || units[position] == 0x58 {
          radix = 16
          position += 1
        }
        let digitsStart = position
        var value: UInt32 = 0
        while position < units.count, let digit = hexValue(units[position]), digit < radix {
          value = min(value &* radix &+ digit, 0x110000)
          position += 1
        }
        guard position > digitsStart else {  // no digits: the `&#` / `&#x` stays text
          out.append(contentsOf: units[index..<digitsStart])
          index = digitsStart
          continue
        }
        if position < units.count, units[position] == 0x3B { position += 1 }
        var scalar = value
        if scalar == 0 || scalar > 0x10FFFF || (scalar >= 0xD800 && scalar <= 0xDFFF) {
          scalar = 0xFFFD
        } else if let mapped = c1[scalar] {
          scalar = mapped
        }
        append(scalar: scalar, to: &out)
        index = position
      } else if isAlphanumeric(next) {  // named
        var end = index + 1
        while end < units.count && isAlphanumeric(units[end]) { end += 1 }
        let run = String(decoding: units[(index + 1)..<end], as: UTF16.self)
        var matched: (length: Int, replacement: [UInt16])?
        if end < units.count, units[end] == 0x3B, let replacement = HTMLEntities.table[run + ";"] {
          matched = (run.utf16.count + 1, replacement)
        } else {
          var length = min(run.utf16.count, HTMLEntities.longestName)
          while length >= 2 {
            if let replacement = HTMLEntities.table[String(run.prefix(length))] {
              matched = (length, replacement)
              break
            }
            length -= 1
          }
        }
        guard let matched else {
          out.append(0x26)
          index += 1
          continue
        }
        let after = index + 1 + matched.length
        let terminated = units[after - 1] == 0x3B
        if inAttribute, !terminated, after < units.count, units[after] == 0x3D || isAlphanumeric(units[after]) {
          out.append(0x26)  // historical: `&amp=` and `&ampx` in an attribute value stay as written
          index += 1
          continue
        }
        out.append(contentsOf: matched.replacement)
        index = after
      } else {
        out.append(0x26)
        index += 1
      }
    }
    return out
  }

  // MARK: Tokenizer

  private struct Tag {
    var name: String
    var attributes: [(name: String, value: [UInt16])]
    var selfClosing: Bool
    /// Index just after the closing `>`.
    var end: Int

    func attribute(_ name: String) -> [UInt16]? { attributes.first { $0.name == name }?.value }
  }

  private struct Result {
    var title: JSString?
    var ogContent: JSString?
  }

  private struct Scanner {
    let units: [UInt16]
    var foreignDepth = 0
    var templateDepth = 0
    var result = Result()
    var foundTitle = false
    var foundOG = false

    init(_ units: [UInt16]) { self.units = units }

    private func isASCIIAlpha(_ unit: UInt16) -> Bool {
      (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A)
    }
    private func isTagSpace(_ unit: UInt16) -> Bool {
      unit == 0x09 || unit == 0x0A || unit == 0x0C || unit == 0x0D || unit == 0x20
    }

    private func lower(_ unit: UInt16) -> UInt16 { unit >= 0x41 && unit <= 0x5A ? unit | 0x20 : unit }

    private func hasPrefix(_ literal: String, at index: Int) -> Bool {
      let needle = Array(literal.utf16)
      return index + needle.count <= units.count && units[index..<index + needle.count].elementsEqual(needle)
    }

    private func find(_ literal: String, from index: Int) -> Int? {
      let needle = Array(literal.utf16)
      guard !needle.isEmpty else { return index }
      var start = index
      while start + needle.count <= units.count {
        if units[start..<start + needle.count].elementsEqual(needle) { return start }
        start += 1
      }
      return nil
    }

    /// The end of a comment that starts at `index` (`<!--`): after `-->` or `--!>`, with the abrupt `<!-->` and
    /// `<!--->`; the end of the input when it never closes.
    private func commentEnd(at index: Int) -> Int {
      if hasPrefix("<!-->", at: index) { return index + 5 }
      if hasPrefix("<!--->", at: index) { return index + 6 }
      var position = index + 4
      while position + 1 < units.count {
        if units[position] == 0x2D, units[position + 1] == 0x2D {
          if position + 2 < units.count, units[position + 2] == 0x3E { return position + 3 }
          if position + 3 < units.count, units[position + 2] == 0x21, units[position + 3] == 0x3E {
            return position + 4
          }
        }
        position += 1
      }
      return units.count
    }

    private func bogusCommentEnd(from index: Int) -> Int {
      var position = index
      while position < units.count && units[position] != 0x3E { position += 1 }
      return min(position + 1, units.count)
    }

    /// Tokenizes one tag whose `<` (and `/`) start at `index`. `nil`: the input ended inside the tag.
    private func scanTag(at index: Int, isEnd: Bool) -> Tag? {
      var position = index + (isEnd ? 2 : 1)
      let nameStart = position
      while position < units.count, !isTagSpace(units[position]), units[position] != 0x2F, units[position] != 0x3E {
        position += 1
      }
      guard position < units.count else { return nil }
      var tag = Tag(
        name: String(decoding: units[nameStart..<position].map(lower), as: UTF16.self), attributes: [],
        selfClosing: false, end: 0)
      while true {
        while position < units.count, isTagSpace(units[position]) { position += 1 }
        guard position < units.count else { return nil }
        if units[position] == 0x3E {
          tag.end = position + 1
          return tag
        }
        if units[position] == 0x2F {
          if position + 1 < units.count, units[position + 1] == 0x3E {
            tag.selfClosing = true
            tag.end = position + 2
            return tag
          }
          position += 1
          continue
        }
        // attribute name (a leading `=` is part of the name)
        let attributeStart = position
        position += 1
        while position < units.count, !isTagSpace(units[position]), units[position] != 0x2F, units[position] != 0x3E,
          units[position] != 0x3D
        {
          position += 1
        }
        let attributeName = String(decoding: units[attributeStart..<position].map(lower), as: UTF16.self)
        while position < units.count, isTagSpace(units[position]) { position += 1 }
        var value: [UInt16] = []
        if position < units.count, units[position] == 0x3D {
          position += 1
          while position < units.count, isTagSpace(units[position]) { position += 1 }
          guard position < units.count else { return nil }
          if units[position] == 0x22 || units[position] == 0x27 {
            let quote = units[position]
            let valueStart = position + 1
            guard let close = units[valueStart...].firstIndex(of: quote) else { return nil }
            value = HTMLTitle.decode(Array(units[valueStart..<close]), inAttribute: true)
            position = close + 1
          } else if units[position] == 0x3E {
            // `name=>`: an empty value
          } else {
            let valueStart = position
            while position < units.count, !isTagSpace(units[position]), units[position] != 0x3E { position += 1 }
            value = HTMLTitle.decode(Array(units[valueStart..<position]), inAttribute: true)
          }
        }
        if !tag.attributes.contains(where: { $0.name == attributeName }) {
          tag.attributes.append((attributeName, value))
        }
      }
    }

    /// The first `</name` that is an appropriate end tag (followed by whitespace, `/` or `>`), case-insensitive.
    private func appropriateEnd(of name: String, from index: Int) -> Int? {
      let needle = Array("</\(name)".utf16)
      var start = index
      while start + needle.count < units.count {
        if units[start] == 0x3C, units[start + 1] == 0x2F {
          var matches = true
          for offset in 0..<needle.count where lower(units[start + offset]) != needle[offset] {
            matches = false
            break
          }
          if matches {
            let after = units[start + needle.count]
            if isTagSpace(after) || after == 0x2F || after == 0x3E { return start }
          }
        }
        start += 1
      }
      return nil
    }

    mutating func run() -> Result {
      var index = 0
      while index < units.count {
        guard let open = units[index...].firstIndex(of: 0x3C) else { break }
        index = open
        guard index + 1 < units.count else { break }
        let next = units[index + 1]
        if hasPrefix("<!--", at: index) {
          index = commentEnd(at: index)
        } else if next == 0x21 || next == 0x3F {  // <!doctype>, <![CDATA[, <?pi>: bogus comments
          index = bogusCommentEnd(from: index + 2)
        } else if next == 0x2F {
          if index + 2 < units.count, isASCIIAlpha(units[index + 2]) {
            guard let tag = scanTag(at: index, isEnd: true) else { break }
            endTag(tag.name)
            index = tag.end
          } else if index + 2 < units.count, units[index + 2] == 0x3E {
            index += 3
          } else if index + 2 < units.count {
            index = bogusCommentEnd(from: index + 2)
          } else {
            break
          }
        } else if isASCIIAlpha(next) {
          guard let tag = scanTag(at: index, isEnd: false) else { break }
          guard let resume = startTag(tag) else { break }
          index = resume
        } else {
          index += 1
        }
      }
      return result
    }

    private mutating func endTag(_ name: String) {
      switch name {
      case "svg", "math": foreignDepth = max(0, foreignDepth - 1)
      case "template": templateDepth = max(0, templateDepth - 1)
      default: break
      }
    }

    /// Handles a start tag; returns where scanning resumes (after any raw-text content), nil when the rest of the input
    /// is consumed.
    private mutating func startTag(_ tag: Tag) -> Int? {
      let inForeign = foreignDepth > 0
      switch tag.name {
      case "svg", "math":
        if !tag.selfClosing { foreignDepth += 1 }
        return tag.end
      case "template" where !inForeign:
        templateDepth += 1
        return tag.end
      case "meta" where !inForeign && templateDepth == 0:
        if !foundOG, tag.attribute("property").map({ String(decoding: $0, as: UTF16.self) == "og:title" }) == true {
          foundOG = true
          result.ogContent = tag.attribute("content").map { JSString(units: $0) }
        }
        return tag.end
      case "title" where !inForeign, "textarea" where !inForeign:
        let content = tag.end
        guard let close = appropriateEnd(of: tag.name, from: content) else {
          if tag.name == "title", templateDepth == 0, !foundTitle {
            foundTitle = true
            result.title = JSString(units: HTMLTitle.decode(Array(units[content...]), inAttribute: false))
          }
          return nil
        }
        if tag.name == "title", templateDepth == 0, !foundTitle {
          foundTitle = true
          result.title = JSString(units: HTMLTitle.decode(Array(units[content..<close]), inAttribute: false))
        }
        return scanTag(at: close, isEnd: true)?.end
      case "style" where !inForeign, "xmp" where !inForeign, "iframe" where !inForeign, "noembed" where !inForeign,
        "noframes" where !inForeign, "script" where !inForeign:
        guard let close = appropriateEnd(of: tag.name, from: tag.end) else { return nil }
        return scanTag(at: close, isEnd: true)?.end
      case "plaintext" where !inForeign:
        return nil
      default:
        return tag.end
      }
    }
  }
}
