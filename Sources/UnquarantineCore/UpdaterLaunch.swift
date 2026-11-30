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
