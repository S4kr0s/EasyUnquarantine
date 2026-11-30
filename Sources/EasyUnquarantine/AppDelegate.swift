import AppKit
import EasyKit
import EasyUpdater
import UnquarantineCore

/// Two ways in. Launched only to open items (a drop on the Finder or Dock icon, the Quick Action, `open`),
/// the app is a droplet: it removes quarantine, reports and quits. Opened normally, it shows its window
/// and stays open; items dropped while it runs are added to the window.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private lazy var removal = RemovalController(model: model)
    private lazy var mainWindow = MainWindowController(model: model, choose: { [unowned self] in choose() },
                                                       drop: { [unowned self] in process($0) })
    private lazy var settingsWindow = SettingsWindowController(quickAction: quickAction, updater: { [unowned self] in updater })
    /// Sparkle, started only once the user is using the app (see `UpdaterLaunch`). Without SUFeedURL and
    /// SUPublicEDKey (development builds) it stays off and its controls are disabled.
    private(set) var updater: AppUpdater?
    private var updaterLaunch = UpdaterLaunch()
    /// Called with the updater once it starts (the menu swaps in its Check for Updates item).
    var onUpdaterStart: ((AppUpdater) -> Void)?
    private var didFinishLaunching = false
    /// Launched only for items: quit once every batch has been reported.
    private var droplet = false

    var quickAction: QuickAction {
        let template = Bundle.main.resourceURL!.appendingPathComponent(QuickAction.workflowName, isDirectory: true)
        return QuickAction(template: template)
    }

    var about: AboutInfo {
        AboutInfo(license: "GPL-3.0", repository: URL(string: "https://github.com/S4kr0s/EasyUnquarantine")!,
                  diagnosticsFields: { [unowned self] in
                      [DiagnosticsField("Quick Action", "\(quickAction.state)")]
                  })
    }

    // Items that arrive before launch finishes are what the app was launched for.
    func application(_ application: NSApplication, open urls: [URL]) {
        // Only files: a web URL's path must never name a local item.
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return }
        if !didFinishLaunching { droplet = true }
        open(files)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        didFinishLaunching = true
        // The AppleScript version's Quick Action removed quarantine without any warning: replace it right away.
        let legacy = LegacyCleanup(quickAction: quickAction)
        do { try legacy.replaceLegacyQuickAction() } catch {
            Diagnostics.logger.error("Replacing the old Quick Action failed: \(error.localizedDescription, privacy: .public)")
            // Finder still runs the old one, which removes quarantine without the warning: say so.
            let alert = NSAlert(error: error)
            alert.messageText = String(localized: "Couldn't replace the old Quick Action")
            alert.informativeText = String(localized: "Finder's Remove Quarantine still runs the old version, which removes quarantine without a warning. Replace it in Settings.")
            alert.runModal()
        }
        guard !droplet else { return }
        startUpdater(on: .launchFinished(droplet: false))
        showMainWindow()
        DispatchQueue.main.async { [self] in firstLaunchOffers(legacy) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        droplet = false
        showMainWindow()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// One drop can arrive as several open calls; they become one batch (one warning check, one summary).
    /// Only open requests from outside (Finder, the Dock, the Quick Action) are collected; a window drop or a
    /// choice in the panel is one batch already and never mixes with them.
    private lazy var collector: OpenCollector = OpenCollector { [unowned self] urls, identities in process(urls, identities: identities) }

    func open(_ urls: [URL]) {
        collector.add(urls)
    }

    private func process(_ urls: [URL], identities: [String?]? = nil) {
        removal.enqueue(urls, identities: identities ?? urls.map(AdminRemoval.identity)) { [weak self] in
            guard let self, droplet, removal.isIdle, !collector.isCollecting else { return }
            NSApp.terminate(nil)
        }
    }

    @objc func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.treatsFilePackagesAsDirectories = false
        panel.resolvesAliases = false
        panel.prompt = String(localized: "Remove Quarantine")
        panel.message = String(localized: "Choose the items to remove from quarantine.")
        NSApp.activate()
        if panel.runModal() == .OK { process(panel.urls) }
    }

    @objc func showMainWindow() {
        droplet = false
        startUpdater(on: .interactive)
        mainWindow.show()
    }

    @objc func showSettings() {
        startUpdater(on: .interactive)
        settingsWindow.show()
    }

    private func startUpdater(on event: UpdaterLaunch.Event) {
        guard updaterLaunch.shouldStart(on: event) else { return }
        let updater = AppUpdater()
        self.updater = updater
        onUpdaterStart?(updater)
    }

    /// Asked once each, on a normal launch: the Quick Action, and the old droplet app's Trash.
    private func firstLaunchOffers(_ legacy: LegacyCleanup) {
        let offer = QuickActionOffer()
        if offer.shouldOffer {
            offer.recordOffered()
            // Someone else's workflow with this name is only ever replaced from Settings, which says so.
            if quickAction.state == .notInstalled {
                let alert = NSAlert()
                alert.messageText = String(localized: "Add Remove Quarantine to Finder?")
                alert.informativeText = String(localized: "Select items in Finder, then choose Quick Actions > Remove Quarantine from the context menu. You can change this in Settings.")
                alert.addButton(withTitle: String(localized: "Install"))
                alert.addButton(withTitle: String(localized: "Not Now"))
                // Checked again: a workflow added while the question was open is only replaced from Settings.
                if alert.runModal() == .alertFirstButtonReturn, quickAction.state == .notInstalled { settingsWindow.install() }
            }
        }
        if legacy.shouldOfferTrash {
            legacy.recordTrashOffered()
            let offered = legacy.legacyAppIdentity
            let alert = NSAlert()
            alert.messageText = String(localized: "Move the old Unquarantine app to the Trash?")
            // Only claim the Quick Action was replaced when it was (the replacement can fail, for example on a
            // Services folder that can't be written).
            alert.informativeText = LegacyCleanup.trashOfferText(for: quickAction.state)
            alert.addButton(withTitle: String(localized: "Move to Trash"))
            alert.addButton(withTitle: String(localized: "Keep"))
            if alert.runModal() == .alertFirstButtonReturn {
                do { try legacy.moveLegacyAppToTrash(offered: offered) } catch {
                    let failure = NSAlert(error: error)
                    failure.messageText = String(localized: "Couldn't move Unquarantine to the Trash")
                    failure.runModal()
                }
            }
        }
    }
}
