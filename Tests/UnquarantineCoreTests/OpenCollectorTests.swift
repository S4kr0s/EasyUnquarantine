import Foundation
import XCTest
@testable import UnquarantineCore

/// One request that AppKit splits into several open calls becomes one batch.
final class OpenCollectorTests: XCTestCase {
    private let queue = DispatchQueue(label: "OpenCollectorTests")
    private func url(_ name: String) -> URL { URL(fileURLWithPath: "/x/\(name)") }

    func testSplitRequestIsOneBatch() {
        var batches: [[URL]] = []
        let done = expectation(description: "flushed")
        done.assertForOverFulfill = false   // a second flush shows up in the assertion below
        let collector = OpenCollector(delay: 0.2, queue: queue) { urls, _ in batches.append(urls); done.fulfill() }
        // Each part arrives within the delay of the previous one, the last after the first part's delay:
        // every add restarts the wait.
        queue.sync { collector.add([url("folder")]) }
        Thread.sleep(forTimeInterval: 0.12)
        queue.sync { collector.add([url("a"), url("b"), url("folder")]) }
        Thread.sleep(forTimeInterval: 0.12)
        queue.sync { collector.add([url("c")]) }
        wait(for: [done], timeout: 2)
        Thread.sleep(forTimeInterval: 0.3)   // no second flush
        queue.sync {
            XCTAssertEqual(batches, [[url("folder"), url("a"), url("b"), url("c")]])
            XCTAssertFalse(collector.isCollecting)
        }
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
}
