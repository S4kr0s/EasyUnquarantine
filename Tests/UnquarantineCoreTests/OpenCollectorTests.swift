import Foundation
import XCTest
@testable import UnquarantineCore

/// One request that AppKit splits into several open calls becomes one batch.
final class OpenCollectorTests: XCTestCase {
    private let queue = DispatchQueue(label: "OpenCollectorTests")
    private func url(_ name: String) -> URL { URL(fileURLWithPath: "/x/\(name)") }

    // Driven by hand: no timer, so no wall-clock gaps. Each `add` schedules one wait; a wait that has been
    // overtaken by a later add does nothing when it ends, only the last one flushes.
    func testSplitRequestIsOneBatch() {
        var batches: [[URL]] = []
        var waits: [() -> Void] = []
        let collector = OpenCollector(schedule: { waits.append($0) }) { urls, _ in batches.append(urls) }
        collector.add([url("folder")])
        collector.add([url("a"), url("b"), url("folder")])
        waits.removeFirst()()   // the first part's wait ends while the second one is still pending
        XCTAssertTrue(batches.isEmpty)
        XCTAssertTrue(collector.isCollecting)
        collector.add([url("c")])
        waits.removeFirst()()   // the second part's wait ends after the third part arrived
        XCTAssertTrue(batches.isEmpty)
        XCTAssertEqual(waits.count, 1)
        waits.removeFirst()()   // nothing new arrived: flush
        XCTAssertEqual(batches, [[url("folder"), url("a"), url("b"), url("c")]])
        XCTAssertFalse(collector.isCollecting)
        XCTAssertTrue(waits.isEmpty)
    }

    func testSeparateRequestsStaySeparate() {
        var batches: [[URL]] = []
        let first = expectation(description: "first"), second = expectation(description: "second")
        let collector = OpenCollector(delay: 0.1, queue: queue) { urls, _ in
            batches.append(urls)
            (batches.count == 1 ? first : second).fulfill()
        }
        queue.sync { collector.add([url("a")]) }
        wait(for: [first], timeout: 2)
        queue.sync { collector.add([url("b")]) }
        wait(for: [second], timeout: 2)
        queue.sync { XCTAssertEqual(batches, [[url("a")], [url("b")]]) }
    }

    func testEmptyAddDoesNothing() {
        var flushed = false
        let collector = OpenCollector(delay: 0.05, queue: queue) { _, _ in flushed = true }
        queue.sync { collector.add([]) }
        Thread.sleep(forTimeInterval: 0.2)
        queue.sync { XCTAssertFalse(flushed) }
    }

    // The identity is taken when the path arrives: a folder locked during the wait doesn't lose the item.
    func testIdentityIsTakenOnArrival() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("OpenCollectorTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { chmod(folder.path, 0o755); try? FileManager.default.removeItem(at: folder) }
        let item = folder.appendingPathComponent("item")
        XCTAssertTrue(FileManager.default.createFile(atPath: item.path, contents: Data()))
        let expected = AdminRemoval.identity(of: item)
        XCTAssertNotNil(expected)

        var flushed: [String?] = []
        let done = expectation(description: "flushed")
        let collector = OpenCollector(delay: 0.1, queue: queue) { _, identities in flushed = identities; done.fulfill() }
        queue.sync { collector.add([item, url("missing")]) }
        chmod(folder.path, 0o000)
        XCTAssertNil(AdminRemoval.identity(of: item))
        wait(for: [done], timeout: 2)
        queue.sync { XCTAssertEqual(flushed, [expected, nil]) }
    }

    func testLargeBatchDeduplicationIsLinear() {
        var flushed: [URL] = []
        var trigger: (() -> Void)?
        let collector = OpenCollector(schedule: { trigger = $0 }) { urls, _ in flushed = urls }
        let start = ContinuousClock.now
        let urls = (0..<5_000).map { url("item-\($0 % 2_500)") }
        collector.add(urls)
        trigger?()
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(2))
        XCTAssertEqual(flushed.count, 2_500)
        XCTAssertEqual(flushed.first, url("item-0"))
        XCTAssertEqual(flushed.last, url("item-2499"))
    }
}
