import AppKit
import UnquarantineCore
import UserNotifications

/// Reports a batch: a notification when one would show on screen, an alert when it wouldn't, and an
/// alert whenever something failed. `report` returns once the result is visible.
@MainActor final class Reporter: NSObject, UNUserNotificationCenterDelegate {
    private let center = UNUserNotificationCenter.current()
    /// One request per launch: an unanswered one is not repeated for every batch.
    private var askedForAuthorization = false
    /// How long an unanswered notification permission request may hold a report.
    private static let authorizationTimeout: Duration = .seconds(15)

    override init() {
        super.init()
        center.delegate = self
    }

    func report(_ results: [ItemResult]) async {
        guard !results.isEmpty else { return }
        let summary = ResultSummary(results)
        var policy = ReportPolicy(results: results, notifications: await notificationState())
        if policy.notify {
            let content = UNMutableNotificationContent()
            content.title = summary.title
            content.body = summary.body
            do {
                try await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
            } catch {
                policy = policy.afterSchedulingFailed()
            }
        }
        if policy.alert {
            showAlert(summary)
        } else {
            // Give the banner a moment before a droplet quits.
            try? await Task.sleep(for: .seconds(1))
        }
    }

    private func showAlert(_ summary: ResultSummary) {
        let alert = NSAlert()
        alert.alertStyle = summary.failures.isEmpty ? .informational : .warning
        alert.messageText = summary.title
        var text = summary.body
        if summary.failures.count > ResultSummary.nameLimit {
            let shown = summary.failures.prefix(30).joined(separator: "\n")
            text += "\n\n" + shown + (summary.failures.count > 30 ? "\n…" : "")
        }
        alert.informativeText = text
        alert.addButton(withTitle: String(localized: "OK"))
        NSApp.activate()
        alert.runModal()
    }

    private func notificationState() async -> ReportPolicy.NotificationState {
        var settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined, !askedForAuthorization {
            askedForAuthorization = true
            await requestAuthorization()
            settings = await center.notificationSettings()
        }
        return ReportPolicy.NotificationState(
            authorized: settings.authorizationStatus == .authorized,
            alertsEnabled: settings.alertSetting == .enabled,
            bannerStyle: settings.alertStyle != .none)
    }

    /// Asks once; an unanswered request stops waiting after a while and the alert reports instead.
    private func requestAuthorization() async {
        let center = center
        _ = await Waiting.finished(within: Self.authorizationTimeout) {
            _ = try? await center.requestAuthorization(options: [.alert])
        }
    }

    // Show banners while the app is in front too.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions { [.banner, .list] }
}
