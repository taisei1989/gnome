// Opt-in UI performance baseline: the REAL `MainWindow` hosted at 1280 x 800 over a fixture model with 100 / 500 / 1000
// cards, timing the main thread from an intent until SwiftUI has updated, laid out and displayed the window. Off unless
// `GNOME_PERF=1` (`make check` is unaffected). Run in Release, which is what ships:
//
//   GNOME_PERF=1 swift test -c release -Xswiftc -enable-testing --filter GnomeUITests.PerfBenchmarks
//   GNOME_PERF=1 swift test --filter GnomeUITests.PerfBenchmarks               # debug
//
// How a step is timed: run the intent, then pump the main run loop (SwiftUI's update and CoreAnimation's commit run as
// run-loop observers), `layoutSubtreeIfNeeded()` and `displayIfNeeded()`, repeating until two consecutive passes find
// nothing to do (and, for the card move, for at least 400 ms: its animation is 250 ms). The "no-op" row is the same
// measurement around nothing: the floor of the method (subtract it).
// Three clocks: `wall` (intent to quiet window), `busy` (the run loop's non-idle time) and `cpu` (the main thread's CPU
// time). `cpu` is the one to compare on a loaded machine; the three agree when the main thread is the bottleneck.
// The fixture's `setStatus` moves the fixture card in memory, so there is no store latency in these numbers (that is the
// model benchmark's job); this measures what the views cost.

import AppKit
import Foundation
import GnomeDesign
import SwiftUI
import Testing

@testable import GnomeModel
@testable import GnomeUI

private enum PerfEnvironment {
  static let enabled = ProcessInfo.processInfo.environment["GNOME_PERF"] == "1"
}

private struct PerfPair {
  let wall: PerfStats
  let busy: PerfStats
  let cpu: PerfStats

  func line(_ label: String, size: Int) -> String {
    let name = label.padding(toLength: 46, withPad: " ", startingAt: 0)
    func cell(_ stats: PerfStats) -> String {
      "\(String(format: "%8.2f", stats.median)) / \(String(format: "%8.2f", stats.p95))"
    }
    return
      "PERF ui n=\(size) \(name) cpu med/p95 \(cell(cpu))   busy med/p95 \(cell(busy))   wall med/p95 \(cell(wall)) ms"
  }
}

private struct PerfStats {
  let median: Double
  let p95: Double

  init(_ samples: [Duration]) {
    let millis = samples.map { Double($0.components.seconds) * 1000 + Double($0.components.attoseconds) / 1e15 }
      .sorted()
    median = millis[millis.count / 2]
    p95 = millis[Swift.min(millis.count - 1, Int((Double(millis.count) * 0.95).rounded(.up)) - 1)]
  }

  func line(_ label: String, size: Int) -> String {
    let name = label.padding(toLength: 52, withPad: " ", startingAt: 0)
    return
      "PERF ui n=\(size) \(name) median \(String(format: "%9.3f", median)) ms  p95 \(String(format: "%9.3f", p95)) ms"
  }
}

extension GnomeUISuite {
  @MainActor
  @Suite("Perf benchmarks (GNOME_PERF=1)", .enabled(if: PerfEnvironment.enabled))
  struct PerfBenchmarks {
    nonisolated static let sizes = [100, 500, 1000]
    nonisolated static let iterations = 30
    /// How long a card-move animation (`Motion.cardMove`, 0.25 s) is observed: longer than the animation itself.
    nonisolated static let animation = Duration.milliseconds(400)

    /// A fixture board of `count` cards over the four statuses, with tags, a checklist description and links; TB-1 and
    /// TB-2 get a full inspector (description rows and 20 comments), the rest the basic one.
    static func board(_ count: Int) -> PreviewBoard {
      var board = PreviewBoard.seed
      let statuses = StatusID.allCases
      let tags = ["bug", "design", "search", "board", "infra", "docs", "perf"]
      board.cards = (1...count).map { number in
        CardFacts(
          number: number, title: "Issue \(number): ドロップ後にスクロール位置が戻らない問題を調査して修正する",
          status: statuses[number % statuses.count],
          tags: [tags[number % tags.count], tags[(number / 3) % tags.count]],
          links: number % 3 == 0
            ? [("#\(number) Board scroll jumps", "https://github.com/acme/taskboard/issues/\(number)")] : [],
          description: "背景。\n- [ ] 確認\n- [x] 再現\n- [ ] 修正")
      }
      board.inspectors = [:]
      for number in 1...2 {
        guard let card = board.cards.first(where: { $0.idText == "TB-\(number)" }) else { continue }
        let description = "背景と再現手順。\n\n- [ ] 現象を確認\n- [x] 原因を切り分け\n- [ ] 修正\n- [ ] テスト\n\n備考: 参照。"
        var timeline: [TimelineRow] = [.created(id: "created", time: "11/27 09:00")]
        for index in 0..<20 {
          timeline.append(
            .comment(
              id: "c\(index)", time: "11/28 \(10 + index % 10):0\(index % 10)",
              body: PreviewBoard.rows(of: "コメント \(index + 1): 調査メモ。\n再現した。\n- [ ] 次の手順")))
        }
        let base = PreviewBoard.basicInspector(for: card)
        board.inspectors[card.id] = InspectorFacts(
          id: card.id, idText: card.idText, title: card.title, description: description,
          descriptionRows: PreviewBoard.rows(of: description), status: card.status, due: card.due, tags: card.tags,
          links: base.links, parent: nil, subIssues: [], subIssueProgress: nil, timeline: timeline)
      }
      return board
    }

    /// Main-thread busy time (not idle waiting), accumulated by run-loop observers: from the loop waking up to it going
    /// back to sleep. Animations are the reason for it: a card-move animation keeps the loop ticking for a quarter of a
    /// second of wall time, so the wall time alone says nothing about cost.
    ///
    /// The clock stops in an observer ordered LAST. SwiftUI's update and CoreAnimation's commit are themselves observers
    /// of `beforeWaiting`; a single observer ordered first stopped the clock before they ran and measured none of the
    /// work that matters (a 100 ms inspector switch read as 3 ms busy).
    private final class BusyMeter {
      var busy: Duration = .zero
      var since: ContinuousClock.Instant?
      var observers: [CFRunLoopObserver] = []

      init() {
        let starts = CFRunLoopObserverCreateWithHandler(
          nil, CFRunLoopActivity([.entry, .afterWaiting]).rawValue, true, Int.min
        ) { [self] _, _ in since = ContinuousClock.now }
        let stops = CFRunLoopObserverCreateWithHandler(
          nil, CFRunLoopActivity([.beforeWaiting, .exit]).rawValue, true, Int.max
        ) { [self] _, _ in
          if let start = since { busy += ContinuousClock.now - start }
          since = nil
        }
        observers = [starts, stops].compactMap { $0 }
        for observer in observers { CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .defaultMode) }
      }

      /// The handlers retain the meter, so `deinit` never runs: every sample must stop its own meter, or later samples
      /// would also run the callbacks of every earlier one.
      func stop() {
        for observer in observers {
          CFRunLoopObserverInvalidate(observer)
          CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .defaultMode)
        }
        observers = []
      }
    }

    /// Runs the run loop and lays out and displays the window until two consecutive passes are quiet (and at least
    /// `floor` has passed: the frames of a cheap animation are quiet passes too, so quiet alone ends the wait early and
    /// would make a faster animation look like less work).
    private func settleWork(_ host: Snapshot.WindowHost, layoutTime: inout Duration, floor: Duration = .zero) {
      var quiet = 0
      var passes = 0
      let until = ContinuousClock.now + floor
      while (quiet < 2 || ContinuousClock.now < until) && passes < 1000 {
        let start = ContinuousClock.now
        RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.001))
        let work = ContinuousClock.now
        host.window.contentView?.layoutSubtreeIfNeeded()
        host.window.displayIfNeeded()
        layoutTime += ContinuousClock.now - work
        let took = ContinuousClock.now - start
        quiet = took < .milliseconds(3) ? quiet + 1 : 0  // a quiet pass is just the 1 ms run-loop wait
        passes += 1
      }
    }

    /// CPU time of the calling (main) thread: unlike `busy` it does not count time the thread spends descheduled, so it
    /// stays meaningful on a loaded machine.
    private func threadCPU() -> Duration {
      var now = timespec()
      clock_gettime(CLOCK_THREAD_CPUTIME_ID, &now)
      return .seconds(now.tv_sec) + .nanoseconds(now.tv_nsec)
    }

    /// `wall` runs from the intent to a quiet window (animations included); `busy` is the main-thread work in it (the
    /// intent, the run loop's non-idle time, layout and display); `cpu` is the main thread's CPU time over the same span.
    private func time(
      _ host: Snapshot.WindowHost, floor: Duration, prepare: () -> Void = {}, step: () -> Void
    ) -> (wall: Duration, busy: Duration, cpu: Duration) {
      var ignored: Duration = .zero
      prepare()
      settleWork(host, layoutTime: &ignored)
      let meter = BusyMeter()
      var layoutTime: Duration = .zero
      let cpuStart = threadCPU()
      let start = ContinuousClock.now
      step()
      let stepDone = ContinuousClock.now
      settleWork(host, layoutTime: &layoutTime, floor: floor)
      let wall = ContinuousClock.now - start
      meter.stop()
      return (wall, (stepDone - start) + meter.busy + layoutTime, threadCPU() - cpuStart)
    }

    /// `floor`: how long to keep observing after the step even when the window looks quiet (animated steps).
    private func sample(
      _ host: Snapshot.WindowHost, floor: Duration = .zero, prepare: () -> Void = {}, step: () -> Void
    ) -> PerfPair {
      var walls: [Duration] = []
      var busies: [Duration] = []
      var cpus: [Duration] = []
      for round in 0..<(PerfBenchmarks.iterations + 3) {
        let (wall, busy, cpu) = time(host, floor: floor, prepare: prepare, step: step)
        if round >= 3 {
          walls.append(wall)
          busies.append(busy)
          cpus.append(cpu)
        }
      }
      return PerfPair(wall: PerfStats(walls), busy: PerfStats(busies), cpu: PerfStats(cpus))
    }

    /// Hosts `MainWindow` on a fresh fixture model. Toggling the window's `.inspector` while it is hosted raises AppKit's
    /// "more Update Constraints passes than views" exception on this OS (see MainWindowSnapshotTests), so a window is
    /// either opened with its inspector already showing or never opens one.
    private func host(_ size: Int, inspectorOpen: Bool) -> (Gnome, Snapshot.WindowHost) {
      let gnome = Gnome.preview(PerfBenchmarks.board(size))
      if inspectorOpen { gnome.open(Fixture.issue(1)) }
      let host = Snapshot.WindowHost(
        content: MainWindow().environment(gnome), size: CGSize(width: 1280, height: 800), mode: .light)
      return (gnome, host)
    }

    private func viewCount(_ host: Snapshot.WindowHost) -> Int {
      Snapshot.descendants(of: host.window.contentView ?? NSView(), as: NSView.self).count
    }

    /// Steps that change the board with NO inspector in the window (card moves, drag).
    @Test(arguments: PerfBenchmarks.sizes)
    func boardOnlySteps(size: Int) async throws {
      let (gnome, host) = host(size, inspectorOpen: false)
      defer { host.close() }
      let first = Fixture.issue(1)
      var out = ["PERF ui n=\(size) [inspector closed] window hosted, \(viewCount(host)) NSViews"]
      out.append(sample(host, step: {}).line("[closed] no-op (measurement floor)", size: size))
      out.append(
        sample(host, floor: PerfBenchmarks.animation, step: {}).line(
          "[closed] no-op, 400 ms window (floor of c.)", size: size))
      var target: StatusID = .done
      out.append(
        sample(
          host, floor: PerfBenchmarks.animation,
          step: {
            gnome.setStatus(first, target)
            target = target == .done ? .todo : .done
          }
        ).line("[closed] c. setStatus(id, other): card moves", size: size))
      out.append(
        sample(host, prepare: { gnome.dragEnded() }, step: { gnome.dragBegan([first]) })
          .line("[closed] d1. dragBegan([id])", size: size))
      out.append(
        sample(host, prepare: { gnome.dragBegan([first]) }, step: { gnome.dragEnded() })
          .line("[closed] d2. dragEnded()", size: size))
      for line in out { print(line) }
    }

    /// Steps with the inspector showing in the real window: switching the open card, moving a card, dragging.
    @Test(arguments: PerfBenchmarks.sizes)
    func inspectorOpenSteps(size: Int) async throws {
      let (gnome, host) = host(size, inspectorOpen: true)
      defer { host.close() }
      let first = Fixture.issue(1)
      let second = Fixture.issue(2)
      var out = ["PERF ui n=\(size) [inspector open] window hosted, \(viewCount(host)) NSViews"]
      #expect(gnome.inspector?.id == first)
      out.append(sample(host, step: {}).line("[open] no-op (measurement floor)", size: size))
      var toSecond = true
      out.append(
        sample(
          host,
          step: {
            gnome.open(toSecond ? second : first)
            toSecond.toggle()
          }
        ).line("[open] b. open(other id): switch selection", size: size))
      out.append(
        sample(host, floor: PerfBenchmarks.animation, step: {}).line(
          "[open] no-op, 400 ms window (floor of c.)", size: size))
      var target: StatusID = .done
      out.append(
        sample(
          host, floor: PerfBenchmarks.animation,
          step: {
            gnome.setStatus(first, target)
            target = target == .done ? .todo : .done
          }
        ).line("[open] c. setStatus(id, other): card moves", size: size))
      out.append(
        sample(host, prepare: { gnome.dragEnded() }, step: { gnome.dragBegan([first]) })
          .line("[open] d1. dragBegan([id])", size: size))
      out.append(
        sample(host, prepare: { gnome.dragBegan([first]) }, step: { gnome.dragEnded() })
          .line("[open] d2. dragEnded()", size: size))
      for line in out { print(line) }
    }

    /// a. The inspector opening, measured on `InspectorHost` alone (a 520 x 800 window): hosting the real window's
    /// `.inspector` presentation toggle crashes AppKit here, so this is the cost of building the panel (selection
    /// nil -> an issue with 20 comments), not of the split view growing around it.
    @Test(arguments: PerfBenchmarks.sizes)
    func inspectorContentOpens(size: Int) async throws {
      let gnome = Gnome.preview(PerfBenchmarks.board(size))
      let host = Snapshot.WindowHost(
        content: InspectorHost().environment(gnome).frame(width: 520, height: 800),
        size: CGSize(width: 520, height: 800),
        mode: .light)
      defer { host.close() }
      let first = Fixture.issue(1)
      let second = Fixture.issue(2)
      var out = [String]()
      out.append(sample(host, step: {}).line("[panel] no-op (measurement floor)", size: size))
      out.append(
        sample(host, prepare: { gnome.closeInspector() }, step: { gnome.open(first) })
          .line("[panel] a. nothing -> issue with 20 comments", size: size))
      var toSecond = true
      out.append(
        sample(
          host,
          step: {
            gnome.open(toSecond ? second : first)
            toSecond.toggle()
          }
        ).line("[panel] b. issue -> other issue (20 comments)", size: size))
      for line in out { print(line) }
    }
  }
}
