// Required skills (docs/adr/0002-ui-map.md, Settings > エージェント): the directive appended to a hand-off, the built-in default
// for ranga, and the preferences that hold the project cache and the owner's explicit choices. Every UserDefaults is a suite of
// its own (rule R6/A12: never the real preferences).

import Foundation
import Testing

@testable import GnomeModel

@MainActor
@Suite("Required skills")
struct RequiredSkillsTests {
  // MARK: The directive

  @Test func noSkillsLeaveTheMessageExactlyAsItIs() {
    #expect(messageWithRequiredSkills("# TB-1 Fix\n\nbody", skills: []) == "# TB-1 Fix\n\nbody")
    #expect(messageWithRequiredSkills("m", skills: ["", "  "]) == "m")
  }

  @Test func theDirectiveFollowsTheMessageAfterABlankLineAndARule() {
    #expect(
      messageWithRequiredSkills("# TB-1 Fix", skills: ["ranga-ship"])
        == """
        # TB-1 Fix

        ---
        Required skills: before starting any work, you MUST load each of the following skills and follow their instructions: `ranga-ship`
        """)
  }

  @Test func everySkillIsNamedInBackticksInTheOrderGiven() {
    let text = messageWithRequiredSkills("m", skills: ["ranga-ship", " other-skill ", "", "third"])
    #expect(text.hasSuffix(": `ranga-ship`, `other-skill`, `third`"))
    #expect(text.hasPrefix("m\n\n---\nRequired skills:"))
  }

  // MARK: The built-in default

  @Test func rangaRequiresRangaShipByTitleOrByRootFolder() {
    #expect(RequiredSkillPolicy.defaultSkills(title: "ranga", root: "/work/x") == ["ranga-ship"])
    #expect(RequiredSkillPolicy.defaultSkills(title: " Ranga ", root: "/work/x") == ["ranga-ship"])
    #expect(RequiredSkillPolicy.defaultSkills(title: "Web", root: "/Users/me/work/ranga") == ["ranga-ship"])
    #expect(RequiredSkillPolicy.defaultSkills(title: "Web", root: "/Users/me/work/Ranga/") == ["ranga-ship"])
  }

  @Test func otherProjectsRequireNothingByDefault() {
    #expect(RequiredSkillPolicy.defaultSkills(title: "gnome", root: "/work/gnome").isEmpty)
    #expect(RequiredSkillPolicy.defaultSkills(title: "ranga-web", root: "/work/ranga-web").isEmpty)
    // only the LAST path component counts
    #expect(RequiredSkillPolicy.defaultSkills(title: "web", root: "/work/ranga/web").isEmpty)
    #expect(RequiredSkillPolicy.defaultSkills(title: "", root: "").isEmpty)
  }

  // MARK: Preferences: the project cache

  @Test func theProjectCacheIsWrittenAndReadAtTheNextLaunch() {
    let defaults = freshDefaults()
    let preferences = Preferences(defaults: defaults)
    #expect(preferences.projectCache == nil)
    let when = Date(timeIntervalSince1970: 1_764_500_000)
    preferences.cacheProjects(
      [
        CachedProject(id: "p1", title: "ranga", root: "/work/ranga"),
        CachedProject(id: "p2", title: "Docs", root: "/work/docs"),
      ], at: when)

    let next = Preferences(defaults: defaults)
    #expect(next.projectCache?.projects.map(\.title) == ["ranga", "Docs"])
    #expect(next.projectCache?.projects.first?.root == "/work/ranga")
    #expect(next.projectCache?.date == when)
    let json = defaults.string(forKey: "gnome-t3-projects") ?? ""
    #expect(json.contains("\"cachedAt\":1764500000") && json.contains("\"title\":\"ranga\""))
  }

  @Test func aNewFetchReplacesTheCacheAndAnEmptyListIsCachedToo() {
    let defaults = freshDefaults()
    let preferences = Preferences(defaults: defaults)
    preferences.cacheProjects([CachedProject(id: "p1", title: "a", root: "/a")], at: Date(timeIntervalSince1970: 10))
    preferences.cacheProjects([], at: Date(timeIntervalSince1970: 20))
    #expect(Preferences(defaults: defaults).projectCache == ProjectCache(projects: [], cachedAt: 20))
  }

  @Test func anUnreadableCacheReadsAsNoCache() {
    let defaults = freshDefaults()
    defaults.set("{not json", forKey: "gnome-t3-projects")
    #expect(Preferences(defaults: defaults).projectCache == nil)
    defaults.set("{\"projects\":[{\"id\":1}],\"cachedAt\":\"x\"}", forKey: "gnome-t3-projects")
    #expect(Preferences(defaults: defaults).projectCache == nil)
  }

  // MARK: Preferences: the required skills

  @Test func anExplicitChoiceIsStoredNormalizedAndReadAtTheNextLaunch() {
    let defaults = freshDefaults()
    let preferences = Preferences(defaults: defaults)
    preferences.setRequiredSkills(["zeta", " alpha ", "zeta", ""], for: "p1")
    #expect(preferences.requiredSkills(projectID: "p1", title: "Gnome", root: "/work/gnome") == ["alpha", "zeta"])
    #expect(defaults.string(forKey: "gnome-required-skills") == "{\"p1\":[\"alpha\",\"zeta\"]}")
    let next = Preferences(defaults: defaults)
    #expect(next.requiredSkills(projectID: "p1", title: "Gnome", root: "/work/gnome") == ["alpha", "zeta"])
    #expect(next.requiredSkills(projectID: "p2", title: "Docs", root: "/work/docs").isEmpty)
  }

  @Test func withoutAChoiceRangaFallsBackToTheDefaultByTitleAndByRoot() {
    let preferences = Preferences(defaults: freshDefaults())
    #expect(preferences.requiredSkills(projectID: "p1", title: "ranga", root: "/anywhere") == ["ranga-ship"])
    #expect(preferences.requiredSkills(projectID: "p2", title: "Web", root: "/work/ranga") == ["ranga-ship"])
    #expect(preferences.requiredSkills(projectID: "p3", title: "gnome", root: "/work/gnome").isEmpty)
    #expect(!preferences.hasExplicitSkills(projectID: "p1"))
  }

  @Test func anExplicitChoiceOverridesTheDefaultEvenWhenItIsEmpty() {
    let defaults = freshDefaults()
    let preferences = Preferences(defaults: defaults)
    preferences.setRequiredSkills([], for: "p1")
    #expect(preferences.requiredSkills(projectID: "p1", title: "ranga", root: "/work/ranga").isEmpty)
    #expect(preferences.hasExplicitSkills(projectID: "p1"))
    // still empty after a relaunch: "none" is a choice, not an absence
    #expect(
      Preferences(defaults: defaults).requiredSkills(projectID: "p1", title: "ranga", root: "/work/ranga").isEmpty)
    preferences.setRequiredSkills(["other"], for: "p1")
    #expect(preferences.requiredSkills(projectID: "p1", title: "ranga", root: "/work/ranga") == ["other"])
  }

  @Test func theSameChoiceTwiceWritesOnce() {
    let defaults = freshDefaults()
    let preferences = Preferences(defaults: defaults)
    preferences.setRequiredSkills(["a"], for: "p1")
    defaults.set("sentinel", forKey: "gnome-required-skills")
    preferences.setRequiredSkills(["a"], for: "p1")  // unchanged: nothing is written over the sentinel
    #expect(defaults.string(forKey: "gnome-required-skills") == "sentinel")
  }

  @Test func unreadableChoicesReadAsNoChoicesSoTheDefaultsApplyAgain() {
    let defaults = freshDefaults()
    defaults.set("[1,2", forKey: "gnome-required-skills")
    let preferences = Preferences(defaults: defaults)
    #expect(preferences.requiredSkills(projectID: "p1", title: "ranga", root: "/x") == ["ranga-ship"])
    defaults.set("{\"p1\":\"not a list\"}", forKey: "gnome-required-skills")
    #expect(
      Preferences(defaults: defaults).requiredSkills(projectID: "p1", title: "ranga", root: "/x") == ["ranga-ship"])
  }
}
