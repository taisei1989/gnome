import Testing

@testable import GnomeIntegrations

@Suite("Link error codes")
struct LinkErrorCodeTests {
  /// `link.error` is persisted as `^[a-z_]{2,40}$` (else "failed" in the reference), so every code
  /// we write must satisfy it.
  @Test func rawValuesFitThePersistedPattern() {
    for code in LinkErrorCode.allCases {
      let raw = code.rawValue
      #expect((2...40).contains(raw.count), "\(raw)")
      #expect(raw.allSatisfy { ($0 >= "a" && $0 <= "z") || $0 == "_" }, "\(raw)")
    }
  }

  @Test func rawValuesAreUnique() {
    #expect(Set(LinkErrorCode.allCases.map(\.rawValue)).count == LinkErrorCode.allCases.count)
  }
}
