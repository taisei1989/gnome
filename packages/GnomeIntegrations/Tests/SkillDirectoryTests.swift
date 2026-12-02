// Skill discovery on temp directories (rule R6: never the real ~/.claude or ~/.agents).

import Foundation
import Testing

@testable import GnomeIntegrations

@Suite("Skill directory")
struct SkillDirectoryTests {
  private func skill(_ temp: TempDirectory, _ place: String, _ name: String) throws {
    try temp.write("\(place)/\(name)/SKILL.md", "---\nname: \(name)\n---\n")
  }

  @Test func findsEverySkillDirectoryInTheMachineWideAndProjectPlaces() throws {
    let temp = try TempDirectory()
    defer { temp.remove() }
    try skill(temp, "home/.agents/skills", "ranga-ship")
    try skill(temp, "home/.claude/skills", "swiftui")
    try skill(temp, "work/ranga/.claude/skills", "ranga-only")
    try skill(temp, "work/ranga/.agents/skills", "ranga-agents")
    let names = discoverSkills(home: temp.file("home"), projectRoot: temp.file("work/ranga"))
    #expect(names == ["ranga-agents", "ranga-only", "ranga-ship", "swiftui"])
  }

  @Test func aProjectsOwnSkillsAreNotAnotherProjects() throws {
    let temp = try TempDirectory()
    defer { temp.remove() }
    try skill(temp, "home/.claude/skills", "global")
    try skill(temp, "work/a/.claude/skills", "only-a")
    #expect(discoverSkills(home: temp.file("home"), projectRoot: temp.file("work/b")) == ["global"])
    #expect(discoverSkills(home: temp.file("home"), projectRoot: nil) == ["global"])
    #expect(discoverSkills(home: temp.file("home"), projectRoot: "") == ["global"])
    #expect(discoverSkills(home: temp.file("home"), projectRoot: temp.file("work/a")) == ["global", "only-a"])
  }

  @Test func theSameNameInTwoPlacesIsListedOnceAndTheListIsSorted() throws {
    let temp = try TempDirectory()
    defer { temp.remove() }
    for name in ["zeta", "alpha", "mid"] { try skill(temp, "home/.agents/skills", name) }
    try skill(temp, "home/.claude/skills", "alpha")
    try skill(temp, "work/p/.claude/skills", "mid")
    #expect(discoverSkills(home: temp.file("home"), projectRoot: temp.file("work/p")) == ["alpha", "mid", "zeta"])
  }

  @Test func missingDirectoriesAreFine() throws {
    let temp = try TempDirectory()
    defer { temp.remove() }
    #expect(discoverSkills(home: temp.file("nowhere"), projectRoot: temp.file("also/nowhere")).isEmpty)
  }

  @Test func aDirectoryWithoutASkillFileAHiddenOneAndAPlainFileAreNotSkills() throws {
    let temp = try TempDirectory()
    defer { temp.remove() }
    try skill(temp, "home/.claude/skills", "real")
    try temp.write("home/.claude/skills/no-skill-file/README.md", "x")
    try skill(temp, "home/.claude/skills", ".system")
    try temp.write("home/.claude/skills/loose.md", "x")
    // SKILL.md must be a file inside the directory, not the directory name itself
    try temp.write("home/.claude/skills/SKILL.md", "x")
    #expect(discoverSkills(home: temp.file("home"), projectRoot: nil) == ["real"])
  }

  @Test func aLinkedSkillDirectoryCountsAndABrokenLinkDoesNot() throws {
    let temp = try TempDirectory()
    defer { temp.remove() }
    try skill(temp, "home/.agents/skills", "shared")
    try FileManager.default.createDirectory(
      atPath: temp.file("home/.claude/skills"), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      atPath: temp.file("home/.claude/skills/shared"), withDestinationPath: temp.file("home/.agents/skills/shared"))
    try FileManager.default.createSymbolicLink(
      atPath: temp.file("home/.claude/skills/dangling"), withDestinationPath: temp.file("home/gone"))
    #expect(discoverSkills(home: temp.file("home"), projectRoot: nil) == ["shared"])
  }

  @Test func aTrailingSlashOnTheProjectRootIsTheSameProject() throws {
    let temp = try TempDirectory()
    defer { temp.remove() }
    try skill(temp, "work/p/.claude/skills", "mine")
    #expect(discoverSkills(home: temp.file("home"), projectRoot: temp.file("work/p") + "/") == ["mine"])
  }

  @Test func severalProjectsAreReadAtOnceKeyedByRoot() async throws {
    let temp = try TempDirectory()
    defer { temp.remove() }
    try skill(temp, "home/.claude/skills", "global")
    try skill(temp, "work/a/.claude/skills", "only-a")
    let a = temp.file("work/a")
    let b = temp.file("work/b")
    let found = await discoverSkills(home: temp.file("home"), projectRoots: [a, b, a])
    #expect(found == [a: ["global", "only-a"], b: ["global"]])
  }
}
