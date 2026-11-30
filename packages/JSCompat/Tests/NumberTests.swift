import Foundation
import Testing

@testable import JSCompat

struct NumberVectors: Decodable, Sendable {
  struct ToString: Decodable, Sendable {
    let n: String
    let out: VString
  }
  struct Radix: Decodable, Sendable {
    let n: String
    let radix: Int
    let out: VString
  }
  struct Parse: Decodable, Sendable {
    let `in`: VString
    let n: String
  }
  struct IsInteger: Decodable, Sendable {
    let n: String
    let out: Bool
  }
  struct TaskNumber: Decodable, Sendable {
    let id: VString
    let n: String
    let next: VString
    let echo: VString
  }
  struct NotifyWait: Decodable, Sendable {
    let env: VString?
    let n: String
    let raw: String
  }

  let toString: [ToString]
  let toStringRadix: [Radix]
  let parse: [Parse]
  let isInteger: [IsInteger]
  let taskNumber: [TaskNumber]
  let notifyWait: [NotifyWait]
}

@Suite("JSNumber")
struct NumberTests {
  @Test func spotChecks() {
    #expect(JSNumber.toString(1e21) == "1e+21")
    #expect(JSNumber.toString(1e-7) == "1e-7")
    #expect(JSNumber.toString(-0.0) == "0")
    #expect(JSNumber.toString(1.2345678901234568e20) == "123456789012345680000")
    #expect(JSNumber.toString(255, radix: 16) == "ff")
    #expect(JSNumber.toString(0.5, radix: 2) == "0.1")
    #expect(JSNumber.parse(" 0x1F4 ") == 500)
    #expect(JSNumber.parse("").isZero)
    #expect(JSNumber.parse("abc").isNaN)
    #expect(JSNumber.isInteger(5) && !JSNumber.isInteger(5.5) && !JSNumber.isInteger(.infinity))
    #expect(JSNumber.isTruthy(1) && !JSNumber.isTruthy(0) && !JSNumber.isTruthy(-0.0) && !JSNumber.isTruthy(.nan))
  }
}

@Suite("JSNumber vs the oracle")
struct NumberVectorTests {
  static let vectors = Vectors.number

  @Test func numberToStringMatchesNode() throws {
    var run = VectorRun("number/toString")
    for v in try Self.vectors.get().toString {
      let x = double(bits: v.n)
      let got = JSNumber.toString(x)
      run.check(got == v.out.js, "\(shortBits(x)): got \(show(got)), want \(show(v.out.js))")
    }
    run.finish()
  }

  @Test func numberToStringRadixMatchesNode() throws {
    var run = VectorRun("number/toString(radix)")
    for v in try Self.vectors.get().toStringRadix {
      let x = double(bits: v.n)
      let got = JSNumber.toString(x, radix: v.radix)
      run.check(got == v.out.js, "\(shortBits(x)) radix \(v.radix): got \(show(got)), want \(show(v.out.js))")
    }
    run.finish()
  }

  @Test func stringToNumberMatchesNode() throws {
    var run = VectorRun("number/Number(string)")
    for v in try Self.vectors.get().parse {
      let want = double(bits: v.n)
      let got = JSNumber.parse(v.in.js)
      let same = (got.isNaN && want.isNaN) || got.bitPattern == want.bitPattern
      run.check(same, "Number(\(show(v.in.js))): got \(shortBits(got)), want \(shortBits(want))")
    }
    run.finish()
  }

  @Test func isIntegerMatchesNode() throws {
    var run = VectorRun("number/isInteger")
    for v in try Self.vectors.get().isInteger {
      let x = double(bits: v.n)
      run.check(JSNumber.isInteger(x) == v.out, "\(shortBits(x))")
    }
    run.finish()
  }

  @Test func theSpecsOwnUsesMatchNode() throws {
    let vectors = try Self.vectors.get()
    var run = VectorRun("number/spec uses")
    // taskNumber(id) = Number(id.slice(3)); nextNumber floor = taskNumber + 1; id echo = "TB-" + String(n)
    for v in vectors.taskNumber {
      let n = JSNumber.parse(v.id.js.slice(3))
      run.check(n.bitPattern == double(bits: v.n).bitPattern, "taskNumber \(show(v.id.js)): got \(shortBits(n))")
      run.check(JSNumber.toString(n + 1) == v.next.js, "next of \(show(v.id.js))")
      run.check(JSString("TB-") + JSNumber.toString(n) == v.echo.js, "echo of \(show(v.id.js))")
    }
    // NOTIFY_WAIT_MS = Number(process.env.TASKBOARD_NOTIFY_WAIT_MS) || 4000 (absent variable = undefined = NaN)
    for v in vectors.notifyWait {
      let parsed = v.env.map { JSNumber.parse($0.js) } ?? .nan
      let wait = JSNumber.isTruthy(parsed) ? parsed : 4000
      run.check(
        wait.bitPattern == double(bits: v.n).bitPattern, "wait \(v.env.map { show($0.js) } ?? "undefined"): got \(wait)"
      )
      run.check(
        (parsed.isNaN && double(bits: v.raw).isNaN) || parsed.bitPattern == double(bits: v.raw).bitPattern,
        "raw \(v.env.map { show($0.js) } ?? "undefined")")
    }
    run.finish()
  }
}
