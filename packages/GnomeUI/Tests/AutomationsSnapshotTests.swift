// Snapshots (rule A17) of the 定期実行 sheet and of the scheduler row on a card's timeline. The sheet is hosted at its own
// size; the system draws the sheet chrome around it in the app. Fixtures only: no manifest of the owner is read.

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
    private var width: Int { Int(Metric.automationsSheet.width) }
    private var height: Int { Int(Metric.automationsSheet.height) }

    private func sheet(
      _ name: String, _ facts: AutomationsFacts, language: AppLanguage = .ja,
      modes: [Snapshot.Mode] = Snapshot.standardModes
    ) -> [Snapshot.Shot] {
      let gnome = Fixture.gnome(board: .withAutomations(facts, language: language), language: language)
      return Snapshot.captureAll(name, modes: modes, size: CGSize(width: width, height: height)) {
        AutomationsSheetView().environment(gnome).background(GnomeColor.bg.color).tint(GnomeColor.accent.color)
      }
    }

    @Test func runHistoryShowsTheRecordsOfOneScheduler() {
      let shots = sheet("sheet-automations-runs", .sample())
      Expect.rendered(shots, width: width, height: height, minInk: 0.01)
      for shot in shots {
        // the failed record's badge text and the failed scheduler's dot are --danger
        Expect.contains(
          shot, .danger, in: CGRect(x: 280, y: 250, width: 700, height: 260), tolerance: 0.05, "failed record")
      }
    }

    @Test func aHighlightedRunHasARing() {
      let plain = sheet("sheet-automations-runs-plain", .sample(), modes: [.light])
      let ringed = sheet("sheet-automations-runs-highlighted", .sample(highlighted: true), modes: [.light])
      Expect.rendered(ringed, width: width, height: height, minInk: 0.01)
      for (with, without) in zip(ringed, plain) {
        #expect(with.pixels() != without.pixels(), "\(with.mode): the opened run is marked")
      }
    }

    @Test func promptsShowTheFilesAndTheSelectedText() {
      let shots = sheet("sheet-automations-prompts", .sample(tab: .prompts))
      Expect.rendered(shots, width: width, height: height, minInk: 0.01)
    }

    @Test func theLogTabShowsTheTail() {
      let shots = sheet("sheet-automations-log", .sample(tab: .log), modes: Snapshot.plainModes)
      Expect.rendered(shots, width: width, height: height, minInk: 0.01)
    }

    @Test func noManifestsExplainsWhereToPutThem() {
      let empty = sheet("sheet-automations-empty", .empty())
      Expect.rendered(empty, width: width, height: height, minInk: 0.003)
      let broken = sheet("sheet-automations-empty-broken", .empty(broken: true), modes: Snapshot.plainModes)
      Expect.rendered(broken, width: width, height: height, minInk: 0.003)
      for shot in broken {
        Expect.contains(shot, .warn, in: CGRect(x: 20, y: 198, width: 150, height: 20), tolerance: 0.03, "broken title")
      }
    }

    @Test func theSheetReadsInEnglish() {
      let shots = sheet(
        "sheet-automations-en", .sample(language: .en), language: .en, modes: Snapshot.plainModes)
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

    @Test func theCommandIsOnEverySurfaceOfTheTable() {
      let bar = MenuBarRows()
      #expect(bar.view == [.showAutomations])
      #expect(AppCommand.items(on: .toolbar).contains(.showAutomations))
      #expect(AppCommand.items(on: .sidebarFooter) == [.showAutomations])
    }
  }
}
