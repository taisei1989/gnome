import Foundation
import Testing

@testable import JSCompat

struct JSONVectors: Decodable, Sendable {
  struct Parse: Decodable, Sendable {
    let `in`: VString
    let out: VValue?
    let err: Bool?
  }
  struct Stringify: Decodable, Sendable {
    let value: VValue
    let indent: Int
    let out: VString
  }
  struct Both: Decodable, Sendable {
    let value: VValue
    let pretty: VString
    let compact: VString
  }
  struct ToString: Decodable, Sendable {
    let value: VValue
    let out: VString?
    let err: String?
    let message: String?
  }
  struct Truthy: Decodable, Sendable {
    let value: VValue
    let out: Bool
  }

  let parse: [Parse]
  let stringify: [Stringify]
  let stringifyBoth: [Both]
  let toString: [ToString]
  let truthy: [Truthy]
}

@Suite("JSON")
struct JSONTests {
  @Test func parseSpotChecks() throws {
    let value = try JSON.parse(#"{"b":1,"2":true,"a":[],"b":3}"#)
    #expect(value.objectValue?.keys == ["2", "b", "a"])  // index keys first, duplicate keeps its first position
    #expect(value["b"] == .number(3))
    #expect(throws: JSONParseError.self) { try JSON.parse("\u{FEFF}{}") }
    #expect(throws: JSONParseError.self) { try JSON.parse("[1,]") }
  }

  @Test func stringifySpotChecks() {
    let board: JSONValue = ["a": [], "b": [:], "c": [1, "x"]]
    #expect(JSON.stringify(board, indent: 2) == "{\n  \"a\": [],\n  \"b\": {},\n  \"c\": [\n    1,\n    \"x\"\n  ]\n}")
    #expect(JSON.stringify(board) == #"{"a":[],"b":{},"c":[1,"x"]}"#)
    #expect(JSON.stringify(.string(JSString(units: [0xD83D]))) == #""\ud83d""#)
  }

  @Test func jsObjectOrderAndDeletion() {
    var object = JSObject()
    object["b"] = 1
    object["2"] = 2
    object["a"] = 3
    #expect(object.keys == ["2", "b", "a"])
    object["b"] = nil
    object["b"] = 4  // deleted and set again: appended
    #expect(object.keys == ["2", "a", "b"])
    var other = JSObject()
    other["a"] = 3
    other["2"] = 2
    other["b"] = 4
    #expect(object == other)  // same enumeration order and values
  }

  @Test func deeplyNestedInputFailsInsteadOfOverflowingTheStack() {
    let depth = JSON.maxDepth + 1
    let text = JSString(String(repeating: "[", count: depth) + String(repeating: "]", count: depth))
    do {
      _ = try JSON.parse(text)
      Issue.record("expected a depth failure")
    } catch {
      #expect(error.tooDeep)
    }
    let ok = JSString(String(repeating: "[", count: JSON.maxDepth) + String(repeating: "]", count: JSON.maxDepth))
    #expect((try? JSON.parse(ok)) != nil)
  }
}

@Suite("JSON vs the oracle")
struct JSONVectorTests {
  static let vectors = Vectors.json

  @Test func parseMatchesNode() throws {
    var run = VectorRun("json/parse")
    for v in try Self.vectors.get().parse {
      let result = Result { try JSON.parse(v.in.js) }
      if v.err != true {
        let want = v.out ?? .null  // a JSON `null` value decodes as a missing `out`
        switch result {
        case .success(let got):
          run.check(
            identical(got, want.jsonValue),
            "\(show(v.in.js)): got \(JSON.stringify(got)), want \(JSON.stringify(want.jsonValue))")
        case .failure: run.check(false, "\(show(v.in.js)): rejected, the oracle accepts")
        }
      } else {
        if case .success(let got) = result {
          run.check(false, "\(show(v.in.js)): accepted as \(JSON.stringify(got)), the oracle rejects")
        } else {
          run.check(true, "")
        }
      }
    }
    run.finish()
  }

  @Test func stringifyMatchesNode() throws {
    var run = VectorRun("json/stringify")
    for v in try Self.vectors.get().stringify {
      let got = JSON.stringify(v.value.jsonValue, indent: v.indent)
      run.check(got == v.out.js, "indent \(v.indent): got \(show(got)), want \(show(v.out.js))")
    }
    for v in try Self.vectors.get().stringifyBoth {
      let value = v.value.jsonValue
      run.check(JSON.stringify(value, indent: 2) == v.pretty.js, "pretty \(show(v.pretty.js))")
      run.check(JSON.stringify(value) == v.compact.js, "compact \(show(v.compact.js))")
    }
    run.finish()
  }

  @Test func parseThenStringifyRoundTripsLikeNode() throws {
    // what the board does: JSON.stringify(JSON.parse(text), null, 2); expected through the oracle's own pretty text
    var run = VectorRun("json/roundtrip")
    for v in try Self.vectors.get().stringifyBoth {
      let again = try? JSON.parse(v.pretty.js)
      run.check(again.map { JSON.stringify($0, indent: 2) } == v.pretty.js, "round trip of \(show(v.pretty.js))")
    }
    run.finish()
  }

  @Test func stringConversionAndTruthinessMatchNode() throws {
    let vectors = try Self.vectors.get()
    var run = VectorRun("json/String(value)+ToBoolean")
    for v in vectors.toString {
      let value = v.value.jsonValue
      switch Result(catching: { () throws(JSTypeError) -> JSString in try value.jsToString() }) {
      case .success(let got):
        run.check(v.out?.js == got, "String(\(JSON.stringify(value))): got \(show(got))")
      case .failure(let error):
        run.check(
          v.err == "TypeError" && JSString(v.message ?? "") == error.message,
          "String(\(JSON.stringify(value))) threw \(error.message)")
      }
    }
    for v in vectors.truthy {
      run.check(v.value.jsonValue.jsTruthy == v.out, "ToBoolean \(JSON.stringify(v.value.jsonValue))")
    }
    run.finish()
  }
}
