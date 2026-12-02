// The agent skills installed on this machine, found on disk: a skill is a directory that holds a `SKILL.md`. Read-only
// (rule I3: nothing here writes a file) and not part of the frozen `taskboard` contract (R4). A missing directory, an
// unreadable one or a plain file in the list is simply not a skill; nothing here throws.
//
// Where skills live (the conventions of Claude Code and the shared agent-skills layout):
//   <home>/.agents/skills/<name>/SKILL.md          every project on this machine
//   <home>/.claude/skills/<name>/SKILL.md          every project on this machine
//   <projectRoot>/.claude/skills/<name>/SKILL.md   that project only
//   <projectRoot>/.agents/skills/<name>/SKILL.md   that project only
// A symbolic link to a skill directory counts (`~/.claude/skills/x -> ../../.agents/skills/x` is common). A name that starts
// with a dot (`.system`, `.git`) is not a skill.
//
// MARK: Usage
//
//   let names = discoverSkills(home: processes.homeDirectory, projectRoot: "/work/ranga")   // ["ranga-ship", "swiftui", ...]
//   // the Settings pane asks for every cached project at once, off the main actor
//   let byRoot = await discoverSkills(home: home, projectRoots: projects.map(\.root))       // [root: names]

internal import Foundation

/// The names of the skills available to `projectRoot` (every machine-wide one plus the project's own), unique and sorted.
/// `projectRoot` nil, or empty, lists the machine-wide skills only.
public func discoverSkills(home: String, projectRoot: String?) -> [String] {
  var directories = [home + "/.agents/skills", home + "/.claude/skills"]
  if let projectRoot, !projectRoot.isEmpty {
    let root = projectRoot.hasSuffix("/") && projectRoot.count > 1 ? String(projectRoot.dropLast()) : projectRoot
    directories += [root + "/.claude/skills", root + "/.agents/skills"]
  }
  var names = Set<String>()
  let files = FileManager.default
  for directory in directories {
    for entry in (try? files.contentsOfDirectory(atPath: directory)) ?? [] where !entry.hasPrefix(".") {
      var isDirectory: ObjCBool = false
      // `fileExists` follows symbolic links, so a linked skill directory is a directory here.
      guard files.fileExists(atPath: directory + "/" + entry, isDirectory: &isDirectory), isDirectory.boolValue,
        files.fileExists(atPath: directory + "/" + entry + "/SKILL.md")
      else { continue }
      names.insert(entry)
    }
  }
  return names.sorted()
}

/// `discoverSkills(home:projectRoot:)` for several projects, keyed by root. `@concurrent`: the directory reads run on the
/// global executor, never on the caller's (the app's main) actor.
@concurrent
public func discoverSkills(home: String, projectRoots: [String]) async -> [String: [String]] {
  var found: [String: [String]] = [:]
  for root in projectRoots where found[root] == nil {
    found[root] = discoverSkills(home: home, projectRoot: root)
  }
  return found
}
