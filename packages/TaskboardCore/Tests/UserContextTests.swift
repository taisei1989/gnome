import JSCompat
import Testing

@testable import TaskboardCore

private let t0: JSString = "2026-11-30T21:04:00.000Z"
private let t1: JSString = "2026-11-30T22:30:00.000Z"
private let t2: JSString = "2026-12-01T08:00:00.000Z"

private func text(_ character: Character, _ count: Int) -> JSString {
  JSString(String(repeating: character, count: count))
}

private func applying(
  _ change: ContextChange, to context: UserContext = .empty, at now: JSString = t0
) throws(TaskboardError) -> UserContext {
  try context.applying(change, now: now)
}

/// A context built from `.set`s, so the fixtures go through the same door as production writes.
private func context(_ pairs: [(String, String)], at now: JSString = t0, by author: ContextAuthor = .you) throws
  -> UserContext
{
  var context = UserContext.empty
  for (key, value) in pairs {
    context = try context.applying(.set(key: JSString(key), value: JSString(value), by: author), now: now)
  }
  return context
}

private func pair(_ key: JSString, _ value: JSString) -> (key: JSString, value: JSString) { (key: key, value: value) }

private func readable(_ file: ContextFile) throws -> UserContext {
  guard case .ok(let context) = file else { throw Unreadable(file: file) }
  return context
}

private struct Unreadable: Error { let file: ContextFile }

private func keys(_ context: UserContext) -> [String] { context.entries.map { $0.key.value.string } }
private func values(_ context: UserContext) -> [String] { context.entries.map { $0.value.string } }

private func key(_ raw: String) throws -> ContextKey { try ContextKey(parsing: JSString(raw)) }

@Suite("Context keys")
struct ContextKeyTests {
  @Test func aKeyIsTrimmedAndHasOneToFortyCharacters() throws {
    #expect(try key("  role \n").value == "role")
    #expect(try ContextKey(parsing: text("k", 40)).value == text("k", 40))
    #expect(throws: TaskboardError.contextKeyInvalid) { try ContextKey(parsing: text("k", 41)) }
    #expect(throws: TaskboardError.contextKeyInvalid) { try ContextKey(parsing: "") }
    #expect(throws: TaskboardError.contextKeyInvalid) { try ContextKey(parsing: " \t\u{2028} ") }
  }

  @Test func theLimitCountsUTF16UnitsLikeEveryOtherLimit() throws {
    #expect(try ContextKey(parsing: text("😀", 20)).value.length == 40)
    #expect(throws: TaskboardError.contextKeyInvalid) { try ContextKey(parsing: text("😀", 21)) }
  }

  @Test(arguments: ["a\nb", "a\rb", "a\r\nb", "a\u{2028}b", "a\u{2029}b"])
  func aLineBreakInsideIsRejected(raw: String) {
    #expect(throws: TaskboardError.contextKeyInvalid) { try ContextKey(parsing: JSString(raw)) }
  }

  @Test func lineBreaksAroundTheKeyAreTrimmedNotRejected() throws {
    #expect(try key("\n\u{2028}role\r\u{2029}").value == "role")
  }

  @Test func theChangesValidateTheKeyEvenWhenTheyWouldRemoveOrNotFindIt() {
    #expect(throws: TaskboardError.contextKeyInvalid) { try applying(.set(key: "a\nb", value: "x", by: .you)) }
    #expect(throws: TaskboardError.contextKeyInvalid) { try applying(.set(key: "a\nb", value: "", by: .you)) }
    #expect(throws: TaskboardError.contextKeyInvalid) { try applying(.remove(key: "")) }
    #expect(throws: TaskboardError.contextKeyInvalid) {
      try applying(.merge([pair(text("k", 41), "x")], by: .you))
    }
  }

  @Test func keysDifferingOnlyInCaseAreDifferentKeys() throws {
    let result = try context([("Role", "a"), ("role", "b")])
    #expect(keys(result) == ["Role", "role"])
  }
}

@Suite("Applying a change")
struct ContextApplyTests {
  @Test func setAppendsNewKeysInInsertionOrder() throws {
    let result = try context([("role", "engineer"), ("focus", "gnome"), ("status", "busy")])
    #expect(keys(result) == ["role", "focus", "status"])
    #expect(values(result) == ["engineer", "gnome", "busy"])
  }

  @Test func updatingAKeyKeepsItsPositionAndTakesTheNewValueTimeAndAuthor() throws {
    let before = try context([("role", "engineer"), ("focus", "gnome"), ("status", "busy")], at: t0)
    let after = try applying(
      .set(key: "focus", value: "context", by: .agent(name: "claude-code")), to: before, at: t1)
    #expect(keys(after) == ["role", "focus", "status"])
    let focus = try #require(after[key("focus")])
    #expect(focus.value == "context" && focus.updatedAt == t1 && focus.by == .agent(name: "claude-code"))
    let role = try #require(after[key("role")])
    #expect(role.updatedAt == t0 && role.by == .you)  // the neighbours are untouched
  }

  @Test func theKeyIsLookedUpAfterTrimmingSoARepeatedSetUpdatesInsteadOfDuplicating() throws {
    let result = try context([("role", "a"), ("  role\n", "b")])
    #expect(keys(result) == ["role"] && values(result) == ["b"])
  }

  @Test func theValueIsTrimmedAtItsEndsAndKeepsInnerLineBreaks() throws {
    let result = try applying(.set(key: "notes", value: "\n  line one\nline two \u{3000}\n", by: .you))
    #expect(try #require(result[key("notes")]).value == "line one\nline two")
  }

  @Test(arguments: ["", "   ", "\n\t \u{2028}"])
  func anEmptyValueRemovesTheKeyAndKeepsTheOrderOfTheRest(blank: String) throws {
    let before = try context([("a", "1"), ("b", "2"), ("c", "3")])
    let after = try applying(.set(key: "b", value: JSString(blank), by: .you), to: before)
    #expect(keys(after) == ["a", "c"])
    #expect(try applying(.set(key: "zzz", value: JSString(blank), by: .you), to: before) == before)  // nothing there
  }

  @Test func removeDeletesAKeyAndAMissingKeyIsNotAnError() throws {
    let before = try context([("a", "1"), ("b", "2")])
    #expect(keys(try applying(.remove(key: " a "), to: before)) == ["b"])
    #expect(try applying(.remove(key: "nope"), to: before) == before)
    #expect(try applying(.remove(key: "a"), to: .empty) == .empty)
  }

  @Test func settingTheSameValueAgainChangesNothingNotEvenTheAuthor() throws {
    let before = try context([("status", "busy"), ("focus", "gnome")], at: t0, by: .you)
    let after = try applying(.set(key: "status", value: "busy", by: .agent(name: "codex")), to: before, at: t1)
    #expect(after == before)
    let entry = try #require(after[key("status")])
    #expect(entry.updatedAt == t0 && entry.by == .you)
    #expect(after.updatedAt == t0)
  }

  @Test func theSameValueIsComparedAfterTrimmingBothEnds() throws {
    let before = try context([("status", "busy\nuntil friday")], at: t0, by: .you)
    let after = try applying(
      .set(key: " status ", value: "\n busy\nuntil friday \u{3000}", by: .agent(name: "codex")), to: before, at: t1)
    #expect(after == before)
  }

  @Test func aDifferentValueStillTakesTheNewTimeAndAuthor() throws {
    let before = try context([("status", "busy")], at: t0, by: .you)
    let after = try applying(.set(key: "status", value: "free", by: .agent(name: "codex")), to: before, at: t1)
    let entry = try #require(after[key("status")])
    #expect(entry.updatedAt == t1 && entry.by == .agent(name: "codex"))
  }

  @Test func theSameValueInAnotherCaseIsADifferentValue() throws {
    let before = try context([("status", "busy")], at: t0, by: .you)
    let after = try applying(.set(key: "status", value: "Busy", by: .agent(name: "codex")), to: before, at: t1)
    #expect(try #require(after[key("status")]).by == .agent(name: "codex"))
  }

  @Test func aChangeNeverMutatesTheContextItWasAppliedTo() throws {
    let before = try context([("a", "1")])
    _ = try applying(.set(key: "b", value: "2", by: .you), to: before)
    #expect(keys(before) == ["a"])
  }
}

@Suite("Merging an import")
struct ContextMergeTests {
  @Test func eachPairIsUpsertedInOrderAndUnmentionedKeysAreKept() throws {
    let before = try context([("role", "engineer"), ("focus", "gnome"), ("keep", "me")], at: t0)
    let after = try applying(
      .merge(
        [(key: "focus", value: "context"), (key: "status", value: "busy"), (key: "goal", value: "ship")], by: .you),
      to: before, at: t1)
    #expect(keys(after) == ["role", "focus", "keep", "status", "goal"])
    #expect(values(after) == ["engineer", "context", "me", "busy", "ship"])
    #expect(try #require(after[key("keep")]).updatedAt == t0)
    #expect(try #require(after[key("focus")]).updatedAt == t1)
    #expect(try #require(after[key("status")]).updatedAt == t1)
  }

  @Test func anEntryWhoseValueIsUnchangedKeepsItsTimeAndAuthor() throws {
    let before = try context([("role", "engineer"), ("focus", "gnome")], at: t0, by: .agent(name: "claude-code"))
    let after = try applying(
      .merge([(key: "role", value: "  engineer\n"), (key: "focus", value: "new")], by: .you), to: before, at: t1)
    let role = try #require(after[key("role")])
    #expect(role.updatedAt == t0 && role.by == .agent(name: "claude-code"))  // trimmed, then equal: untouched
    let focus = try #require(after[key("focus")])
    #expect(focus.updatedAt == t1 && focus.by == .you)
  }

  @Test func importingTheSamePairsTwiceChangesNothingTheSecondTime() throws {
    let pairs: [(key: JSString, value: JSString)] = [(key: "role", value: "engineer"), (key: "focus", value: "gnome")]
    let once = try applying(.merge(pairs, by: .you), at: t0)
    #expect(try applying(.merge(pairs, by: .you), to: once, at: t2) == once)
  }

  @Test func anEmptyValueRemovesLikeSet() throws {
    let before = try context([("a", "1"), ("b", "2")])
    let after = try applying(.merge([(key: "a", value: ""), (key: "c", value: "3")], by: .you), to: before)
    #expect(keys(after) == ["b", "c"])
  }

  @Test func aKeyRepeatedInOnePasteEndsWithTheLastValue() throws {
    let after = try applying(
      .merge([(key: "a", value: "1"), (key: "b", value: "2"), (key: "a", value: "3")], by: .you))
    #expect(keys(after) == ["a", "b"] && values(after) == ["3", "2"])
  }

  @Test func oneInvalidPairFailsTheWholeImport() throws {
    let before = try context([("a", "1")])
    #expect(throws: TaskboardError.contextKeyInvalid) {
      try applying(.merge([(key: "b", value: "2"), (key: "bad\nkey", value: "3")], by: .you), to: before)
    }
    #expect(throws: TaskboardError.contextValueTooLong) {
      try applying(.merge([pair("b", "2"), pair("c", text("v", 2001))], by: .you), to: before)
    }
  }
}

@Suite("Context limits")
struct ContextLimitTests {
  @Test func aValueHasAtMost2000CharactersAfterTrimming() throws {
    let exact = try applying(.set(key: "a", value: text("v", 2000), by: .you))
    #expect(try #require(exact[key("a")]).value.length == 2000)
    #expect(throws: TaskboardError.contextValueTooLong) {
      try applying(.set(key: "a", value: text("v", 2001), by: .you))
    }
    let padded = try applying(.set(key: "a", value: "  " + text("v", 2000) + "\n", by: .you))
    #expect(try #require(padded[key("a")]).value.length == 2000)  // the limit is on what is kept
    #expect(throws: TaskboardError.contextValueTooLong) {
      try applying(.set(key: "a", value: text("😀", 1001), by: .you))  // 2002 UTF-16 units
    }
  }

  @Test func aContextHasAtMost40Keys() throws {
    let full = try context((0..<40).map { ("k\($0)", "v") })
    #expect(full.entries.count == 40)
    #expect(throws: TaskboardError.contextFull) { try applying(.set(key: "one more", value: "v", by: .you), to: full) }
    #expect(try applying(.set(key: "k7", value: "changed", by: .you), to: full).entries.count == 40)
    #expect(try applying(.remove(key: "k7"), to: full).entries.count == 39)
  }

  @Test func theValuesTotalAtMost8000Characters() throws {
    let full = try context((0..<4).map { ("k\($0)", String(repeating: "v", count: 2000)) })
    #expect(throws: TaskboardError.contextTooLarge) { try applying(.set(key: "k4", value: "v", by: .you), to: full) }
    let smaller = try applying(.set(key: "k0", value: "short", by: .you), to: full)
    #expect(try applying(.set(key: "k4", value: text("v", 1995), by: .you), to: smaller).entries.count == 5)
    #expect(throws: TaskboardError.contextTooLarge) {
      try applying(.set(key: "k4", value: text("v", 1996), by: .you), to: smaller)
    }
  }

  @Test func theLimitsApplyToTheResultOfAMergeNotToItsSteps() throws {
    let full = try context((0..<40).map { ("k\($0)", "v") })
    // 41 keys part-way through, 40 at the end
    let swapped = try applying(.merge([(key: "new", value: "v"), (key: "k0", value: "")], by: .you), to: full)
    #expect(swapped.entries.count == 40 && keys(swapped).last == "new")
    #expect(throws: TaskboardError.contextFull) {
      try applying(
        .merge([(key: "new", value: "v"), (key: "other", value: "v"), (key: "k0", value: "")], by: .you), to: full)
    }
    let heavy = try context((0..<4).map { ("k\($0)", String(repeating: "v", count: 2000)) })
    let rewritten = try applying(
      .merge([pair("k4", text("v", 2000)), pair("k0", "")], by: .you), to: heavy)
    #expect(rewritten.entries.count == 4)
  }

  @Test func theErrorsNameTheirLimitInPlainEnglish() {
    #expect(TaskboardError.contextKeyInvalid.message == "Context key must be 1-40 characters with no line breaks")
    #expect(TaskboardError.contextValueTooLong.message == "Context value must be at most 2000 characters")
    #expect(TaskboardError.contextFull.message == "Context is full: at most 40 keys")
    #expect(TaskboardError.contextTooLarge.message == "Context is too large: values total at most 8000 characters")
    #expect(TaskboardError.contextCorrupt.message == "context.json is not valid; fix or delete it")
  }
}

@Suite("Authors")
struct ContextAuthorTests {
  @Test(arguments: [
    (ContextAuthor.you, "you"), (.agent(name: "claude-code"), "agent:claude-code"), (.agent(name: ""), "agent"),
    (.agent(name: "a:b"), "agent:a:b"), (.agent(name: "you"), "agent:you"),
  ])
  func anAuthorSurvivesTheRoundTripThroughItsPersistedText(author: ContextAuthor, persisted: String) {
    #expect(author.persisted == JSString(persisted))
    #expect(ContextAuthor(persisted: JSString(persisted)) == author)
  }

  @Test(arguments: [("bob", "bob"), ("", ""), ("agent:", ""), ("You", "You"), ("agent", "")])
  func textThatIsNotAKnownSpellingIsAnAgentAndNeverAFailure(persisted: String, name: String) {
    #expect(ContextAuthor(persisted: JSString(persisted)) == .agent(name: JSString(name)))
  }

  @Test func anUnknownAuthorInAFileDoesNotMakeTheFileCorrupt() throws {
    let file = ContextFile.decode(
      #"{"version":1,"entries":[{"key":"a","value":"1","updatedAt":"2026-11-30T21:04:00.000Z","by":"mystery"}]}"#)
    let context = try readable(file)
    #expect(try #require(context[key("a")]).by == .agent(name: "mystery"))
  }
}

@Suite("Latest change")
struct ContextUpdatedAtTests {
  @Test func anEmptyContextHasNoUpdatedAt() {
    #expect(UserContext.empty.updatedAt == nil)
  }

  @Test func updatedAtIsTheLatestEntryNotTheLatestInOrder() throws {
    var context = try applying(.set(key: "a", value: "1", by: .you), at: t1)
    context = try applying(.set(key: "b", value: "2", by: .you), to: context, at: t0)
    #expect(keys(context) == ["a", "b"] && context.updatedAt == t1)
    context = try applying(.set(key: "b", value: "3", by: .you), to: context, at: t2)
    #expect(context.updatedAt == t2)
    context = try applying(.remove(key: "b"), to: context)
    #expect(context.updatedAt == t1)  // what is left is what counts
  }
}

@Suite("context.json codec")
struct ContextCodecTests {
  private static let ok =
    #"{"version":1,"entries":[{"key":"a","value":"1","updatedAt":"2026-11-30T21:04:00.000Z","by":"you"}]}"#

  @Test func theFileIsPrettyJSONWithTheEntryFieldsInOrderAndATrailingNewline() throws {
    let context = try context([("role", "engineer")], at: t0)
      .applying(.set(key: "status", value: "line one\nline \"two\"", by: .agent(name: "claude-code")), now: t1)
    #expect(
      context.encodedForDisk() == """
        {
          "version": 1,
          "entries": [
            {
              "key": "role",
              "value": "engineer",
              "updatedAt": "2026-11-30T21:04:00.000Z",
              "by": "you"
            },
            {
              "key": "status",
              "value": "line one\\nline \\"two\\"",
              "updatedAt": "2026-11-30T22:30:00.000Z",
              "by": "agent:claude-code"
            }
          ]
        }

        """)
    #expect(UserContext.empty.encodedForDisk() == "{\n  \"version\": 1,\n  \"entries\": []\n}\n")
  }

  @Test func whatIsEncodedDecodesToTheSameContextInTheSameOrder() throws {
    var original = try context([("役割", "エンジニア\n二行目"), ("emoji 😀", "a \u{2028} b"), ("quote\"s", "back\\slash")])
    original = try original.applying(.set(key: "agent", value: "x", by: .agent(name: "")), now: t1)
    original = try original.applying(.set(key: "named", value: "y", by: .agent(name: "codex")), now: t2)
    #expect(ContextFile.decode(original.encodedForDisk()) == .ok(original))
    #expect(ContextFile.decode(UserContext.empty.encodedForDisk()) == .ok(.empty))
  }

  @Test func noTextIsMissingAndBlankTextIsAnEmptyContext() {
    #expect(ContextFile.decode(nil) == .missing)
    #expect(ContextFile.decode("") == .ok(.empty))
    #expect(ContextFile.decode(" \n\t ") == .ok(.empty))
  }

  @Test func aHandWrittenFileIsReadAsWrittenAndUnknownFieldsAreIgnored() throws {
    let file = ContextFile.decode(
      #"{"extra":true,"version":1,"entries":[{"key":" role ","value":"x","updatedAt":"2026-11-30T21:04:00.000Z","by":"you","note":1}]}"#
    )
    let context = try readable(file)
    #expect(keys(context) == ["role"])
  }

  @Test(arguments: [
    "{nope", "[]", "5", "null", "{}", #"{"entries":[]}"#, #"{"version":2,"entries":[]}"#,
    #"{"version":"1","entries":[]}"#,
    #"{"version":1}"#, #"{"version":1,"entries":{}}"#, #"{"version":1,"entries":[5]}"#,
    #"{"version":1,"entries":[{"value":"1","updatedAt":"x","by":"you"}]}"#,
    #"{"version":1,"entries":[{"key":"a","updatedAt":"x","by":"you"}]}"#,
    #"{"version":1,"entries":[{"key":"a","value":"1","by":"you"}]}"#,
    #"{"version":1,"entries":[{"key":"a","value":"1","updatedAt":"x"}]}"#,
    #"{"version":1,"entries":[{"key":"a","value":1,"updatedAt":"x","by":"you"}]}"#,
    #"{"version":1,"entries":[{"key":"a","value":"1","updatedAt":"x","by":5}]}"#,
    #"{"version":1,"entries":[{"key":"","value":"1","updatedAt":"x","by":"you"}]}"#,
    #"{"version":1,"entries":[{"key":"a\nb","value":"1","updatedAt":"x","by":"you"}]}"#,
    #"{"version":1,"entries":[{"key":"a","value":"1","updatedAt":"x","by":"you"},{"key":"a","value":"2","updatedAt":"x","by":"you"}]}"#,
    #"{"version":1,"entries":[{"key":"a","value":"1","updatedAt":"x","by":"you"},{"key":" a ","value":"2","updatedAt":"x","by":"you"}]}"#,
    #"{"version":1,"entries":[{"key":"a","value":"","updatedAt":"x","by":"you"}]}"#,
    #"{"version":1,"entries":[{"key":"a","value":"  \n","updatedAt":"x","by":"you"}]}"#,
  ])
  func aFileThatIsNotAValidContextIsCorrupt(raw: String) {
    #expect(ContextFile.decode(JSString(raw)) == .corrupt, "\(raw)")
  }

  @Test func aFileBeyondTheLimitsIsCorruptRatherThanClamped() {
    func file(_ entries: [(String, String)]) -> JSString {
      let items = entries.map { #"{"key":"\#($0.0)","value":"\#($0.1)","updatedAt":"x","by":"you"}"# }
      return JSString(#"{"version":1,"entries":["# + items.joined(separator: ",") + "]}")
    }
    let long = String(repeating: "v", count: 2000)
    #expect(ContextFile.decode(file([("a", long)])) != .corrupt)
    #expect(ContextFile.decode(file([("a", long + "v")])) == .corrupt)
    #expect(ContextFile.decode(file((0..<40).map { ("k\($0)", "v") })) != .corrupt)
    #expect(ContextFile.decode(file((0..<41).map { ("k\($0)", "v") })) == .corrupt)
    #expect(ContextFile.decode(file((0..<4).map { ("k\($0)", long) })) != .corrupt)
    #expect(ContextFile.decode(file((0..<4).map { ("k\($0)", long) } + [("k4", "v")])) == .corrupt)
  }

  @Test func aChangeStartsFromEmptyWhenThereIsNoFileAndRefusesACorruptOne() throws {
    let change = ContextChange.set(key: "a", value: "1", by: .you)
    #expect(keys(try ContextFile.missing.applying(change, now: t0)) == ["a"])
    #expect(keys(try ContextFile.ok(context([("z", "1")])).applying(change, now: t0)) == ["z", "a"])
    #expect(throws: TaskboardError.contextCorrupt) { try ContextFile.corrupt.applying(change, now: t0) }
    #expect(throws: TaskboardError.contextCorrupt) { try ContextFile.corrupt.applying(.remove(key: "a"), now: t0) }
  }
}
