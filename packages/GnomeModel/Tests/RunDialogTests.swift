// The run dialog: phase machine, saved selection through `reconcileRun`, the form projection and the start flow
// (docs/spec/03 section I). The T3 bridge is a fake; the store is real.

import Foundation
import GnomeIntegrations
import JSCompat
import TaskboardCore
import TaskboardStore
import Testing

@testable import GnomeModel

@MainActor
@Suite("Run dialog")
struct RunDialogTests {
  struct Failure: Error {}

  private func seededHarness(bridge: FakeBridge = FakeBridge(), defaults: UserDefaults = freshDefaults()) async throws
    -> Harness
  {
    let harness = try Harness(bridge: bridge, defaults: defaults)
    try await harness.seed("Fix scroll", description: "jumps after drop", tags: ["bug"])
    try await harness.sync()
    return harness
  }

  private func openSession(_ harness: Harness) throws -> RunSession {
    guard case .run(let session)? = harness.gnome.sheet else { throw Failure() }
    return session
  }

  private func formOf(_ session: RunSession) -> RunForm? {
    switch session.phase {
    case .ready(let form), .starting(let form): form
    case .failed(_, let form): form
    case .loading: nil
    }
  }

  @Test func theSheetOpensLoadingThenShowsTheFormWithDefaults() async throws {
    let harness = try await seededHarness()
    defer { harness.finish() }
    harness.gnome.perform(.runWithAgent, on: issue(1))
    let session = try openSession(harness)
    #expect(session.phase == .loading)
    #expect(session.taskIDText == "TB-1")
    #expect(session.message == "# TB-1 Fix scroll\n\njumps after drop\n\nTags: bug")
    #expect(await eventually { formOf(session) != nil })

    let form = try #require(formOf(session))
    #expect((form.projectID, form.providerID, form.modelID) == ("p1", "codex", "gpt-5"))
    #expect(form.projectRoot == "/work/gnome")
    #expect(form.models.map(\.id) == ["gpt-5", "gpt-mini"])
    #expect(form.providers.map(\.logoKey) == ["codex", "claudeAgent", "acpRegistry:devin"])
    // Effort is a menu with its default; the boolean is a Toggle; the single-value option is hidden
    #expect(
      form.options == [
        .menu(
          id: "effort", label: L10n(.ja).effort,
          values: [RunForm.Choice(id: "low", label: "low"), RunForm.Choice(id: "high", label: "high")],
          selected: "high"),
        .toggle(id: "fast", label: "fast", isOn: false),
      ])
  }

  @Test func theSavedSelectionIsReconciledAgainstTheCatalog() async throws {
    let defaults = freshDefaults()
    let preferences = Preferences(defaults: defaults)
    preferences.saveRunSelection(
      RunSelection(
        projectId: "p2", providerId: "claude", modelId: "sonnet", options: ["reasoningEffort": .string("low")]))
    let harness = try await seededHarness(defaults: defaults)
    defer { harness.finish() }
    harness.gnome.presentRun(issue(1))
    let session = try openSession(harness)
    #expect(await eventually { formOf(session) != nil })
    let form = try #require(formOf(session))
    #expect((form.projectID, form.providerID, form.modelID) == ("p2", "claude", "sonnet"))
    #expect(
      form.options == [
        .menu(
          id: "reasoningEffort", label: L10n(.ja).effort,
          values: ["low", "medium", "high"].map { RunForm.Choice(id: $0, label: $0) }, selected: "low")
      ])
  }

  @Test func aSavedSelectionThatNoLongerExistsFallsBackToTheFirstOfEach() async throws {
    let defaults = freshDefaults()
    Preferences(defaults: defaults).saveRunSelection(
      RunSelection(projectId: "gone", providerId: "gone", modelId: "gone", options: ["effort": .string("nope")]))
    let harness = try await seededHarness(defaults: defaults)
    defer { harness.finish() }
    harness.gnome.presentRun(issue(1))
    let session = try openSession(harness)
    #expect(await eventually { formOf(session) != nil })
    let form = try #require(formOf(session))
    #expect((form.projectID, form.providerID, form.modelID) == ("p1", "codex", "gpt-5"))
    // an option value the model does not offer is replaced by the default
    if case .menu(_, _, _, let selected)? = form.options.first {
      #expect(selected == "high")
    } else {
      Issue.record("Effort is the first control")
    }
  }

  @Test func changingTheProviderResetsTheModelAndKeepsValidOptions() async throws {
    let harness = try await seededHarness()
    defer { harness.finish() }
    harness.gnome.presentRun(issue(1))
    let session = try openSession(harness)
    #expect(await eventually { formOf(session) != nil })

    session.chooseModel("gpt-mini")
    #expect(formOf(session)?.modelID == "gpt-mini")
    #expect(formOf(session)?.options.isEmpty == true)
    session.chooseModel("gpt-5")
    session.setOption("effort", to: .string("low"))
    session.setOption("fast", to: .bool(true))
    #expect(
      formOf(session)?.options.map(\.id) == ["effort", "fast"]
        && formOf(session)?.options.last
          == .toggle(id: "fast", label: "fast", isOn: true)
    )

    session.chooseProvider("claude")  // the model resets to the provider's first; Effort has its own option id
    #expect(formOf(session)?.providerID == "claude")
    #expect(formOf(session)?.modelID == "sonnet")
    session.chooseProject("p2")
    #expect(formOf(session)?.projectRoot == "/work/docs")
    session.chooseProvider("codex")  // back: the model is the first again, and the old option values are gone
    #expect(formOf(session)?.modelID == "gpt-5")
    // a value the option does not offer is ignored
    session.setOption("effort", to: .string("ultra"))
    #expect(
      formOf(session)?.options.first
        == .menu(
          id: "effort", label: L10n(.ja).effort,
          values: [RunForm.Choice(id: "low", label: "low"), RunForm.Choice(id: "high", label: "high")],
          selected: "high"))
  }

  @Test func aBlankMessageFailsValidationWithTheFormEditable() async throws {
    let harness = try await seededHarness()
    defer { harness.finish() }
    harness.gnome.presentRun(issue(1))
    let session = try openSession(harness)
    #expect(await eventually { formOf(session) != nil })
    session.message = " \n\u{FEFF} "
    session.start()
    #expect(session.phase == .failed(message: L10n(.ja).instructionRequired, form: formOf(session)))
    #expect(harness.bridge.requests.isEmpty)
    // fixing the message and starting again works from the failed phase
    session.message = "do it"
    session.start()
    #expect(await eventually { harness.gnome.sheet == nil })
    #expect(harness.bridge.requests.count == 1)
  }

  @Test func startingRunsTheBridgeSavesTheSelectionRecordsTheRunAndClosesTheSheet() async throws {
    let harness = try await seededHarness()
    defer { harness.finish() }
    harness.gnome.presentRun(issue(1))
    let session = try openSession(harness)
    #expect(await eventually { formOf(session) != nil })
    session.setOption("effort", to: .string("low"))
    session.message = "  go  "
    session.start()
    // the form is disabled while starting
    if case .starting = session.phase {
    } else if harness.gnome.sheet != nil {
      Issue.record("expected .starting, got \(session.phase)")
    }

    #expect(await eventually { harness.gnome.sheet == nil })
    let request = try #require(harness.bridge.requests.first)
    #expect(request.title == "TB-1 Fix scroll")
    #expect(request.message == "[Gnome TB-1]\ngo")  // trimmed
    #expect(
      (request.selection.projectId, request.selection.providerId, request.selection.modelId) == ("p1", "codex", "gpt-5")
    )
    // every option of the model is sent, hidden single-value ones included, in catalog order
    #expect(request.selection.options == ["effort": .string("low"), "fast": .bool(false), "mode": .string("auto")])
    #expect(request.selection.optionOrder == ["effort", "fast", "mode"])

    #expect(harness.gnome.attention.toast?.text == L10n(.ja).runStarted)
    // saved ("gnome-agent-run"), and read back by the next dialog
    let saved = try #require(harness.defaults.string(forKey: "gnome-agent-run"))
    #expect(saved.contains("\"modelId\":\"gpt-5\"") && saved.contains("\"effort\":\"low\""))
    #expect(Preferences(defaults: harness.defaults).savedRunSelection?.options["effort"] == .string("low"))

    // recorded in one write: the run on the timeline, the card moved from todo to in progress
    let task = try #require(try await harness.task("TB-1"))
    #expect(task.status == .inProgress)
    #expect(task.timeline.count == 1)
    if case .run(let run) = task.timeline[0] {
      #expect(run.threadId.value == "th-1" && run.url == "t3code://threads/env/th-1")
    } else {
      Issue.record("the timeline holds the run")
    }
  }

  @Test func aCatalogFailureShowsTheMessageAndReloadTriesAgain() async throws {
    let bridge = FakeBridge(catalog: .failure(BridgeError(message: "T3 Code が起動していません。")))
    let harness = try await seededHarness(bridge: bridge)
    defer { harness.finish() }
    harness.gnome.presentRun(issue(1))
    let session = try openSession(harness)
    #expect(await eventually { session.phase == .failed(message: "T3 Code が起動していません。", form: nil) })

    bridge.setCatalog(.success(TestCatalog.standard))
    session.reload()
    #expect(session.phase == .loading)
    #expect(await eventually { formOf(session) != nil })
    if case .ready = session.phase {} else { Issue.record("expected .ready, got \(session.phase)") }
    // reload does nothing outside a failed-without-form phase
    session.reload()
    if case .ready = session.phase {} else { Issue.record("expected .ready, got \(session.phase)") }
  }

  @Test func anEmptyCatalogIsNoRunTarget() async throws {
    let empty = T3Catalog(environmentID: nil, projects: [], providers: [])
    let harness = try await seededHarness(bridge: FakeBridge(catalog: .success(empty)))
    defer { harness.finish() }
    harness.gnome.presentRun(issue(1))
    let session = try openSession(harness)
    #expect(await eventually { session.phase == .failed(message: L10n(.ja).noRunTarget, form: nil) })
  }

  @Test func theCachedCatalogShowsTheFormAtOnceAndIsStillRefreshed() async throws {
    let harness = try await seededHarness()
    defer { harness.finish() }
    harness.gnome.presentRun(issue(1))
    #expect(await eventually { formOf(try! openSession(harness)) != nil })
    harness.gnome.dismissSheet()
    #expect(harness.bridge.catalogCalls == 1)

    harness.gnome.presentRun(issue(1))
    let second = try openSession(harness)
    if case .ready = second.phase {
    } else {
      Issue.record("the cache gives the form synchronously, got \(second.phase)")
    }
    #expect(await eventually { harness.bridge.catalogCalls == 2 })
  }

  @Test func aStartFailureKeepsTheFormAndAClosedSheetGetsAToast() async throws {
    let bridge = FakeBridge(started: .failure(BridgeError(message: "t3 コマンドが見つかりません。")))
    let harness = try await seededHarness(bridge: bridge)
    defer { harness.finish() }
    harness.gnome.presentRun(issue(1))
    let session = try openSession(harness)
    #expect(await eventually { formOf(session) != nil })
    session.start()
    #expect(await eventually { session.phase == .failed(message: "t3 コマンドが見つかりません。", form: formOf(session)) })
    #expect(harness.gnome.sheet != nil && harness.gnome.attention.toast == nil)
    #expect(harness.defaults.string(forKey: "gnome-agent-run") == nil)  // saved only after a SUCCESSFUL start

    // the user closes the dialog while it is starting: the failure is reported by toast
    bridge.setStartDelay(.milliseconds(120))
    session.start()
    harness.gnome.dismissSheet()
    #expect(await eventually { harness.gnome.attention.toast?.text == "t3 コマンドが見つかりません。" })
  }

  @Test func aRunThatCannotBeRecordedClosesTheSheetAndSaysSo() async throws {
    let bridge = FakeBridge()
    bridge.setStartDelay(.milliseconds(120))
    let harness = try await seededHarness(bridge: bridge)
    defer { harness.finish() }
    harness.gnome.presentRun(issue(1))
    let session = try openSession(harness)
    #expect(await eventually { formOf(session) != nil })
    session.start()
    _ = try await harness.store.apply(.deleteTask("TB-1"))  // the task vanishes while T3 starts the thread
    #expect(await eventually { harness.gnome.sheet == nil })
    #expect(
      await eventually {
        harness.gnome.attention.toast?.text == L10n(.ja).runNotRecorded(L10n(.ja).taskboardError(.taskNotFound("TB-1")))
      })
    // the selection was still saved: the thread did start
    #expect(harness.defaults.string(forKey: "gnome-agent-run") != nil)
  }

  @Test func closingTheSheetWhileStartingLetsTheRunFinishAndReportByToast() async throws {
    let bridge = FakeBridge()
    bridge.setStartDelay(.milliseconds(100))
    let harness = try await seededHarness(bridge: bridge)
    defer { harness.finish() }
    harness.gnome.presentRun(issue(1))
    let session = try openSession(harness)
    #expect(await eventually { formOf(session) != nil })
    session.start()
    harness.gnome.dismissSheet()
    #expect(harness.gnome.sheet == nil)
    #expect(await eventually { harness.gnome.attention.toast?.text == L10n(.ja).runStarted })
    #expect(try await harness.task("TB-1")?.status == .inProgress)
  }

  // MARK: Required skills

  /// The standard catalog with its projects replaced: ranga (a default skill by title) and a project that requires nothing.
  private var rangaCatalog: T3Catalog {
    let standard = TestCatalog.standard
    return T3Catalog(
      environmentID: standard.environmentID,
      projects: [
        T3Catalog.Project(id: "p1", title: "Gnome", root: "/work/gnome"),
        T3Catalog.Project(id: "p3", title: "ranga", root: "/work/ranga-app"),
      ], providers: standard.providers)
  }

  @Test func theFormShowsTheSkillsOfTheSelectedProjectAndFollowsTheChoice() async throws {
    let harness = try await seededHarness(bridge: FakeBridge(catalog: .success(rangaCatalog)))
    defer { harness.finish() }
    harness.gnome.presentRun(issue(1))
    let session = try openSession(harness)
    #expect(await eventually { formOf(session) != nil })
    #expect(formOf(session)?.projectID == "p1")
    #expect(formOf(session)?.skills == [])
    session.chooseProject("p3")
    #expect(formOf(session)?.skills == ["ranga-ship"])
    session.chooseProject("p1")
    #expect(formOf(session)?.skills == [])
  }

  @Test func aChoiceMadeInSettingsReachesTheOpenFormAtOnce() async throws {
    let harness = try await seededHarness(bridge: FakeBridge(catalog: .success(rangaCatalog)))
    defer { harness.finish() }
    harness.gnome.presentRun(issue(1))
    let session = try openSession(harness)
    #expect(await eventually { formOf(session) != nil })
    session.chooseProject("p3")
    harness.gnome.preferences.setRequiredSkills(["ranga-ship", "swiftui"], for: "p3")
    #expect(formOf(session)?.skills == ["ranga-ship", "swiftui"])
    harness.gnome.preferences.setRequiredSkills([], for: "p3")  // an explicit "none" beats the default
    #expect(formOf(session)?.skills == [])
  }

  @Test func startingAppendsTheDirectiveOfTheSelectedProjectAndNothingElseChanges() async throws {
    let harness = try await seededHarness(bridge: FakeBridge(catalog: .success(rangaCatalog)))
    defer { harness.finish() }
    harness.gnome.presentRun(issue(1))
    let session = try openSession(harness)
    #expect(await eventually { formOf(session) != nil })
    session.chooseProject("p3")
    session.message = "  go  "
    session.start()
    #expect(await eventually { harness.gnome.sheet == nil })
    let request = try #require(harness.bridge.requests.first)
    #expect(request.selection.projectId == "p3")
    #expect(request.title == "TB-1 Fix scroll")
    #expect(request.message == "[Gnome TB-1]\n" + messageWithRequiredSkills("go", skills: ["ranga-ship"]))
    #expect(
      request.message.hasPrefix("[Gnome TB-1]\ngo\n\n---\nRequired skills:")
        && request.message.hasSuffix("`ranga-ship`"))
    // the editable message never held the directive
    #expect(session.message == "  go  ")
  }

  @Test func theDirectiveNamesEveryChosenSkillAndAProjectWithoutOneSendsTheMessageAsItIs() async throws {
    let harness = try await seededHarness(bridge: FakeBridge(catalog: .success(rangaCatalog)))
    defer { harness.finish() }
    harness.gnome.preferences.setRequiredSkills(["zeta", "alpha"], for: "p1")
    harness.gnome.presentRun(issue(1))
    var session = try openSession(harness)
    #expect(await eventually { formOf(session) != nil })
    session.message = "first"
    session.start()
    #expect(await eventually { harness.gnome.sheet == nil })
    #expect(harness.bridge.requests.first?.message.hasSuffix("`alpha`, `zeta`") == true)

    harness.gnome.preferences.setRequiredSkills([], for: "p1")
    harness.gnome.presentRun(issue(1))
    session = try openSession(harness)
    #expect(await eventually { formOf(session) != nil })
    session.message = "second"
    session.start()
    #expect(await eventually { harness.gnome.sheet == nil })
    #expect(harness.bridge.requests.last?.message == "[Gnome TB-1]\nsecond")
  }

  @Test func everyFetchedCatalogCachesTheProjectsForSettings() async throws {
    let harness = try await seededHarness(bridge: FakeBridge(catalog: .success(rangaCatalog)))
    defer { harness.finish() }
    #expect(harness.gnome.preferences.projectCache == nil)
    harness.gnome.presentRun(issue(1))
    #expect(await eventually { harness.gnome.preferences.projectCache != nil })
    #expect(harness.gnome.preferences.projectCache?.projects.map(\.title) == ["Gnome", "ranga"])
    #expect(harness.gnome.catalog != nil)
    // and the next launch reads it from the stored defaults
    #expect(Preferences(defaults: harness.defaults).projectCache?.projects.map(\.id) == ["p1", "p3"])
  }
}
