import Foundation

@testable import JSCompat

struct StringVectors: Decodable, Sendable {
  struct Decode: Decodable, Sendable {
    let hex: String
    let out: VString
  }
  struct Encode: Decodable, Sendable {
    let `in`: VString
    let hex: String
  }
  struct Unary: Decodable, Sendable {
    let `in`: VString
    let out: VString
  }
  struct LowerScalar: Decodable, Sendable {
    let scalar: UInt32
    let out: JSString
    init(from decoder: any Decoder) throws {
      var container = try decoder.unkeyedContainer()
      scalar = try container.decode(UInt32.self)
      out = try container.decode(VString.self).js
    }
  }
  struct Slice: Decodable, Sendable {
    let `in`: VString
    let start: Int
    let end: Int?
    let out: VString
  }
  struct Needle: Decodable, Sendable {
    let `in`: VString
    let needle: VString
    let out: Bool
  }
  struct IndexOf: Decodable, Sendable {
    let `in`: VString
    let needle: VString
    let from: Int
    let out: Int
  }
  struct Pad: Decodable, Sendable {
    let `in`: VString
    let maxLength: Int
    let fill: VString
    let out: VString
  }
  struct Split: Decodable, Sendable {
    let `in`: VString
    let sep: VString
    let out: [VString]
  }
  struct Join: Decodable, Sendable {
    let parts: [VString]
    let sep: VString
    let out: VString
  }
  struct CodePoints: Decodable, Sendable {
    let `in`: VString
    let out: [UInt32]
  }

  let utf8Decode: [Decode]
  let utf8Encode: [Encode]
  let trimUnits: [UInt16]
  let trim: [Unary]
  let lowerScalars: [LowerScalar]
  let toLowerCase: [Unary]
  let slice: [Slice]
  let includes: [Needle]
  let startsWith: [Needle]
  let endsWith: [Needle]
  let indexOf: [IndexOf]
  let padStart: [Pad]
  let split: [Split]
  let join: [Join]
  let codePoints: [CodePoints]
  let regexDigit: [UInt16]
  let regexWord: [UInt16]
  let regexSpace: [UInt16]
}
