import Foundation
import Testing

@testable import JSCompat

// Vector files are generated from the Node 26.8.1 oracle by conformance/harness/vectors.mjs (rule J2) and decoded
// here without any JSCompat code, so a bug in JSCompat cannot hide in the loader. Encodings (see vectors.mjs):
//   string  "abc" | {"u":[units]}        number  {"n":"<ieee754 bits, hex>"}
//   value   null | bool | string | {"n":..} | [..] | {"o":[[key, value], ...]}

enum VectorError: Error { case missing(String) }

enum Vectors {
  /// `JSC_VECTOR_DIR=/path` runs the same tests over a bigger ad-hoc fuzz generated with
  /// `VECTORS_SCALE=8 VECTORS_SEED=7 CONFORMANCE_VECTORS=/path node conformance/harness/vectors.mjs`.
  static func load<T: Decodable>(_ name: String, as type: T.Type = T.self) throws -> T {
    if let directory = ProcessInfo.processInfo.environment["JSC_VECTOR_DIR"] {
      return try JSONDecoder().decode(T.self, from: Data(contentsOf: URL(fileURLWithPath: directory + "/\(name).json")))
    }
    guard let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Vectors") else {
      throw VectorError.missing(name)
    }
    return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
  }

  static let string = Result { try load("string", as: StringVectors.self) }
  static let number = Result { try load("number", as: NumberVectors.self) }
  static let json = Result { try load("json", as: JSONVectors.self) }
  static let date = Result { try load("date", as: DateVectors.self) }
  static let url = Result { try load("url", as: URLZooVectors.self) }
}

/// A JS string that survived JSON: plain text, or its UTF-16 units when it holds a lone surrogate.
struct VString: Decodable, Sendable {
  let js: JSString

  private struct Units: Decodable { let u: [UInt16] }

  init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    if let text = try? container.decode(String.self) {
      js = JSString(text)
    } else {
      js = JSString(units: try container.decode(Units.self).u)
    }
  }
}

/// IEEE-754 bits as the vectors write them.
func double(bits hex: String) -> Double { Double(bitPattern: UInt64(hex, radix: 16) ?? 0) }

/// A decoded value tree (the generator's `V()` encoding).
indirect enum VValue: Decodable, Sendable {
  case null
  case bool(Bool)
  case number(Double)
  case string(JSString)
  case array([VValue])
  case object([(JSString, VValue)])

  private struct Tagged: Decodable {
    let n: String?
    let u: [UInt16]?
    let o: [Entry]?
  }

  private struct Entry: Decodable {
    let key: JSString
    let value: VValue
    init(from decoder: any Decoder) throws {
      var container = try decoder.unkeyedContainer()
      key = try container.decode(VString.self).js
      value = try container.decode(VValue.self)
    }
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    if container.decodeNil() {
      self = .null
    } else if let b = try? container.decode(Bool.self) {
      self = .bool(b)
    } else if let s = try? container.decode(String.self) {
      self = .string(JSString(s))
    } else if let a = try? container.decode([VValue].self) {
      self = .array(a)
    } else {
      let tagged = try container.decode(Tagged.self)
      if let n = tagged.n {
        self = .number(double(bits: n))
      } else if let u = tagged.u {
        self = .string(JSString(units: u))
      } else {
        self = .object((tagged.o ?? []).map { ($0.key, $0.value) })
      }
    }
  }

  var jsonValue: JSONValue {
    switch self {
    case .null: .null
    case .bool(let b): .bool(b)
    case .number(let n): .number(n)
    case .string(let s): .string(s)
    case .array(let a): .array(a.map(\.jsonValue))
    case .object(let entries):
      {
        var object = JSObject()
        for (key, value) in entries { object[key] = value.jsonValue }
        return .object(object)
      }()
    }
  }
}

/// Structural identity with IEEE bit equality for numbers (so -0 != 0) and key-order equality for objects.
func identical(_ a: JSONValue, _ b: JSONValue) -> Bool {
  switch (a, b) {
  case (.null, .null): return true
  case (.bool(let x), .bool(let y)): return x == y
  case (.number(let x), .number(let y)): return x.bitPattern == y.bitPattern || (x.isNaN && y.isNaN)
  case (.string(let x), .string(let y)): return x == y
  case (.array(let x), .array(let y)):
    return x.count == y.count && zip(x, y).allSatisfy { identical($0, $1) }
  case (.object(let x), .object(let y)):
    let l = x.entries
    let r = y.entries
    return l.count == r.count && zip(l, r).allSatisfy { $0.key == $1.key && identical($0.value, $1.value) }
  default: return false
  }
}

/// Collects mismatches of one vector group and reports them (and the pass count) once.
struct VectorRun {
  let name: String
  private(set) var total = 0
  private(set) var failures: [String] = []

  init(_ name: String) { self.name = name }

  mutating func check(_ ok: Bool, _ detail: @autoclosure () -> String) {
    total += 1
    if !ok { failures.append(detail()) }
  }

  /// Prints `VECTORS <name>: passed/total` and fails the test with the first mismatches.
  func finish(sourceLocation: SourceLocation = #_sourceLocation) {
    print("VECTORS \(name): \(total - failures.count)/\(total)")
    if failures.isEmpty && total > 0 { return }
    // JSC_VECTOR_FAILURES=all shows every mismatch (default: the first 12)
    let limit = ProcessInfo.processInfo.environment["JSC_VECTOR_FAILURES"] == "all" ? failures.count : 12
    let shown = failures.prefix(limit).joined(separator: "\n  ")
    Issue.record(
      "\(name): \(failures.count) of \(total) vectors differ from the oracle\n  \(shown)",
      sourceLocation: sourceLocation)
  }
}

func show(_ s: JSString) -> String {
  s.units.map { $0 < 0x20 || $0 > 0x7E ? "\\u{\(String($0, radix: 16))}" : String(UnicodeScalar($0) ?? "?") }.joined()
}

func shortBits(_ x: Double) -> String { "\(x) [\(String(x.bitPattern, radix: 16))]" }
