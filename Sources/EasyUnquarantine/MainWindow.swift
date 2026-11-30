import AppKit
import EasyKit
import SwiftUI
import UnquarantineCore

@MainActor final class MainWindowController {
    private let model: AppModel
    private let choose: () -> Void
    private let drop: ([URL]) -> Void
    private var window: NSWindow?

    init(model: AppModel, choose: @escaping () -> Void, drop: @escaping ([URL]) -> Void) {
        self.model = model
        self.choose = choose
        self.drop = drop
    }

    func show() {
        if window == nil {
            let view = MainView(model: model, choose: choose, drop: drop)
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "EasyUnquarantine"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.setFrameAutosaveName("Main")
            if !window.setFrameUsingName("Main") { window.center() }
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

struct MainView: View {
    @ObservedObject var model: AppModel
    let choose: () -> Void
    let drop: ([URL]) -> Void
    @State private var targeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: EasyTokens.space4) {
            dropZone
            DashboardCard(String(localized: "Recent"), systemImage: "clock") {
                if model.results.isEmpty {
                    Text(String(localized: "Items you remove from quarantine are listed here."))
                        .font(EasyTokens.body).foregroundStyle(EasyTokens.inkSecondary)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: EasyTokens.space2) {
                            ForEach(Array(model.results.enumerated()), id: \.offset) { _, result in
                                ResultRow(result: result)
                            }
                        }
                    }.frame(maxHeight: 280)
                }
            } trailing: {
                if let activity = model.activity { activityChip(activity) }
            }
        }
        .padding(EasyTokens.space6)
        .frame(width: 480)
        .background(EasyTokens.surfaceWindow)
    }

    private var dropZone: some View {
        DashboardCard(String(localized: "Remove Quarantine"), systemImage: "checkmark.shield") {
            VStack(spacing: EasyTokens.space3) {
                Image(systemName: "arrow.down.doc").font(.system(size: 32)).foregroundStyle(EasyTokens.inkSecondary)
                Text(String(localized: "Drop files, folders or apps here")).font(EasyTokens.headline).foregroundStyle(EasyTokens.ink)
                Text(String(localized: "They open without Gatekeeper's \"downloaded from the internet\" check."))
                    .font(EasyTokens.hint).foregroundStyle(EasyTokens.inkSecondary).multilineTextAlignment(.center)
                Button(String(localized: "Choose…"), action: choose).keyboardShortcut("o")
            }
            .frame(maxWidth: .infinity, minHeight: 170)
            .background {
                RoundedRectangle(cornerRadius: EasyTokens.radiusMd)
                    .strokeBorder(targeted ? EasyTokens.accent : EasyTokens.hairlineStrong,
                                  style: StrokeStyle(lineWidth: targeted ? 2 : 1, dash: [6, 4]))
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty else { return false }
            drop(files)
            return true
        } isTargeted: { targeted = $0 }
    }

    private func activityChip(_ activity: AppModel.Activity) -> StatusChip {
        switch activity {
        case .working: StatusChip(String(localized: "Working…"), state: .live)
        case .waitingForAdmin: StatusChip(String(localized: "Waiting for administrator…"), state: .warning)
        }
    }
}

private struct ResultRow: View {
    let result: ItemResult

    var body: some View {
        Tile(result.name) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: result.url.path))
                .resizable().frame(width: 28, height: 28)
        } detail: {
            HStack(spacing: EasyTokens.space2) {
                chip
                Text(result.url.deletingLastPathComponent().path).lineLimit(1).truncationMode(.middle)
            }
        }
        .help(result.url.path)
    }

    private var chip: StatusChip {
        switch result.outcome {
        case .removed: StatusChip(String(localized: "Removed"), state: .live)
        case .notQuarantined: StatusChip(String(localized: "Not quarantined"))
        case .needsAdmin: StatusChip(String(localized: "Needs an administrator"), state: .warning)
        case .cancelled: StatusChip(String(localized: "Cancelled"), state: .warning)
        case .failed: StatusChip(String(localized: "Failed"), state: .danger)
        }
    }
}
