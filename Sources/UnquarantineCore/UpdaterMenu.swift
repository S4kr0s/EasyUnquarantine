import AppKit

/// The app menu's Check for Updates item. Disabled until `launch` creates the updater (never during a droplet
/// run), then replaced in place by the updater's own item.
@MainActor public enum UpdaterMenu {
    public static func add<Updater>(to menu: NSMenu, title: String, launch: AppLaunch<Updater>,
                                    item makeItem: @escaping (Updater) -> NSMenuItem) {
        let placeholder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        placeholder.isEnabled = false
        menu.addItem(placeholder)
        launch.onUpdaterStart = { [weak menu, weak placeholder] updater in
            guard let menu, let placeholder else { return }
            let index = menu.index(of: placeholder)
            guard index >= 0 else { return }
            menu.removeItem(at: index)
            menu.insertItem(makeItem(updater), at: index)
        }
    }
}
