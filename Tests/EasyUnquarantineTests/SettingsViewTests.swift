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
}
