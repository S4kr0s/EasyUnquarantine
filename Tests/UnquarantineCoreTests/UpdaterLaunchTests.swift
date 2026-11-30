import XCTest
@testable import UnquarantineCore

final class UpdaterLaunchTests: XCTestCase {
    // A Finder drop: launch finishes as a droplet, processes, quits. Sparkle never starts.
    func testDropOnlyNeverStarts() {
        var launch = UpdaterLaunch()
        XCTAssertFalse(launch.shouldStart(on: .launchFinished(droplet: true)))
        XCTAssertFalse(launch.started)
    }

    // A normal launch starts it once; showing the window afterwards doesn't start a second one.
    func testNormalLaunchStartsOnce() {
        var launch = UpdaterLaunch()
        XCTAssertTrue(launch.shouldStart(on: .launchFinished(droplet: false)))
        XCTAssertFalse(launch.shouldStart(on: .interactive))
        XCTAssertFalse(launch.shouldStart(on: .launchFinished(droplet: false)))
    }

    // Reopened (Dock click, Show Window, Settings) while a droplet run is still processing: it starts then.
    func testDropThenReopenStarts() {
        var launch = UpdaterLaunch()
        XCTAssertFalse(launch.shouldStart(on: .launchFinished(droplet: true)))
        XCTAssertTrue(launch.shouldStart(on: .interactive))
        XCTAssertTrue(launch.started)
        XCTAssertFalse(launch.shouldStart(on: .interactive))
    }
}
