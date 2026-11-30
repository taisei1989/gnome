// The reply/file comparison both `ConformanceKit` (frozen clock, recorded goldens) and `doctor --shadow` (two live
// servers, real clock) need: normalize BOTH sides with the same rules, in the same transcript order, then compare
// byte for byte and say what differs in a form a person can read.
//
// This file deliberately does not use JSCompat: the checker must not depend on the code under test.
//
// MARK: Usage
//
//   var comparator = ParityComparator(clock: ClockDomain(windowStartEpochMilliseconds: t0, endEpochMilliseconds: t1))
//   var differences = comparator.compareReplies(reference: referenceLines, candidate: candidateLines)
//   differences += comparator.compareFiles(reference: ["board.json": a], candidate: ["board.json": b])
//   // replies first, then files: one first-appearance numbering per side across the whole transcript

/// One thing that differs between the reference and the candidate, after normalization.
public struct ParityDifference: Sendable, Equatable, CustomStringConvertible {
  /// What was compared: `reply 3`, `reply 3 (get_task TB-2)`, `file board.json`, `reply count`.
  public let subject: String
  /// The normalized reference text (nil: it has none, for example a file only the candidate wrote).
  public let reference: String?
  public let candidate: String?

  public init(subject: String, reference: String?, candidate: String?) {
    self.subject = subject
    self.reference = reference
    self.candidate = candidate
  }

  /// A short, single-paragraph diff: the first position where the texts differ, with context.
  public var description: String {
    guard let reference, let candidate else {
      let which = reference == nil ? "candidate only" : "reference only"
      return "\(subject): present in \(which)"
    }
    let a = Array(reference), b = Array(candidate)
    var at = 0
    while at < a.count, at < b.count, a[at] == b[at] { at += 1 }
    func excerpt(_ characters: [Character]) -> String {
      let from = max(0, at - 30)
      let to = min(characters.count, at + 50)
      let body = from < to ? String(characters[from..<to]) : ""
      return (from > 0 ? "..." : "") + body + (to < characters.count ? "..." : "")
    }
    return "\(subject) differs at offset \(at): reference `\(excerpt(a))` / candidate `\(excerpt(b))`"
  }
}

public struct ParityComparator {
  private var reference: Normalizer
  private var candidate: Normalizer
  private let scrubReference: @Sendable (String) -> String
  private let scrubCandidate: @Sendable (String) -> String

  /// `clock` decides what is renamed (nil: nothing but notice ids). `scrub*` run BEFORE normalization on that
  /// side's text only, for values that are legitimately different per side (a per-run directory is
  /// replaced by `<DIR>` there, as the recorded goldens do). `liveServers`: both sides generate notice ids from real
  /// randomness (`doctor --shadow`), so their random suffixes are renamed by first appearance, not compared.
  public init(
    clock: ClockDomain?,
    liveServers: Bool = false,
    scrubReference: @escaping @Sendable (String) -> String = { $0 },
    scrubCandidate: @escaping @Sendable (String) -> String = { $0 }
  ) {
    reference = Normalizer(clock: clock, renamesNoticeSuffixes: liveServers)
    candidate = Normalizer(clock: clock, renamesNoticeSuffixes: liveServers)
    self.scrubReference = scrubReference
    self.scrubCandidate = scrubCandidate
  }

  /// Compares line i of one side with line i of the other (`.ordered` comparison). `labels[i]`, when given, names
  /// the request that produced reply i.
  public mutating func compareReplies(
    reference referenceReplies: [String], candidate candidateReplies: [String], labels: [String] = []
  ) -> [ParityDifference] {
    var differences: [ParityDifference] = []
    if referenceReplies.count != candidateReplies.count {
      differences.append(
        ParityDifference(
          subject: "reply count", reference: String(referenceReplies.count),
          candidate: String(candidateReplies.count)))
    }
    for index in 0..<min(referenceReplies.count, candidateReplies.count) {
      let want = reference.normalize(scrubReference(referenceReplies[index]))
      let got = candidate.normalize(scrubCandidate(candidateReplies[index]))
      guard want != got else { continue }
      let name = index < labels.count ? "reply \(index) (\(labels[index]))" : "reply \(index)"
      differences.append(ParityDifference(subject: name, reference: want, candidate: got))
    }
    return differences
  }

  /// Compares files by name (a missing key = the file does not exist on that side), in sorted name order so the
  /// first-appearance numbering is the same on both sides.
  public mutating func compareFiles(
    reference referenceFiles: [String: String], candidate candidateFiles: [String: String]
  )
    -> [ParityDifference]
  {
    var differences: [ParityDifference] = []
    for name in Set(referenceFiles.keys).union(candidateFiles.keys).sorted() {
      let want = referenceFiles[name].map { reference.normalize(scrubReference($0)) }
      let got = candidateFiles[name].map { candidate.normalize(scrubCandidate($0)) }
      if want != got { differences.append(ParityDifference(subject: "file \(name)", reference: want, candidate: got)) }
    }
    return differences
  }
}
