import AppKit
import EasyKit
import SwiftUI
import UnquarantineCore

@MainActor final class IconCache {
    static let shared = IconCache(limit: AppModel.limit)
    private let cache = NSCache<NSString, NSImage>(), loader: @Sendable (String) -> NSImage

    init(limit: Int = AppModel.limit, loader: @escaping @Sendable (String) -> NSImage = { path in
        let image = NSWorkspace.shared.icon(forFile: path); image.size = NSSize(width: 28, height: 28); return image
    }) { cache.countLimit = max(1, limit); self.loader = loader }

    func cached(forPath path: String) -> NSImage? { cache.object(forKey: path as NSString) }
    func load(forPath path: String) async -> NSImage {
        if let hit = cached(forPath: path) { return hit }
        let loadFn = loader
        let image = await Task.detached(priority: .utility) { loadFn(path) }.value
        cache.setObject(image, forKey: path as NSString); return image
    }
}

@MainActor final class MainWindowController: NSObject, NSWindowDelegate {
    private let model: AppModel, choose: () -> Void, drop: ([URL]) -> Void
    private var window: NSWindow?
    init(model: AppModel, choose: @escaping () -> Void, drop: @escaping ([URL]) -> Void) { self.model = model; self.choose = choose; self.drop = drop }
    func windowWillClose(_ notification: Notification) { window = nil }

    func show() {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: MainView(model: model, choose: choose, drop: drop)))
            w.title = "EasyUnquarantine"; w.styleMask = [.titled, .closable, .miniaturizable]
            w.isReleasedWhenClosed = false; w.delegate = self; w.setFrameAutosaveName("Main")
            if !w.setFrameUsingName("Main") { w.center() }
            window = w
        }
        NSApp.activate(); window?.makeKeyAndOrderFront(nil)
    }
}

struct MainView: View {
    @ObservedObject var model: AppModel
    let choose: () -> Void, drop: ([URL]) -> Void
    @State private var targeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: EasyTokens.space4) {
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
                let files = urls.filter(\.isFileURL); guard !files.isEmpty else { return false }; drop(files); return true
            } isTargeted: { targeted = $0 }

            DashboardCard(String(localized: "Recent"), systemImage: "clock") {
                if model.results.isEmpty {
                    Text(String(localized: "Items you remove from quarantine are listed here."))
                        .font(EasyTokens.body).foregroundStyle(EasyTokens.inkSecondary)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: EasyTokens.space2) {
                            ForEach(model.results) { ResultRow(result: $0) }
                        }
                    }.frame(maxHeight: 280)
                }
            } trailing: {
                if let activity = model.activity {
                    switch activity {
                    case .working: StatusChip(String(localized: "Working…"), state: .live)
                    case .waitingForAdmin: StatusChip(String(localized: "Waiting for administrator…"), state: .warning)
                    }
                }
            }
        }
        .padding(EasyTokens.space6).frame(width: 480).background(EasyTokens.surfaceWindow)
    }
}

private struct ResultRow: View {
    let result: ItemResult
    @State private var icon: NSImage?

    var body: some View {
        Tile(result.name) {
            Group {
                if let image = icon ?? IconCache.shared.cached(forPath: result.url.path) {
                    Image(nsImage: image).resizable()
                } else {
                    Image(systemName: "doc").resizable().scaledToFit().foregroundStyle(EasyTokens.inkSecondary)
                }
            }.frame(width: 28, height: 28)
        } detail: {
            HStack(spacing: EasyTokens.space2) {
                switch result.outcome {
                case .removed: StatusChip(String(localized: "Removed"), state: .live)
                case .notQuarantined: StatusChip(String(localized: "Not quarantined"))
                case .needsAdmin: StatusChip(String(localized: "Needs an administrator"), state: .warning)
                case .cancelled: StatusChip(String(localized: "Cancelled"), state: .warning)
                case .failed: StatusChip(String(localized: "Failed"), state: .danger)
                }
                Text(result.url.deletingLastPathComponent().path).lineLimit(1).truncationMode(.middle)
            }
        }
        .help(result.url.path)
        .task(id: result.url.path) { if icon == nil { icon = await IconCache.shared.load(forPath: result.url.path) } }
    }
}
