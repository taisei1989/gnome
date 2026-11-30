// The run dialog opens on coten Claude / Opus / effort high (`preferredRun`), whatever was saved for the provider.

import GnomeIntegrations
import JSCompat
import TaskboardCore
import Testing

@testable import GnomeModel

@MainActor
@Suite("Run defaults")
struct RunDefaultsTests {
  private func values(_ texts: String...) -> [RunOptionValue] { texts.map { .string(JSString($0)) } }

  /// The T3 catalog's shape: two Claude instances (only "coten" is preferred), Codex instances including one named
  /// "Codex coten", and a model list in which the Opus id carries a version.
  private func catalog(withCoten: Bool = true) -> T3Catalog {
    let effort = T3Catalog.Option(
      id: "effort", values: values("low", "medium", "high", "xhigh", "max"), default: .string("medium"))
    func claude(_ id: JSString, _ name: JSString) -> T3Catalog.Provider {
      T3Catalog.Provider(
        id: id, name: name, driver: "claudeAgent",
        models: [
          T3Catalog.Model(id: "claude-sonnet-5-5", label: "Sonnet", options: [effort]),
          T3Catalog.Model(id: "claude-opus-5-5", label: "Opus", options: [effort]),
        ])
    }
    var providers = [
      claude("claudeAgent_claude_mame", "mame"),
      T3Catalog.Provider(
        id: "codex_coten", name: "Codex coten", driver: "codex",
        models: [T3Catalog.Model(id: "gpt-5", label: "GPT-5", options: [])]),
    ]
    if withCoten { providers.insert(claude("claudeAgent", "coten"), at: 1) }
    return T3Catalog(
      environmentID: "env",
      projects: [
        T3Catalog.Project(id: "p1", title: "Gnome", root: "/work/gnome"),
        T3Catalog.Project(id: "p2", title: "Docs", root: "/work/docs"),
      ], providers: providers)
  }

  @Test func preferredRunPicksCotenClaudeOpusAtHighAndKeepsTheProject() throws {
    let run = try #require(preferredRun(catalog(), project: "p2"))
    #expect((run.projectId, run.providerId, run.modelId) == ("p2", "claudeAgent", "claude-opus-5-5"))
    #expect(run.options == ["effort": .string("high")])
  }

  @Test func preferredRunIsNilWithoutTheCotenClaudeProvider() {
    #expect(preferredRun(catalog(withCoten: false), project: "p1") == nil)
  }

  private func openedSession(_ catalog: T3Catalog, saved: RunSelection) async throws -> RunForm {
    let defaults = freshDefaults()
    Preferences(defaults: defaults).saveRunSelection(saved)
    let harness = try Harness(bridge: FakeBridge(catalog: .success(catalog)), defaults: defaults)
    defer { harness.finish() }
    try await harness.seed("Fix scroll", description: "", tags: [])
    try await harness.sync()
    harness.gnome.presentRun(issue(1))
    guard case .run(let session)? = harness.gnome.sheet else { throw Failed() }
    #expect(
      await eventually {
        if case .ready = session.phase { true } else { false }
      })
    guard case .ready(let form) = session.phase else { throw Failed() }
    return form
  }

  struct Failed: Error {}

  @Test func theDialogOpensOnCotenOpusHighEvenWhenAnotherProviderWasSaved() async throws {
    let saved = RunSelection(
      projectId: "p2", providerId: "codex_coten", modelId: "gpt-5", options: [:])
    let form = try await openedSession(catalog(), saved: saved)
    #expect((form.projectID, form.providerID, form.modelID) == ("p2", "claudeAgent", "claude-opus-5-5"))
    guard case .menu(_, _, _, let selected)? = form.options.first else {
      Issue.record("Effort is a menu")
      return
    }
    #expect(selected == "high")
  }

  @Test func withoutCotenTheSavedProviderIsKept() async throws {
    let saved = RunSelection(projectId: "p2", providerId: "claudeAgent_claude_mame", modelId: "claude-sonnet-5-5")
    let form = try await openedSession(catalog(withCoten: false), saved: saved)
    #expect((form.projectID, form.providerID, form.modelID) == ("p2", "claudeAgent_claude_mame", "claude-sonnet-5-5"))
  }
}
