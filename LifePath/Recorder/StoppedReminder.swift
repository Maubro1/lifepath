import UserNotifications

/// A quiet notification set 45 min ahead and pushed forward while recording runs, so it only appears once LifePath has stopped (an
/// update or refresh, swiped away, ended by iOS). iOS shows it by itself; a stopped app can't. In 28 days of log a running app
/// never went over 8 min without a sign of life.
@MainActor enum StoppedReminder {
    private static let id = "recording-stopped"
    private static var pushed: ContinuousClock.Instant?

    static func push() {
        if let p = pushed, ContinuousClock.now - p < .seconds(600) { return }
        pushed = ContinuousClock.now
        let content = UNMutableNotificationContent()
        content.title = "LifePath isn't recording"
        content.body = "Open LifePath once to start it again. If it won't open, refresh it in SideStore first."
        content.interruptionLevel = .passive   // no sound, the screen stays dark: it can come at night
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [id])
        center.add(UNNotificationRequest(identifier: id, content: content,   // the same id replaces the pending one
                                         trigger: UNTimeIntervalNotificationTrigger(timeInterval: 2700, repeats: false)))
    }

    static func cancel() {
        pushed = nil
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
    }
}
