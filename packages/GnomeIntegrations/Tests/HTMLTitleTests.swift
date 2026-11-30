import JSCompat
import Testing

@testable import GnomeIntegrations

// `htmlTitle` without a DOM: expectations are what `DOMParser` + `querySelector('meta[property="og:title"]')` +
// `document.title` give for each page (the WHATWG tokenizer and tree-construction rules the scanner follows).
@Suite("HTML title scanner")
struct HTMLTitleTests {
  private func title(_ html: String) -> String { HTMLTitle.title(in: JSString(html)).string }

  @Test(arguments: [
    ("<html><head><title>Hello</title></head><body></body></html>", "Hello"),
    ("<TITLE>  A \n\t B </TITLE>", "A B"),
    ("<title>a\u{A0}\u{A0}b</title>", "a b"),
    ("<p>no title here</p>", ""),
    ("", ""),
    ("<body><p>x</p><title>late</title>", "late"),
    ("<title>first</title><title>second</title>", "first"),
    ("<title/>x</title>", "x"),
    ("<title lang=ja>属性つき</title>", "属性つき"),
  ])
  func plainTitles(html: String, expected: String) {
    #expect(title(html) == expected)
  }

  @Test(arguments: [
    // og:title wins, an empty or missing content falls back to the title (the FIRST og meta decides)
    ("<meta property=\"og:title\" content=\"OG &amp; Co\"><title>T</title>", "OG & Co"),
    ("<title>T</title><meta property=\"og:title\" content=\"After\">", "After"),
    ("<meta property=\"og:title\" content=\"\"><meta property=\"og:title\" content=\"X\"><title>T</title>", "T"),
    ("<meta property=\"og:title\"><title>T</title>", "T"),
    ("<meta property=\"og:title\" content=\"   \"><title>T</title>", ""),
    ("<meta name=\"og:title\" content=\"N\"><title>T</title>", "T"),
    ("<meta property=\"OG:title\" content=\"N\"><title>T</title>", "T"),
    ("<META PROPERTY='og:title' CONTENT='Upper'>", "Upper"),
    ("<meta property=og:title content=bare>", "bare"),
    ("<meta property=\"og:title\" content=\"a\" content=\"b\">", "a"),
    // attribute-value references: a legacy name before `=` or a letter is not decoded
    ("<meta property=og:title content='A &amp= B &ampx &amp;'>", "A &amp= B &ampx &"),
  ])
  func openGraph(html: String, expected: String) {
    #expect(title(html) == expected)
  }

  @Test(arguments: [
    ("<!-- <title>no</title> --><title>yes</title>", "yes"),
    ("<!--><title>after abrupt comment</title>", "after abrupt comment"),
    ("<!---><title>after abrupt dash comment</title>", "after abrupt dash comment"),
    ("<!-- a --!> <title>bang end</title>", "bang end"),
    ("<!DOCTYPE html><title>doctype</title>", "doctype"),
    // a bogus comment ends at the FIRST `>`, the one of the `<title>` inside it
    ("<![CDATA[ <title>cdata</title> ]]><title>real</title>", "real"),
    ("<?php <title>pi</title> ?><title>real</title>", "real"),
    ("<?x ?><title>after pi</title>", "after pi"),
    ("<script>var a = '<title>x</title>'</script><title>real</title>", "real"),
    ("<style>/* <title>x</title> */</style><title>real</title>", "real"),
    ("<textarea><title>x</title></textarea><title>y</title>", "y"),
    ("<noscript><title>t</title></noscript>", "t"),
    ("<svg><title>icon</title></svg><title>page</title>", "page"),
    ("<svg><g/><title>icon</title></svg><title>page</title>", "page"),
    ("<math><title>m</title></math><title>page</title>", "page"),
    ("<template><title>t</title><meta property=og:title content=hidden></template><title>real</title>", "real"),
    ("<div data-x=\">\" title='<title>no</title>'><title>ok</title>", "ok"),
    ("<a title=\"</title>\"></a><title>fine</title>", "fine"),
    ("<title>abc", "abc"),
    ("<title>a<b>c</b>", "a<b>c</b>"),
    ("<title>a</title extra=1>b", "a"),
    ("<title>a</TITLE\n>", "a"),
    ("<plaintext><title>no</title>", ""),
    ("<title", ""),
  ])
  func structure(html: String, expected: String) {
    #expect(title(html) == expected)
  }

  @Test(arguments: [
    (
      "<title>&lt;b&gt; &copy; &#x1F600; &#65;&#x41 &#128; &#0; &#xD800; &#x110000;</title>",
      "<b> © 😀 AA € \u{FFFD} \u{FFFD} \u{FFFD}"
    ),
    ("<title>&amp;amp; &AMP &amp &notit; &notin; &bogus; &;</title>", "&amp; & & ¬it; ∉ &bogus; &;"),
    ("<title>&#; &#x; &# &</title>", "&#; &#x; &# &"),
    ("<title>&NotEqualTilde; &fjlig; &nbsp;x</title>", "≂̸ fj x"),
    ("<title>&#x80; &#x9F; &#x81;</title>", "€ Ÿ \u{81}"),
  ])
  func characterReferences(html: String, expected: String) {
    #expect(title(html) == expected)
  }

  @Test func cutsToTwoHundredUnits() {
    let long = String(repeating: "あ", count: 250)
    #expect(title("<title>\(long)</title>").count == 200)
    // slice(0, 200) works on UTF-16 units and can split a pair; the trailing half is a lone surrogate
    let emoji = HTMLTitle.title(in: JSString("<title>" + String(repeating: "😀", count: 150) + "</title>"))
    #expect(emoji.length == 200)
    // the cut happens after the trim, so a space at the cut stays
    let padded = "<title>" + String(repeating: "a", count: 199) + " b</title>"
    #expect(title(padded) == String(repeating: "a", count: 199) + " ")
  }

  @Test func theEntityTableIsTheWhatwgOne() {
    #expect(HTMLEntities.table.count == 2231)
    #expect(HTMLEntities.table["amp;"] == [0x26] && HTMLEntities.table["amp"] == [0x26])
    #expect(HTMLEntities.table["CounterClockwiseContourIntegral;"] == [0x2233])
    #expect(HTMLEntities.longestName == HTMLEntities.table.keys.map(\.utf16.count).max())
  }
}
