import Darwin
import Foundation
import XCTest
@testable import UnquarantineCore

/// The package root, for the strings tables and fixtures (resources are copied by build.sh, not SwiftPM).
let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

func strings(_ language: String) -> Strings {
    Strings(bundle: Bundle(url: packageRoot.appendingPathComponent("Resources/\(language).lproj"))!)
}

final class PoliciesTests: FixtureTestCase {
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUpWithError() throws {
        try super.setUpWithError()
        suite = "UnquarantineTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suite)
        try super.tearDownWithError()
    }

    // 7c. Cancel changes nothing and asks again; Continue removes and is not asked again.
    func testFirstRunWarning() throws {
        let item = try file("download.app")
        var asked = 0
        // The same gate RemovalController.run calls before it changes anything.
        func attempt(_ proceed: Bool) -> ItemOutcome? {
            guard FirstRunWarning(defaults: defaults).allowsRemoval(confirm: { asked += 1; return proceed }) else { return nil }
            return QuarantineRemover.remove(item)
        }
        XCTAssertNil(attempt(false))
        XCTAssertEqual(asked, 1)
        XCTAssertTrue(isQuarantined(item))
        XCTAssertTrue(FirstRunWarning(defaults: defaults).needsWarning, "asked again")
        XCTAssertEqual(attempt(true), .removed)
        XCTAssertEqual(asked, 2, "asked again after Cancel")
        XCTAssertFalse(isQuarantined(item))
        try quarantine(item)
        XCTAssertEqual(attempt(false), .removed, "not asked once the user continued")
        XCTAssertEqual(asked, 2)
        XCTAssertFalse(FirstRunWarning(defaults: UserDefaults(suiteName: suite)!).needsWarning, "not asked on the next launch")
    }

    // 7d. How a batch is reported, from the notification settings.
    func testReportPolicy() {
        let ok = [ItemResult(url: URL(fileURLWithPath: "/a"), outcome: .removed)]
        let mixed = ok + [ItemResult(url: URL(fileURLWithPath: "/b"), outcome: .failed(EPERM))]
        let shows = ReportPolicy.NotificationState(authorized: true, alertsEnabled: true, bannerStyle: true)

        XCTAssertEqual(ReportPolicy(results: ok, notifications: shows), ReportPolicy(notify: true, alert: false))
        XCTAssertEqual(ReportPolicy(results: mixed, notifications: shows), ReportPolicy(notify: true, alert: true))
        for hidden in [
            ReportPolicy.NotificationState(authorized: false, alertsEnabled: true, bannerStyle: true),
            ReportPolicy.NotificationState(authorized: true, alertsEnabled: false, bannerStyle: true),
            ReportPolicy.NotificationState(authorized: true, alertsEnabled: true, bannerStyle: false),
        ] {
            XCTAssertEqual(ReportPolicy(results: ok, notifications: hidden), ReportPolicy(notify: false, alert: true))
        }
        XCTAssertEqual(ReportPolicy(results: ok, notifications: shows).afterSchedulingFailed(), ReportPolicy(notify: false, alert: true))
    }

    // 7e. The Quick Action offer: once, whatever the answer.
    func testQuickActionOffer() {
        let offer = QuickActionOffer(defaults: defaults)
        XCTAssertTrue(offer.shouldOffer)
        offer.recordOffered()
        XCTAssertFalse(QuickActionOffer(defaults: defaults).shouldOffer)
    }

    // 8. Summary text in English and German.
    func testSummary() {
        func results(_ removed: Int, _ failed: Int, cancelled: Int = 0) -> [ItemResult] {
            (0..<removed).map { ItemResult(url: URL(fileURLWithPath: "/r/ok\($0)"), outcome: .removed) }
                + (0..<failed).map { ItemResult(url: URL(fileURLWithPath: "/f/bad\($0)"), outcome: .failed(EPERM)) }
                + (0..<cancelled).map { ItemResult(url: URL(fileURLWithPath: "/c/skip\($0)"), outcome: .cancelled) }
        }
        let en = strings("en"), de = strings("de")

        var s = ResultSummary(results(1, 0), strings: en)
        XCTAssertEqual(s.title, "Removed from quarantine"); XCTAssertEqual(s.body, "ok0")
        s = ResultSummary(results(5, 0), strings: en)
        XCTAssertEqual(s.title, "Removed 5 items from quarantine"); XCTAssertEqual(s.body, "ok0, ok1, ok2 and 2 more")
        s = ResultSummary(results(0, 2), strings: en)
        XCTAssertEqual(s.title, "Couldn't remove quarantine"); XCTAssertEqual(s.body, "Failed: bad0, bad1")
        s = ResultSummary(results(0, 0, cancelled: 2), strings: en)
        XCTAssertEqual(s.title, "Removal cancelled", "the first pass may already have cleared part of a folder")
        let clean = [ItemResult(url: URL(fileURLWithPath: "/n/clean0"), outcome: .notQuarantined)]
        s = ResultSummary(clean, strings: en)
        XCTAssertEqual(s.title, "Wasn't quarantined"); XCTAssertEqual(s.body, "clean0")
        s = ResultSummary(clean + [ItemResult(url: URL(fileURLWithPath: "/n/clean1"), outcome: .notQuarantined)], strings: de)
        XCTAssertEqual(s.title, "2 Objekte waren nicht in Quarantäne")
        s = ResultSummary(results(1, 0) + clean, strings: en)
        XCTAssertEqual(s.title, "Removed from quarantine", "an item without quarantine isn't counted as removed")
        XCTAssertEqual(s.body, "ok0")
        s = ResultSummary(results(1, 1) + clean, strings: en)
        XCTAssertEqual(s.title, "Removed 1 of 3 items from quarantine"); XCTAssertEqual(s.body, "Removed: ok0\nFailed: bad0")
        s = ResultSummary(results(2, 4), strings: en)
        XCTAssertEqual(s.title, "Removed 2 of 6 items from quarantine")
        XCTAssertEqual(s.body, "Removed: ok0, ok1\nFailed: bad0, bad1, bad2 and 1 more")
        XCTAssertEqual(s.failures, ["bad0", "bad1", "bad2", "bad3"])
        s = ResultSummary([ItemResult(url: URL(fileURLWithPath: "/x/%@ %d %n"), outcome: .removed)], strings: en)
        XCTAssertEqual(s.body, "%@ %d %n", "names are never format strings")

        s = ResultSummary(results(1, 0), strings: de)
        XCTAssertEqual(s.title, "Quarantäne entfernt")
        s = ResultSummary(results(5, 0), strings: de)
        XCTAssertEqual(s.title, "Quarantäne von 5 Objekten entfernt"); XCTAssertEqual(s.body, "ok0, ok1, ok2 und 2 weitere")
        s = ResultSummary(results(2, 4), strings: de)
        XCTAssertEqual(s.title, "Quarantäne von 2 von 6 Objekten entfernt")
        XCTAssertEqual(s.body, "Entfernt: ok0, ok1\nFehlgeschlagen: bad0, bad1, bad2 und 1 weitere")
    }
}
