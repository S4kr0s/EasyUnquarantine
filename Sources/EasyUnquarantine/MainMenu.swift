import AppKit
import EasyKit
import EasyUpdater

/// The menu bar: app, File and Window menus.
@MainActor enum MainMenu {
    static func make(delegate: AppDelegate) -> NSMenu {
        let main = NSMenu()

        let app = NSMenu()
        app.addItem(AboutWindow.menuItem { [unowned delegate] in delegate.about })
        // Disabled until the updater starts (never during a droplet run), then replaced by EasyUpdater's item.
        let updates = NSMenuItem(title: String(localized: "Check for Updates…"), action: nil, keyEquivalent: "")
        updates.isEnabled = false
        app.addItem(updates)
        delegate.launch.onUpdaterStart = { [weak app, weak updates] updater in
            guard let app, let updates else { return }
            let index = app.index(of: updates)
            guard index >= 0 else { return }
            app.removeItem(at: index)
            app.insertItem(updater.makeMenuItem(), at: index)
        }
        app.addItem(.separator())
        app.addItem(item(String(localized: "Settings…"), #selector(AppDelegate.showSettings), ",", delegate))
        app.addItem(.separator())
        app.addItem(item(String(localized: "Hide EasyUnquarantine"), #selector(NSApplication.hide(_:)), "h"))
        let others = item(String(localized: "Hide Others"), #selector(NSApplication.hideOtherApplications(_:)), "h")
        others.keyEquivalentModifierMask = [.command, .option]
        app.addItem(others)
        app.addItem(item(String(localized: "Show All"), #selector(NSApplication.unhideAllApplications(_:)), ""))
        app.addItem(.separator())
        app.addItem(item(String(localized: "Quit EasyUnquarantine"), #selector(NSApplication.terminate(_:)), "q"))
        add(app, titled: "EasyUnquarantine", to: main)

        let file = NSMenu(title: String(localized: "File"))
        file.addItem(item(String(localized: "Choose…"), #selector(AppDelegate.choose), "o", delegate))
        file.addItem(item(String(localized: "Show Window"), #selector(AppDelegate.showMainWindow), "1", delegate))
        file.addItem(.separator())
        file.addItem(item(String(localized: "Close"), #selector(NSWindow.performClose(_:)), "w"))
        add(file, titled: file.title, to: main)

        let window = NSMenu(title: String(localized: "Window"))
        window.addItem(item(String(localized: "Minimize"), #selector(NSWindow.performMiniaturize(_:)), "m"))
        add(window, titled: window.title, to: main)
        NSApp.windowsMenu = window
        return main
    }

    private static func item(_ title: String, _ action: Selector, _ key: String, _ target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = target
        return item
    }

    private static func add(_ menu: NSMenu, titled title: String, to main: NSMenu) {
        let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        holder.submenu = menu
        main.addItem(holder)
    }
}
