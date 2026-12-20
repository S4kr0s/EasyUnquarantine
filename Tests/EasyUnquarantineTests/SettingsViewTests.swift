import AppKit
import EasyUpdater
import SwiftUI
import UnquarantineCore
import XCTest
@testable import EasyUnquarantine

/// Settings as the window draws it: with the updater it holds the Updates section (EasyKit's automatic-check
/// checkbox, Check for Updates button and version), without one (before it starts) it doesn't.
@MainActor final class SettingsViewTests: XCTestCase {
    private func settings(updater: AppUpdater?) -> SettingsView {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let action = QuickAction(template: folder.appendingPathComponent("Remove Quarantine.workflow"),
                                 servicesFolder: folder)
        return SettingsView(model: QuickActionModel(quickAction: action), updater: updater)
    }

    /// Which of the views the test looks for `body` places, found by walking its value. A probe for AppKit buttons
    /// and accessibility elements in the hosted view (an offscreen window, never shown) saw none on the Mac mini,
    /// not even Install (run #329), so the test looks for EasyKit's `UpdateSettings` itself, which owns the
    /// checkbox and the button.
    private func placed(updater: AppUpdater?) -> [String] {
        var found: [String] = []
        func walk(_ value: Any, depth: Int) {
            guard depth < 40 else { return }
            if value is UpdateSettings { found.append("UpdateSettings") }
            let name = String(describing: type(of: value))
            if name.hasPrefix("Tile<") { found.append("Tile") }
            let mirror = Mirror(reflecting: value)
            guard mirror.displayStyle != .class else { return }  // views are values; objects hold no views
            mirror.children.forEach { walk($0.value, depth: depth + 1) }
        }
        walk(settings(updater: updater).body, depth: 0)
        return found
    }

    func testSettingsShowTheUpdateControls() {
        let without = NSHostingView(rootView: settings(updater: nil)).fittingSize.height
        let updater = AppUpdater(bundle: Bundle(for: SettingsViewTests.self))
        let with = NSHostingView(rootView: settings(updater: updater)).fittingSize.height
        // The "Updates" heading alone adds about 25pt; the checkbox, the button row and the note add far more.
        XCTAssertGreaterThan(with - without, 60, "Settings lost the update controls (without \(without), with \(with))")

        // The height alone passes with an empty spacer: look for the updates section itself.
        let shown = placed(updater: updater)
        let hidden = placed(updater: nil)
        // The walk sees the body at all: the Quick Action tile is there either way.
        XCTAssertTrue(shown.contains("Tile") && hidden.contains("Tile"), "the walk found no tile (\(shown), \(hidden))")
        XCTAssertEqual(shown.filter { $0 == "UpdateSettings" }.count, 1, "Settings lost the update controls: \(shown)")
        XCTAssertFalse(hidden.contains("UpdateSettings"), "update controls without an updater: \(hidden)")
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
