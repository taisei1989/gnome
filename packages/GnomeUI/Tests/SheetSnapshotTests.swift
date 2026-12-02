// Snapshots (rule A17) of the two sheets (New issue, Run with agent in every phase) and of Settings. The sheet bodies
// are hosted directly at their widths; the system draws the sheet chrome around them in the app.

import AppKit
import GnomeDesign
import GnomeModel
import SwiftUI
import Testing

@testable import GnomeModel
@testable import GnomeUI

extension GnomeUISuite {
  @MainActor
  @Suite("Sheets and Settings")
  struct SheetSnapshots {
    // MARK: Fixtures

    static func form(
      options: [RunForm.OptionControl] = [
        .menu(
          id: "effort", label: "Effort",
          values: [
            .init(id: "low", label: "low"), .init(id: "medium", label: "medium"), .init(id: "high", label: "high"),
          ],
          selected: "medium"),
        .toggle(id: "fastMode", label: "fastMode", isOn: true),
      ], skills: [String] = ["ranga-ship"]
    ) -> RunForm {
      RunForm(
        projects: [
          .init(id: "p1", label: "gnome"), .init(id: "p2", label: "taskboard-web"),
        ],
        providers: [
          .init(id: "claude", name: "Claude", logoKey: "claudeAgent"),
          .init(id: "codex", name: "Codex", logoKey: "codex"),
          .init(id: "acp", name: "Devin", logoKey: "acpRegistry:devin"),
          .init(id: "mystery", name: "Orbit", logoKey: "unknown-driver"),
        ],
        models: [.init(id: "sonnet", label: "Sonnet 5.5"), .init(id: "opus", label: "Opus 5")],
        options: options, projectID: "p1", providerID: "claude", modelID: "sonnet",
        projectRoot: "/example/projects/gnome", skills: skills)
    }

    private func runSheet(_ name: String, phase: RunSession.Phase, height: Int) -> [Snapshot.Shot] {
      let gnome = Fixture.gnome()
      let session = RunSession(
        previewTaskID: "TB-5", message: "# TB-5 リンクのタイトルをGitHub・Notion・Slackから取得する\n\nTags: links, feature",
        phase: phase, owner: gnome)
      return Snapshot.captureAll(name, size: CGSize(width: Int(Metric.sheetWidth.run), height: height)) {
        RunSheetView(session: session).environment(gnome).background(GnomeColor.bg.color).tint(GnomeColor.accent.color)
      }
    }

    // MARK: New issue

    @Test func newIssueSheet() {
      let gnome = Fixture.gnome()
      let state = NewIssueSheet(status: .inProgress)
      let shots = Snapshot.captureAll(
        "sheet-new-issue", size: CGSize(width: Int(Metric.sheetWidth.newIssue), height: 220)
      ) {
        NewIssueSheetView(state: state).environment(gnome).background(GnomeColor.bg.color).tint(GnomeColor.accent.color)
      }
      Expect.rendered(shots, width: Int(Metric.sheetWidth.newIssue), height: 220, minInk: 0.003)
    }

    // MARK: Run with agent

    @Test func runSheetLoading() {
      let shots = runSheet("sheet-run-loading", phase: .loading, height: 190)
      Expect.rendered(shots, width: Int(Metric.sheetWidth.run), height: 190, minInk: 0.003)
      // The sheet advertises its form-sized ideal height from `.loading`, so macOS `.sheet` never locks at the small
      // spinner height when `.ready(form)` arrives.
      let gnome = Fixture.gnome()
      let session = RunSession(previewTaskID: "TB-5", message: "", phase: .loading, owner: gnome)
      let hosting = NSHostingView(rootView: RunSheetView(session: session).environment(gnome))
      let fitting = hosting.fittingSize
      #expect(fitting.width == Metric.sheetWidth.run)
      #expect(fitting.height >= Metric.runSheetIdealHeight)
    }

    @Test func runSheetReady() {
      let shots = runSheet("sheet-run-ready", phase: .ready(Self.form()), height: 520)
      Expect.rendered(shots, width: Int(Metric.sheetWidth.run), height: 520, minInk: 0.01)
    }

    @Test func runSheetShowsTheRequiredSkillsDirectlyUnderTheMessage() {
      let many = ["ranga-ship", "swiftui-pro", "git-commit", "a-skill-with-a-rather-long-name", "another-skill"]
      let shots = runSheet("sheet-run-skills", phase: .ready(Self.form(skills: many)), height: 560)
      Expect.rendered(shots, width: Int(Metric.sheetWidth.run), height: 560, minInk: 0.01)
      let none = runSheet("sheet-run-skills-none", phase: .ready(Self.form(skills: [])), height: 520)
      Expect.rendered(none, width: Int(Metric.sheetWidth.run), height: 520, minInk: 0.01)
      let single = runSheet("sheet-run-skills-one", phase: .ready(Self.form()), height: 520)
      // The skills row sits directly under the message editor: against the form that says 「なし」, the header and the editor
      // above are identical, the band under the editor differs (chips against plain text), and everything from the Project
      // field down is identical, so the row takes the same room whatever it holds.
      let width = CGFloat(Metric.sheetWidth.run)
      let above = CGRect(x: 0, y: 0, width: width, height: 196)
      let band = CGRect(x: 0, y: 196, width: width, height: 36)
      let below = CGRect(x: 0, y: 232, width: width, height: 520 - 232)
      for (chips, empty) in zip(single, none) {
        #expect(chips.pixels(in: above) == empty.pixels(in: above), "\(chips.mode): above the row nothing changes")
        #expect(chips.pixels(in: band) != empty.pixels(in: band), "\(chips.mode): the row changes with the skills")
        #expect(chips.pixels(in: below) == empty.pixels(in: below), "\(chips.mode): below the row nothing changes")
      }
    }

    @Test func runSheetSkillsRowReadsInEnglish() {
      let gnome = Fixture.gnome(language: .en)
      let session = RunSession(
        previewTaskID: "TB-5", message: "# TB-5 Fetch link titles", phase: .ready(Self.form()), owner: gnome)
      let shots = Snapshot.captureAll(
        "sheet-run-skills-en", modes: Snapshot.plainModes,
        size: CGSize(width: Int(Metric.sheetWidth.run), height: 520)
      ) {
        RunSheetView(session: session).environment(gnome).background(GnomeColor.bg.color).tint(GnomeColor.accent.color)
      }
      Expect.rendered(shots, width: Int(Metric.sheetWidth.run), height: 520, minInk: 0.01)
    }

    @Test func runSheetStarting() {
      let shots = runSheet("sheet-run-starting", phase: .starting(Self.form()), height: 520)
      Expect.rendered(shots, width: Int(Metric.sheetWidth.run), height: 520, minInk: 0.01)
    }

    @Test func runSheetFailedWithTheFormShowsTheErrorBox() {
      let shots = runSheet(
        "sheet-run-failed-form", phase: .failed(message: "指示を入力してください", form: Self.form()), height: 580)
      Expect.rendered(shots, width: Int(Metric.sheetWidth.run), height: 580, minInk: 0.01)
      for shot in shots {
        Expect.contains(shot, .danger, in: CGRect(x: 20, y: 380, width: 640, height: 70), tolerance: 0.1, "error box")
      }
    }

    @Test func runSheetFailedWithoutAFormOffersReload() {
      let shots = runSheet(
        "sheet-run-failed-noform", phase: .failed(message: "T3 Code に使えるプロジェクトまたはプロバイダーがありません", form: nil), height: 190)
      Expect.rendered(shots, width: Int(Metric.sheetWidth.run), height: 190, minInk: 0.003)
    }

    // MARK: Settings

    private func pane<Pane: View>(
      _ name: String, gnome: Gnome, height: Int, modes: [Snapshot.Mode] = Snapshot.standardModes,
      @ViewBuilder _ pane: () -> Pane
    ) -> [Snapshot.Shot] {
      let content = pane()
      return Snapshot.captureAll(name, modes: modes, size: CGSize(width: Int(Metric.settingsWidth), height: height)) {
        content.environment(gnome).tint(GnomeColor.accent.color)
      }
    }

    @Test func settingsGeneral() {
      let gnome = Fixture.gnome()
      let prompt = pane("settings-general", gnome: gnome, height: 340) { GeneralPane() }
      Expect.rendered(prompt, width: Int(Metric.settingsWidth), height: 340, minInk: 0.003)
      let english = Fixture.gnome(language: .en)
      let englishShots = pane(
        "settings-general-en", gnome: english, height: 340, modes: Snapshot.plainModes
      ) { GeneralPane() }
      Expect.rendered(englishShots, width: Int(Metric.settingsWidth), height: 340, minInk: 0.003)
      var granted = PreviewBoard.seed
      granted.notifications = .granted
      let grantedShots = pane(
        "settings-general-granted", gnome: Fixture.gnome(board: granted), height: 340, modes: Snapshot.plainModes
      ) { GeneralPane() }
      Expect.rendered(grantedShots, width: Int(Metric.settingsWidth), height: 340, minInk: 0.003)
      var denied = PreviewBoard.seed
      denied.notifications = .denied
      let deniedShots = pane(
        "settings-general-denied", gnome: Fixture.gnome(board: denied), height: 340, modes: Snapshot.plainModes
      ) { GeneralPane() }
      Expect.rendered(deniedShots, width: Int(Metric.settingsWidth), height: 340, minInk: 0.003)
      for shot in grantedShots {
        Expect.contains(shot, .ok, in: CGRect(x: 380, y: 120, width: 180, height: 160), tolerance: 0.06, "granted dot")
      }
      for shot in deniedShots {
        Expect.contains(
          shot, .danger, in: CGRect(x: 300, y: 120, width: 260, height: 160), tolerance: 0.06, "denied dot")
      }
    }

    // MARK: Updates (ADR 0003)

    static let notes =
      "## What's Changed\n* feat: in-app updates by @owner in #7\n* fix: the sidebar footer\n\n**Full Changelog**: v1.0.0...v1.0.1"

    static func updateBoard(_ state: UpdateState, blocked: String? = nil) -> PreviewBoard {
      var board = PreviewBoard.seed
      board.update = state
      board.updateBlockedReason = blocked
      board.notifications = .granted
      return board
    }

    @Test func settingsGeneralUpdateStates() {
      let offer = UpdateOfferFacts(version: "1.0.1", notes: Self.notes, published: "2026-12-01")
      let states: [(String, PreviewBoard)] = [
        ("settings-update-uptodate", Self.updateBoard(.upToDate("1.0.0"))),
        ("settings-update-available", Self.updateBoard(.available(offer))),
        (
          "settings-update-blocked",
          Self.updateBoard(.available(offer), blocked: L10n(.ja).updateBlockedNotInApplications)
        ),
        ("settings-update-checking", Self.updateBoard(.checking)),
        ("settings-update-downloading", Self.updateBoard(.downloading)),
        ("settings-update-failed", Self.updateBoard(.failed(code: "gh_not_logged_in"))),
      ]
      for (name, board) in states {
        let shots = pane(name, gnome: Fixture.gnome(board: board), height: 720, modes: Snapshot.plainModes) {
          GeneralPane()
        }
        Expect.rendered(shots, width: Int(Metric.settingsWidth), height: 720, minInk: 0.003)
      }
      let available = pane(
        "settings-update-available-hc", gnome: Fixture.gnome(board: Self.updateBoard(.available(offer))), height: 720,
        modes: [.darkHighContrast]
      ) { GeneralPane() }
      Expect.rendered(available, width: Int(Metric.settingsWidth), height: 720, minInk: 0.003)
      // the status dot carries the tone: ok for up to date, warn for an offer, danger for a failure
      let tones: [(String, UpdateState, GnomeColor)] = [
        ("tone-ok", .upToDate("1.0.0"), .ok), ("tone-warn", .available(offer), .warn),
        ("tone-bad", .failed(code: "network"), .danger),
      ]
      for (name, state, token) in tones {
        let shots = pane(
          "settings-update-\(name)", gnome: Fixture.gnome(board: Self.updateBoard(state)), height: 720, modes: [.light]
        ) {
          GeneralPane()
        }
        for shot in shots {
          Expect.contains(shot, token, in: CGRect(x: 0, y: 230, width: 300, height: 180), tolerance: 0.06, name)
        }
      }
    }

    @Test func theReleaseNotesSheetShowsTheNotesAndTheInstallButton() {
      let offer = UpdateOfferFacts(version: "1.0.1", notes: Self.notes, published: "2026-12-01")
      let gnome = Fixture.gnome(board: Self.updateBoard(.available(offer)))
      let shots = Snapshot.captureAll("sheet-update", size: CGSize(width: Int(Metric.updateSheetWidth), height: 430)) {
        UpdatePromptView().environment(gnome).background(GnomeColor.bg.color).tint(GnomeColor.accent.color)
      }
      Expect.rendered(shots, width: Int(Metric.updateSheetWidth), height: 430, minInk: 0.01)
      let blocked = Fixture.gnome(board: Self.updateBoard(.available(offer), blocked: L10n(.ja).updateBlockedDebug))
      let blockedShots = Snapshot.captureAll(
        "sheet-update-blocked", modes: Snapshot.plainModes,
        size: CGSize(width: Int(Metric.updateSheetWidth), height: 430)
      ) {
        UpdatePromptView().environment(blocked).background(GnomeColor.bg.color).tint(GnomeColor.accent.color)
      }
      Expect.rendered(blockedShots, width: Int(Metric.updateSheetWidth), height: 430, minInk: 0.01)
      let empty = Fixture.gnome(
        board: Self.updateBoard(.available(UpdateOfferFacts(version: "1.0.2", notes: "", published: nil))))
      let emptyShots = Snapshot.captureAll(
        "sheet-update-no-notes", modes: [.light], size: CGSize(width: Int(Metric.updateSheetWidth), height: 430)
      ) {
        UpdatePromptView().environment(empty).background(GnomeColor.bg.color).tint(GnomeColor.accent.color)
      }
      Expect.rendered(emptyShots, width: Int(Metric.updateSheetWidth), height: 430, minInk: 0.005)
    }

    @Test func settingsIntegrations() {
      let shots = pane("settings-integrations", gnome: Fixture.gnome(), height: 520) { IntegrationsPane() }
      Expect.rendered(shots, width: Int(Metric.settingsWidth), height: 520, minInk: 0.003)
      var board = PreviewBoard.seed
      let ja = L10n(.ja)
      board.notion = IntegrationsModel.Row(
        service: .notion, name: "Notion", status: ja.connectedAs("Acme"), tone: .ok, action: .disconnect)
      board.slack = IntegrationsModel.Row(
        service: .slack, name: "Slack", status: ja.reconnectNeeded, tone: .warn, action: .reconnect,
        detail: ja.linkErrorHelp("needs_reauth"))
      board.github = IntegrationsModel.Row(
        service: .github, name: "GitHub", status: ja.notConnected, tone: .bad, action: .copyCommand("gh auth login"))
      let others = pane(
        "settings-integrations-states", gnome: Fixture.gnome(board: board), height: 520, modes: Snapshot.plainModes
      ) { IntegrationsPane() }
      Expect.rendered(others, width: Int(Metric.settingsWidth), height: 520, minInk: 0.003)
      var busy = PreviewBoard.seed
      busy.notion = IntegrationsModel.Row(
        service: .notion, name: "Notion", status: ja.checking, tone: .neutral, action: .connect, isBusy: true)
      let busyShots = pane(
        "settings-integrations-busy", gnome: Fixture.gnome(board: busy), height: 520, modes: [.light]
      ) {
        IntegrationsPane()
      }
      Expect.rendered(busyShots, width: Int(Metric.settingsWidth), height: 520, minInk: 0.003)
    }

    @Test func settingsIntegrationsWithABuiltInGoogleClientIsOneButton() {
      var board = PreviewBoard.seed
      board.google = IntegrationsModel.Row(
        service: .google, name: "Google", status: L10n(.ja).notConnected, tone: .neutral, action: .signIn)
      let shots = pane(
        "settings-integrations-google-signin", gnome: Gnome.preview(board), height: 360, modes: [.light, .dark]
      ) {
        IntegrationsPane()
      }
      Expect.rendered(shots, width: Int(Metric.settingsWidth), height: 360, minInk: 0.003)
    }

    @Test func settingsIntegrationsWithABuiltInGoogleClientThatNeedsAReconnectAlsoOffersDisconnect() {
      let ja = L10n(.ja)
      func shots(_ name: String, needsReconnect: Bool) -> [Snapshot.Shot] {
        var board = PreviewBoard.seed
        board.google = IntegrationsModel.Row(
          service: .google, name: "Google", status: ja.reconnectNeeded, tone: .bad, action: .signIn,
          needsReconnect: needsReconnect)
        return pane(name, gnome: Gnome.preview(board), height: 360, modes: [.light, .dark]) { IntegrationsPane() }
      }
      let offered = shots("settings-integrations-google-reconnect-signin", needsReconnect: true)
      Expect.rendered(offered, width: Int(Metric.settingsWidth), height: 360, minInk: 0.003)
      let plain = shots("settings-integrations-google-reconnect-signin-plain", needsReconnect: false)
      for (with, without) in zip(offered, plain) {
        #expect(with.pixels() != without.pixels(), "\(with.mode): the 切断 button is drawn under the row")
      }
    }

    @Test func settingsContext() {
      let height = 1100
      let empty = pane("settings-context-empty", gnome: Fixture.gnome(), height: height) { ContextPane() }
      Expect.rendered(empty, width: Int(Metric.settingsWidth), height: height, minInk: 0.003)
      let saved = pane(
        "settings-context", gnome: Fixture.gnome(board: .withContext(.sample())), height: height
      ) { ContextPane() }
      Expect.rendered(saved, width: Int(Metric.settingsWidth), height: height, minInk: 0.003)
      for (with, without) in zip(saved, empty) {
        #expect(with.pixels() != without.pixels(), "\(with.mode): the saved entries are drawn")
      }
      let english = pane(
        "settings-context-en",
        gnome: Fixture.gnome(board: .withContext(.sample(language: .en), language: .en), language: .en),
        height: height, modes: Snapshot.plainModes
      ) { ContextPane() }
      Expect.rendered(english, width: Int(Metric.settingsWidth), height: height, minInk: 0.003)
    }

    @Test func settingsContextWarnsAboutACorruptFileAndShowsAFailedImport() {
      let ja = L10n(.ja)
      let corrupt = ContextFacts(load: .corrupt(path: "/Users/me/.taskboard/context.json"))
      let warned = pane(
        "settings-context-corrupt", gnome: Fixture.gnome(board: .withContext(corrupt)), height: 1100,
        modes: Snapshot.plainModes
      ) { ContextPane() }
      Expect.rendered(warned, width: Int(Metric.settingsWidth), height: 1100, minInk: 0.003)
      for shot in warned {
        Expect.contains(shot, .warn, in: CGRect(x: 0, y: 0, width: 560, height: 120), tolerance: 0.02, "warning text")
      }
      var failed = ContextFacts.sample()
      failed.lastImport = ContextFacts.ImportResult(
        added: 0, updated: 0, skipped: 0, message: ja.contextImportNothingFound, isError: true)
      let shots = pane(
        "settings-context-import-error", gnome: Fixture.gnome(board: .withContext(failed)), height: 1100,
        modes: [.light]
      ) { ContextPane() }
      Expect.rendered(shots, width: Int(Metric.settingsWidth), height: 1100, minInk: 0.003)
    }

    @Test func settingsMCP() {
      let shots = pane("settings-mcp", gnome: Fixture.gnome(), height: 380) { MCPPane() }
      Expect.rendered(shots, width: Int(Metric.settingsWidth), height: 380, minInk: 0.003)
      var unreadable = PreviewBoard.seed
      unreadable.mcpEnabled = nil
      let hidden = pane(
        "settings-mcp-no-switch", gnome: Fixture.gnome(board: unreadable), height: 380, modes: [.light]
      ) {
        MCPPane()
      }
      Expect.rendered(hidden, width: Int(Metric.settingsWidth), height: 380, minInk: 0.003)
    }
  }
}
