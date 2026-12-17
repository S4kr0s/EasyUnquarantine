import Foundation

/// Joins rapid open calls into one batch with O(1) deduplication and arrival-time identities.
public final class OpenCollector {
    private let schedule: (@escaping () -> Void) -> Void
    private let flush: ([URL], [String?]) -> Void
    private var items: [URL] = [], seen = Set<URL>(), identities: [String?] = [], generation = 0

    public init(delay: TimeInterval = 0.3, queue: DispatchQueue = .main, flush: @escaping ([URL], [String?]) -> Void) {
        self.schedule = { work in queue.asyncAfter(deadline: .now() + delay, execute: work) }; self.flush = flush
    }

    init(schedule: @escaping (@escaping () -> Void) -> Void, flush: @escaping ([URL], [String?]) -> Void) {
        self.schedule = schedule; self.flush = flush
    }

    public var isCollecting: Bool { !items.isEmpty }

    public func add(_ urls: [URL]) {
        for url in urls where seen.insert(url).inserted {
            items.append(url); identities.append(AdminRemoval.identity(of: url))
        }
        guard !items.isEmpty else { return }
        generation += 1; let current = generation
        schedule { [weak self] in
            guard let self, current == generation, !items.isEmpty else { return }
            let batch = items, ids = identities
            items = []; seen.removeAll(); identities = []
            flush(batch, ids)
        }
    }
}
