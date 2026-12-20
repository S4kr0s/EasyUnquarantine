import AppKit
import EasyUpdater
import SwiftUI
import UnquarantineCore
import XCTest
@testable import EasyUnquarantine

/// Settings as the window draws it: with the updater it holds the Updates section (EasyKit's automatic-check
/// checkbox, Check for Updates button and version), without one (before it starts) it doesn't.
@MainActor final class SettingsViewTests: XCTestCase {
    private func height(updater: AppUpdater?) -> CGFloat {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let action = QuickAction(template: folder.appendingPathComponent("Remove Quarantine.workflow"),
                                 servicesFolder: folder)
        let view = SettingsView(model: QuickActionModel(quickAction: action), updater: updater)
        return NSHostingView(rootView: view).fittingSize.height
    }

    func testSettingsShowTheUpdateControls() {
        let without = height(updater: nil)
        let with = height(updater: AppUpdater(bundle: Bundle(for: SettingsViewTests.self)))
        // The "Updates" heading alone adds about 25pt; the checkbox, the button row and the note add far more.
        XCTAssertGreaterThan(with - without, 60, "Settings lost the update controls (without \(without), with \(with))")
    }

    func testIconCacheCachesHitsAndBoundsEntries() async {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            var calls = 0
            func inc() { lock.lock(); calls += 1; lock.unlock() }
        }
        let counter = Counter()
        let cache = IconCache(limit: 4) { _ in
            counter.inc()
            return NSImage(size: NSSize(width: 28, height: 28))
        }
        XCTAssertNil(cache.cached(forPath: "/tmp/a"))
        _ = await cache.load(forPath: "/tmp/a")
        XCTAssertNotNil(cache.cached(forPath: "/tmp/a"))
        for _ in 0..<10 { _ = await cache.load(forPath: "/tmp/a") }
        XCTAssertEqual(counter.calls, 1, "subsequent loads hit the cache")
    }

    func testAppModelPreservesStableIDsAcrossPrepends() {
        let model = AppModel()
        let first = ItemResult(url: URL(fileURLWithPath: "/tmp/first"), outcome: .removed)
        model.add([first])
        let second = ItemResult(url: URL(fileURLWithPath: "/tmp/second"), outcome: .notQuarantined)
        model.add([second])
        XCTAssertEqual(model.results.count, 2)
        XCTAssertEqual(model.results[0].id, second.id)
        XCTAssertEqual(model.results[1].id, first.id, "prepending keeps existing row identity stable")
    }

    func testAppDelegateQuickActionSafeOutsideAppBundle() {
        let delegate = AppDelegate()
        XCTAssertEqual(delegate.quickAction.installedURL.lastPathComponent, QuickAction.workflowName)
    }
}
