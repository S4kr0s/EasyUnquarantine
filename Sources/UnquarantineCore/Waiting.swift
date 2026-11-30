import Foundation

/// Waits for work that may never finish and may ignore cancellation, such as an unanswered system
/// permission prompt.
public enum Waiting {
    /// Returns true when `operation` finished within `timeout`, false when the time ran out first. The
    /// caller is never held past the timeout: the operation keeps running on its own and its end is ignored.
    /// (A task group would not do: it waits for every child before it returns, cancelled or not.)
    public static func finished(within timeout: Duration, _ operation: @escaping @Sendable () async -> Void) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let once = ResumeOnce(continuation)
            Task { await operation(); once.resume(true) }
            Task { try? await Task.sleep(for: timeout); once.resume(false) }
        }
    }
}

private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?
    init(_ continuation: CheckedContinuation<Bool, Never>) { self.continuation = continuation }

    func resume(_ value: Bool) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: value)
    }
}
