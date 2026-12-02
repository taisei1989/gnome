// Settings > エージェント: the model over a fake T3 bridge, a sandbox home (rule R6: never ~/.claude or ~/.agents) and a
// UserDefaults suite of its own. The cache and the choices live in Preferences (RequiredSkillsTests); this is the model's
// refresh rules, the discovery, the toggles and the facts.

import Foundation
import GnomeIntegrations
import JSCompat
import Testing

@testable import GnomeModel

@MainActor
@Suite("Agent skills model")
struct AgentSkillsModelTests {
  private func catalog(_ projects: [(String, String, String)]) -> T3Catalog {
    let standard = TestCatalog.standard
    return T3Catalog(
      environmentID: standard.environmentID,
      projects: projects.map { T3Catalog.Project(id: JSString($0.0), title: JSString($0.1), root: JSString($0.2)) },
      providers: standard.providers)
  }

  private func skill(_ harness: Harness, _ place: String, _ name: String) throws {
    let directory = harness.box.directory + "/" + place + "/" + name
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    try "---\nname: \(name)\n---\n".write(toFile: directory + "/SKILL.md", atomically: true, encoding: .utf8)
  }

  private func cache(_ harness: Harness, age: TimeInterval, projects: [CachedProject]? = nil) {
    harness.gnome.preferences.cacheProjects(
      projects ?? [CachedProject(id: "p1", title: "Gnome", root: "/work/gnome")], at: Date().addingTimeInterval(-age))
  }

  // MARK: Refreshing

  @Test func reloadFetchesTheCatalogCachesTheProjectsAndUpdatesTheLabel() async throws {
    let bridge = FakeBridge(
      catalog: .success(catalog([("p1", "ranga", "/work/ranga"), ("p2", "Docs", "/work/docs")])))
    let harness = try Harness(bridge: bridge)
    defer { harness.finish() }
    #expect(harness.gnome.agentSkillsFacts.projects.isEmpty)
    #expect(harness.gnome.agentSkillsFacts.updatedLabel == L10n(.ja).agentSkillsNeverUpdated)

    harness.gnome.agentSkills.reload()
    #expect(harness.gnome.agentSkillsFacts.isRefreshing)
    #expect(await eventually { harness.gnome.agentSkillsFacts.projects.count == 2 })
    #expect(await eventually { !harness.gnome.agentSkillsFacts.isRefreshing })
    let facts = harness.gnome.agentSkillsFacts
    #expect(facts.projects.map(\.title) == ["ranga", "Docs"])
    #expect(facts.error == nil)
    #expect(facts.updatedLabel.hasPrefix("最終更新: ") && facts.updatedLabel != L10n(.ja).agentSkillsNeverUpdated)
    #expect(harness.gnome.catalog?.projects.count == 2)  // the in-memory cache follows
    #expect(Preferences(defaults: harness.defaults).projectCache?.projects.map(\.id) == ["p1", "p2"])
    #expect(bridge.catalogCalls == 1)
  }

  @Test func aFailedReloadKeepsTheCacheAndShowsTheBridgesText() async throws {
    let bridge = FakeBridge(catalog: .failure(BridgeError(message: "T3 Code が起動していません。")))
    let harness = try Harness(bridge: bridge)
    defer { harness.finish() }
    cache(harness, age: 600)
    harness.gnome.agentSkills.reload()
    #expect(
      await eventually { harness.gnome.agentSkillsFacts.error != nil && !harness.gnome.agentSkillsFacts.isRefreshing })
    let facts = harness.gnome.agentSkillsFacts
    #expect(facts.error == "T3 Code が起動していません。")
    #expect(facts.projects.map(\.title) == ["Gnome"])  // the cache stays
    // a later reload that works clears the error
    bridge.setCatalog(.success(catalog([("p1", "Gnome", "/work/gnome")])))
    harness.gnome.agentSkills.reload()
    #expect(
      await eventually { harness.gnome.agentSkillsFacts.error == nil && !harness.gnome.agentSkillsFacts.isRefreshing })
  }

  @Test func reloadWhileAFetchIsOutDoesNotStartASecond() async throws {
    let bridge = FakeBridge()
    let harness = try Harness(bridge: bridge)
    defer { harness.finish() }
    harness.gnome.agentSkills.reload()
    harness.gnome.agentSkills.reload()
    #expect(await eventually { !harness.gnome.agentSkillsFacts.isRefreshing && bridge.catalogCalls >= 1 })
    #expect(bridge.catalogCalls == 1)
  }

  @Test func appearingWithoutACacheRefreshesByItself() async throws {
    let bridge = FakeBridge()
    let harness = try Harness(bridge: bridge)
    defer { harness.finish() }
    harness.gnome.agentSkills.appeared()
    #expect(await eventually { harness.gnome.agentSkillsFacts.projects.count == 2 })
    #expect(bridge.catalogCalls == 1)
  }

  @Test func appearingWithACacheOlderThanAnHourRefreshes() async throws {
    let bridge = FakeBridge()
    let harness = try Harness(bridge: bridge)
    defer { harness.finish() }
    cache(harness, age: 2 * 3600)
    harness.gnome.agentSkills.appeared()
    #expect(await eventually { harness.gnome.agentSkillsFacts.projects.count == 2 })
    #expect(bridge.catalogCalls == 1)
  }

  @Test func appearingWithAFreshCacheAsksNobodyButStillShowsTheProjects() async throws {
    let bridge = FakeBridge()
    let harness = try Harness(bridge: bridge)
    defer { harness.finish() }
    cache(harness, age: 3600 - 120)
    harness.gnome.agentSkills.appeared()
    #expect(await settles { bridge.catalogCalls == 0 && !harness.gnome.agentSkillsFacts.isRefreshing })
    #expect(harness.gnome.agentSkillsFacts.projects.map(\.title) == ["Gnome"])
  }

  @Test func selectingTheTabInSettingsDoesTheSameAsTheAppearingPane() async throws {
    let bridge = FakeBridge()
    let harness = try Harness(bridge: bridge)
    defer { harness.finish() }
    harness.gnome.selectSettingsTab(.agents)
    #expect(harness.gnome.settingsTab == .agents)
    #expect(await eventually { bridge.catalogCalls == 1 && harness.gnome.agentSkillsFacts.projects.count == 2 })
    // the window opening again while the tab is already showing: the cache is fresh now, so nothing is asked
    harness.gnome.refreshAgentSkills()
    #expect(await settles { bridge.catalogCalls == 1 })
  }

  @Test func theRunSheetsCatalogAlsoFeedsTheSettingsList() async throws {
    let harness = try Harness(bridge: FakeBridge(catalog: .success(catalog([("p9", "ranga", "/work/ranga")]))))
    defer { harness.finish() }
    try await harness.seed("Fix scroll")
    try await harness.sync()
    harness.gnome.presentRun(issue(1))
    #expect(await eventually { harness.gnome.agentSkillsFacts.projects.map(\.id) == ["p9"] })
  }

  // MARK: Skills on disk

  @Test func theMenuOffersTheMachineWideSkillsPlusThatProjectsOwn() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    let root = harness.box.directory + "/work/ranga"
    try skill(harness, ".agents/skills", "ranga-ship")
    try skill(harness, ".claude/skills", "swiftui")
    try skill(harness, "work/ranga/.claude/skills", "ranga-only")
    cache(
      harness, age: 60,
      projects: [
        CachedProject(id: "p1", title: "ranga", root: root),
        CachedProject(id: "p2", title: "Docs", root: harness.box.directory + "/work/docs"),
      ])
    harness.gnome.agentSkills.appeared()
    #expect(await eventually { harness.gnome.agentSkillsFacts.projects.first?.choices.count == 3 })
    let rows = harness.gnome.agentSkillsFacts.projects
    #expect(rows[0].choices.map(\.name) == ["ranga-only", "ranga-ship", "swiftui"])
    #expect(rows[1].choices.map(\.name) == ["ranga-ship", "swiftui"])
  }

  @Test func aRequiredSkillThatIsNotInstalledIsStillOfferedSoItCanBeSwitchedOff() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    cache(harness, age: 60, projects: [CachedProject(id: "p1", title: "ranga", root: harness.box.directory + "/none")])
    // nothing installed anywhere (the sandbox home is empty): whether or not the read has landed, the required skill is offered
    let row = try #require(harness.gnome.agentSkillsFacts.projects.first)
    #expect(row.required == ["ranga-ship"] && row.isDefault)
    #expect(row.choices == [.init(name: "ranga-ship", isRequired: true)])
  }

  // MARK: Toggling

  @Test func rangaShowsItsDefaultAsSuchAndTheFirstToggleWritesAnExplicitChoice() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    try skill(harness, ".agents/skills", "ranga-ship")
    try skill(harness, ".agents/skills", "swiftui")
    cache(
      harness, age: 60, projects: [CachedProject(id: "p1", title: "ranga", root: harness.box.directory + "/work/ranga")]
    )
    harness.gnome.agentSkills.appeared()
    #expect(await eventually { harness.gnome.agentSkillsFacts.projects.first?.choices.count == 2 })
    var row = try #require(harness.gnome.agentSkillsFacts.projects.first)
    #expect(row.isDefault && row.required == ["ranga-ship"])
    #expect(harness.defaults.string(forKey: "gnome-required-skills") == nil)

    harness.gnome.agentSkills.setSkill("swiftui", required: true, in: "p1")
    row = try #require(harness.gnome.agentSkillsFacts.projects.first)
    #expect(!row.isDefault && row.required == ["ranga-ship", "swiftui"])  // the default's skill is kept
    #expect(row.choices.map(\.isRequired) == [true, true])
    #expect(harness.defaults.string(forKey: "gnome-required-skills") == "{\"p1\":[\"ranga-ship\",\"swiftui\"]}")

    harness.gnome.agentSkills.setSkill("ranga-ship", required: false, in: "p1")
    harness.gnome.agentSkills.setSkill("swiftui", required: false, in: "p1")
    row = try #require(harness.gnome.agentSkillsFacts.projects.first)
    #expect(row.required.isEmpty && !row.isDefault)  // an explicit "none" beats the default
    #expect(harness.defaults.string(forKey: "gnome-required-skills") == "{\"p1\":[]}")
  }

  @Test func switchingOffTheDefaultWritesAnEmptyChoiceAndTheRunSheetFollows() async throws {
    let harness = try Harness(bridge: FakeBridge(catalog: .success(catalog([("p1", "ranga", "/work/ranga")]))))
    defer { harness.finish() }
    try await harness.seed("Fix scroll")
    try await harness.sync()
    harness.gnome.presentRun(issue(1))
    guard case .run(let session)? = harness.gnome.sheet else { throw RunDialogTests.Failure() }
    #expect(await eventually { if case .ready = session.phase { true } else { false } })
    guard case .ready(let before) = session.phase else { throw RunDialogTests.Failure() }
    #expect(before.skills == ["ranga-ship"])
    harness.gnome.agentSkills.setSkill("ranga-ship", required: false, in: "p1")
    guard case .ready(let after) = session.phase else { throw RunDialogTests.Failure() }
    #expect(after.skills.isEmpty)
  }

  @Test func aSkillAlreadyInTheWantedStateWritesNothing() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    cache(harness, age: 60, projects: [CachedProject(id: "p1", title: "ranga", root: "/work/ranga")])
    harness.gnome.agentSkills.setSkill("ranga-ship", required: true, in: "p1")  // already required by the default
    harness.gnome.agentSkills.setSkill("other", required: false, in: "p1")  // already not required
    #expect(harness.defaults.string(forKey: "gnome-required-skills") == nil)
    #expect(harness.gnome.agentSkillsFacts.projects.first?.isDefault == true)
  }

  @Test func aToggleForAProjectThatIsNotCachedIsIgnored() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    harness.gnome.agentSkills.setSkill("x", required: true, in: "ghost")
    #expect(harness.defaults.string(forKey: "gnome-required-skills") == nil)
  }

  // MARK: Fixtures

  @Test func theFixtureModelServesItsOwnFactsAndFetchesNothing() {
    let gnome = previewGnome(.withAgentSkills(.sample()))
    #expect(gnome.agentSkillsFacts == AgentSkillsFacts.sample())
    gnome.agentSkills.reload()  // a fixture has no bridge: nothing happens
    gnome.agentSkills.appeared()
    #expect(gnome.agentSkillsFacts == AgentSkillsFacts.sample())
    #expect(gnome.agentSkillsFacts.projects.first?.isDefault == true)
  }
}
