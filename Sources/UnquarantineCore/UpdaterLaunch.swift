/// When the app starts its updater (Sparkle). Only once the user is using the app: when its window or
/// Settings opens, which a normal launch and a reopen (a Dock click, a second launch) both do. Never while the
/// app runs only as a droplet (process, report, quit): Sparkle could ask its automatic-check question in the
/// middle of a Finder drop, or check while the app is about to quit.
public struct UpdaterLaunch: Equatable {
    public enum Event: Equatable {
        /// Launch finished; `droplet` when the app was launched only to open items.
        case launchFinished(droplet: Bool)
        /// The main window or Settings is shown: the user is using the app.
        case interactive
    }

    public private(set) var started = false

    public init() {}

    /// Whether to start the updater now. True at most once.
    public mutating func shouldStart(on event: Event) -> Bool {
        guard !started else { return false }
        switch event {
        case .launchFinished(let droplet): started = !droplet
        case .interactive: started = true
        }
        return started
    }
}

/// How the app was launched and when it creates its updater. Launched only to open items, it is a droplet
/// (process, report, quit) until the user uses it: the main window, Settings or a reopen. The updater is
/// created by `makeUpdater`, at most once and never during a droplet run.
@MainActor public final class AppLaunch<Updater> {
    /// Launched only for items: quit once every batch has been reported.
    public private(set) var isDroplet = false
    public private(set) var updater: Updater?
    /// Called with the updater once it is created.
    public var onUpdaterStart: ((Updater) -> Void)?
    private var didFinishLaunching = false
    private var updaterLaunch = UpdaterLaunch()
    private let makeUpdater: () -> Updater

    public init(makeUpdater: @escaping () -> Updater) {
        self.makeUpdater = makeUpdater
    }

    /// Items arrived to open; before launch finishes they are what the app was launched for.
    public func filesOpened() {
        if !didFinishLaunching { isDroplet = true }
    }

    /// Launch finished. Returns whether this is a normal launch (show the window). It starts nothing: the
    /// updater waits for the window or Settings, so an alert shown at launch comes and goes before Sparkle.
    public func launchFinished() -> Bool {
        didFinishLaunching = true
        return !isDroplet
    }

    /// The main window or Settings is shown, or the app is reopened: the user is using it, so it stays open.
    public func userInteracted() {
        isDroplet = false
        startUpdater(on: .interactive)
    }

    private func startUpdater(on event: UpdaterLaunch.Event) {
        guard updaterLaunch.shouldStart(on: event) else { return }
        let updater = makeUpdater()
        self.updater = updater
        onUpdaterStart?(updater)
    }
}
