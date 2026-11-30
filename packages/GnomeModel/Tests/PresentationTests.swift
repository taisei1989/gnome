import JSCompat
import TaskboardCore
import Testing

@testable import GnomeModel

@Suite("Presentation values")
struct PresentationTests {
  /// The presentation mirror of `Status` must not become a second list of statuses (rule R7).
  @Test func statusIDMirrorsTheCoreStatus() {
    #expect(StatusID.allCases.map(\.core) == Status.allCases)
    #expect(StatusID.allCases.map { StatusID($0.core) } == StatusID.allCases)
    #expect(StatusID.allCases.map(\.label) == Status.allCases.map { $0.label.string })
  }

  @Test func checklistIndentIsCappedAtTwelveSteps() {
    #expect(Presentation.checklistIndent(0) == 0)
    #expect(Presentation.checklistIndent(3) == 21)
    #expect(Presentation.checklistIndent(40) == 84)
  }

  @Test func everyLinkErrorCodeHasAHelpText() {
    // `L10n.linkErrorHelp` switches exhaustively over `LinkErrorCode` (rule I5); unknown strings fall back to `failed`.
    #expect(L10n.linkErrorHelp("not-a-code") == L10n.linkErrorHelp("failed"))
    #expect(L10n.linkErrorHelp("needs_reauth").contains("claude.ai") == false)
  }
}
