// Attention: how the app gets the user's attention (toast, halo, Dock badge, system notification). One job, one
// writer, owned by `Gnome` for the app's lifetime.
//
// Rules (docs/spec/03 sections D and L, Non-Obvious 4, 5, 17):
//   toast   single instance; a new message replaces the old and restarts the 3600 ms timer.
//   halo    ids added by OTHER writers ring for 6 s while the window is active; each new batch restarts the timer for the
//           whole set; opening a card clears its ring.
//   badge   while the window is NOT active the additions are counted instead ("3" on the Dock tile), the timer does not
//           start; activation clears the badge and starts the timer for what arrived while away.
//   notice  an agent notice (`notify`): window inactive AND notifications authorized: a system notification (body only),
//           otherwise the toast; the caller marks it delivered either way.
//
// MARK: Usage
//
//   ToastHost    ->  gnome.attention.toast                       // single instance, 3.6 s, a replacement restarts
//   CardView     ->  gnome.attention.fresh.contains(card.id)     // external-add halo, 6 s while active
//   Shell        ->  NSApp.dockTile.badgeLabel = gnome.attention.badge

public import Observation

@MainActor @Observable
public final class Attention {
  /// How long things stay: the reference constants, and the clock they sleep on. Injectable so a test neither waits
  /// seconds nor races the wall clock: it hands in a sleeper it advances by hand.
  struct Timing {
    var toast: Duration = .milliseconds(3600)
    var halo: Duration = .seconds(6)
    /// The update check (ADR 0003): once this long after launch, then every `updateInterval`.
    var updateFirstCheck: Duration = .seconds(10)
    var updateInterval: Duration = .seconds(6 * 3600)
    var sleep: Sleep = { try await Task.sleep(for: $0) }
    static let reference = Timing()
  }

  public private(set) var toast: ToastMessage?
  /// Ids added by OTHER writers that the user has not looked at; ring for 6 s once the window is active.
  public private(set) var fresh: Set<IssueID> = []
  /// Dock badge text ("3") while unseen external additions accumulate in the background; nil clears.
  public private(set) var badge: String?
  public private(set) var isWindowActive = false

  @ObservationIgnored private var nextToastID = 0
  @ObservationIgnored private var unseen = 0
  @ObservationIgnored private var toastTimer: Task<Void, Never>?
  @ObservationIgnored private var haloTimer: Task<Void, Never>?
  @ObservationIgnored private let notifier: any SystemNotifier
  @ObservationIgnored private let timing: Timing
  @ObservationIgnored private let spawn: Spawn

  init(notifier: any SystemNotifier, timing: Timing = .reference, spawn: @escaping Spawn) {
    self.notifier = notifier
    self.timing = timing
    self.spawn = spawn
  }

  /// Single instance; a new message replaces the current one and restarts the 3600 ms timer. VoiceOver is told by the
  /// toast capsule itself (GnomeDesign), which keeps the model free of AppKit.
  public func show(_ text: String) {
    nextToastID += 1
    let id = nextToastID
    toast = ToastMessage(id: id, text: text)
    toastTimer?.cancel()
    let duration = timing.toast
    let sleep = timing.sleep
    toastTimer = spawn { [weak self] in
      try? await sleep(duration)
      guard !Task.isCancelled, let self, toast?.id == id else { return }
      toast = nil
    }
  }

  /// From the window's `appearsActive` (key window of the active app). Activation clears the badge and starts the 6 s
  /// halo timer for anything that arrived while away (reference `onWindowSeen`). Deactivation keeps a running timer.
  public func windowActivityChanged(_ active: Bool) {
    isWindowActive = active
    guard active else { return }
    unseen = 0
    if badge != nil { badge = nil }
    if !fresh.isEmpty { restartHaloTimer() }
  }

  /// Active: fresh union ids and restart the 6 s timer for the whole set; inactive: unseen += n, badge.
  func noteAdded(_ ids: [IssueID]) {
    guard !ids.isEmpty else { return }
    fresh.formUnion(ids)
    if isWindowActive {
      restartHaloTimer()
    } else {
      unseen += ids.count
      badge = String(unseen)
    }
  }

  /// Opening a card clears its ring (reference `openTask`).
  func opened(_ id: IssueID) {
    if fresh.contains(id) { fresh.remove(id) }
  }

  /// `notify` delivery: window inactive AND notifications authorized: a system notification (body only), otherwise the
  /// toast (also when posting fails). Either way the caller marks the entries delivered (reference `showNotice`).
  func present(notice body: String) async {
    if !isWindowActive, await notifier.authorization() == .granted {
      do {
        try await notifier.post(body: body)
        return
      } catch {
        // fall through to the toast, like the reference's `catch`
      }
    }
    show(body)
  }

  /// Cancels the timers (the model is going away: tests, and the app's termination).
  func stop() {
    toastTimer?.cancel()
    haloTimer?.cancel()
  }

  private func restartHaloTimer() {
    haloTimer?.cancel()
    let duration = timing.halo
    let sleep = timing.sleep
    haloTimer = spawn { [weak self] in
      try? await sleep(duration)
      guard !Task.isCancelled, let self else { return }
      fresh.removeAll()
    }
  }
}

public struct ToastMessage: Identifiable, Equatable, Sendable {
  /// Monotonic, so an identical text still re-triggers the transition.
  public let id: Int
  public let text: String
}

public enum NotificationAuthorization: Sendable, Equatable { case granted, prompt, denied, unavailable }

/// UNUserNotificationCenter behind a seam (it needs a signed bundle; tests use a fake).
public protocol SystemNotifier: Sendable {
  func authorization() async -> NotificationAuthorization
  func requestAuthorization() async -> NotificationAuthorization
  /// Body only, no title (reference). A failure makes the caller show the toast instead.
  func post(body: String) async throws
}

/// No notifications: fixture models, the scaffold placeholder and processes without an app bundle.
struct UnavailableNotifier: SystemNotifier {
  func authorization() async -> NotificationAuthorization { .unavailable }
  func requestAuthorization() async -> NotificationAuthorization { .unavailable }
  func post(body: String) async throws {}
}

/// How the model's timers wait: `Task.sleep` in the app, a hand-advanced clock in tests.
typealias Sleep = @Sendable (Duration) async throws -> Void

/// The work-spawning seam of the app's sub-models: `Gnome.spawn`, the ONLY place that creates unstructured tasks (A2).
typealias Spawn = @MainActor (_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never>
