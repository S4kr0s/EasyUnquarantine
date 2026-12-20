import Foundation
import XCTest
@testable import UnquarantineCore

/// The notification permission request may never be answered; the report must not wait for it.
final class WaitingTests: XCTestCase {
    /// Stands in for a prompt nobody answers: it ignores cancellation and ends only when the test says so.
    private final class Unanswered: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: CheckedContinuation<Void, Never>?
        private var answered = false
        func wait() async {
            await withCheckedContinuation { continuation in
                lock.lock()
                if answered { lock.unlock(); continuation.resume(); return }
                waiting = continuation
                lock.unlock()
            }
        }
        func answer() {
            lock.lock()
            answered = true
            let pending = waiting
            waiting = nil
            lock.unlock()
            pending?.resume()
        }
    }

    func testUnansweredOperationTimesOut() async {
        let prompt = Unanswered()
        let start = ContinuousClock.now
        let finished = await Waiting.finished(within: .milliseconds(100)) { await prompt.wait() }
        XCTAssertFalse(finished)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(2), "not held until the prompt is answered")
        prompt.answer()   // a late answer is ignored
        try? await Task.sleep(for: .milliseconds(50))
    }

    func testFinishedOperation() async {
        let finished = await Waiting.finished(within: .seconds(5)) { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(finished)
    }

    func testManyFastCompletionsCancelTimeoutsWithoutDelay() async {
        let start = ContinuousClock.now
        for _ in 0..<100 {
            let ok = await Waiting.finished(within: .seconds(60)) {}
            XCTAssertTrue(ok)
        }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(2))
    }
}
