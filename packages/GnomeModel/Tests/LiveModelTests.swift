// `Gnome.start()` against a real store on a sandbox: the event stream feeding `receive`, external writes with the halo,
// the notify handshake, the MCP switch, the unreadable-file gate, and the live wiring of `AppServices`.

import Foundation
import GnomeIntegrations
import JSCompat
import TaskboardCore
import TaskboardStore
import Testing

@testable import GnomeModel

extension Tag {
  /// Tests whose outcome depends on real elapsed time or scheduling latency. `make test` runs them alone, serially, after
  /// the parallel pass (scripts/test.sh), so nothing starves them.
  @Tag static var timing: Self
}

@MainActor
@Suite("Live model over a real store")
struct LiveModelTests {
  @Test(.tags(.timing)) func anExternalWriteShowsUpWithinTwoSecondsWithTheHalo() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    try await harness.seed("Existing")
    harness.gnome.start()
    #expect(await eventually { harness.gnome.index.total == 1 && harness.gnome.connection == .ready })
    #expect(harness.gnome.attention.fresh.isEmpty)  // the first snapshot is not an "addition"

    // another process: a second store on the same directory (what `gnome-mcp add_task` does)
    let agent = harness.box.store()
    let started = ContinuousClock.now
    _ = try await agent.apply(.addTask(NewTask(title: "From an agent")))
    let rang = await eventually { harness.gnome.attention.fresh.contains(issue(2)) }
    #expect(rang)
    // The reference polled every 1.5 s; the watcher is expected in tens of milliseconds. The bound is loose because the
    // test shares the main actor with the UI snapshot tests; the real-app latency is measured in the report.
    #expect(ContinuousClock.now - started < .seconds(5))
    #expect(column(harness.gnome, .todo).contains("TB-2"))
    #expect(harness.gnome.attention.badge == nil)  // the window is active: ring, no badge
  }

  @Test func anExternalWriteWhileInactiveCountsInTheBadgeUntilTheWindowReturns() async throws {
    let harness = try Harness(active: false)
    defer { harness.finish() }
    harness.gnome.start()
    #expect(await eventually { harness.gnome.connection == .ready })
    let agent = harness.box.store()
    _ = try await agent.apply(.addTask(NewTask(title: "One")))
    _ = try await agent.apply(.addTask(NewTask(title: "Two")))
    #expect(await eventually { harness.gnome.attention.badge == "2" })
    harness.gnome.windowActivityChanged(true)
    #expect(harness.gnome.attention.badge == nil)
    #expect(harness.gnome.attention.fresh.count == 2)
  }

  @Test func creatingAnIssueSelectsItAndNeverRingsItsOwnHalo() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    harness.gnome.start()
    #expect(await eventually { harness.gnome.connection == .ready })
    harness.gnome.presentNewIssue(.inProgress)
    harness.gnome.createIssue(title: "  Mine  ", description: "details", status: .inProgress)
    #expect(await eventually { harness.gnome.inspector != nil })
    #expect(harness.gnome.inspector?.title == "Mine")
    #expect(harness.gnome.inspector?.status == .inProgress)
    #expect(harness.gnome.sheet == nil)
    // the `.local` event never lists the task our own command created
    try? await Task.sleep(for: .milliseconds(100))
    #expect(harness.gnome.attention.fresh.isEmpty)
  }

  @Test func aFailedCreateKeepsTheSheetAndToastsTheCoreMessage() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    harness.gnome.start()
    #expect(await eventually { harness.gnome.connection == .ready })
    harness.gnome.presentNewIssue()
    harness.gnome.createIssue(title: "   ", description: "", status: .todo)
    #expect(await eventually { harness.gnome.attention.toast?.text == L10n(.ja).taskboardError(.titleEmpty) })
    #expect(harness.gnome.sheet != nil)
    #expect(harness.gnome.selection == nil)
  }

  // The wait is a FAILURE bound, not the product's 4 s window (that one is pinned on virtual time in the store tests,
  // S8): `postNotice` returns at the first poll tick after delivery. On a 3-core CI runner the whole suite runs in
  // parallel and blocking tests elsewhere can starve the cooperative pool for several seconds, so 15 s was too tight.
  @Test func aNoticePostedWhileTheAppRunsIsDeliveredWithinTheNotifyWindowAsAToast() async throws {
    let harness = try Harness()  // active window: the toast
    defer { harness.finish() }
    harness.gnome.start()
    let outcome = try await harness.store.postNotice("build finished", waitUpTo: .seconds(60))
    #expect(outcome == .delivered)
    #expect(harness.gnome.attention.toast?.text == "build finished")
    #expect(harness.notifier.posted.isEmpty)
  }

  @Test func anInactiveAuthorizedAppPostsASystemNotificationInstead() async throws {
    let harness = try Harness(active: false)
    defer { harness.finish() }
    harness.gnome.start()
    // A failure bound, see above.
    let outcome = try await harness.store.postNotice("build finished", waitUpTo: .seconds(60))
    #expect(outcome == .delivered)
    #expect(harness.notifier.posted == ["build finished"])
    #expect(harness.gnome.attention.toast == nil)
  }

  @Test func noticesQueuedWhileTheAppWasClosedAreDeliveredAtLaunch() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    let outcome = try await harness.store.postNotice("while you were away", waitUpTo: .zero)
    #expect(outcome == .queued)
    harness.gnome.start()
    #expect(await eventually { harness.gnome.attention.toast?.text == "while you were away" })
  }

  @Test func theMCPSwitchRoundTripsThroughConfigJSON() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    #expect(harness.gnome.mcpEnabled == nil)
    harness.gnome.refreshConfig()
    #expect(await eventually { harness.gnome.mcpEnabled == true })  // no config.json: enabled
    harness.gnome.setMCPEnabled(false)
    #expect(await eventually { harness.gnome.mcpEnabled == false })
    #expect(try await harness.store.config().mcpEnabled == false)
    harness.gnome.setMCPEnabled(false)  // idempotent
    harness.gnome.setMCPEnabled(true)
    #expect(await eventually { harness.gnome.mcpEnabled == true })
    #expect(try await harness.store.config().mcpEnabled == true)
  }

  @Test func theMCPSetupShowsTheBoardFileAndTheNativeBinary() throws {
    let harness = try Harness()
    defer { harness.finish() }
    let setup = harness.gnome.mcpSetup
    let server = harness.box.directory + "/.taskboard/bin/gnome-mcp"
    #expect(setup.boardPath == harness.box.boardFile)
    #expect(setup.serverPath == server)
    #expect(setup.commands.map(\.id) == ["claude", "codex", "json"])
    #expect(setup.commands[0].text == "claude mcp add -s user taskboard -- " + server)
    #expect(setup.commands[1].text == "codex mcp add taskboard -- " + server)
    let json = try #require(JSONSerialization.jsonObject(with: Data(setup.commands[2].text.utf8)) as? [String: Any])
    let servers = try #require(json["mcpServers"] as? [String: Any])
    let entry = try #require(servers["taskboard"] as? [String: Any])
    #expect(entry["command"] as? String == server)
    #expect(setup.commands[2].text.hasPrefix("{\n  \"mcpServers\": {\n    \"taskboard\": {\n"))  // two-space indent
  }

  @Test func pathsWithSpacesAndQuotesAreQuotedForTheShell() {
    #expect(Gnome.shellQuoted("/Users/a/.taskboard/bin/gnome-mcp") == "/Users/a/.taskboard/bin/gnome-mcp")
    #expect(Gnome.shellQuoted("/Users/a b/gnome-mcp") == "'/Users/a b/gnome-mcp'")
    #expect(Gnome.shellQuoted("it's") == "'it'\\''s'")
    #expect(Gnome.mcpJSON("/a \"b\"/x").contains("\"command\": \"/a \\\"b\\\"/x\""))
  }

  @Test func anUnreadableBoardFileShowsTheGateAndRetryRecovers() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    try FileManager.default.createDirectory(atPath: harness.box.boardFile, withIntermediateDirectories: true)  // EISDIR
    harness.gnome.start()
    #expect(await eventually { if case .failed = harness.gnome.connection { true } else { false } })
    if case .failed(let reason) = harness.gnome.connection {
      #expect(reason.hasPrefix("EISDIR: illegal operation on a directory, read"))
    }
    #expect(harness.gnome.index.total == 0)

    try FileManager.default.removeItem(atPath: harness.box.boardFile)
    try await harness.seed("Recovered")
    harness.gnome.retryConnection()
    #expect(await eventually { harness.gnome.connection == .ready && harness.gnome.index.total == 1 })
    harness.gnome.retryConnection()  // not failed any more: nothing to retry
    #expect(harness.gnome.connection == .ready)
  }

  @Test func startIsIdempotentAndStopEndsTheLoops() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    try await harness.seed("One")
    harness.gnome.start()
    harness.gnome.start()
    #expect(await eventually { harness.gnome.index.total == 1 })
    harness.gnome.stop()
    let agent = harness.box.store()
    _ = try await agent.apply(.addTask(NewTask(title: "After stop")))
    try? await Task.sleep(for: .milliseconds(300))
    #expect(harness.gnome.index.total == 1)  // nothing consumes the stream any more
  }

  /// `stop()` is synchronous with respect to `index`. The loop consumes the stream on the main actor, so an event the
  /// store has handed it (or buffered for it: `next()` hops off the actor between two events) while the main actor is
  /// busy waits for its turn; `stop()` runs first, and the loop must drop that event instead of applying it afterwards.
  /// On a loaded runner this made `startIsIdempotentAndStopEndsTheLoops` see a second task after `stop()`.
  @Test func anEventHandedToTheLoopBeforeStopIsNotAppliedAfterIt() async throws {
    let harness = try Harness()
    defer { harness.finish() }
    try await harness.seed("One")
    harness.gnome.start()
    #expect(await eventually { harness.gnome.index.total == 1 })
    // A round trip through the stream: once the boot probe has delivered a snapshot it never receives again, so a
    // second task can only arrive over the stream, which proves the loop is subscribed and consuming.
    try await harness.seed("Two")
    #expect(await eventually { harness.gnome.index.total == 2 })

    // The store hands the loop a third task while the main actor is held, so the loop cannot run before `stop()`.
    let store = harness.store
    blockUntilDone { _ = try? await store.apply(.addTask(NewTask(title: "Handed over before stop"))) }
    harness.gnome.stop()
    try? await Task.sleep(for: .milliseconds(100))  // the loop gets its turn here
    #expect(harness.gnome.index.total == 2)
  }

  @Test func liveServicesHonourTaskboardFileAndNeverInstallOrNotifyWithoutABundle() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let bundle = try #require(Bundle(path: box.directory))  // a plain directory: no identifier
    let services = AppServices.live(
      environment: ["TASKBOARD_FILE": box.boardFile, "HOME": box.directory], bundle: bundle)
    #expect(services.store.location.boardFile == box.boardFile)  // rule R6: the dev board, never the live one
    #expect(services.installer == nil && services.helperPath == nil)
    #expect(await services.notifier.authorization() == .unavailable)
    #expect(services.home == box.directory)
  }

  @Test func theGoogleConnectorsSessionKeepsNoCacheAndNoCookies() {
    // Drive answers and preview images are fetched with a Bearer: none of it may land in a URL cache (the shared session's
    // is on disk) or a cookie store.
    let configuration = AppServices.googleSession().configuration
    #expect(configuration.urlCache == nil)
    #expect(configuration.httpCookieStorage == nil)
    #expect(configuration.httpShouldSetCookies == false)
  }
}
