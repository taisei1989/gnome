import JSCompat
import Testing

@testable import TaskboardCore

@Suite("Context text")
struct ContextImportTests {
  private func parsed(_ text: String) -> [[String]] {
    ContextText.parse(JSString(text)).map { [$0.key.string, $0.value.string] }
  }

  @Test func aHeadingStartsAnEntryAndItsLinesAreTheValue() {
    #expect(
      parsed("## role\nSolo developer\n\n## focus\nShip the app\nwrite the docs\n") == [
        ["role", "Solo developer"], ["focus", "Ship the app\nwrite the docs"],
      ])
  }

  @Test func oneToThreeHashesAreHeadingsAndFourAreValueText() {
    #expect(parsed("# a\n1\n### b\n2\n#### c\n3") == [["a", "1"], ["b", "2\n#### c\n3"]])
    #expect(parsed("#nospace\nx") == [])
  }

  @Test func textBeforeTheFirstHeadingAndFenceLinesAreIgnored() {
    #expect(parsed("Here is what I know:\n```markdown\n## role\ndev\n```\n") == [["role", "dev"]])
  }

  @Test func emptySectionsAreSkipped() {
    #expect(parsed("## a\n\n## b\n  \n## c\nvalue") == [["c", "value"]])
  }

  @Test func aRepeatedKeyKeepsItsPlaceAndTakesTheLastValue() {
    #expect(parsed("## a\n1\n## b\n2\n## a\n3") == [["a", "3"], ["b", "2"]])
  }

  @Test func windowsLineEndsAndPaddingAreTrimmed() {
    #expect(parsed("## role  \r\n  dev  \r\n\r\n") == [["role", "dev"]])
  }

  @Test func nothingUsableGivesNoPairs() {
    #expect(parsed("") == [])
    #expect(parsed("just a sentence") == [])
  }

  @Test func renderIsTheInverseOfParse() throws {
    var context = UserContext.empty
    for (key, value) in [("role", "dev"), ("focus", "line one\nline two")] {
      context = try context.applying(
        .set(key: JSString(key), value: JSString(value), by: .you), now: "2026-11-30T00:00:00.000Z")
    }
    let text = ContextText.render(context)
    #expect(text.string == "## role\ndev\n\n## focus\nline one\nline two")
    let again = try UserContext.empty.applying(
      .merge(ContextText.parse(text), by: .you), now: "2026-11-30T00:00:00.000Z")
    #expect(
      again.entries.map { [$0.key.value.string, $0.value.string] } == [
        ["role", "dev"], ["focus", "line one\nline two"],
      ])
    #expect(ContextText.render(.empty).isEmpty)
  }
}

@Suite("Context text round trip")
struct ContextTextRoundTripTests {
  private func roundTrip(_ pairs: [(String, String)]) -> [[String]] {
    let text = ContextText.render(pairs.map { (key: JSString($0.0), value: JSString($0.1)) })
    return ContextText.parse(text).map { [$0.key.string, $0.value.string] }
  }

  @Test(arguments: [
    "intro\n## note\nmore",
    "### x\n# y",
    "x\n  ## indented heading",
    "#hashtag stays\n#### four",
    "\\## already escaped\n\\\\# twice",
    "```swift\nlet a = 1\n```",
    "before\n```\nfenced\n```\nafter",
    "```",
  ])
  func aValueSurvivesRenderThenParse(value: String) {
    #expect(
      roundTrip([("a", "first"), ("b", value), ("c", "last")]) == [["a", "first"], ["b", value], ["c", "last"]])
    #expect(roundTrip([("b", value)]) == [["b", value]])
  }

  @Test func aFullyFencedAnswerStillParses() {
    let answer = "```markdown\n## role\ndev\n## focus\n```swift\ncode\n```\nend\n```\n"
    let parsed = ContextText.parse(JSString(answer)).map { [$0.key.string, $0.value.string] }
    #expect(parsed == [["role", "dev"], ["focus", "```swift\ncode\n```\nend"]])
  }

  @Test func aModelsEscapedHeadingLineBecomesValueText() {
    let parsed = ContextText.parse("## a\n\\## not a key\nz").map { [$0.key.string, $0.value.string] }
    #expect(parsed == [["a", "## not a key\nz"]])
  }
}
