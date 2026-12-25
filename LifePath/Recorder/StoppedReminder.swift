import UserNotifications

/// Tells you that LifePath stopped recording: once right after it stops and once more a day later (owner, 25 Dec 2026).
/// Swiped away: 30 s later, set by the app's last breath. Ended without warning (an update, a refresh, iOS): a notification set 45 min
/// ahead and pushed forward while recording runs. iOS shows them by itself; a stopped app can't. In 28 days of log a running app
/// never went over 8 min without a sign of life.
@MainActor enum StoppedReminder {
    private static let first = "recording-stopped", nextDay = "recording-stopped-next-day"
    private static var pushed: ContinuousClock.Instant?

    static func push() {
        if let p = pushed, ContinuousClock.now - p < .seconds(600) { return }
        pushed = ContinuousClock.now
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [first, nextDay])
        // No banner: nobody closed it just now, and it can come at night.
        schedule(after: 2700, level: .passive)
    }

    /// The app is being closed. iOS allows a few seconds here; waiting makes sure the notifications are handed over.
    static func closing() {
        guard pushed != nil else { return }   // paused or never started: nothing stops
        let saved = DispatchSemaphore(value: 0)
        schedule(after: 30, level: .active) { saved.signal() }
        _ = saved.wait(timeout: .now() + 2)
        _ = saved.wait(timeout: .now() + 1)
    }

    static func cancel() {
        pushed = nil
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [first, nextDay])
    }

    /// The same ids replace what was pending, so each comes once.
    private static func schedule(after delay: TimeInterval, level: UNNotificationInterruptionLevel, done: @escaping @Sendable () -> Void = {}) {
        for (id, seconds) in [(first, delay), (nextDay, delay + 86_400)] {
            let content = UNMutableNotificationContent()
            content.title = "LifePath isn't recording"
            content.body = "Open LifePath once to start it again. If it won't open, refresh it in SideStore first."
            content.interruptionLevel = level
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: trigger)) { _ in done() }
        }
    }
}
