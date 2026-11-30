// The reference's link-title functions, ported rule for rule (`core` in conformance/reference/mcp-server.mjs):
// `parseGithubTarget`, `parseSlackTarget`, `notionTitleFromResult`, `slackTitleFromResult` and `cleanSlackText`.
//
// Every regular expression of the reference is hand-matched on UTF-16 units instead of translated to Swift `Regex`:
// JS `\s`, `\w`, `.`, `^`/`$` with the `m` flag, `/i` and the backtracking of `(.+)$` all differ subtly from Swift's.
// The behaviour is pinned by `Tests/Vectors/link-titles.json`, generated from the oracle by
// `conformance/harness/link-vectors.mjs` (and by the `40-core-probe.txt` golden).
//
// MARK: Usage
//
//   // github resolver
//   if let target = LinkTitles.parseGithubTarget(url.href), target.kind != .repo { ... gh api repos/\(owner)/\(repo)/issues/\(n) }
//   // slack connector
//   guard let target = LinkTitles.parseSlackTarget(url.href) else { throw LinkResolveError(code: .unsupported) }
//   let title = LinkTitles.slackTitle(payload: body, content: [])                // "Slackメッセージ" when empty
//   // notion connector
//   let title = LinkTitles.notionTitle(payload: result.structuredContent, content: result.content)

internal import JSCompat

struct GithubTarget: Equatable, Sendable {
  enum Kind: Equatable, Sendable { case repo, issues, pull }
  let owner, repo: JSString
  let kind: Kind
  /// The digits as written (leading zeros kept, no numeric conversion).
  let number: JSString?
}

struct SlackTarget: Equatable, Sendable {
  let channel: JSString
  /// `<first 10 digits>.<last 6 digits>`
  let ts: JSString
}

enum LinkTitles {
  static let slackFallbackTitle: JSString = "Slackメッセージ"

  // MARK: GitHub and Slack URLs

  private static func isRepoCharacter(_ unit: UInt16) -> Bool {
    JSRegexClass.isWord(unit) || unit == 0x2E || unit == 0x2D  // [\w.-]
  }

  /// `parseGithubTarget(url)`: the host (lowercase, ONE leading `www.` removed) is `github.com` and the path is
  /// `^/([\w.-]+)/([\w.-]+)(?:/(issues|pull)/(\d+)(?:/.*)?)?/?$` with owner and repo not all dots. `nil` for anything
  /// else (the reference throws on an unparsable url; stored urls always parse).
  static func parseGithubTarget(_ url: JSString) -> GithubTarget? {
    guard let parsed = JSURL(url) else { return nil }
    var host = parsed.hostname.toLowerCase()
    if host.startsWith("www.") { host = host.slice(4) }
    guard host == "github.com" else { return nil }
    let path = parsed.pathname.units
    guard path.first == 0x2F else { return nil }
    var index = 1
    func segment() -> ArraySlice<UInt16> {
      let start = index
      while index < path.count && isRepoCharacter(path[index]) { index += 1 }
      return path[start..<index]
    }
    let owner = segment()
    guard !owner.isEmpty, index < path.count, path[index] == 0x2F else { return nil }
    index += 1
    let repo = segment()
    guard !repo.isEmpty, !owner.allSatisfy({ $0 == 0x2E }), !repo.allSatisfy({ $0 == 0x2E }) else { return nil }
    let rest = Array(path[index...])
    let ownerText = JSString(units: owner)
    let repoText = JSString(units: repo)
    if rest.isEmpty || rest == [0x2F] {
      return GithubTarget(owner: ownerText, repo: repoText, kind: .repo, number: nil)
    }
    for (word, kind) in [("/issues/", GithubTarget.Kind.issues), ("/pull/", .pull)] where rest.starts(with: word.utf16)
    {
      var position = word.utf16.count
      let digitsStart = position
      while position < rest.count && JSRegexClass.isDigit(rest[position]) { position += 1 }
      guard position > digitsStart, position == rest.count || rest[position] == 0x2F else { return nil }
      return GithubTarget(
        owner: ownerText, repo: repoText, kind: kind, number: JSString(units: rest[digitsStart..<position]))
    }
    return nil
  }

  /// `parseSlackTarget(url)`: the host is NOT checked; the path must be `^/archives/([A-Z0-9]+)/p(\d{16})/?$`.
  static func parseSlackTarget(_ url: JSString) -> SlackTarget? {
    guard let parsed = JSURL(url) else { return nil }
    let path = parsed.pathname.units
    let prefix = Array("/archives/".utf16)
    guard path.starts(with: prefix) else { return nil }
    var index = prefix.count
    let channelStart = index
    while index < path.count && ((path[index] >= 0x41 && path[index] <= 0x5A) || JSRegexClass.isDigit(path[index])) {
      index += 1
    }
    guard index > channelStart, index + 1 < path.count, path[index] == 0x2F, path[index + 1] == 0x70 else { return nil }
    let channel = path[channelStart..<index]
    index += 2
    let digitsStart = index
    while index < path.count && JSRegexClass.isDigit(path[index]) && index - digitsStart < 16 { index += 1 }
    guard index - digitsStart == 16 else { return nil }
    let digits = Array(path[digitsStart..<index])
    guard index == path.count || (path[index] == 0x2F && index + 1 == path.count) else { return nil }
    let ts = JSString(units: digits[0..<10] + [0x2E] + digits[10..<16])
    return SlackTarget(channel: JSString(units: channel), ts: ts)
  }

  // MARK: Notion

  /// `notionTitleFromResult(result)`: `payload.title` when it is a non-blank string; else the first
  /// `"title"\s*:\s*"((?:[^"\\]|\\.)*)"` of the payload (when it is a string) or of the content blocks' texts joined
  /// by `\n`, JSON-unescaped and trimmed. `nil` when there is none or it is blank.
  static func notionTitle(payload: JSONValue?, content: [JSONValue]) -> JSString? {
    if case .object(let object)? = payload, case .string(let title)? = object["title"], !title.trim().isEmpty {
      return title.trim()
    }
    let raw: JSString
    if case .string(let text)? = payload { raw = text } else { raw = joinedText(content) }
    guard let literal = firstTitleLiteral(in: raw) else { return nil }
    guard case .string(let decoded)? = try? JSON.parse("\"" + literal + "\"") else { return nil }
    let title = decoded.trim()
    return title.isEmpty ? nil : title
  }

  /// `(content ?? []).map((b) => b?.text ?? '').join('\n')`
  private static func joinedText(_ content: [JSONValue]) -> JSString {
    content.map { block -> JSString in
      guard let text = block["text"], !text.isNull else { return "" }
      return (try? text.jsToString()) ?? ""
    }.joined(separator: "\n")
  }

  /// The group of the first `"title"\s*:\s*"((?:[^"\\]|\\.)*)"` match: the body of the string literal, undecoded.
  private static func firstTitleLiteral(in text: JSString) -> JSString? {
    let units = text.units
    let needle = Array("\"title\"".utf16)
    var start = 0
    while start + needle.count <= units.count {
      defer { start += 1 }
      guard units[start..<start + needle.count].elementsEqual(needle) else { continue }
      var index = start + needle.count
      while index < units.count && JSRegexClass.isSpace(units[index]) { index += 1 }
      guard index < units.count, units[index] == 0x3A else { continue }
      index += 1
      while index < units.count && JSRegexClass.isSpace(units[index]) { index += 1 }
      guard index < units.count, units[index] == 0x22 else { continue }
      index += 1
      let bodyStart = index
      while index < units.count {
        let unit = units[index]
        if unit == 0x22 { return JSString(units: units[bodyStart..<index]) }
        if unit == 0x5C {  // `\\.`: the dot does not match a line terminator
          guard index + 1 < units.count, !JS.isLineTerminator(units[index + 1]) else { break }
          index += 2
        } else {
          index += 1
        }
      }
    }
    return nil
  }

  // MARK: Slack

  /// `slackTitleFromResult(result)`: the first message's text (`payload.messages[0].text`, or `payload[0].text`), else
  /// the text recovered from the string form of the result; `cleanSlackText`; empty gives "Slackメッセージ"; more than
  /// 80 code points are cut to 80 plus "…".
  static func slackTitle(payload: JSONValue?, content: [JSONValue]) -> JSString {
    var list: [JSONValue]?
    if case .object(let object)? = payload, case .array(let messages)? = object["messages"] {
      list = messages
    } else if case .array(let items)? = payload {
      list = items
    }
    let text: JSString
    if let first = list?.first, case .string(let direct)? = first["text"] {
      text = direct
    } else {
      text = textFromString(rawText(payload, content))
    }
    let clean = cleanSlackText(text)
    if clean.isEmpty { return slackFallbackTitle }
    return cutToCodePoints(clean, 80)
  }

  /// `Array.from(s).length > 80 ? first 80 code points + '…' : s`
  private static func cutToCodePoints(_ text: JSString, _ limit: Int) -> JSString {
    let units = text.units
    var index = 0
    var count = 0
    while index < units.count {
      if count == limit { return JSString(units: Array(units[0..<index]) + [0x2026]) }
      let unit = units[index]
      if unit >= 0xD800 && unit <= 0xDBFF, index + 1 < units.count, units[index + 1] >= 0xDC00,
        units[index + 1] <= 0xDFFF
      {
        index += 2
      } else {
        index += 1
      }
      count += 1
    }
    return text
  }

  /// `slackRawText(result)`
  private static func rawText(_ payload: JSONValue?, _ content: [JSONValue]) -> JSString {
    if case .string(let text)? = payload { return text }
    if case .object(let object)? = payload, case .string(let messages)? = object["messages"] { return messages }
    return joinedText(content)
  }

  /// `slackTextFromString(raw)`: a `THREAD:` line (minus one trailing `[author]` tag), else the first `>` quote line,
  /// else the first message line.
  static func textFromString(_ raw: JSString) -> JSString {
    let units = raw.units
    for start in lineStarts(units) {
      guard units[start...].starts(with: "THREAD:".utf16) else { continue }
      var index = start + 7
      while index < units.count && (units[index] == 0x20 || units[index] == 0x09) { index += 1 }
      let text = JSString(units: units[index..<lineEnd(units, index)])
      return removingTrailingAuthorTag(text)
    }
    for start in lineStarts(units) {
      guard start < units.count, units[start] == 0x3E else { continue }
      let end = lineEnd(units, start + 1)
      guard end > start + 1 else { continue }
      var from = start + 1
      // `[ \t]?` takes the first space or tab only when a non-empty group remains
      if (units[from] == 0x20 || units[from] == 0x09) && end - from >= 2 { from += 1 }
      return JSString(units: units[from..<end])
    }
    return firstMessageLine(raw)
  }

  /// Indexes where `^` matches with the `m` flag: 0 and every position after a line terminator (including the end).
  private static func lineStarts(_ units: [UInt16]) -> [Int] {
    var starts = [0]
    for (index, unit) in units.enumerated() where JS.isLineTerminator(unit) { starts.append(index + 1) }
    return starts
  }

  /// Where `.*` from `index` stops: the next line terminator or the end.
  private static func lineEnd(_ units: [UInt16], _ index: Int) -> Int {
    var end = index
    while end < units.count && !JS.isLineTerminator(units[end]) { end += 1 }
    return end
  }

  /// `.replace(/\s*\[[^[\]\n]*\]\s*$/, '')`
  private static func removingTrailingAuthorTag(_ text: JSString) -> JSString {
    let units = text.units
    var end = units.count
    while end > 0 && JSRegexClass.isSpace(units[end - 1]) { end -= 1 }
    guard end > 0, units[end - 1] == 0x5D else { return text }
    var open = end - 2
    while open >= 0 && units[open] != 0x5B && units[open] != 0x5D && units[open] != 0x0A { open -= 1 }
    guard open >= 0, units[open] == 0x5B else { return text }
    var start = open
    while start > 0 && JSRegexClass.isSpace(units[start - 1]) { start -= 1 }
    return JSString(units: units[0..<start])
  }

  /// `firstSlackMessageLine(raw)`
  private static func firstMessageLine(_ raw: JSString) -> JSString {
    if let labeled = labeledMessage(raw.units) { return labeled }
    for line in raw.split("\n").map({ $0.trim() }) where !line.isEmpty && !isMetaLine(line.units) {
      return removingTimePrefix(line)
    }
    return ""
  }

  /// `/^\s*(?:message|text)\s*:\s*(.+)$/im`: the group of the first match, with the `(.+)` backtracking over a blank
  /// remainder like the engine does.
  private static func labeledMessage(_ units: [UInt16]) -> JSString? {
    for start in lineStarts(units) {
      var index = start
      while index < units.count && JSRegexClass.isSpace(units[index]) { index += 1 }
      var keywordEnd: Int?
      for keyword in ["message", "text"] where matches(units, at: index, keyword) {
        keywordEnd = index + keyword.utf16.count
        break
      }
      guard var cursor = keywordEnd else { continue }
      while cursor < units.count && JSRegexClass.isSpace(units[cursor]) { cursor += 1 }
      guard cursor < units.count, units[cursor] == 0x3A else { continue }
      cursor += 1
      let afterColon = cursor
      while cursor < units.count && JSRegexClass.isSpace(units[cursor]) { cursor += 1 }
      if cursor < units.count {
        return JSString(units: units[cursor..<lineEnd(units, cursor)])
      }
      // Only whitespace to the end: `\s*` gives characters back until `.+` can match one that is not a terminator.
      var back = units.count - 1
      while back >= afterColon && JS.isLineTerminator(units[back]) { back -= 1 }
      if back >= afterColon { return JSString(units: units[back..<lineEnd(units, back)]) }
    }
    return nil
  }

  /// `.replace(/^\[[^\]]{4,40}\]\s*/, '')`
  private static func removingTimePrefix(_ line: JSString) -> JSString {
    let units = line.units
    guard units.first == 0x5B, let close = units.firstIndex(of: 0x5D) else { return line }
    let length = close - 1
    guard (4...40).contains(length) else { return line }
    var end = close + 1
    while end < units.count && JSRegexClass.isSpace(units[end]) { end += 1 }
    return JSString(units: units[end...])
  }

  private static func matches(_ units: [UInt16], at index: Int, _ literal: String) -> Bool {
    let needle = Array(literal.utf16)
    guard index + needle.count <= units.count else { return false }
    for offset in 0..<needle.count where JS.foldASCII(units[index + offset]) != needle[offset] { return false }
    return true
  }

  private static let metaKeywords = [
    "thread", "message", "messages", "channel", "participant", "participants", "reply count", "reply_count", "replies",
    "ts", "timestamp", "time", "date", "user", "from", "author", "reaction", "reactions", "permalink", "parent",
    "next cursor", "next_cursor", "cursor",
  ]

  /// `SLACK_META_LINE` on one trimmed line (case-insensitive):
  ///  `^\s*(?:#{1,6}\s|={3,}|-{3,}|\*{3,})`
  ///  `^\s*[-*_#=\s]*(?:thread|messages?|channel|participants?|reply[ _]count|replies|ts|timestamp|time|date|user|from|`
  ///  `author|reactions?|permalink|parent|next[ _]cursor|cursor)\s*[:=]`
  ///  `^\s*\(?\d+ (?:repl(?:y|ies)|messages?)\)?\s*$`
  static func isMetaLine(_ line: [UInt16]) -> Bool {
    var start = 0
    while start < line.count && JSRegexClass.isSpace(line[start]) { start += 1 }
    // 1. markdown header or a rule
    var run = start
    while run < line.count && line[run] == 0x23 { run += 1 }
    if (1...6).contains(run - start), run < line.count, JSRegexClass.isSpace(line[run]) { return true }
    for mark in [UInt16(0x3D), 0x2D, 0x2A]
    where start + 3 <= line.count && line[start..<start + 3].allSatisfy({ $0 == mark }) {
      return true
    }
    // 2. `key:` / `key=`
    var key = start
    while key < line.count && ("-*_#=".utf16.contains(line[key]) || JSRegexClass.isSpace(line[key])) { key += 1 }
    for word in metaKeywords where matches(line, at: key, word) {
      var after = key + word.utf16.count
      while after < line.count && JSRegexClass.isSpace(line[after]) { after += 1 }
      if after < line.count, line[after] == 0x3A || line[after] == 0x3D { return true }
    }
    // 3. `(3 replies)`
    var index = start
    if index < line.count, line[index] == 0x28 { index += 1 }
    let digitsStart = index
    while index < line.count && JSRegexClass.isDigit(line[index]) { index += 1 }
    if index > digitsStart, index < line.count, line[index] == 0x20 {
      for word in ["reply", "replies", "message", "messages"] where matches(line, at: index + 1, word) {
        var after = index + 1 + word.utf16.count
        if after < line.count, line[after] == 0x29 { after += 1 }
        while after < line.count && JSRegexClass.isSpace(line[after]) { after += 1 }
        if after == line.count { return true }
      }
    }
    return false
  }

  // MARK: cleanSlackText

  /// `cleanSlackText(s)`, in order: `<@U..|name>` -> `@name` / `<@U..>` -> `@user`; `<#C..|chan>` -> `#chan`;
  /// `<!word|label>` -> `@label`, `<!here>` -> `@here` (`\w+` keywords only); `<https:..|text>` -> `text`;
  /// `<https:..>` -> the url; whitespace runs collapse to one space; trim.
  static func cleanSlackText(_ text: JSString) -> JSString {
    var units = text.units
    units = replaceAll(units, mention)
    units = replaceAll(units, channel)
    units = replaceAll(units, special)
    units = replaceAll(units, labeledLink)
    units = replaceAll(units, bareLink)
    return JS.collapseWhitespace(JSString(units: units)).trim()
  }

  private typealias Matcher = (_ units: [UInt16], _ index: Int) -> (end: Int, replacement: [UInt16])?

  /// `s.replace(/…/g, …)`: matches are found left to right; no match at a position advances by one unit.
  private static func replaceAll(_ units: [UInt16], _ match: Matcher) -> [UInt16] {
    var out: [UInt16] = []
    out.reserveCapacity(units.count)
    var index = 0
    while index < units.count {
      if units[index] == 0x3C, let found = match(units, index) {
        out.append(contentsOf: found.replacement)
        index = found.end
      } else {
        out.append(units[index])
        index += 1
      }
    }
    return out
  }

  /// Advances over units that are not any of `stops`.
  private static func skip(_ units: [UInt16], from index: Int, until stops: [UInt16]) -> Int {
    var end = index
    while end < units.count && !stops.contains(units[end]) { end += 1 }
    return end
  }

  /// `<@[^>|]+(?:\|([^>]+))?>` -> `@${n ?? 'user'}`
  private static func mention(_ units: [UInt16], _ index: Int) -> (end: Int, replacement: [UInt16])? {
    guard index + 1 < units.count, units[index + 1] == 0x40 else { return nil }
    let idEnd = skip(units, from: index + 2, until: [0x3E, 0x7C])
    guard idEnd > index + 2, idEnd < units.count else { return nil }
    if units[idEnd] == 0x3E { return (idEnd + 1, Array("@user".utf16)) }
    let nameEnd = skip(units, from: idEnd + 1, until: [0x3E])
    guard nameEnd > idEnd + 1, nameEnd < units.count else { return nil }
    return (nameEnd + 1, [0x40] + units[(idEnd + 1)..<nameEnd])
  }

  /// `<#[^>|]+\|([^>]+)>` -> `#$1`
  private static func channel(_ units: [UInt16], _ index: Int) -> (end: Int, replacement: [UInt16])? {
    guard index + 1 < units.count, units[index + 1] == 0x23 else { return nil }
    let idEnd = skip(units, from: index + 2, until: [0x3E, 0x7C])
    guard idEnd > index + 2, idEnd < units.count, units[idEnd] == 0x7C else { return nil }
    let nameEnd = skip(units, from: idEnd + 1, until: [0x3E])
    guard nameEnd > idEnd + 1, nameEnd < units.count else { return nil }
    return (nameEnd + 1, [0x23] + units[(idEnd + 1)..<nameEnd])
  }

  /// `<!(\w+)(?:\|([^>]+))?>` -> `@${l ?? k}`
  private static func special(_ units: [UInt16], _ index: Int) -> (end: Int, replacement: [UInt16])? {
    guard index + 1 < units.count, units[index + 1] == 0x21 else { return nil }
    var wordEnd = index + 2
    while wordEnd < units.count && JSRegexClass.isWord(units[wordEnd]) { wordEnd += 1 }
    guard wordEnd > index + 2, wordEnd < units.count else { return nil }
    if units[wordEnd] == 0x3E { return (wordEnd + 1, [0x40] + units[(index + 2)..<wordEnd]) }
    guard units[wordEnd] == 0x7C else { return nil }
    let labelEnd = skip(units, from: wordEnd + 1, until: [0x3E])
    guard labelEnd > wordEnd + 1, labelEnd < units.count else { return nil }
    return (labelEnd + 1, [0x40] + units[(wordEnd + 1)..<labelEnd])
  }

  /// `https?:` after the `<` at `index`; the position after the colon.
  private static func schemeEnd(_ units: [UInt16], _ index: Int) -> Int? {
    guard units[(index + 1)...].starts(with: "http".utf16) else { return nil }
    var position = index + 5
    if position < units.count, units[position] == 0x73 { position += 1 }
    guard position < units.count, units[position] == 0x3A else { return nil }
    return position + 1
  }

  /// `<(https?:[^>|]+)\|([^>]+)>` -> `$2`
  private static func labeledLink(_ units: [UInt16], _ index: Int) -> (end: Int, replacement: [UInt16])? {
    guard let afterScheme = schemeEnd(units, index) else { return nil }
    let urlEnd = skip(units, from: afterScheme, until: [0x3E, 0x7C])
    guard urlEnd > afterScheme, urlEnd < units.count, units[urlEnd] == 0x7C else { return nil }
    let textEnd = skip(units, from: urlEnd + 1, until: [0x3E])
    guard textEnd > urlEnd + 1, textEnd < units.count else { return nil }
    return (textEnd + 1, Array(units[(urlEnd + 1)..<textEnd]))
  }

  /// `<(https?:[^>]+)>` -> `$1`
  private static func bareLink(_ units: [UInt16], _ index: Int) -> (end: Int, replacement: [UInt16])? {
    guard let afterScheme = schemeEnd(units, index) else { return nil }
    let end = skip(units, from: afterScheme, until: [0x3E])
    guard end > afterScheme, end < units.count else { return nil }
    return (end + 1, Array(units[(index + 1)..<end]))
  }
}
