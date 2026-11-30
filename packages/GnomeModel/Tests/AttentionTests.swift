// Toast timing and the notice delivery choice (docs/spec/03 section D "Notices", `showNotice`): a system notification only
// when the window is inactive AND notifications are authorized, otherwise the toast. Either way the notice is consumed.

import Testing

@testable import GnomeModel

@MainActor
@Suite("Attention: toast and notices")
struct AttentionTests {
  private func attention(_ notifier: FakeNotifier, active: Bool, time: ManualTime = ManualTime()) -> Attention {
    let attention = Attention(
      notifier: notifier, timing: Attention.Timing(sleep: time.sleep), spawn: { Gnome.spawn($0) })
    attention.windowActivityChanged(active)
    return attention
  }

  @Test func anInactiveAuthorizedWindowGetsASystemNotificationWithTheBodyOnly() async {
    let notifier = FakeNotifier(.granted)
    let attention = attention(notifier, active: false)
    await attention.present(notice: "ビルドが完了しました")
    #expect(notifier.posted == ["ビルドが完了しました"])
    #expect(attention.toast == nil)
  }

  @Test func anActiveWindowGetsTheToastEvenWhenAuthorized() async {
    let notifier = FakeNotifier(.granted)
    let attention = attention(notifier, active: true)
    await attention.present(notice: "hello")
    #expect(notifier.posted.isEmpty)
    #expect(attention.toast?.text == "hello")
  }

  @Test(arguments: [NotificationAuthorization.prompt, .denied, .unavailable])
  func withoutPermissionTheInactiveWindowFallsBackToTheToast(state: NotificationAuthorization) async {
    let notifier = FakeNotifier(state)
    let attention = attention(notifier, active: false)
    await attention.present(notice: "hello")
    #expect(notifier.posted.isEmpty)
    #expect(attention.toast?.text == "hello")
  }

  @Test func aFailedSystemNotificationFallsBackToTheToast() async {
    let notifier = FakeNotifier(.granted, failPosts: true)
    let attention = attention(notifier, active: false)
    await attention.present(notice: "hello")
    #expect(attention.toast?.text == "hello")
  }

  @Test func aToastLastsThreePointSixSecondsAndAReplacementRestartsTheTimer() async {
    let time = ManualTime()
    let attention = attention(FakeNotifier(), active: true, time: time)
    attention.show("first")
    let firstID = attention.toast?.id
    #expect(await eventually { time.waiting == 1 })
    time.advance(by: .seconds(2))
    attention.show("second")  // replaces the first and restarts the timer: the first one's sleeper is cancelled
    #expect(attention.toast?.text == "second")
    #expect(attention.toast?.id != firstID)
    #expect(await eventually { time.waiting == 1 })
    time.advance(by: .seconds(1.5))  // 3.5 s after the first, 1.5 s after the second
    #expect(await settles { time.waiting == 1 })
    #expect(attention.toast?.text == "second")
    time.advance(by: .seconds(2.1))  // 3.6 s after the second
    #expect(await eventually { attention.toast == nil })
  }

  @Test func anIdenticalTextStillGetsANewToastIdentity() {
    let attention = attention(FakeNotifier(), active: true)
    attention.show("same")
    let first = attention.toast?.id
    attention.show("same")
    #expect(attention.toast?.id != first)
  }

  @Test func theNoticeBodyIsPresentedVerbatim() async {
    let notifier = FakeNotifier(.granted)
    let attention = attention(notifier, active: false)
    let long = String(repeating: "あ", count: 299) + "…"
    await attention.present(notice: long)
    #expect(notifier.posted == [long])
  }
}
