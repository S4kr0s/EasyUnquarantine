import AppKit
import EasyKit
import EasyUpdater
import SwiftUI
import UnquarantineCore

@MainActor final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let model: QuickActionModel
    private let updater: () -> AppUpdater?
    private var window: NSWindow?

    init(quickAction: QuickAction, updater: @escaping () -> AppUpdater?) {
        model = QuickActionModel(quickAction: quickAction); self.updater = updater
    }

    func show() {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model, updater: updater())))
            w.title = String(localized: "EasyUnquarantine Settings"); w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false; w.delegate = self; w.center()
            window = w
        }
        model.refresh(); NSApp.activate(); window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { window = nil }
    func install() { model.refresh(); model.install() }
}

@MainActor final class QuickActionModel: ObservableObject {
    let quickAction: QuickAction
    @Published private(set) var state: QuickAction.State

    init(quickAction: QuickAction) { self.quickAction = quickAction; state = quickAction.state }
    func refresh() { state = quickAction.state }
    func install() { let shown = state; perform(String(localized: "Couldn't install the Quick Action")) { [quickAction] in try quickAction.install(replacing: shown) } }
    func remove() { perform(String(localized: "Couldn't remove the Quick Action"), quickAction.remove) }

    private func perform(_ failureTitle: String, _ change: () throws -> Void) {
        guard quickAction.state == state else { refresh(); return }
        do { try change() } catch { let a = NSAlert(error: error); a.messageText = failureTitle; a.runModal() }
        refresh()
    }
}

struct SettingsView: View {
    @ObservedObject var model: QuickActionModel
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
                        switch model.state {
                        case .installed: StatusChip(String(localized: "Installed"), state: .live)
                        case .notInstalled: StatusChip(String(localized: "Not installed"))
                        case .legacy: StatusChip(String(localized: "Old version installed"), state: .warning)
                        case .other: StatusChip(String(localized: "Another workflow with this name is installed"), state: .warning)
                        }
                        Spacer(minLength: EasyTokens.space2)
                        switch model.state {
                        case .installed: Button(String(localized: "Remove"), action: model.remove)
                        case .notInstalled: Button(String(localized: "Install"), action: model.install)
                        case .legacy, .other: Button(String(localized: "Replace"), action: model.install)
                        }
                    }
                }
            }
            if let updater {
                Text(String(localized: "Updates")).font(EasyTokens.headline).foregroundStyle(EasyTokens.ink).padding(.top, EasyTokens.space2)
                UpdateSettings(updater)
            }
        }
        .padding(EasyTokens.space4).frame(width: 440).fixedSize().onAppear { model.refresh() }
    }
}
