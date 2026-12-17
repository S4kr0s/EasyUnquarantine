import AppKit
import EasyKit
import EasyUpdater
import UnquarantineCore

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let repoURL = URL(string: "https://github.com/S4kr0s/EasyUnquarantine")!
    let model = AppModel(), launch = AppLaunch { AppUpdater() }
    var updater: AppUpdater? { launch.updater }
    private lazy var removal = RemovalController(model: model)
    private lazy var mainWindow = MainWindowController(model: model, choose: { [weak self] in self?.choose() }, drop: { [weak self] in self?.process($0) })
    private lazy var settingsWindow = SettingsWindowController(quickAction: quickAction, updater: { [weak self] in self?.updater })
    private lazy var collector = OpenCollector { [weak self] urls, ids in self?.process(urls, identities: ids) }
    lazy var quickAction = QuickAction(template: (Bundle.main.resourceURL ?? Bundle.main.bundleURL).appendingPathComponent(QuickAction.workflowName, isDirectory: true))

    var about: AboutInfo {
        AboutInfo(license: "GPL-3.0", repository: Self.repoURL, diagnosticsFields: { [weak self] in
            [DiagnosticsField("Quick Action", "\(self?.quickAction.state ?? .notInstalled)")]
        })
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return }
        launch.filesOpened(); collector.add(files)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard launch.launchFinished() else { return }
        showMainWindow()
        let action = quickAction
        Task { @MainActor [weak self] in
            let err: Error? = await Task.detached(priority: .utility) {
                do { _ = try LegacyCleanup(quickAction: action).replaceLegacyQuickAction(); return nil } catch { return error }
            }.value
            guard let self else { return }
            if let err {
                Diagnostics.logger.error("Replacing the old Quick Action failed: \(err.localizedDescription, privacy: .public)")
                let a = NSAlert(error: err)
                a.messageText = String(localized: "Couldn't replace the old Quick Action")
                a.informativeText = String(localized: "Finder's Remove Quarantine still runs the old version, which removes quarantine without a warning. Replace it in Settings.")
                a.runModal()
            }
            firstLaunchOffers(LegacyCleanup(quickAction: action))
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { showMainWindow(); return true }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    private func process(_ urls: [URL], identities: [String?]? = nil) {
        removal.enqueue(urls, identities: identities ?? urls.map(AdminRemoval.identity)) { [weak self] in
            guard let self, launch.isDroplet, removal.isIdle, !collector.isCollecting else { return }
            NSApp.terminate(nil)
        }
    }

    @objc func choose() {
        let p = NSOpenPanel()
        p.canChooseFiles = true; p.canChooseDirectories = true; p.allowsMultipleSelection = true
        p.treatsFilePackagesAsDirectories = false; p.resolvesAliases = false
        p.prompt = String(localized: "Remove Quarantine")
        p.message = String(localized: "Choose the items to remove from quarantine.")
        NSApp.activate(); if p.runModal() == .OK { process(p.urls) }
    }

    @objc func showMainWindow() { launch.userInteracted(); mainWindow.show() }
    @objc func showSettings() { launch.userInteracted(); settingsWindow.show() }

    private func confirm(_ title: String, _ info: String, _ yes: String, _ no: String) -> Bool {
        let a = NSAlert(); a.messageText = title; a.informativeText = info
        a.addButton(withTitle: yes); a.addButton(withTitle: no)
        return a.runModal() == .alertFirstButtonReturn
    }

    private func firstLaunchOffers(_ legacy: LegacyCleanup) {
        let offer = QuickActionOffer()
        if offer.shouldOffer {
            offer.recordOffered()
            if quickAction.state == .notInstalled,
               confirm(String(localized: "Add Remove Quarantine to Finder?"),
                       String(localized: "Select items in Finder, then choose Quick Actions > Remove Quarantine from the context menu. You can change this in Settings."),
                       String(localized: "Install"), String(localized: "Not Now")),
               quickAction.state == .notInstalled { settingsWindow.install() }
        }
        if legacy.shouldOfferTrash {
            legacy.recordTrashOffered(); let offered = legacy.legacyAppIdentity
            if confirm(String(localized: "Move the old Unquarantine app to the Trash?"),
                       LegacyCleanup.trashOfferText(for: quickAction.state),
                       String(localized: "Move to Trash"), String(localized: "Keep")) {
                do { try legacy.moveLegacyAppToTrash(offered: offered) } catch {
                    let a = NSAlert(error: error); a.messageText = String(localized: "Couldn't move Unquarantine to the Trash"); a.runModal()
                }
            }
        }
    }
}

@MainActor enum MainMenu {
    static func make(delegate: AppDelegate) -> NSMenu {
        func item(_ t: String, _ a: Selector, _ k: String, _ target: AnyObject? = nil, _ mods: NSEvent.ModifierFlags? = nil) -> NSMenuItem {
            let m = NSMenuItem(title: t, action: a, keyEquivalent: k); m.target = target
            if let mods { m.keyEquivalentModifierMask = mods }; return m
        }
        func sub(_ title: String, _ items: [NSMenuItem], to main: NSMenu) -> NSMenu {
            let menu = NSMenu(title: title); items.forEach(menu.addItem)
            let h = NSMenuItem(title: title, action: nil, keyEquivalent: ""); h.submenu = menu; main.addItem(h); return menu
        }
        let main = NSMenu(), app = NSMenu()
        app.addItem(AboutWindow.menuItem { [weak delegate] in
            delegate?.about ?? AboutInfo(license: "GPL-3.0", repository: URL(string: "https://github.com/S4kr0s/EasyUnquarantine")!)
        })
        UpdaterMenu.add(to: app, title: String(localized: "Check for Updates…"), launch: delegate.launch) { $0.makeMenuItem() }
        [
            .separator(), item(String(localized: "Settings…"), #selector(AppDelegate.showSettings), ",", delegate), .separator(),
            item(String(localized: "Hide EasyUnquarantine"), #selector(NSApplication.hide(_:)), "h"),
            item(String(localized: "Hide Others"), #selector(NSApplication.hideOtherApplications(_:)), "h", nil, [.command, .option]),
            item(String(localized: "Show All"), #selector(NSApplication.unhideAllApplications(_:)), ""), .separator(),
            item(String(localized: "Quit EasyUnquarantine"), #selector(NSApplication.terminate(_:)), "q")
        ].forEach(app.addItem)
        let appHolder = NSMenuItem(title: "EasyUnquarantine", action: nil, keyEquivalent: ""); appHolder.submenu = app; main.addItem(appHolder)
        _ = sub(String(localized: "File"), [
            item(String(localized: "Choose…"), #selector(AppDelegate.choose), "o", delegate),
            item(String(localized: "Show Window"), #selector(AppDelegate.showMainWindow), "1", delegate), .separator(),
            item(String(localized: "Close"), #selector(NSWindow.performClose(_:)), "w")
        ], to: main)
        NSApp.windowsMenu = sub(String(localized: "Window"), [item(String(localized: "Minimize"), #selector(NSWindow.performMiniaturize(_:)), "m")], to: main)
        return main
    }
}
