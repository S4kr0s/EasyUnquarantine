import Foundation
import XCTest
@testable import UnquarantineCore

/// Only ever against temp folders: the real ~/Library/Services and /Applications are never touched.
final class QuickActionTests: FixtureTestCase {
    private var services: URL!
    private var flushes = 0
    private var defaults: UserDefaults!
    private let template = packageRoot.appendingPathComponent("Resources/Remove Quarantine.workflow")
    private let legacyFixture = packageRoot.appendingPathComponent("Tests/UnquarantineCoreTests/Fixtures/Legacy Remove Quarantine.workflow")

    override func setUpWithError() throws {
        try super.setUpWithError()
        services = root.appendingPathComponent("Library/Services")
        defaults = makeDefaults()
    }

    private var trash: URL { root.appendingPathComponent("Trash") }

    private var quickAction: QuickAction {
        var action = QuickAction(template: template, servicesFolder: services)
        action.refresh = { [unowned self] in flushes += 1 }
        action.discard = { [unowned self] url in
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(UUID().uuidString))
        }
        return action
    }

    private var trashed: [URL] {
        (try? FileManager.default.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil)) ?? []
    }

    private var servicesContents: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: services.path)) ?? []
    }

    func testTemplateOnlyOpensTheApp() {
        XCTAssertEqual(QuickAction.command(of: template), #"exec /usr/bin/open -b de.sakros.EasyUnquarantine "$@""#)
        XCTAssertTrue(QuickAction.isLegacy(command: QuickAction.command(of: legacyFixture) ?? ""))
        XCTAssertFalse(QuickAction.isLegacy(command: QuickAction.command(of: template) ?? ""))
        // Someone else's workflow that also runs xattr is not this project's old one.
        XCTAssertFalse(QuickAction.isLegacy(command: #"for f in "$@"; do /usr/bin/xattr -dr com.apple.quarantine "$f"; done"#))
        XCTAssertFalse(QuickAction.isLegacy(command: #"echo "xattr -dr com.apple.quarantine""#))
        // The old body with one line added is someone's customization.
        let legacy = QuickAction.command(of: legacyFixture) ?? ""
        XCTAssertFalse(QuickAction.isLegacy(command: legacy + "\necho done >> ~/log.txt"))
        XCTAssertFalse(QuickAction.isLegacy(command: "echo start\n" + legacy))
    }

    // 7e. Install into (a temp) Services folder, then Remove.
    func testInstallAndRemove() throws {
        XCTAssertEqual(quickAction.state, .notInstalled)
        try quickAction.install()
        XCTAssertEqual(quickAction.state, .installed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: services.appendingPathComponent("Remove Quarantine.workflow/Contents/document.wflow").path))
        try quickAction.remove()
        XCTAssertEqual(quickAction.state, .notInstalled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: quickAction.installedURL.path))
        XCTAssertEqual(trashed.count, 1, "removed into the Trash")
        try quickAction.install()
        try FileManager.default.removeItem(at: quickAction.installedURL.appendingPathComponent("Contents/Info.plist"))
        XCTAssertEqual(quickAction.state, .other, "without its service declaration Finder doesn't show it")
        try quickAction.remove()
        XCTAssertEqual(flushes, 4, "the Services menu is refreshed after each change")
        XCTAssertEqual(servicesContents, [], "no staging copy left behind")

        // An empty service declaration isn't installed either.
        try quickAction.install()
        let plist = quickAction.installedURL.appendingPathComponent("Contents/Info.plist")
        try PropertyListSerialization.data(fromPropertyList: [String: Any](), format: .xml, options: 0).write(to: plist)
        XCTAssertEqual(quickAction.state, .other)
        try quickAction.remove()

        // A symlink that leads nowhere still occupies the path: shown as someone else's, and Install replaces it.
        try FileManager.default.createSymbolicLink(at: quickAction.installedURL, withDestinationURL: services.appendingPathComponent("gone"))
        XCTAssertEqual(quickAction.state, .other)
        try quickAction.install()
        XCTAssertEqual(quickAction.state, .installed)
        try quickAction.remove()
    }

    // The same command reading stdin instead of the arguments would open the app with nothing.
    func testChangedInputIsNotOurs() throws {
        try quickAction.install()
        let wflow = quickAction.installedURL.appendingPathComponent("Contents/document.wflow")
        var plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: wflow), format: nil) as! [String: Any]
        var actions = plist["actions"] as! [[String: Any]]
        var action = actions[0]["action"] as! [String: Any]
        var parameters = action["ActionParameters"] as! [String: Any]
        parameters["inputMethod"] = 0
        action["ActionParameters"] = parameters; actions[0]["action"] = action; plist["actions"] = actions
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: wflow)
        XCTAssertEqual(quickAction.state, .other)
    }

    // A service that no longer takes files isn't offered for them in Finder.
    func testChangedServiceIsNotInstalled() throws {
        try quickAction.install()
        let url = quickAction.installedURL.appendingPathComponent("Contents/Info.plist")
        var plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as! [String: Any]
        var services = plist["NSServices"] as! [[String: Any]]
        services[0]["NSSendTypes"] = ["public.utf8-plain-text"]
        services[0].removeValue(forKey: "NSSendFileTypes")
        plist["NSServices"] = services
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: url)
        XCTAssertEqual(quickAction.state, .other)
    }

    // Remove checks the workflow again: one put there since Settings looked is left alone.
    func testRemoveLeavesSomeoneElsesWorkflow() throws {
        try quickAction.install()
        try FileManager.default.removeItem(at: quickAction.installedURL)
        try FileManager.default.copyItem(at: legacyFixture, to: quickAction.installedURL)
        try quickAction.remove()
        XCTAssertEqual(quickAction.state, .legacy, "left in place")
        XCTAssertEqual(trashed, [])
    }

    func testTrashOfferText() {
        let strings = strings("en")
        XCTAssertEqual(LegacyCleanup.trashOfferText(for: .installed, strings: strings), "EasyUnquarantine replaces it. Its Quick Action has already been replaced.")
        XCTAssertEqual(LegacyCleanup.trashOfferText(for: .legacy, strings: strings), "EasyUnquarantine replaces it. Its Quick Action is still installed; replace it in Settings.")
        XCTAssertEqual(LegacyCleanup.trashOfferText(for: .notInstalled, strings: strings), "EasyUnquarantine replaces it.")
        XCTAssertEqual(LegacyCleanup.trashOfferText(for: .other, strings: strings), "EasyUnquarantine replaces it.")
    }

    // Replacing someone else's workflow (Settings > Replace) keeps it in the Trash.
    func testReplacedWorkflowGoesToTheTrash() throws {
        try FileManager.default.createDirectory(at: services, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: legacyFixture, to: quickAction.installedURL)
        try quickAction.install()
        XCTAssertEqual(quickAction.state, .installed)
        XCTAssertEqual(trashed.count, 1)
        XCTAssertTrue(QuickAction.isLegacy(command: QuickAction.command(of: trashed[0]) ?? ""), "the old workflow, intact")
        XCTAssertEqual(servicesContents, [QuickAction.workflowName])
    }

    // A copy that fails leaves the installed workflow as it was.
    func testFailedInstallKeepsTheOldWorkflow() throws {
        try FileManager.default.createDirectory(at: services, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: legacyFixture, to: quickAction.installedURL)
        var broken = QuickAction(template: root.appendingPathComponent("missing.workflow"), servicesFolder: services)
        broken.discard = quickAction.discard
        broken.refresh = { XCTFail("nothing changed") }
        XCTAssertThrowsError(try broken.install())
        XCTAssertEqual(quickAction.state, .legacy)
        XCTAssertEqual(trashed, [])
        XCTAssertEqual(servicesContents, [QuickAction.workflowName], "no staging copy left behind")
    }

    // A Trash that fails swaps the old workflow back: the path is never left empty or half-written.
    func testFailedTrashKeepsTheOldWorkflow() throws {
        try FileManager.default.createDirectory(at: services, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: legacyFixture, to: quickAction.installedURL)
        var failing = quickAction
        var trashTried = false
        failing.discard = { url in
            trashTried = true
            XCTAssertEqual(url.lastPathComponent, QuickAction.workflowName, "the old workflow keeps its name")
            XCTAssertTrue(QuickAction.isLegacy(command: QuickAction.command(of: url) ?? ""))
            XCTAssertEqual(QuickAction.command(of: self.quickAction.installedURL), QuickAction.command(of: self.template),
                           "the new one is already in place")
            throw CocoaError(.fileWriteNoPermission)
        }
        failing.refresh = { XCTFail("nothing changed") }
        XCTAssertThrowsError(try failing.install())
        XCTAssertTrue(trashTried, "the exchange happened and was rolled back")
        XCTAssertEqual(quickAction.state, .legacy)
        XCTAssertEqual(servicesContents, [QuickAction.workflowName], "no staging folder left behind")
    }

    // HFS+ can't exchange two items: the old workflow goes to the Trash first, then the new one moves in.
    func testInstallWithoutExchange() throws {
        try FileManager.default.createDirectory(at: services, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: legacyFixture, to: quickAction.installedURL)
        var hfs = quickAction
        hfs.exchange = { _, _ in throw POSIXError(.ENOTSUP) }
        try hfs.install()
        XCTAssertEqual(quickAction.state, .installed)
        XCTAssertEqual(trashed.count, 1)
        XCTAssertTrue(QuickAction.isLegacy(command: QuickAction.command(of: trashed[0]) ?? ""))
        XCTAssertEqual(servicesContents, [QuickAction.workflowName])
    }

    // On HFS+, an install stopped after moving the old workflow aside: the next launch puts it back, then replaces it.
    func testOldWorkflowMovedAsideIsRestoredAtLaunch() throws {
        let stage = services.appendingPathComponent(".EasyUnquarantine-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stage.appendingPathComponent("old"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: legacyFixture, to: stage.appendingPathComponent("old/\(QuickAction.workflowName)"))
        try FileManager.default.copyItem(at: template, to: stage.appendingPathComponent(QuickAction.workflowName))
        XCTAssertEqual(quickAction.state, .notInstalled)
        let cleanup = LegacyCleanup(quickAction: quickAction, legacyApp: root.appendingPathComponent("Unquarantine.app"), defaults: defaults)
        XCTAssertTrue(try cleanup.replaceLegacyQuickAction(), "restored, recognised as the old one and replaced")
        XCTAssertEqual(quickAction.state, .installed)
        XCTAssertEqual(trashed.compactMap { QuickAction.command(of: $0) }.filter(QuickAction.isLegacy).count, 1, "the old one is in the Trash")
        XCTAssertEqual(servicesContents, [QuickAction.workflowName])
    }

    // On HFS+, a Trash that fails leaves the old workflow aside, never deleted; the new one is installed (no error
    // claiming otherwise) and the next launch trashes the old one.
    func testFailedTrashWithoutExchangeKeepsTheOldWorkflow() throws {
        try FileManager.default.createDirectory(at: services, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: legacyFixture, to: quickAction.installedURL)
        var hfs = quickAction
        hfs.exchange = { _, _ in throw POSIXError(.ENOTSUP) }
        hfs.discard = { _ in throw CocoaError(.fileWriteNoPermission) }
        let flushesBefore = flushes
        try hfs.install()
        XCTAssertEqual(flushes, flushesBefore + 1, "the Services menu is refreshed")
        XCTAssertEqual(quickAction.state, .installed)
        let aside = servicesContents.filter { $0.hasPrefix(".EasyUnquarantine-") }
        XCTAssertEqual(aside.count, 1)
        XCTAssertTrue(QuickAction.isLegacy(command: QuickAction.command(of: services.appendingPathComponent("\(aside[0])/old/\(QuickAction.workflowName)")) ?? ""))
        quickAction.trashLeftovers()
        XCTAssertEqual(trashed.count, 1)
        XCTAssertEqual(servicesContents, [QuickAction.workflowName])
    }

    // Migration replaces only the old workflow: one saved over it while the new copy was being made is put back,
    // never trashed, with or without an exchange.
    func testMigrationLeavesAWorkflowSavedMeanwhile() throws {
        for exchanges in [true, false] {
            try? FileManager.default.removeItem(at: services)
            try FileManager.default.createDirectory(at: services, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: legacyFixture, to: quickAction.installedURL)
            XCTAssertEqual(quickAction.state, .legacy)
            let installed = quickAction.installedURL
            var saved = false
            var racing = quickAction
            racing.exchange = { a, b in
                if !saved {
                    saved = true
                    try FileManager.default.removeItem(at: installed)
                    try FileManager.default.createDirectory(at: installed.appendingPathComponent("Contents/custom"),
                                                            withIntermediateDirectories: true)
                }
                guard exchanges else { throw POSIXError(.ENOTSUP) }
                try QuickAction.swap(a, b)
            }
            let cleanup = LegacyCleanup(quickAction: racing, legacyApp: root.appendingPathComponent("Unquarantine.app"), defaults: defaults)
            XCTAssertThrowsError(try cleanup.replaceLegacyQuickAction(), "exchanges: \(exchanges)")
            XCTAssertTrue(FileManager.default.fileExists(atPath: installed.appendingPathComponent("Contents/custom").path))
            XCTAssertEqual(quickAction.state, .other)
            XCTAssertEqual(trashed, [])
            XCTAssertEqual(servicesContents, [QuickAction.workflowName], "exchanges: \(exchanges)")
        }
    }

    // A stage another instance is still installing from (locked) is left alone by cleanup.
    func testLockedStageIsLeftAlone() throws {
        try quickAction.install()
        let stage = services.appendingPathComponent(".EasyUnquarantine-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
        try FileManager.default.copyItem(at: template, to: stage.appendingPathComponent(QuickAction.workflowName))
        let lock = open(stage.path, O_RDONLY | O_DIRECTORY)
        XCTAssertEqual(flock(lock, LOCK_EX), 0)
        quickAction.trashLeftovers()
        XCTAssertEqual(trashed, [], "in use")
        close(lock)
        quickAction.trashLeftovers()
        XCTAssertEqual(trashed.count, 1, "abandoned")
        XCTAssertEqual(servicesContents, [QuickAction.workflowName])
    }

    // A volume without locks: an install stopped with the old workflow aside is still recovered at launch, once the
    // stage has been untouched for a minute (a newer one may be in use).
    func testStageWithoutLocksIsRecovered() throws {
        let stage = services.appendingPathComponent(".EasyUnquarantine-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stage.appendingPathComponent("old"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: legacyFixture, to: stage.appendingPathComponent("old/\(QuickAction.workflowName)"))
        var nfs = quickAction
        nfs.lockStage = { _ in errno = ENOTSUP; return -1 }
        nfs.trashLeftovers()
        XCTAssertEqual(quickAction.state, .notInstalled, "new: may be in use")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -120)], ofItemAtPath: stage.path)
        nfs.trashLeftovers()
        XCTAssertEqual(quickAction.state, .legacy, "the old workflow is back")
        XCTAssertEqual(servicesContents, [QuickAction.workflowName])
    }

    // An install stopped between the exchange and the Trash: the old workflow is put in the Trash at the next launch.
    func testLeftoverFromAStoppedInstallGoesToTheTrash() throws {
        try quickAction.install()
        let stage = services.appendingPathComponent(".EasyUnquarantine-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
        try FileManager.default.copyItem(at: legacyFixture, to: stage.appendingPathComponent(QuickAction.workflowName))
        let cleanup = LegacyCleanup(quickAction: quickAction, legacyApp: root.appendingPathComponent("Unquarantine.app"), defaults: defaults)
        // A symlink with a stage name, and a folder not named as install names them, are never touched.
        let archive = try folder("archive", quarantined: false)
        try FileManager.default.copyItem(at: legacyFixture, to: archive.appendingPathComponent(QuickAction.workflowName))
        try FileManager.default.createSymbolicLink(at: services.appendingPathComponent(".EasyUnquarantine-\(UUID().uuidString)"),
                                                   withDestinationURL: archive)
        let backup = services.appendingPathComponent(".EasyUnquarantine-backup", isDirectory: true)
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: false)
        try FileManager.default.copyItem(at: legacyFixture, to: backup.appendingPathComponent(QuickAction.workflowName))
        XCTAssertFalse(try cleanup.replaceLegacyQuickAction(), "ours is installed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: archive.appendingPathComponent(QuickAction.workflowName).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup.appendingPathComponent(QuickAction.workflowName).path))
        XCTAssertEqual(trashed.count, 1)
        XCTAssertTrue(QuickAction.isLegacy(command: QuickAction.command(of: trashed[0]) ?? ""))
        XCTAssertEqual(servicesContents.filter { !$0.hasPrefix(".EasyUnquarantine-") }, [QuickAction.workflowName])
        XCTAssertEqual(servicesContents.count, 3, "the staging folder is gone; the symlink and the backup stay")
    }

    // 7f. The AppleScript version's workflow is replaced at launch whatever the user answers to the offer.
    func testLegacyQuickActionIsReplaced() throws {
        try FileManager.default.createDirectory(at: services, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: legacyFixture, to: quickAction.installedURL)
        XCTAssertEqual(quickAction.state, .legacy)
        let cleanup = LegacyCleanup(quickAction: quickAction, legacyApp: root.appendingPathComponent("Unquarantine.app"), defaults: defaults)
        QuickActionOffer(defaults: defaults).recordOffered()   // "Not now"
        XCTAssertTrue(try cleanup.replaceLegacyQuickAction())
        XCTAssertEqual(quickAction.state, .installed)
        XCTAssertFalse(try cleanup.replaceLegacyQuickAction(), "only once")
    }

    // 7f. The old workflow with an action someone added is theirs now: left alone at launch.
    func testCustomizedLegacyWorkflowIsLeftAlone() throws {
        try FileManager.default.createDirectory(at: services, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: legacyFixture, to: quickAction.installedURL)
        let wflow = quickAction.installedURL.appendingPathComponent("Contents/document.wflow")
        var plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: wflow), format: nil) as! [String: Any]
        var actions = plist["actions"] as! [[String: Any]]
        actions.append(actions[0])
        plist["actions"] = actions
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: wflow)

        XCTAssertEqual(quickAction.state, .other)
        let cleanup = LegacyCleanup(quickAction: quickAction, legacyApp: root.appendingPathComponent("Unquarantine.app"), defaults: defaults)
        XCTAssertFalse(try cleanup.replaceLegacyQuickAction())
        XCTAssertEqual(trashed, [])
    }

    // The old workflow set to another shell or to read stdin in Automator is theirs now too.
    func testLegacyWorkflowWithChangedShellIsLeftAlone() throws {
        for (key, value) in [("shell", "/bin/bash" as Any), ("inputMethod", 0 as Any)] {
            try? FileManager.default.removeItem(at: quickAction.installedURL)
            try FileManager.default.createDirectory(at: services, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: legacyFixture, to: quickAction.installedURL)
            let wflow = quickAction.installedURL.appendingPathComponent("Contents/document.wflow")
            var plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: wflow), format: nil) as! [String: Any]
            var actions = plist["actions"] as! [[String: Any]]
            var action = actions[0]["action"] as! [String: Any]
            var parameters = action["ActionParameters"] as! [String: Any]
            parameters[key] = value
            action["ActionParameters"] = parameters; actions[0]["action"] = action; plist["actions"] = actions
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: wflow)
            XCTAssertEqual(quickAction.state, .other, key)
            let cleanup = LegacyCleanup(quickAction: quickAction, legacyApp: root.appendingPathComponent("Unquarantine.app"), defaults: defaults)
            XCTAssertFalse(try cleanup.replaceLegacyQuickAction(), key)
        }
        XCTAssertEqual(trashed, [])
    }

    // The old workflow with its action disabled in Automator runs nothing; replacing it would turn removal back on.
    // Automator reads the flag inside `action`; one next to it changes nothing, so that workflow is still the old one.
    func testLegacyWorkflowWithDisabledActionIsLeftAlone() throws {
        for inner in [true, false] {
            try? FileManager.default.removeItem(at: quickAction.installedURL)
            try FileManager.default.createDirectory(at: services, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: legacyFixture, to: quickAction.installedURL)
            let wflow = quickAction.installedURL.appendingPathComponent("Contents/document.wflow")
            var plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: wflow), format: nil) as! [String: Any]
            var actions = plist["actions"] as! [[String: Any]]
            if inner {
                var action = actions[0]["action"] as! [String: Any]
                action["Disabled"] = true
                actions[0]["action"] = action
            } else {
                actions[0]["Disabled"] = true
            }
            plist["actions"] = actions
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: wflow)
            XCTAssertEqual(quickAction.state, inner ? .other : .legacy)
        }
        let cleanup = LegacyCleanup(quickAction: quickAction, legacyApp: root.appendingPathComponent("Unquarantine.app"), defaults: defaults)
        XCTAssertTrue(try cleanup.replaceLegacyQuickAction(), "the flag outside `action` doesn't disable it")
        try FileManager.default.removeItem(at: quickAction.installedURL)
        try FileManager.default.copyItem(at: legacyFixture, to: quickAction.installedURL)
        let wflow = quickAction.installedURL.appendingPathComponent("Contents/document.wflow")
        var plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: wflow), format: nil) as! [String: Any]
        var actions = plist["actions"] as! [[String: Any]]
        var action = actions[0]["action"] as! [String: Any]
        action["Disabled"] = true
        actions[0]["action"] = action; plist["actions"] = actions
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: wflow)
        let trashedBefore = trashed.count
        XCTAssertFalse(try cleanup.replaceLegacyQuickAction())
        XCTAssertEqual(trashed.count, trashedBefore, "a disabled one is left alone")
    }

    // The old workflow set to receive only folders in Automator is theirs now too.
    func testLegacyWorkflowWithChangedInputIsLeftAlone() throws {
        try FileManager.default.createDirectory(at: services, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: legacyFixture, to: quickAction.installedURL)
        let url = quickAction.installedURL.appendingPathComponent("Contents/Info.plist")
        var plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as! [String: Any]
        var declared = plist["NSServices"] as! [[String: Any]]
        declared[0]["NSSendFileTypes"] = ["public.folder"]
        plist["NSServices"] = declared
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: url)

        XCTAssertEqual(quickAction.state, .other)
        let cleanup = LegacyCleanup(quickAction: quickAction, legacyApp: root.appendingPathComponent("Unquarantine.app"), defaults: defaults)
        XCTAssertFalse(try cleanup.replaceLegacyQuickAction())
        XCTAssertEqual(trashed, [])
    }

    // 7f. Someone else's workflow with the same name is left alone.
    func testOtherWorkflowIsLeftAlone() throws {
        let other = quickAction.installedURL.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: template.appendingPathComponent("Contents/document.wflow"),
                                         to: other.appendingPathComponent("document.wflow"))
        let wflow = other.appendingPathComponent("document.wflow")
        var plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: wflow), format: nil) as! [String: Any]
        var actions = plist["actions"] as! [[String: Any]]
        var action = actions[0]["action"] as! [String: Any]
        var parameters = action["ActionParameters"] as! [String: Any]
        parameters["COMMAND_STRING"] = "say hello"
        action["ActionParameters"] = parameters; actions[0]["action"] = action; plist["actions"] = actions
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: wflow)

        XCTAssertEqual(quickAction.state, .other)
        let cleanup = LegacyCleanup(quickAction: quickAction, legacyApp: root.appendingPathComponent("Unquarantine.app"), defaults: defaults)
        XCTAssertFalse(try cleanup.replaceLegacyQuickAction())
        XCTAssertEqual(QuickAction.command(of: quickAction.installedURL), "say hello")
    }

    // 7f. The old droplet is offered for the Trash once and never removed without asking.
    func testLegacyAppOffer() throws {
        let app = root.appendingPathComponent("Unquarantine.app")
        let cleanup = LegacyCleanup(quickAction: quickAction, legacyApp: app, defaults: defaults)
        XCTAssertFalse(cleanup.shouldOfferTrash, "no app, no offer")
        let scripts = try folder("Contents/Resources/Scripts", in: app, quarantined: false)
        try file("main.scpt", in: scripts, quarantined: false)
        XCTAssertTrue(cleanup.shouldOfferTrash)
        cleanup.recordTrashOffered()   // "Keep"
        XCTAssertFalse(cleanup.shouldOfferTrash)
        XCTAssertTrue(FileManager.default.fileExists(atPath: app.path), "kept")

        let other = try folder("Other.app", quarantined: false)
        XCTAssertFalse(LegacyCleanup(quickAction: quickAction, legacyApp: other, defaults: defaults).legacyAppPresent)

        // Replaced while the offer was open: the replacement stays.
        let offered = cleanup.legacyAppIdentity
        XCTAssertNotNil(offered)
        let replacement = root.appendingPathComponent("replacement.app")
        try FileManager.default.copyItem(at: app, to: replacement)
        try FileManager.default.moveItem(at: app, to: root.appendingPathComponent("moved.app"))
        try FileManager.default.moveItem(at: replacement, to: app)
        XCTAssertThrowsError(try cleanup.moveLegacyAppToTrash(offered: offered))
        XCTAssertTrue(FileManager.default.fileExists(atPath: app.path), "the replacement is left alone")
        XCTAssertThrowsError(try cleanup.moveLegacyAppToTrash(offered: nil))

        // Still the one offered: it goes to the Trash.
        try cleanup.moveLegacyAppToTrash(offered: cleanup.legacyAppIdentity)
        XCTAssertFalse(FileManager.default.fileExists(atPath: app.path), "trashed")
    }

    func testStateCachesPlistReadsAndInvalidatesOnChange() throws {
        try quickAction.install()
        QuickAction.invalidateCache()
        let before = QuickAction.plistReadCount
        XCTAssertEqual(quickAction.state, .installed)
        let firstCallReads = QuickAction.plistReadCount - before
        XCTAssertLessThanOrEqual(firstCallReads, 4, "at most 1 wflow + 1 Info.plist for installed and template")

        // Repeated checks do zero plist reads from disk.
        let cachedStart = QuickAction.plistReadCount
        for _ in 0..<50 { XCTAssertEqual(quickAction.state, .installed) }
        XCTAssertEqual(QuickAction.plistReadCount, cachedStart, "cached state performs zero disk plist reads")

        // Modifying document.wflow invalidates the cache immediately.
        let wflow = quickAction.installedURL.appendingPathComponent("Contents/document.wflow")
        try Data("not a plist".utf8).write(to: wflow)
        XCTAssertEqual(quickAction.state, .other)
    }

    func testMalformedPlistsNeverCrash() throws {
        let contents = quickAction.installedURL.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        // Corrupt bytes in both plists
        try Data([0x00, 0xFF, 0xFE, 0x01]).write(to: contents.appendingPathComponent("document.wflow"))
        try Data("<<<broken>>>".utf8).write(to: contents.appendingPathComponent("Info.plist"))
        XCTAssertEqual(quickAction.state, .other)
        // Valid plist with wrong root type (array instead of dict)
        let arrayPlist = try PropertyListSerialization.data(fromPropertyList: ["not", "a", "dict"], format: .xml, options: 0)
        try arrayPlist.write(to: contents.appendingPathComponent("document.wflow"))
        try arrayPlist.write(to: contents.appendingPathComponent("Info.plist"))
        XCTAssertEqual(quickAction.state, .other)
    }
}
