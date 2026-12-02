// Snapshots (rule A17) of Settings > エージェント: the cached projects with their required skills, the built-in default's note,
// the empty state, a fetch in flight and a failed one. The pane is hosted at the Settings width; the Form scrolls in the window,
// so the snapshot is taller than the window and shows it whole. Fixtures only: no T3 Code, no skills directory is read.

import AppKit
import GnomeDesign
import GnomeModel
import SwiftUI
import Testing

@testable import GnomeUI

extension GnomeUISuite {
  @MainActor
  @Suite("Agent skills")
  struct AgentSkillsSnapshots {
    private var width: Int { Int(Metric.settingsWidth) }

    private func pane(
      _ name: String, _ facts: AgentSkillsFacts, language: AppLanguage = .ja, height: Int = 760,
      modes: [Snapshot.Mode] = Snapshot.standardModes
    ) -> [Snapshot.Shot] {
      let gnome = Fixture.gnome(board: .withAgentSkills(facts, language: language), language: language)
      return Snapshot.captureAll(name, modes: modes, size: CGSize(width: width, height: height)) {
        AgentSkillsPane().environment(gnome).tint(GnomeColor.accent.color)
      }
    }

    @Test func eachProjectListsItsRequiredSkillsAndMarksTheBuiltInDefault() {
      let shots = pane("settings-agents", .sample())
      Expect.rendered(shots, width: width, height: 760, minInk: 0.01)
    }

    @Test func theTabReadsInEnglish() {
      let shots = pane(
        "settings-agents-en", .sample(language: .en), language: .en, modes: Snapshot.plainModes)
      Expect.rendered(shots, width: width, height: 760, minInk: 0.01)
    }

    @Test func noProjectCachedYetExplainsHowToGetThem() {
      let shots = pane("settings-agents-empty", .empty(), height: 320)
      Expect.rendered(shots, width: width, height: 320, minInk: 0.003)
      let loading = pane("settings-agents-empty-loading", .empty(refreshing: true), height: 320, modes: [.light])
      Expect.rendered(loading, width: width, height: 320, minInk: 0.003)
      for (idle, busy) in zip(shots.filter { $0.mode == .light }, loading) {
        #expect(idle.pixels() != busy.pixels(), "the fetch in flight is visible")
      }
    }

    @Test func aFailedReloadShowsTheBridgesTextAboveTheKeptProjects() {
      let facts = AgentSkillsFacts.sample().with(
        refreshing: false, error: "T3 Code が起動していません。アプリを開いてからやり直してください。")
      let shots = pane("settings-agents-error", facts, modes: Snapshot.plainModes)
      Expect.rendered(shots, width: width, height: 760, minInk: 0.01)
      for shot in shots {
        Expect.contains(shot, .danger, in: CGRect(x: 0, y: 0, width: 560, height: 220), tolerance: 0.1, "error text")
      }
    }

    @Test func aReloadInFlightDisablesTheButtonAndShowsProgress() {
      let busy = pane("settings-agents-refreshing", AgentSkillsFacts.sample().with(refreshing: true), modes: [.light])
      let idle = pane("settings-agents-idle", .sample(), modes: [.light])
      Expect.rendered(busy, width: width, height: 760, minInk: 0.01)
      for (with, without) in zip(busy, idle) {
        #expect(with.pixels() != without.pixels(), "the header changes while the fetch is out")
      }
    }

    @Test func theModelServesTheFactsAndTheSixthTabExists() {
      let gnome = Fixture.gnome(board: .withAgentSkills(.sample()))
      #expect(gnome.agentSkillsFacts.projects.map(\.title).first == "ranga")
      #expect(SettingsTab.allCases.last == .agents)
      #expect(gnome.l10n.agents == "エージェント")
      #expect(Fixture.gnome(language: .en).l10n.agents == "Agents")
    }
  }
}
