import CryptoKit
import Darwin
import Foundation

/// The Finder Quick Action "Remove Quarantine": a workflow in ~/Library/Services whose only job is
/// `open -b de.sakros.EasyUnquarantine "$@"`, so the warning, prompt and report all come from the app.
public struct QuickAction {
    public static let workflowName = "Remove Quarantine.workflow"

    /// The workflow bundled in the app (`Contents/Resources/Remove Quarantine.workflow`).
    public let template: URL
    /// Normally `~/Library/Services`.
    public let servicesFolder: URL
    /// Refreshes the Services menu after a change (`pbs -flush`).
    public var refresh: () -> Void = QuickAction.flushServices
    /// Puts a replaced or removed workflow aside (the Trash), so nothing the user made is lost for good.
    public var discard: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    public init(template: URL, servicesFolder: URL = QuickAction.userServicesFolder) {
        self.template = template
        self.servicesFolder = servicesFolder
    }

    public static var userServicesFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Services", isDirectory: true)
    }

    public var installedURL: URL { servicesFolder.appendingPathComponent(Self.workflowName, isDirectory: true) }

    public enum State: Equatable { case notInstalled, installed, legacy, other }

    public var state: State { state(of: installedURL) }

    /// What the workflow at `url` is (the installed one, or one taken out by an install).
    func state(of url: URL) -> State {
        guard (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil else { return .notInstalled }
        let command = Self.command(of: url) ?? ""
        if isOurs(url) { return Self.services(of: url) == Self.services(of: template) ? .installed : .other }
        // The old workflow ran its body the way the template does (zsh, input as arguments) and declared the same
        // service; one whose shell, input or service was changed is someone's.
        if Self.isLegacy(command: command), matchesTemplate(["inputMethod", "shell"], url),
           Self.services(of: url) == Self.services(of: template) { return .legacy }
        return .other
    }

    /// Installs the template. A workflow already there (an older one, or someone else's) goes to the Trash, and
    /// only once the new copy is complete. The two are exchanged in one step (`RENAME_SWAP`), so the path always
    /// holds a whole workflow, even if the app stops halfway; a failed copy or Trash leaves the old one in place.
    /// HFS+ can't exchange: there the old one is moved aside into the stage first, then the new one in; if the Trash
    /// then fails, the old one stays aside until the next launch (`trashLeftovers`).
    ///
    /// `replacing`: replace only a workflow in this state (automatic migration passes `.legacy`). The one taken out
    /// is checked after the exchange (or the move aside), so one saved over it meanwhile goes straight back.
    public func install(replacing expected: State? = nil) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: servicesFolder, withIntermediateDirectories: true)
        trashLeftovers()
        // A hidden folder next to it: not picked up as a Quick Action, on the same volume for the swap, and the old
        // workflow keeps its name on the way to the Trash.
        let (stage, stageLock) = try makeLockedStage()
        // Released after the stage is cleaned up (closing the descriptor drops the lock).
        defer { close(stageLock) }
        let staged = stage.appendingPathComponent(Self.workflowName, isDirectory: true)
        let aside = stage.appendingPathComponent(Self.asideFolder, isDirectory: true)
        var stagedIsOld = false
        var keepStage = false
        do {
            try fm.copyItem(at: template, to: staged)
            if !occupied {
                // Gone meanwhile: nothing left to replace.
                if let expected, expected != .notInstalled { throw POSIXError(.ESTALE) }
                try fm.moveItem(at: staged, to: installedURL)
            } else {
                do {
                    try exchange(staged, installedURL)
                    stagedIsOld = true
                    if let expected, state(of: staged) != expected {
                        try exchange(staged, installedURL)
                        stagedIsOld = false
                        throw POSIXError(.ESTALE)
                    }
                } catch let error as POSIXError where error.code == .ENOTSUP {
                    // No exchange: move the old one aside into the stage (a rename, so it is whole), then the new one
                    // in. Stopped in between, the next launch puts the old one back (`trashLeftovers`).
                    let old = aside.appendingPathComponent(Self.workflowName, isDirectory: true)
                    try fm.createDirectory(at: aside, withIntermediateDirectories: false)
                    try fm.moveItem(at: installedURL, to: old)
                    // From here the stage may hold the only copy of the old one: never deleted with it.
                    keepStage = true
                    if let expected, state(of: old) != expected {
                        try fm.moveItem(at: old, to: installedURL)
                        keepStage = false
                        throw POSIXError(.ESTALE)
                    }
                    do { try fm.moveItem(at: staged, to: installedURL) } catch {
                        if (try? fm.moveItem(at: old, to: installedURL)) != nil { keepStage = false }
                        throw error
                    }
                    // The new one is installed either way; a Trash that fails leaves the old one aside.
                    try? discard(old)
                }
                if stagedIsOld {
                    do { try discard(staged) } catch {
                        try exchange(staged, installedURL)
                        stagedIsOld = false
                        throw error
                    }
                    stagedIsOld = false
                }
            }
        } catch {
            // Never delete the old workflow: if it couldn't be swapped back it stays in the hidden folder, and the
            // next install or launch puts it in the Trash.
            if !stagedIsOld && !keepStage { try? fm.removeItem(at: stage) }
            throw error
        }
        // Both are empty now unless the old workflow is still aside.
        rmdir(aside.path)
        rmdir(stage.path)
        refresh()
    }

    /// A new stage folder, locked until the install is done: cleanup in another instance skips a locked stage.
    /// Cleanup may lock and remove a new, empty stage before this install locks it; then the locked folder is no
    /// longer the one at the stage's path, and another stage is made. A volume without locks (NFS `nolocks`)
    /// installs unlocked.
    func makeLockedStage() throws -> (URL, Int32) {
        var lastError: Error = POSIXError(.ESTALE)
        for _ in 0..<3 {
            let stage = servicesFolder.appendingPathComponent("\(Self.stagePrefix)\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
            let lock = open(stage.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard lock >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            if flock(lock, LOCK_EX) != 0, errno != ENOTSUP, errno != EOPNOTSUPP {
                lastError = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                close(lock); rmdir(stage.path)
                continue
            }
            var locked = stat(), current = stat()
            if fstat(lock, &locked) == 0, lstat(stage.path, &current) == 0,
               locked.st_dev == current.st_dev, locked.st_ino == current.st_ino {
                return (stage, lock)
            }
            close(lock)
        }
        throw lastError
    }

    static let stagePrefix = ".EasyUnquarantine-"
    static let asideFolder = "old"

    /// Takes a stage's lock without waiting, as cleanup does. Tests replace it to act like a volume without locks.
    var lockStage: (Int32) -> Int32 = { flock($0, LOCK_EX | LOCK_NB) }

    /// Exchanges two items in one step. Tests replace it to act like HFS+.
    var exchange: (URL, URL) throws -> Void = QuickAction.swap

    static func swap(_ a: URL, _ b: URL) throws {
        guard renamex_np(a.path, b.path, UInt32(RENAME_SWAP)) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// Cleans up after an install that stopped halfway. An old workflow moved aside (HFS+) goes back into place if
    /// nothing took it, otherwise to the Trash, like a workflow left in the stage after an exchange. Folders are
    /// removed only once empty, so nothing is ever deleted. Only real folders named as `install` names them (the
    /// prefix and a UUID) count; a symlink is never followed, and a stage an install is still using is left alone.
    public func trashLeftovers() {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: servicesFolder.path) else { return }
        func exists(_ url: URL) -> Bool { (try? fm.attributesOfItem(atPath: url.path)) != nil }
        func isFolder(_ url: URL) -> Bool {
            var info = stat()
            return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
        }
        for name in names where name.hasPrefix(Self.stagePrefix) && UUID(uuidString: String(name.dropFirst(Self.stagePrefix.count))) != nil {
            let stage = servicesFolder.appendingPathComponent(name, isDirectory: true)
            // O_NOFOLLOW: a symlink with a stage name fails here. A stage another instance is installing from is
            // locked by it and skipped.
            let lock = open(stage.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard lock >= 0 else { continue }
            defer { close(lock) }
            if lockStage(lock) != 0 {
                // A volume without locks (NFS `nolocks`) can't tell a stage in use: one untouched for a minute is
                // abandoned (an install takes well under a second), or the old workflow could stay aside forever.
                guard errno == ENOTSUP || errno == EOPNOTSUPP else { continue }
                var info = stat()
                guard fstat(lock, &info) == 0, time(nil) - info.st_mtimespec.tv_sec > 60 else { continue }
            }
            let aside = stage.appendingPathComponent(Self.asideFolder, isDirectory: true)
            if isFolder(aside) {
                let old = aside.appendingPathComponent(Self.workflowName, isDirectory: true)
                if exists(old) {
                    if !occupied { try? fm.moveItem(at: old, to: installedURL) } else { try? discard(old) }
                }
                rmdir(aside.path)
            }
            let left = stage.appendingPathComponent(Self.workflowName, isDirectory: true)
            if exists(left) { try? discard(left) }
            rmdir(stage.path)
        }
    }

    /// Moves the installed workflow to the Trash, only when it is this app's (checked now, not when Settings
    /// last looked: someone else's workflow put there since is left alone).
    public func remove() throws {
        guard occupied, isOurs else { return }
        try discard(installedURL)
        refresh()
    }

    /// Something is at the workflow's path, even a symlink that leads nowhere.
    var occupied: Bool { (try? FileManager.default.attributesOfItem(atPath: installedURL.path)) != nil }

    /// The installed workflow's action is the template's: the same command, shell and input (as arguments).
    var isOurs: Bool { isOurs(installedURL) }
    func isOurs(_ url: URL) -> Bool { matchesTemplate(["COMMAND_STRING", "inputMethod", "shell"], url) }

    private func matchesTemplate(_ keys: [String], _ url: URL) -> Bool {
        guard let installed = Self.parameters(of: url), let ours = Self.parameters(of: template) else { return false }
        return keys.allSatisfy { (installed[$0] as? NSObject) == (ours[$0] as? NSObject) }
    }

    /// The service declaration Finder reads (menu title, file types it takes). Installed means the template's.
    static func services(of workflow: URL) -> NSArray? {
        guard let data = try? Data(contentsOf: workflow.appendingPathComponent("Contents/Info.plist")),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let services = plist["NSServices"] as? NSArray, services.count > 0 else { return nil }
        return services
    }

    /// The shell script of a workflow's "Run Shell Script" action.
    static func command(of workflow: URL) -> String? {
        parameters(of: workflow)?["COMMAND_STRING"] as? String
    }

    /// The parameters of a workflow's "Run Shell Script" action, when that is its only action: ours and the old
    /// one have exactly one, so a workflow with more actions was changed by someone and is never ours or legacy.
    /// An action disabled in Automator (the `Disabled` flag Automator reads, inside `action`) doesn't run, so that workflow was changed too.
    static func parameters(of workflow: URL) -> [String: Any]? {
        let url = workflow.appendingPathComponent("Contents/document.wflow")
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let actions = plist["actions"] as? [[String: Any]], actions.count == 1,
              let inner = actions[0]["action"] as? [String: Any],
              (inner["Disabled"] as? Bool) != true,
              let parameters = inner["ActionParameters"] as? [String: Any],
              parameters["COMMAND_STRING"] is String else { return nil }
        return parameters
    }

    /// SHA-256 of the AppleScript-era workflow's shell body: quickaction.zsh from this project's first version,
    /// which its build.sh embedded with `$(cat quickaction.zsh)` (trailing newlines dropped). There was one.
    static let legacyCommandSHA256 = "ff181854c62c52b226489991662e1df1fbcbe9a7ab5b1894d0b9ec30e717df1d"

    /// Only that exact body counts: any change, even one line, makes the workflow someone else's, and someone
    /// else's workflow is never replaced at launch.
    static func isLegacy(command: String) -> Bool {
        var body = Substring(command)
        while body.hasSuffix("\n") { body = body.dropLast() }
        return SHA256.hash(data: Data(body.utf8)).map { String(format: "%02x", $0) }.joined() == legacyCommandSHA256
    }

    public static func flushServices() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/System/Library/CoreServices/pbs")
        process.arguments = ["-flush"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
    }
}

/// Upgrades from the AppleScript version: its Quick Action is replaced by the app's at once (it would
/// otherwise keep removing quarantine without the warning); its old app is offered for the Trash once.
public struct LegacyCleanup {
    public static let offeredTrashKey = "OfferedLegacyAppTrash"
    public let quickAction: QuickAction
    /// Normally /Applications/Unquarantine.app.
    public let legacyApp: URL
    let defaults: UserDefaults

    public init(quickAction: QuickAction,
                legacyApp: URL = URL(fileURLWithPath: "/Applications/Unquarantine.app", isDirectory: true),
                defaults: UserDefaults = .standard) {
        self.quickAction = quickAction
        self.legacyApp = legacyApp
        self.defaults = defaults
    }

    /// Replaces the legacy Quick Action. Returns true when it did. Leaves any other workflow alone.
    @discardableResult
    public func replaceLegacyQuickAction() throws -> Bool {
        quickAction.trashLeftovers()
        guard quickAction.state == .legacy else { return false }
        try quickAction.install(replacing: .legacy)
        return true
    }

    /// The old droplet, recognised by its name and its compiled AppleScript.
    public var legacyAppPresent: Bool {
        FileManager.default.fileExists(atPath: legacyApp.appendingPathComponent("Contents/Resources/Scripts/main.scpt").path)
    }

    public var shouldOfferTrash: Bool { legacyAppPresent && !defaults.bool(forKey: Self.offeredTrashKey) }
    public func recordTrashOffered() { defaults.set(true, forKey: Self.offeredTrashKey) }

    /// The text of the offer to trash the old app, by what is installed now.
    public static func trashOfferText(for state: QuickAction.State, strings: Strings = .app) -> String {
        switch state {
        case .installed: strings("EasyUnquarantine replaces it. Its Quick Action has already been replaced.")
        case .legacy: strings("EasyUnquarantine replaces it. Its Quick Action is still installed; replace it in Settings.")
        case .notInstalled, .other: strings("EasyUnquarantine replaces it.")
        }
    }

    /// The old app's identity when it was offered (`AdminRemoval.identity(of:)`), so the Trash takes only that app.
    public var legacyAppIdentity: String? { legacyAppPresent ? AdminRemoval.identity(of: legacyApp) : nil }

    /// Moves the old app to the Trash only if it is still the one offered (`identity`) and still the old droplet:
    /// something put at its path while the question was open is left alone.
    public func moveLegacyAppToTrash(offered identity: String?) throws {
        guard let identity, legacyAppPresent, AdminRemoval.identity(of: legacyApp) == identity else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: legacyApp.path])
        }
        try FileManager.default.trashItem(at: legacyApp, resultingItemURL: nil)
    }
}
