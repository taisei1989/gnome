import JSCompat
import Testing

@testable import TaskboardCore

/// Expectations are the output of the oracle's `core.descriptionLines` / `toggleChecklistItem` for the same input
/// (`conformance/goldens/40-core-probe.txt`, section "descriptionLines / checklistProgress / toggleChecklistItem").
@Suite("Checklist (descriptionLines, progress, toggle)")
struct ChecklistTests {
  /// `t<line>:<text>` for text, `x<line>/<indent>:<text>` for a checked task, `o<line>/<indent>:<text>` for an open one.
  private func render(_ description: JSString) -> [String] {
    descriptionLines(description).map { line in
      switch line {
      case .text(let n, let text): "t\(n):\(text.string)"
      case .task(let n, let indent, let checked, let text): "\(checked ? "x" : "o")\(n)/\(indent):\(text.string)"
      }
    }
  }

  @Test func basicMarkersAndNumbers() {
    let lines = render(
      "- [ ] a\n- [x] b\n- [X] c\n* [ ] d\n+ [x] e\n1. [ ] f\n2) [x] g\n123456789. [ ] nine\n1234567890. [ ] ten")
    #expect(
      lines == [
        "o0/0:a", "x1/0:b", "x2/0:c", "o3/0:d", "x4/0:e", "o5/0:f", "x6/0:g", "o7/0:nine", "t8:1234567890. [ ] ten",
      ])
  }

  @Test func nearMissesAreText() {
    let description: JSString =
      "-[ ] x\n- [] x\n- [  ] x\n- [y] x\n[ ] x\n- [ ]x\n- [x]y\n> - [ ] quote\n1.[ ] x\n1 [ ] x\n- (x) y\n-\t[ ] ok"
    let lines = render(description)
    #expect(lines.prefix(11).allSatisfy { $0.hasPrefix("t") })
    #expect(lines[11] == "o11/0:ok")
  }

  @Test func textAfterTheBracketKeepsAllButOneLeadingWhitespace() {
    #expect(
      render("- [ ]\n- [ ] \n-   [ ]   spaced   \n- [x]\ttab") == ["o0/0:", "o1/0:", "o2/0:  spaced   ", "x3/0:tab"])
    #expect(
      render("- [ ]   three spaces\n- [x] \ttab after space") == ["o0/0:  three spaces", "x1/0:\ttab after space"])
  }

  @Test func indentCountsTabsAsFour() {
    let lines = render("- [ ] a\n  - [ ] b\n\t- [ ] d\n \t- [ ] f\n\u{00A0}\u{00A0}- [ ] g\n        - [ ] h")
    #expect(lines == ["o0/0:a", "o1/2:b", "o2/4:d", "o3/5:f", "o4/2:g", "o5/8:h"])
  }

  @Test func fencesSwallowTasks() {
    #expect(
      render("before\n```\n- [ ] in fence\n```\n- [ ] after") == [
        "t0:before", "t1:```", "t2:- [ ] in fence", "t3:```", "o4/0:after",
      ])
    // an info string cannot close; a longer or equal run of the same character does
    #expect(render("```js\n- [ ] in\n```js\n- [ ] still in\n```\n- [ ] out").suffix(1) == ["o5/0:out"])
    #expect(render("~~~\n- [ ] in\n```\n- [ ] still in\n~~~\n- [ ] out").suffix(1) == ["o5/0:out"])
    #expect(render("````\n- [ ] in\n```\n- [ ] still in\n`````\n- [ ] out").suffix(1) == ["o5/0:out"])
    #expect(
      render("```\n- [ ] in\n   ```   \n- [ ] out1\n~~~~\n- [ ] in2\n~~~~~~~~\n- [ ] out2").filter { $0.hasPrefix("o") }
        == ["o3/0:out1", "o7/0:out2"])
    // an unclosed fence swallows the rest
    #expect(
      render("- [ ] before\n```\n- [ ] x\n- [x] y").filter { $0.hasPrefix("o") || $0.hasPrefix("x") } == ["o0/0:before"]
    )
  }

  @Test func backtickInfoStringIsInlineCodeNotAFence() {
    #expect(
      render("```a`b\n- [ ] counts\n``` \n- [ ] swallowed") == [
        "t0:```a`b", "o1/0:counts", "t2:``` ", "t3:- [ ] swallowed",
      ])
    #expect(
      render("~~~ a`b\n- [ ] in fence\n~~~\n- [ ] out") == ["t0:~~~ a`b", "t1:- [ ] in fence", "t2:~~~", "o3/0:out"])
    #expect(
      render("``\n- [ ] counts\n    ```\n- [ ] swallowed\n    ```\n- [ ] counts again").filter { $0.hasPrefix("o") }
        == ["o1/0:counts", "o5/0:counts again"])
  }

  @Test func lineEndingsAndSeparators() {
    // CR stripped, lines split by LF only
    #expect(render("a\r\n- [ ] x\r\n- [x] y\r\n") == ["t0:a", "o1/0:x", "x2/0:y", "t3:"])
    #expect(render("a\r- [ ] x\n- [x] y") == ["t0:a\r- [ ] x", "x1/0:y"])  // a lone CR is not a separator
    // U+2028 inside a line is not a separator, and `.` cannot match it, so that fence line is not a fence
    #expect(
      render("- [ ] a\u{2028}- [ ] b\n```x\u{2028}y\n- [ ] counts\n- [ ]   tail").filter { $0.hasPrefix("o") }.count
        == 3)
    #expect(render("- [ ] a\n") == ["o0/0:a", "t1:"])
  }

  @Test func progressIgnoresFences() {
    #expect(
      checklistProgress("- [x] a\n- [ ] b\n```\n- [x] c\n```\n  - [X] d\ntext") == ChecklistProgress(done: 2, total: 3))
    #expect(checklistProgress("hello\nworld") == ChecklistProgress(done: 0, total: 0))
    #expect(checklistProgress("") == ChecklistProgress(done: 0, total: 0))
  }

  @Test func toggleChangesOnlyTheBox() {
    #expect(toggleChecklistItem("- [ ] a\n- [x] b", line: 0) == "- [x] a\n- [x] b")
    #expect(toggleChecklistItem("- [ ] a\n- [x] b", line: 1) == "- [ ] a\n- [ ] b")
    #expect(toggleChecklistItem("- [X] a", line: 0) == "- [ ] a")
    #expect(
      toggleChecklistItem("* [ ] a\n+ [ ] b\n1. [ ] c\n2) [ ] d", line: 3) == "* [ ] a\n+ [ ] b\n1. [ ] c\n2) [x] d")
    #expect(toggleChecklistItem("x\n    - [ ] deep", line: 1) == "x\n    - [x] deep")
    #expect(toggleChecklistItem("-\t[ ] a", line: 0) == "-\t[x] a")
    #expect(toggleChecklistItem("a\r\n- [ ] x\r\n- [x] y\r\n", line: 1) == "a\r\n- [x] x\r\n- [x] y\r\n")
    #expect(toggleChecklistItem("- [ ] a [ ] b\n- [ ] c", line: 0) == "- [x] a [ ] b\n- [ ] c")
    #expect(toggleChecklistItem("- [ ]", line: 0) == "- [x]")
    #expect(toggleChecklistItem(toggleChecklistItem("- [ ] a", line: 0), line: 0) == "- [ ] a")
  }

  @Test func toggleOfANonTaskLineReturnsTheSameText() {
    #expect(toggleChecklistItem("plain\n- [ ] a", line: 0) == "plain\n- [ ] a")
    #expect(toggleChecklistItem("- [ ] a", line: 5) == "- [ ] a")
    #expect(toggleChecklistItem("- [ ] a", line: -1) == "- [ ] a")
    #expect(toggleChecklistItem("```\n- [ ] a\n```", line: 1) == "```\n- [ ] a\n```")
  }
}
