import Testing

@testable import TaskboardParity

@Suite("ParityComparator")
struct ParityComparatorTests {
  static let window = ClockDomain(
    windowStartEpochMilliseconds: 1_780_315_200_000, endEpochMilliseconds: 1_780_315_205_000)

  @Test func identicalTranscriptsAfterRenamingHaveNoDifferences() {
    var comparator = ParityComparator(clock: Self.window)
    let differences = comparator.compareReplies(
      reference: [#"{"id":1,"at":"2026-06-01T12:00:01.000Z"}"#, #"{"id":2,"at":"2026-06-01T12:00:01.000Z"}"#],
      candidate: [#"{"id":1,"at":"2026-06-01T12:00:04.500Z"}"#, #"{"id":2,"at":"2026-06-01T12:00:04.500Z"}"#])
    #expect(differences.isEmpty)
  }

  @Test func aDifferenceNamesTheReplyAndWhereItDiffers() throws {
    var comparator = ParityComparator(clock: nil)
    let differences = comparator.compareReplies(
      reference: ["same", #"{"title":"alpha"}"#], candidate: ["same", #"{"title":"alpHa"}"#],
      labels: ["initialize", "get_task TB-1"])
    let only = try #require(differences.first)
    #expect(differences.count == 1)
    #expect(only.subject == "reply 1 (get_task TB-1)")
    #expect(only.description.contains("offset 13"))
    #expect(only.description.contains("alpha"))
    #expect(only.description.contains("alpHa"))
  }

  @Test func aReplyCountMismatchIsReportedAndTheCommonPrefixIsStillCompared() {
    var comparator = ParityComparator(clock: nil)
    let differences = comparator.compareReplies(reference: ["a", "b", "c"], candidate: ["a", "X"])
    #expect(differences.map(\.subject) == ["reply count", "reply 1"])
  }

  @Test func filesAreComparedByNameAndAMissingFileIsADifference() {
    var comparator = ParityComparator(clock: nil)
    let differences = comparator.compareFiles(
      reference: ["board.json": "{}", "config.json": "{}"], candidate: ["board.json": "{}", "notifications.json": "[]"])
    #expect(differences.map(\.subject) == ["file config.json", "file notifications.json"])
    #expect(differences[0].description == "file config.json: present in reference only")
    #expect(differences[1].description == "file notifications.json: present in candidate only")
  }

  @Test func theClockNumberingContinuesFromTheRepliesIntoTheFiles() {
    var comparator = ParityComparator(clock: Self.window)
    // <T0> is taken by the replies on both sides, so the file's later instant is <T1> on both sides.
    var differences = comparator.compareReplies(
      reference: [#""2026-06-01T12:00:01.000Z""#], candidate: [#""2026-06-01T12:00:02.000Z""#])
    differences += comparator.compareFiles(
      reference: ["board.json": #"["2026-06-01T12:00:01.000Z","2026-06-01T12:00:03.000Z"]"#],
      candidate: ["board.json": #"["2026-06-01T12:00:02.000Z","2026-06-01T12:00:04.000Z"]"#])
    #expect(differences.isEmpty)
  }

  @Test func perSideScrubbingReplacesTheRunDirectoryOnly() {
    var comparator = ParityComparator(
      clock: nil,
      scrubReference: { $0.replacing("/tmp/A", with: "<DIR>") },
      scrubCandidate: { $0.replacing("/tmp/B", with: "<DIR>") })
    #expect(comparator.compareReplies(reference: ["at /tmp/A/board.json"], candidate: ["at /tmp/B/board.json"]).isEmpty)
    #expect(
      !comparator.compareReplies(reference: ["at /tmp/A/board.json"], candidate: ["at /tmp/B/other.json"]).isEmpty)
  }
}
