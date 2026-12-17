import AppKit
import Foundation

public struct FirstRunWarning {
    public static let key = "AcknowledgedGatekeeperWarning"; let defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    public var needsWarning: Bool { !defaults.bool(forKey: Self.key) }
    public func allowsRemoval(confirm: () -> Bool) -> Bool { needsWarning ? answer(continue: confirm()) : true }
    public func answer(continue proceed: Bool) -> Bool { if proceed { defaults.set(true, forKey: Self.key) }; return proceed }
}

public struct QuickActionOffer {
    public static let key = "OfferedQuickAction"; let defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    public var shouldOffer: Bool { !defaults.bool(forKey: Self.key) }
    public func recordOffered() { defaults.set(true, forKey: Self.key) }
}

public struct ReportPolicy: Equatable, Sendable {
    public struct NotificationState: Equatable, Sendable {
        public var authorized, alertsEnabled, bannerStyle: Bool
        public init(authorized: Bool, alertsEnabled: Bool, bannerStyle: Bool) { self.authorized = authorized; self.alertsEnabled = alertsEnabled; self.bannerStyle = bannerStyle }
        public var canShow: Bool { authorized && alertsEnabled && bannerStyle }
    }
    public let notify, alert: Bool
    public init(results: [ItemResult], notifications: NotificationState) { notify = notifications.canShow; alert = !notifications.canShow || results.contains { !$0.outcome.succeeded } }
    public func afterSchedulingFailed() -> ReportPolicy { ReportPolicy(notify: false, alert: true) }
    init(notify: Bool, alert: Bool) { self.notify = notify; self.alert = alert }
}

public struct UpdaterLaunch: Equatable {
    public enum Event: Equatable { case launchFinished(droplet: Bool), interactive }
    public private(set) var started = false; public init() {}
    public mutating func shouldStart(on event: Event) -> Bool {
        guard !started else { return false }; started = switch event { case .launchFinished(let d): !d; case .interactive: true }; return started
    }
}

@MainActor public final class AppLaunch<Updater> {
    public private(set) var isDroplet = false; public private(set) var updater: Updater?; public var onUpdaterStart: ((Updater) -> Void)?
    private var didFinishLaunching = false, updaterLaunch = UpdaterLaunch(); private let makeUpdater: () -> Updater
    public init(makeUpdater: @escaping () -> Updater) { self.makeUpdater = makeUpdater }
    public func filesOpened() { if !didFinishLaunching { isDroplet = true } }
    public func launchFinished() -> Bool { didFinishLaunching = true; return !isDroplet }
    public func userInteracted() { isDroplet = false; guard updaterLaunch.shouldStart(on: .interactive) else { return }; let u = makeUpdater(); updater = u; onUpdaterStart?(u) }
}

@MainActor public enum UpdaterMenu {
    public static func add<Updater>(to menu: NSMenu, title: String, launch: AppLaunch<Updater>, item makeItem: @escaping (Updater) -> NSMenuItem) {
        let ph = NSMenuItem(title: title, action: nil, keyEquivalent: ""); ph.isEnabled = false; menu.addItem(ph)
        launch.onUpdaterStart = { [weak menu, weak ph] u in guard let menu, let ph, case let i = menu.index(of: ph), i >= 0 else { return }; menu.removeItem(at: i); menu.insertItem(makeItem(u), at: i) }
    }
}

public enum Waiting {
    public static func finished(within timeout: Duration, _ operation: @escaping @Sendable () async -> Void) async -> Bool {
        await withCheckedContinuation { cont in
            let once = ResumeOnce(cont), timer = Task { try? await Task.sleep(for: timeout); once.resume(false) }
            Task { await operation(); timer.cancel(); once.resume(true) }
        }
    }
}

private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock(); private var continuation: CheckedContinuation<Bool, Never>?
    init(_ c: CheckedContinuation<Bool, Never>) { continuation = c }
    func resume(_ v: Bool) { lock.lock(); let p = continuation; continuation = nil; lock.unlock(); p?.resume(returning: v) }
}
