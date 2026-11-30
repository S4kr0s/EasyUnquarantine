import Foundation

/// Joins items that arrive close together into one batch.
///
/// One drop or one Quick Action run can reach the app as several `application(_:open:)` calls (AppKit splits
/// a request, for example a folder without quarantine apart from files). Without this every part would get
/// its own warning check, summary and alert. Each `add` restarts the wait; when nothing new arrives for
/// `delay`, `flush` gets everything in arrival order, each item once, with its `AdminRemoval.identity(of:)` taken
/// when it arrived: the object the user chose then is the one both passes may change.
public final class OpenCollector {
    private let delay: TimeInterval
    private let queue: DispatchQueue
    private let flush: (_ urls: [URL], _ identities: [String?]) -> Void
    private var items: [URL] = []
    private var identities: [String?] = []
    private var generation = 0

    /// Call `add` on `queue` (the main queue in the app); `flush` runs there too.
    public init(delay: TimeInterval = 0.3, queue: DispatchQueue = .main, flush: @escaping (_ urls: [URL], _ identities: [String?]) -> Void) {
        self.delay = delay
        self.queue = queue
        self.flush = flush
    }

    public var isCollecting: Bool { !items.isEmpty }

    public func add(_ urls: [URL]) {
        for url in urls where !items.contains(url) {
            items.append(url)
            identities.append(AdminRemoval.identity(of: url))
        }
        guard !items.isEmpty else { return }
        generation += 1
        let current = generation
        queue.asyncAfter(deadline: .now() + delay) { [self] in
            guard current == generation, !items.isEmpty else { return }
            let batch = items, batchIdentities = identities
            items = []; identities = []
            flush(batch, batchIdentities)
        }
    }
}
