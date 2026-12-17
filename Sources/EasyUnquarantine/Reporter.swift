import AppKit
import UnquarantineCore
import UserNotifications

@MainActor final class Reporter: NSObject, UNUserNotificationCenterDelegate {
    private let center = UNUserNotificationCenter.current()
    private var askedForAuthorization = false
    private static let authorizationTimeout: Duration = .seconds(15)

    override init() { super.init(); center.delegate = self }

    func report(_ results: [ItemResult]) async {
        guard !results.isEmpty else { return }
        let summary = ResultSummary(results)
        var policy = ReportPolicy(results: results, notifications: await notificationState())
        if policy.notify {
            let content = UNMutableNotificationContent(); content.title = summary.title; content.body = summary.body
            do { try await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) }
            catch { policy = policy.afterSchedulingFailed() }
        }
        if policy.alert { showAlert(summary) } else { try? await Task.sleep(for: .seconds(1)) }
    }

    private func showAlert(_ summary: ResultSummary) {
        let a = NSAlert()
        a.alertStyle = summary.failures.isEmpty ? .informational : .warning
        a.messageText = summary.title; a.informativeText = summary.body
        if summary.failures.count > ResultSummary.nameLimit {
            let scroll = NSTextView.scrollableTextView()
            scroll.frame = NSRect(x: 0, y: 0, width: 300, height: 160); scroll.borderType = .bezelBorder
            if let text = scroll.documentView as? NSTextView {
                text.string = summary.failures.joined(separator: "\n")
                text.isEditable = false; text.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            }
            a.accessoryView = scroll
        }
        a.addButton(withTitle: String(localized: "OK")); NSApp.activate(); a.runModal()
    }

    private func notificationState() async -> ReportPolicy.NotificationState {
        var s = await center.notificationSettings()
        if s.authorizationStatus == .notDetermined, !askedForAuthorization {
            askedForAuthorization = true
            let center = center
            _ = await Waiting.finished(within: Self.authorizationTimeout) { _ = try? await center.requestAuthorization(options: [.alert]) }
            s = await center.notificationSettings()
        }
        return ReportPolicy.NotificationState(authorized: s.authorizationStatus == .authorized,
                                              alertsEnabled: s.alertSetting == .enabled, bannerStyle: s.alertStyle != .none)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions { [.banner, .list] }
}
