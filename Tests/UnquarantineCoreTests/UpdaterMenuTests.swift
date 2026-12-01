import AppKit
import XCTest
@testable import UnquarantineCore

/// The app menu's Check for Updates item: a disabled placeholder until the updater starts, then the updater's
/// own item in its place (never during a droplet run).
@MainActor final class UpdaterMenuTests: XCTestCase {
    private func menu(for app: AppLaunch<Int>) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "About", action: nil, keyEquivalent: ""))
        UpdaterMenu.add(to: menu, title: "Check for Updates…", launch: app) { n in
            NSMenuItem(title: "Updater \(n)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        }
        menu.addItem(.separator())
        return menu
    }

    func testPlaceholderIsReplacedByTheUpdatersItemOnceStarted() {
        let app = AppLaunch { 1 }
        let menu = menu(for: app)
        XCTAssertEqual(menu.items.map(\.title), ["About", "Check for Updates…", ""])
        XCTAssertFalse(menu.items[1].isEnabled, "disabled until the updater starts")
        XCTAssertTrue(app.launchFinished())
        app.userInteracted()
        XCTAssertEqual(menu.items.map(\.title), ["About", "Updater 1", ""])
        XCTAssertEqual(menu.items[1].action, #selector(NSApplication.terminate(_:)))
    }

    func testDropletKeepsThePlaceholder() {
        let app = AppLaunch { 1 }
        let menu = menu(for: app)
        app.filesOpened()
        XCTAssertFalse(app.launchFinished())
        XCTAssertEqual(menu.items.map(\.title), ["About", "Check for Updates…", ""])
        XCTAssertNil(app.updater)
    }
}
