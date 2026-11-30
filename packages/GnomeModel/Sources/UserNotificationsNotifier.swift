// The real `SystemNotifier`: UNUserNotificationCenter (docs/spec/03 section A: `desktop.notification.show({body})`,
// `desktop.permissions.state/request('notifications')`). It needs an app bundle, so `AppServices.live()` builds it only
// when the process has a bundle identifier; a bare test process gets `UnavailableNotifier`.
//
// MARK: Usage
//
//   let notifier: any SystemNotifier = UserNotificationsNotifier()
//   if await notifier.authorization() == .granted { try await notifier.post(body: "デプロイが完了しました") }   // no title
//   _ = await notifier.requestAuthorization()                            // Settings > 一般 > 通知 > 許可

internal import UserNotifications

struct UserNotificationsNotifier: SystemNotifier {
  func authorization() async -> NotificationAuthorization {
    let settings = await UNUserNotificationCenter.current().notificationSettings()
    return Self.map(settings.authorizationStatus)
  }

  /// `requestAuthorization(options: [.alert, .sound, .badge])`, then the resulting state (a refusal is `.denied`).
  func requestAuthorization() async -> NotificationAuthorization {
    let center = UNUserNotificationCenter.current()
    _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
    return Self.map(await center.notificationSettings().authorizationStatus)
  }

  func post(body: String) async throws {
    let content = UNMutableNotificationContent()
    content.body = body
    try await UNUserNotificationCenter.current().add(
      UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
  }

  /// `.authorized` -> granted, `.notDetermined` -> prompt, `.denied` -> denied; the provisional and ephemeral states
  /// deliver quietly, which is still granted.
  static func map(_ status: UNAuthorizationStatus) -> NotificationAuthorization {
    switch status {
    case .authorized, .provisional, .ephemeral: .granted
    case .notDetermined: .prompt
    case .denied: .denied
    @unknown default: .unavailable
    }
  }
}
