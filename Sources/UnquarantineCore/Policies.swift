import Foundation

/// The one-time Gatekeeper warning shown before the first removal.
public struct FirstRunWarning {
    public static let key = "AcknowledgedGatekeeperWarning"
    let defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public var needsWarning: Bool { !defaults.bool(forKey: Self.key) }

    /// The gate before every batch: asks with `confirm` (the warning dialog) until the user continues once.
    /// `false` means change nothing.
    public func allowsRemoval(confirm: () -> Bool) -> Bool {
        guard needsWarning else { return true }
        return answer(continue: confirm())
    }

    /// `true` lets the removal go ahead and stops the warning; `false` leaves everything as it is.
    public func answer(continue proceed: Bool) -> Bool {
        if proceed { defaults.set(true, forKey: Self.key) }
        return proceed
    }
}

/// The Quick Action offer on first launch: asked once, whatever the answer.
public struct QuickActionOffer {
    public static let key = "OfferedQuickAction"
    let defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public var shouldOffer: Bool { !defaults.bool(forKey: Self.key) }
    public func recordOffered() { defaults.set(true, forKey: Self.key) }
}

/// How the app reports a batch, from the notification settings it read.
public struct ReportPolicy: Equatable, Sendable {
    public struct NotificationState: Equatable, Sendable {
        public var authorized: Bool
        public var alertsEnabled: Bool
        public var bannerStyle: Bool
        public init(authorized: Bool, alertsEnabled: Bool, bannerStyle: Bool) {
            self.authorized = authorized; self.alertsEnabled = alertsEnabled; self.bannerStyle = bannerStyle
        }
        /// A notification would be shown on screen.
        public var canShow: Bool { authorized && alertsEnabled && bannerStyle }
    }

    public let notify: Bool
    public let alert: Bool

    /// Notify when a notification can show; alert when it can't, and always when something failed.
    public init(results: [ItemResult], notifications: NotificationState) {
        notify = notifications.canShow
        alert = !notifications.canShow || results.contains { !$0.outcome.succeeded }
    }

    /// When scheduling the notification failed, the alert takes its place.
    public func afterSchedulingFailed() -> ReportPolicy { ReportPolicy(notify: false, alert: true) }

    init(notify: Bool, alert: Bool) { self.notify = notify; self.alert = alert }
}
