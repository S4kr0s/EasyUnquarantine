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

@MainActor final class AppLaunchTests: XCTestCase {
    private var made = 0
    private func launch() -> AppLaunch<Int> {
        AppLaunch { [unowned self] in made += 1; return made }
    }

    // A Finder drop: files before launch finishes, a droplet; the updater is never created.
    func testDropOnlyCreatesNoUpdater() {
        let app = launch()
        app.filesOpened()
        XCTAssertFalse(app.launchFinished())
        app.filesOpened()
        XCTAssertTrue(app.isDroplet)
        XCTAssertNil(app.updater)
        XCTAssertEqual(made, 0)
    }

    // A normal launch creates it once; the window, Settings and reopens don't create another.
    func testNormalLaunchCreatesOnce() {
        let app = launch()
        var started: [Int] = []
        app.onUpdaterStart = { started.append($0) }
        XCTAssertTrue(app.launchFinished())
        XCTAssertNil(app.updater, "nothing starts before the window or Settings opens")
        app.userInteracted()
        app.userInteracted()
        app.filesOpened()
        XCTAssertFalse(app.isDroplet)
        XCTAssertEqual(made, 1)
        XCTAssertEqual(started, [1])
    }

    // Settings (or the window, or a Dock click) while a drop is still processing: no longer a droplet, so
    // the batch's end doesn't quit, and the updater starts once.
    func testInteractionDuringDropEndsDroplet() {
        let app = launch()
        app.filesOpened()
        XCTAssertFalse(app.launchFinished())
        app.userInteracted()
        XCTAssertFalse(app.isDroplet)
        XCTAssertEqual(app.updater, 1)
        app.userInteracted()
        XCTAssertEqual(made, 1)
    }
}
