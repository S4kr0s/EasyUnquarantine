import AppKit
import EasyKit
import UnquarantineCore

/// What the window shows.
@MainActor final class AppModel: ObservableObject {
    enum Activity: Equatable { case working, waitingForAdmin }
    @Published var activity: Activity?
    /// Newest first, at most `limit`.
    @Published private(set) var results: [ItemResult] = []
    static let limit = 200

    func add(_ batch: [ItemResult]) {
        results = Array((batch.reversed() + results).prefix(Self.limit))
    }
}

/// Runs batches one after another: warning, removal with this user's rights, one admin retry, report.
@MainActor final class RemovalController {
    private let model: AppModel
    private let reporter = Reporter()
    private var pending = 0

    init(model: AppModel) { self.model = model }

    var isIdle: Bool { pending == 0 }

    private var tail: Task<Void, Never>?

    /// `finished` runs after this batch's report is visible (or the warning was cancelled).
    /// `identities`: which object each path named when it arrived (`AdminRemoval.identity(of:)`). Both passes
    /// change only that object, even if the path is swapped while the warning or an earlier batch is still open.
    func enqueue(_ urls: [URL], identities: [String?], finished: @escaping () -> Void) {
        precondition(urls.count == identities.count)
        pending += 1
        let previous = tail
        tail = Task { [self] in
            await previous?.value
            await run(urls, identities: identities)
            pending -= 1
            finished()
        }
    }

    private func run(_ urls: [URL], identities: [String?]) async {
        guard confirmWarning() else { return }
        model.activity = .working
        defer { model.activity = nil }

        let firstPass = await Task.detached(priority: .userInitiated) {
            zip(urls, identities).map { QuarantineRemover.removeReporting($0, identity: $1) }
        }.value
        var outcomes = firstPass.map(\.outcome)
        let retry = outcomes.indices.filter { outcomes[$0] == .needsAdmin }
        if !retry.isEmpty {
            model.activity = .waitingForAdmin
            // Let the window show the state before the prompt holds the main thread.
            try? await Task.sleep(for: .milliseconds(50))
            NSApp.activate()
            let admin = AdminRemoval(prompt: String(localized: "EasyUnquarantine wants to remove quarantine from items you don't have permission to change."))
            let retried = admin.run(retry.map { urls[$0] }, identities: retry.map { identities[$0] },
                                    runner: NSAppleScriptRunner.run)
            for (index, outcome) in zip(retry, retried) {
                outcomes[index] = ItemOutcome.afterRetry(outcome, firstPassRemovedSome: firstPass[index].removedSome)
            }
        }
        let results = zip(urls, outcomes).map { ItemResult(url: $0, outcome: $1) }
        for result in results where !result.outcome.succeeded {
            Diagnostics.logger.notice("Not removed (\(String(describing: result.outcome), privacy: .public)): \(result.url.path, privacy: .private)")
        }
        model.add(results)
        model.activity = nil
        await reporter.report(results)
    }

    /// The one-time Gatekeeper warning. Cancel changes nothing and asks again next time.
    private func confirmWarning() -> Bool {
        FirstRunWarning().allowsRemoval { showWarning() }
    }

    private func showWarning() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Only remove quarantine from apps you trust")
        alert.informativeText = String(localized: "Removing quarantine skips Gatekeeper's check for these items, so macOS no longer warns you before they open. This warning is shown only once.")
        alert.addButton(withTitle: String(localized: "Continue"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }
}
