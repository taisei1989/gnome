// Required skills: the skills an agent MUST use when a card is handed to it ("エージェントに任せる"), chosen per T3 Code project.
//
// `t3 thread start` has no skill flag and the T3 bridge contract is frozen (`T3Bridge`, `bridge-probe.mjs`), so a skill is
// "applied" through the message: `RunSession.start()` appends a directive to the trimmed message when the project requires
// any. The editable message in the sheet never holds the directive; it is added at send time only, and the run record, the
// thread title and the bridge are unchanged.
//
// Which skills a project requires is `Preferences.requiredSkills(projectID:title:root:)`: the explicit choice from
// Settings > エージェント when there is one (an empty list is a choice too), else the built-in default below.
//
// MARK: Usage
//
//   RequiredSkillPolicy.defaultSkills(title: "ranga", root: "/work/ranga")            // ["ranga-ship"]
//   messageWithRequiredSkills("# TB-1 Fix", skills: ["ranga-ship"])                  // the message + the directive
//   messageWithRequiredSkills("# TB-1 Fix", skills: [])                              // unchanged

/// Product policy: what a project requires until the owner chooses otherwise in Settings.
enum RequiredSkillPolicy {
  /// The project whose hand-offs must always ship through its skill: matched by its T3 title or by the last component of
  /// its root, case-insensitively (`Ranga`, `/Users/me/work/ranga/`).
  static let rangaProject = "ranga"
  static let rangaSkill = "ranga-ship"

  /// `["ranga-ship"]` for ranga, nothing for any other project.
  static func defaultSkills(title: String, root: String) -> [String] {
    let wanted = rangaProject
    let titleMatches = title.trimmingWhitespace().lowercased() == wanted
    let rootMatches = root.split(separator: "/").last.map { $0.lowercased() == wanted } ?? false
    return titleMatches || rootMatches ? [rangaSkill] : []
  }
}

/// The names as stored: trimmed, no empty one, no duplicate, in alphabetical order, so the directive reads the same on
/// every machine and a toggle never reorders what the owner already chose.
func normalizedSkillNames(_ names: [String]) -> [String] {
  Array(Set(names.map { $0.trimmingWhitespace() }.filter { !$0.isEmpty })).sorted()
}

/// Wire text for the AGENT, not UI: it is read by the model that receives the thread, in the language of `ticketPrompt`'s
/// own scaffolding (`Tags:`, `Links:`), so it is a constant here and not an `L10n` entry (rule A6 covers what a person
/// reads in the app; R13/R16 do not apply to agent-facing text).
enum RequiredSkillsDirective {
  static let rule = "---"
  static let heading = "Required skills:"
  static let instruction =
    "before starting any work, you MUST load each of the following skills and follow their instructions:"
}

/// `message` followed by a blank line, a rule and the directive naming each skill in backticks, in the order given. No
/// skills: `message` exactly as it is.
///
///     <message>
///
///     ---
///     Required skills: before starting any work, you MUST load each of the following skills and follow their instructions: `ranga-ship`, `other-skill`
func messageWithRequiredSkills(_ message: String, skills: [String]) -> String {
  let names = skills.map { $0.trimmingWhitespace() }.filter { !$0.isEmpty }
  guard !names.isEmpty else { return message }
  let list = names.map { "`\($0)`" }.joined(separator: ", ")
  return
    "\(message)\n\n\(RequiredSkillsDirective.rule)\n\(RequiredSkillsDirective.heading) \(RequiredSkillsDirective.instruction) \(list)"
}

extension String {
  /// White space (`Character.isWhitespace`) off both ends. Skill and project names are the app's own text (a directory name,
  /// a T3 title), not wire text, so this is not a `JSString` job (rule R3 covers the board's wire text).
  fileprivate func trimmingWhitespace() -> String {
    var text = Substring(self)
    while let first = text.first, first.isWhitespace { text.removeFirst() }
    while let last = text.last, last.isWhitespace { text.removeLast() }
    return String(text)
  }
}
