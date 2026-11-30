import AppKit
import EasyKit
import EasyUpdater
import SwiftUI
import UnquarantineCore

/// Settings: the Finder Quick Action, as an EasyKit tile, and updates (automatic checks, version, Check for
/// Updates). An AppKit window
/// rather than a SwiftUI `Settings` scene: the app keeps the AppKit lifecycle so a droplet launch handles its files
/// before any window exists, and a scene needs the SwiftUI `App` lifecycle.
@MainActor final class SettingsWindowController {
    private let model: QuickActionModel
    private let updater: () -> AppUpdater?
    private var window: NSWindow?

    init(quickAction: QuickAction, updater: @escaping () -> AppUpdater?) {
        model = QuickActionModel(quickAction: quickAction)
        self.updater = updater
    }

    func show() {
        if window == nil {
            let view = SettingsView(model: model, updater: updater())
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = String(localized: "EasyUnquarantine Settings")
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        model.refresh()
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    /// The first-launch offer: the model may hold a state from an earlier visit to Settings.
    func install() {
        model.refresh()
        model.install()
    }
}

@MainActor final class QuickActionModel: ObservableObject {
    let quickAction: QuickAction
    @Published private(set) var state: QuickAction.State

    init(quickAction: QuickAction) {
        self.quickAction = quickAction
        state = quickAction.state
    }

    func refresh() { state = quickAction.state }

    func install() {
        // Replaces only what Settings showed when the user chose: a workflow saved there since is left alone.
        let shown = state
        perform(String(localized: "Couldn't install the Quick Action")) { [quickAction] in try quickAction.install(replacing: shown) }
    }

    func remove() {
        perform(String(localized: "Couldn't remove the Quick Action"), quickAction.remove)
    }

    private func perform(_ failureTitle: String, _ change: () throws -> Void) {
        // The buttons show the state Settings last saw; if the workflow changed since, show that instead.
        guard quickAction.state == state else { refresh(); return }
        do { try change() } catch {
            let alert = NSAlert(error: error)
            alert.messageText = failureTitle
            alert.runModal()
        }
        refresh()
    }
}

struct SettingsView: View {
    @ObservedObject var model: QuickActionModel
    /// Nil only before the updater starts, which showing Settings does first.
    let updater: AppUpdater?

    var body: some View {
        VStack(alignment: .leading, spacing: EasyTokens.space2) {
            Text(String(localized: "Finder Quick Action")).font(EasyTokens.headline).foregroundStyle(EasyTokens.ink)
            Tile(String(localized: "Remove Quarantine")) {
                Image(systemName: "contextualmenu.and.cursorarrow").font(.title2).foregroundStyle(EasyTokens.inkSecondary)
            } detail: {
                VStack(alignment: .leading, spacing: EasyTokens.space2) {
                    Text(String(localized: "Select items in Finder, then choose Quick Actions > Remove Quarantine from the context menu."))
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        status
                        Spacer(minLength: EasyTokens.space2)
                        button
                    }
                }
            }
            if let updater {
                Text(String(localized: "Updates")).font(EasyTokens.headline).foregroundStyle(EasyTokens.ink)
                    .padding(.top, EasyTokens.space2)
                UpdateSettings(updater)
            }
        }
        .padding(EasyTokens.space4)
        .frame(width: 440)
        .fixedSize()
        .onAppear { model.refresh() }
    }

    private var status: StatusChip {
        switch model.state {
        case .installed: StatusChip(String(localized: "Installed"), state: .live)
        case .notInstalled: StatusChip(String(localized: "Not installed"))
        case .legacy: StatusChip(String(localized: "Old version installed"), state: .warning)
        case .other: StatusChip(String(localized: "Another workflow with this name is installed"), state: .warning)
        }
    }

    @ViewBuilder private var button: some View {
        switch model.state {
        case .installed: Button(String(localized: "Remove"), action: model.remove)
        case .notInstalled: Button(String(localized: "Install"), action: model.install)
        case .legacy, .other: Button(String(localized: "Replace"), action: model.install)
        }
    }
}
