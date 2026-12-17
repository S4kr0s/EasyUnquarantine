import AppKit
import EasyKit
import UnquarantineCore

@MainActor final class AppModel: ObservableObject {
    enum Activity: Equatable { case working, waitingForAdmin }
    @Published var activity: Activity?
    @Published private(set) var results: [ItemResult] = []
    nonisolated static let limit = 200
    func add(_ batch: [ItemResult]) { results = Array((batch.reversed() + results).prefix(Self.limit)) }
}

@MainActor final class RemovalController {
    private let model: AppModel, reporter = Reporter()
    private var pending = 0, tail: Task<Void, Never>?

    init(model: AppModel) { self.model = model }
    var isIdle: Bool { pending == 0 }

    func enqueue(_ urls: [URL], identities: [String?], finished: @escaping () -> Void) {
        let ids = identities.count == urls.count ? identities : urls.map(AdminRemoval.identity)
        pending += 1
        let previous = tail
        tail = Task { [weak self] in
            await previous?.value
            guard let self else { finished(); return }
            await run(urls, identities: ids)
            pending -= 1
            finished()
        }
    }

    private func run(_ urls: [URL], identities: [String?]) async {
        guard FirstRunWarning().allowsRemoval(confirm: showWarning) else { return }
        model.activity = .working
        defer { model.activity = nil }

        let firstPass = await Task.detached(priority: .userInitiated) {
            zip(urls, identities).map { QuarantineRemover.removeReporting($0, identity: $1) }
        }.value
        var outcomes = firstPass.map(\.outcome)
        let retry = outcomes.indices.filter { outcomes[$0] == .needsAdmin }
        if !retry.isEmpty {
            model.activity = .waitingForAdmin
            NSApp.activate()
            let prompt = String(localized: "EasyUnquarantine wants to remove quarantine from items you don't have permission to change.")
            let retryURLs = retry.map { urls[$0] }, retryIDs = retry.map { identities[$0] }
            let retried = await Task.detached(priority: .userInitiated) {
                AdminRemoval(prompt: prompt).run(retryURLs, identities: retryIDs, runner: NSAppleScriptRunner.run)
            }.value
            for (index, outcome) in zip(retry, retried) {
                outcomes[index] = ItemOutcome.afterRetry(outcome, firstPassRemovedSome: firstPass[index].removedSome)
            }
        }
        let results = zip(urls, outcomes).map { ItemResult(url: $0, outcome: $1) }
        for r in results where !r.outcome.succeeded {
            Diagnostics.logger.notice("Not removed (\(String(describing: r.outcome), privacy: .public)): \(r.url.path, privacy: .private)")
        }
        model.add(results); model.activity = nil
        await reporter.report(results)
    }

    private func showWarning() -> Bool {
        let a = NSAlert(); a.alertStyle = .warning
        a.messageText = String(localized: "Only remove quarantine from apps you trust")
        a.informativeText = String(localized: "Removing quarantine skips Gatekeeper's check for these items, so macOS no longer warns you before they open. This warning is shown only once.")
        a.addButton(withTitle: String(localized: "Continue")); a.addButton(withTitle: String(localized: "Cancel"))
        NSApp.activate()
        return a.runModal() == .alertFirstButtonReturn
    }
}
