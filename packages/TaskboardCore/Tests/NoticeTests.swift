import JSCompat
import Testing

@testable import TaskboardCore

private let t0 = Timestamp(epochMilliseconds: 1_767_225_600_000)
private let t1 = Timestamp(epochMilliseconds: 1_767_225_601_000)

@Suite("Notices and config")
struct NoticeTests {
  @Test func validateTrimsAndCountsUTF16Units() throws {
    #expect(try NoticeList.validate("  hi \n") == "hi")
    #expect(throws: TaskboardError.noticeEmpty) { try NoticeList.validate(" \u{FEFF} ") }
    let max300 = JSString(String(repeating: "あ", count: 300))
    #expect(try NoticeList.validate(" " + max300 + " ") == max300)
    #expect(throws: TaskboardError.noticeTooLong) {
      try NoticeList.validate(JSString(String(repeating: "a", count: 301)))
    }
    #expect(throws: TaskboardError.noticeTooLong) {
      try NoticeList.validate(JSString(String(repeating: "😀", count: 151)))
    }  // 302 units
    #expect(try NoticeList.validate(JSString(String(repeating: "😀", count: 150))).length == 300)
  }

  @Test func appendKeepsTheLast50AndTheEntryShape() {
    var list = NoticeList.empty
    for i in 0..<55 { list = list.appending(message: JSString("m\(i)"), id: JSString("n-\(i)"), now: t0).list }
    #expect(list.entries.count == 50)
    #expect(list.entries.first?.id == "n-5" && list.entries.last?.id == "n-54")
    #expect(
      list.encodedForDisk().string.hasPrefix(
        "{\n  \"notifications\": [\n    {\n      \"id\": \"n-5\",\n      \"message\": \"m5\",\n      \"createdAt\": \"2026-01-01T00:00:00.000Z\",\n      \"deliveredAt\": null\n    }"
      ))
  }

  @Test func decodeKeepsForeignFieldsVerbatimAndDropsMalformedEntries() {
    let list = NoticeList.decode(
      #"{"extra":1,"notifications":[{"id":"a","message":"x","foo":[1],"deliveredAt":""},{"id":5,"message":"x"},null,"s",{"id":"b"},{"id":"c","message":"y","deliveredAt":5}]}"#
    )
    #expect(list.entries.map(\.id) == ["a", "c"])
    #expect(list.undelivered.map(\.id) == ["a"])  // "" is falsy, 5 counts as delivered
    #expect(list.encodedForDisk().string.contains("\"foo\": [\n        1\n      ]"))
    #expect(!list.encodedForDisk().string.contains("extra"))
    #expect(NoticeList.decode("{nope") == .empty && NoticeList.decode(#"{"notifications":5}"#) == .empty)
  }

  @Test func markDeliveredOnlyTouchesListedUndeliveredEntries() {
    var list = NoticeList.empty
    list = list.appending(message: "a", id: "1", now: t0).list
    list = list.appending(message: "b", id: "2", now: t0).list
    list = list.markingDelivered(["1"], now: t1)
    list = list.markingDelivered(["1", "2"], now: Timestamp(epochMilliseconds: 1_767_225_700_000))
    #expect(list.entries.map { $0.isDelivered } == [true, true])
    let text = list.encodedForDisk().string
    #expect(text.contains("\"deliveredAt\": \"2026-01-01T00:00:01.000Z\""))  // the first mark stays
    #expect(text.contains("\"deliveredAt\": \"2026-01-01T00:01:40.000Z\""))
  }

  @Test func bodyJoinsAndCutsAt300UnitsWithAnEllipsis() {
    let a = NoticeList.empty.appending(message: "one", id: "1", now: t0).list
    let both = a.appending(message: "two", id: "2", now: t0).list
    #expect(NoticeList.body(both.entries) == "one\ntwo")
    let long = NoticeList.empty.appending(message: JSString(String(repeating: "a", count: 300)), id: "3", now: t0).list
    let body = NoticeList.body(long.appending(message: "b", id: "4", now: t0).list.entries)
    #expect(
      body.length == 300 && body.string.hasSuffix("…")
        && body.slice(0, 299) == JSString(String(repeating: "a", count: 299)))
  }

  @Test func onlyLiteralFalseDisablesTheMCP() {
    for text: JSString? in [
      nil, "", "{nope", "[]", "{}", #"{"mcp":null}"#, #"{"mcp":"off"}"#, #"{"mcp":{}}"#, #"{"mcp":{"enabled":0}}"#,
      #"{"mcp":{"enabled":"false"}}"#, #"{"mcp":{"enabled":null}}"#, "\u{FEFF}{\"mcp\":{\"enabled\":false}}",
    ] {
      #expect(BoardConfig.decode(text).mcpEnabled, "\(text.map(\.string) ?? "nil")")
    }
    #expect(!BoardConfig.decode(#"{"other":1,"mcp":{"enabled":false,"x":2}}"#).mcpEnabled)
    #expect(BoardConfig(mcpEnabled: false).encodedForDisk() == "{\"mcp\":{\"enabled\":false}}\n")  // compact
    #expect(BoardConfig(mcpEnabled: true).encodedForDisk() == "{\"mcp\":{\"enabled\":true}}\n")
  }
}
