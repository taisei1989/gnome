import Foundation
import Testing

@testable import GnomeInstall

private func segments(_ text: String) -> [TOMLSegment] { TOMLLite.segments(of: Array(text.utf8)) }

private func entry(_ text: String) throws -> [String: Any]? {
  guard let value = try TOMLLite.entry(of: segments(text)) else { return nil }
  return jsonObject(JSONText.compact(value))
}

@Suite("TOMLLite: table slices")
struct TOMLSegmentTests {
  @Test func slicesAreTheExactBytesOfTheOriginalFile() {
    let text = "a = 1  # top\n\n[one]\nb = 2\n\n[[two]]\nc = 3\n[two.sub]\nd = 4"
    let parts = segments(text)
    #expect(parts.map(\.name) == ["(top level)", "[one]", "[[two]]", "[two.sub]"])
    #expect(parts.map { String(decoding: $0.bytes, as: UTF8.self) }.joined() == text)
    #expect(parts[2].isArrayTable)
  }

  @Test func aHeaderLookalikeInsideAStringOrAnArrayDoesNotStartATable() {
    let text = """
      [real]
      s = \"\"\"
      [fake-in-basic]
      \"\"\"
      l = '''
      [fake-in-literal]
      '''
      a = [
        "x",
        [1, 2],
      ]
      q = "[not a header]"   # [nor this]
      [second]
      """
    #expect(segments(text).map(\.name) == ["[real]", "[second]"])
  }

  @Test func quotedAndDottedHeadersAreSplitIntoPathParts() {
    let parts = segments("[a.\"b.c\".'d']\nx = 1\n[ spaced . out ]\ny = 2\n")
    #expect(parts.map(\.path) == [["a", "b.c", "d"], ["spaced", "out"]])
  }

  @Test func theTaskboardTablesAreSeparatedFromTheRest() {
    let parts = segments(
      "[x]\n[mcp_servers.taskboard]\nk = 1\n[mcp_servers.taskboard.env]\nA = \"b\"\n[mcp_servers.taskboards]\n[mcp_servers.other]\n"
    )
    #expect(TOMLLite.otherSegments(parts).map(\.name) == ["[x]", "[mcp_servers.taskboards]", "[mcp_servers.other]"])
  }

  @Test func trailingBlankLinesDoNotCountAsADifferenceButEverythingElseDoes() {
    let before = segments("[a]\nx = 1\n\n\n[b]\ny = 2\n")
    #expect(TOMLLite.differences(before: before, after: segments("[a]\nx = 1\n[b]\ny = 2")) == [])
    #expect(TOMLLite.differences(before: before, after: segments("[a]\nx   = 1\n[b]\ny = 2\n")) == ["[a] changed"])
    #expect(TOMLLite.differences(before: before, after: segments("[a]\nx = 1\n")) == ["[b] disappeared"])
    #expect(
      TOMLLite.differences(before: before, after: segments("[a]\nx = 1\n[b]\ny = 2\n[c]\n")) == ["[c] appeared"])
    #expect(
      TOMLLite.differences(before: segments("# c1\n[a]\n"), after: segments("# c2\n[a]\n")) == ["(top level) changed"])
  }
}

@Suite("TOMLLite: the taskboard entry")
struct TOMLEntryTests {
  @Test func readsStringsArraysInlineTablesAndComments() throws {
    let parsed = try entry(
      """
      [mcp_servers.taskboard]  # the server
      command = "/a b/node"
      args = [
        "one",  # first
        'two\\raw',
        \"\"\"three
      line\"\"\",
      ]
      env = { A = "1", "B.C" = '2', n = 3, ok = true }
      startup_timeout_sec = 20
      """)
    #expect(parsed?["command"] as? String == "/a b/node")
    #expect(parsed?["args"] as? [String] == ["one", "two\\raw", "three\nline"])
    let env = parsed?["env"] as? [String: Any]
    #expect(env?["A"] as? String == "1")
    #expect(env?["B.C"] as? String == "2")
    #expect(env?["n"] as? Int == 3)
    #expect(env?["ok"] as? Bool == true)
    #expect(parsed?["startup_timeout_sec"] as? Int == 20)
  }

  @Test func readsSubTablesAndDottedKeys() throws {
    let parsed = try entry(
      """
      [mcp_servers.taskboard]
      command = "x"
      env.FROM_DOTTED = "1"

      [mcp_servers.taskboard.env]
      FROM_TABLE = "2"
      """)
    #expect(parsed?["env"] as? [String: String] == ["FROM_DOTTED": "1", "FROM_TABLE": "2"])
  }

  @Test func escapesInBasicStrings() throws {
    let parsed = try entry("[mcp_servers.taskboard]\ncommand = \"a\\tb\\n\\\"q\\\" \\u00e9 \\\\\"\n")
    #expect(parsed?["command"] as? String == "a\tb\n\"q\" é \\")
  }

  @Test func noTaskboardTableMeansNoEntry() throws {
    #expect(try entry("[mcp_servers.other]\ncommand = \"x\"\n") == nil)
    #expect(try entry("") == nil)
  }

  @Test func anUnparseableTaskboardTableThrowsAndAnUnparseableOtherTableDoesNot() throws {
    #expect(throws: TOMLError.self) { try entry("[mcp_servers.taskboard]\ncommand = [\"x\"\n") }
    #expect(throws: TOMLError.self) { try entry("[mcp_servers.taskboard]\nnot a pair\n") }
    #expect(
      try entry("[other]\nx = = broken {{{\n[mcp_servers.taskboard]\ncommand = \"ok\"\n")?["command"] as? String == "ok"
    )
  }
}
