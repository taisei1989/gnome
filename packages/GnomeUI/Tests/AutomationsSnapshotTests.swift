// Snapshots (rule A17) of Settings > 定期実行 and of the scheduler row on a card's timeline. The pane is hosted at the Settings
// width and the tab's minimum height. Fixtures only: no manifest of the owner is read.

import AppKit
import GnomeDesign
import GnomeModel
import SwiftUI
import Testing

@testable import GnomeUI

extension GnomeUISuite {
  @MainActor
  @Suite("Automations")
  struct AutomationsSnapshots {
    private var width: Int { Int(Metric.settingsWidth) }
    private var height: Int { 1000 }  // taller than the window: the Form scrolls there, the snapshot shows it whole

    private func tab(
      _ name: String, _ facts: AutomationsFacts, language: AppLanguage = .ja,
      modes: [Snapshot.Mode] = Snapshot.standardModes
    ) -> [Snapshot.Shot] {
      let gnome = Fixture.gnome(board: .withAutomations(facts, language: language), language: language)
      return Snapshot.captureAll(name, modes: modes, size: CGSize(width: width, height: height)) {
        AutomationsPane().environment(gnome).tint(GnomeColor.accent.color)
      }
    }

    @Test func runHistoryShowsTheRecordsOfOneScheduler() {
      let shots = tab("settings-automations-runs", .sample())
      Expect.rendered(shots, width: width, height: height, minInk: 0.01)
    }

    @Test func aHighlightedRunHasARing() {
      let plain = tab("settings-automations-runs-plain", .sample(), modes: [.light])
      let ringed = tab("settings-automations-runs-highlighted", .sample(highlighted: true), modes: [.light])
      Expect.rendered(ringed, width: width, height: height, minInk: 0.01)
      for (with, without) in zip(ringed, plain) {
        #expect(with.pixels() != without.pixels(), "\(with.mode): the opened run is marked")
      }
    }

    @Test func promptsShowTheFilesAndTheSelectedText() {
      let shots = tab("settings-automations-prompts", .sample(tab: .prompts))
      Expect.rendered(shots, width: width, height: height, minInk: 0.01)
    }

    @Test func theLogTabShowsTheTail() {
      let shots = tab("settings-automations-log", .sample(tab: .log), modes: Snapshot.plainModes)
      Expect.rendered(shots, width: width, height: height, minInk: 0.01)
    }

    @Test func noManifestsExplainsWhereToPutThem() {
      let empty = tab("settings-automations-empty", .empty())
      Expect.rendered(empty, width: width, height: height, minInk: 0.003)
      let broken = tab("settings-automations-empty-broken", .empty(broken: true), modes: Snapshot.plainModes)
      Expect.rendered(broken, width: width, height: height, minInk: 0.003)
    }

    @Test func brokenManifestsAreListedBesideTheSchedulers() {
      let shots = tab("settings-automations-broken", .sample(), modes: Snapshot.plainModes)
      Expect.rendered(shots, width: width, height: height, minInk: 0.01)
    }

    @Test func theTabReadsInEnglish() {
      let shots = tab("settings-automations-en", .sample(language: .en), language: .en, modes: Snapshot.plainModes)
      Expect.rendered(shots, width: width, height: height, minInk: 0.01)
    }

    @Test func theCardTimelineHasTheSchedulerRow() {
      let board = PreviewBoard.withAutomations(.sample())
      let gnome = Fixture.gnome(open: "TB-3", board: board)
      let facts = Fixture.facts(3, in: gnome)
      #expect(
        facts.timeline.contains {
          if case .automation(_, _, let label, let source, _, _) = $0 {
            label == "会議 → タスク が更新" && source == "実証実験WG定例"
          } else {
            false
          }
        })
      let shots = Snapshot.captureAll(
        "inspector-timeline-automation", size: CGSize(width: 520, height: 300)
      ) {
        OnBoard(gnome, padding: 24) {
          ActivitySection(issue: facts).frame(maxWidth: .infinity, alignment: .topLeading)
        }
      }
      Expect.rendered(shots, width: 520, height: 300, minInk: 0.005)
    }

    @Test func theCommandIsOnlyInTheViewMenu() {
      let bar = MenuBarRows()
      #expect(bar.view == [.setLayout(.board), .setLayout(.list), .showAutomations], "after the two layouts")
      #expect(![bar.app, bar.file, bar.edit, bar.issue.all].contains { $0.contains(.showAutomations) })
      #expect(!AppCommand.items(on: .toolbar).contains(.showAutomations))
    }
  }
}
