// エージェント: the sixth Settings tab. Which skills an agent MUST use when a card is handed to it ("エージェントに任せる"),
// chosen per T3 Code project. One column at the Settings width: a header section (the explanation, 最終更新 with 「プロジェクトを
// 再読み込み」, the bridge's error text when the last fetch failed), then one section per cached project with its required skills
// as chips and a `Menu` of `Toggle`s to change them. Views read ONE Equatable value (`gnome.agentSkillsFacts`) and forward verbs
// to `gnome.agentSkills`; they read no file and ask T3 Code for nothing themselves (rules A1, A2): the model refreshes the
// project list and reads the installed skills when the pane appears. Project titles, roots and skill names are the owner's own
// text and are shown as `Text(verbatim:)`.

import GnomeDesign
import GnomeModel
import SwiftUI

/// Settings > エージェント.
struct AgentSkillsPane: View {
  @Environment(Gnome.self) private var gnome

  var body: some View {
    let facts = gnome.agentSkillsFacts
    Form {
      AgentSkillsHeader(facts: facts)
      if facts.projects.isEmpty {
        // While the first fetch is out the header already says so (and shows its progress): no "nothing yet" beside it.
        if !facts.isRefreshing { AgentSkillsEmpty() }
      } else {
        ForEach(facts.projects) { row in ProjectSkillsSection(row: row) }
      }
    }
    .formStyle(.grouped)
    .onAppear { gnome.agentSkills.appeared() }
  }
}

/// The explanation, when the list was last fetched and the button that fetches it again.
private struct AgentSkillsHeader: View {
  @Environment(Gnome.self) private var gnome
  let facts: AgentSkillsFacts

  var body: some View {
    let l10n = gnome.l10n
    Section {
      Text(verbatim: l10n.agentSkillsIntro).textRole(.body).foregroundStyle(GnomeColor.muted.color)
        .fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 8) {
        Text(verbatim: facts.updatedLabel).textRole(.meta).foregroundStyle(GnomeColor.secondary.color)
        if facts.isRefreshing {
          ProgressView().controlSize(.small)
          Text(verbatim: l10n.agentSkillsRefreshing).textRole(.meta).foregroundStyle(GnomeColor.secondary.color)
        }
        Spacer(minLength: 0)
        Button(l10n.agentSkillsReload) { gnome.agentSkills.reload() }.disabled(facts.isRefreshing)
      }
      if let error = facts.error {
        Text(verbatim: error).textRole(.runError).foregroundStyle(GnomeColor.danger.color).textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}

/// No project cached yet and no fetch out: what to do about it.
private struct AgentSkillsEmpty: View {
  @Environment(Gnome.self) private var gnome

  var body: some View {
    let l10n = gnome.l10n
    Section {
      Text(verbatim: l10n.agentSkillsEmptyTitle).textRole(.bodySemibold)
      Text(verbatim: l10n.agentSkillsEmptyBody).textRole(.body).foregroundStyle(GnomeColor.muted.color)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

/// One project: its title and root, the skills it requires (the built-in default is marked as such) and the menu that changes
/// them. A toggle writes the owner's explicit choice for this project.
private struct ProjectSkillsSection: View {
  @Environment(Gnome.self) private var gnome
  let row: AgentSkillsFacts.ProjectRow

  var body: some View {
    let l10n = gnome.l10n
    Section {
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: row.title).textRole(.bodySemibold).lineLimit(1).truncationMode(.tail)
        Text(verbatim: row.root).textRole(.monoHint).foregroundStyle(GnomeColor.tertiary.color)
          .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
      }
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 8) {
          Text(verbatim: l10n.agentSkillsRequired).textRole(.meta).foregroundStyle(GnomeColor.secondary.color)
          if row.isDefault {
            Text(verbatim: l10n.agentSkillsDefault).textRole(.meta).foregroundStyle(GnomeColor.tertiary.color)
          }
          Spacer(minLength: 0)
          Menu {
            ForEach(row.choices) { choice in
              Toggle(
                choice.name,
                isOn: Binding(
                  get: { choice.isRequired },
                  set: { gnome.agentSkills.setSkill(choice.name, required: $0, in: row.id) }))
            }
          } label: {
            Text(verbatim: l10n.agentSkillsChoose)
          }
          .fixedSize().disabled(row.choices.isEmpty)
        }
        if row.required.isEmpty {
          Text(verbatim: l10n.skillsNone).textRole(.meta).foregroundStyle(GnomeColor.tertiary.color)
        } else {
          FlowLayout {
            ForEach(row.required, id: \.self) { name in Chip { Text(verbatim: name) } }
          }
          .accessibilityElement(children: .combine)
        }
        if row.choices.isEmpty {
          Text(verbatim: l10n.agentSkillsNoneInstalled).textRole(.meta).foregroundStyle(GnomeColor.tertiary.color)
        }
      }
    }
  }
}
