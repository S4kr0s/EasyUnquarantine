import CryptoKit
import Darwin
import Foundation

/// The Finder Quick Action "Remove Quarantine" in ~/Library/Services.
public struct QuickAction {
    public static let workflowName = "Remove Quarantine.workflow"
    static let stagePrefix = ".EasyUnquarantine-", asideFolder = "old"
    static let legacyCommandSHA256 = "ff181854c62c52b226489991662e1df1fbcbe9a7ab5b1894d0b9ec30e717df1d"

    public let template: URL, servicesFolder: URL
    public var refresh: () -> Void = QuickAction.flushServices
    public var discard: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    var lockStage: (Int32) -> Int32 = { flock($0, LOCK_EX | LOCK_NB) }
    var exchange: (URL, URL) throws -> Void = QuickAction.swap

    public init(template: URL, servicesFolder: URL = QuickAction.userServicesFolder) {
        self.template = template; self.servicesFolder = servicesFolder
    }

    public static var userServicesFolder: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Services", isDirectory: true) }
    public var installedURL: URL { servicesFolder.appendingPathComponent(Self.workflowName, isDirectory: true) }
    public enum State: Equatable, Sendable { case notInstalled, installed, legacy, other }
    public var state: State { state(of: installedURL) }

    func state(of url: URL) -> State {
        guard Self.exists(url) else { return .notInstalled }
        guard let installed = Self.cached(url), let ours = Self.cached(template),
              let p = installed.params, let o = ours.params,
              let s = installed.services, let os = ours.services, s == os else { return .other }
        let match = { (keys: [String]) in keys.allSatisfy { (p[$0] as? NSObject) == (o[$0] as? NSObject) } }
        if match(["COMMAND_STRING", "inputMethod", "shell"]) { return .installed }
        if let cmd = p["COMMAND_STRING"] as? String, Self.isLegacy(command: cmd), match(["inputMethod", "shell"]) { return .legacy }
        return .other
    }

    public func install(replacing expected: State? = nil) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: servicesFolder, withIntermediateDirectories: true)
        trashLeftovers()
        let (stage, lock) = try makeLockedStage(); defer { close(lock) }
        let staged = stage.appendingPathComponent(Self.workflowName, isDirectory: true)
        let aside = stage.appendingPathComponent(Self.asideFolder, isDirectory: true)
        var preserveStage = false
        do {
            try fm.copyItem(at: template, to: staged)
            if !occupied {
                if let expected, expected != .notInstalled { throw POSIXError(.ESTALE) }
                try fm.moveItem(at: staged, to: installedURL)
            } else {
                do {
                    try exchange(staged, installedURL); preserveStage = true
                    if let expected, state(of: staged) != expected {
                        try exchange(staged, installedURL); preserveStage = false; throw POSIXError(.ESTALE)
                    }
                    do { try discard(staged); preserveStage = false } catch {
                        try exchange(staged, installedURL); preserveStage = false; throw error
                    }
                } catch let error as POSIXError where error.code == .ENOTSUP {
                    let old = aside.appendingPathComponent(Self.workflowName, isDirectory: true)
                    try fm.createDirectory(at: aside, withIntermediateDirectories: false)
                    try fm.moveItem(at: installedURL, to: old); preserveStage = true
                    if let expected, state(of: old) != expected {
                        try fm.moveItem(at: old, to: installedURL); preserveStage = false; throw POSIXError(.ESTALE)
                    }
                    do { try fm.moveItem(at: staged, to: installedURL) } catch {
                        if (try? fm.moveItem(at: old, to: installedURL)) != nil { preserveStage = false }; throw error
                    }
                    try? discard(old)
                }
            }
        } catch {
            if !preserveStage { try? fm.removeItem(at: stage) }
            throw error
        }
        rmdir(aside.path); rmdir(stage.path)
        Self.invalidateCache(for: installedURL); refresh()
    }

    func makeLockedStage() throws -> (URL, Int32) {
        var lastError: Error = POSIXError(.ESTALE)
        for _ in 0..<3 {
            let stage = servicesFolder.appendingPathComponent("\(Self.stagePrefix)\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
            let lock = open(stage.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard lock >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            if flock(lock, LOCK_EX) != 0, errno != ENOTSUP, errno != EOPNOTSUPP {
                lastError = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO); close(lock); rmdir(stage.path); continue
            }
            var a = stat(), b = stat()
            if fstat(lock, &a) == 0, lstat(stage.path, &b) == 0, a.st_dev == b.st_dev, a.st_ino == b.st_ino { return (stage, lock) }
            close(lock)
        }
        throw lastError
    }

    static func swap(_ a: URL, _ b: URL) throws {
        guard renamex_np(a.path, b.path, UInt32(RENAME_SWAP)) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    public func trashLeftovers() {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: servicesFolder.path) else { return }
        for name in names where name.hasPrefix(Self.stagePrefix) && UUID(uuidString: String(name.dropFirst(Self.stagePrefix.count))) != nil {
            let stage = servicesFolder.appendingPathComponent(name, isDirectory: true)
            let lock = open(stage.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard lock >= 0 else { continue }; defer { close(lock) }
            if lockStage(lock) != 0 {
                var info = stat()
                guard (errno == ENOTSUP || errno == EOPNOTSUPP), fstat(lock, &info) == 0, time(nil) - info.st_mtimespec.tv_sec > 60 else { continue }
            }
            let aside = stage.appendingPathComponent(Self.asideFolder, isDirectory: true); var st = stat()
            if lstat(aside.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR {
                let old = aside.appendingPathComponent(Self.workflowName, isDirectory: true)
                if Self.exists(old) {
                    if !occupied { try? fm.moveItem(at: old, to: installedURL); Self.invalidateCache(for: installedURL) } else { try? discard(old) }
                }
                rmdir(aside.path)
            }
            let left = stage.appendingPathComponent(Self.workflowName, isDirectory: true)
            if Self.exists(left) { try? discard(left) }
            rmdir(stage.path)
        }
    }

    public func remove() throws {
        guard occupied, isOurs else { return }
        try discard(installedURL); Self.invalidateCache(for: installedURL); refresh()
    }

    private static func exists(_ url: URL) -> Bool { var st = stat(); return lstat(url.path, &st) == 0 }
    var occupied: Bool { Self.exists(installedURL) }
    var isOurs: Bool {
        guard let p = Self.cached(installedURL)?.params, let o = Self.cached(template)?.params else { return false }
        return ["COMMAND_STRING", "inputMethod", "shell"].allSatisfy { (p[$0] as? NSObject) == (o[$0] as? NSObject) }
    }
    static func command(of workflow: URL) -> String? { cached(workflow)?.params?["COMMAND_STRING"] as? String }
    static func isLegacy(command: String) -> Bool {
        var body = Substring(command); while body.hasSuffix("\n") { body = body.dropLast() }
        return SHA256.hash(data: Data(body.utf8)).map { String(format: "%02x", $0) }.joined() == legacyCommandSHA256
    }

    public static func flushServices() {
        DispatchQueue.global(qos: .utility).async {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/System/Library/CoreServices/pbs"); p.arguments = ["-flush"]
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            if (try? p.run()) != nil { p.waitUntilExit() }
        }
    }

    // MARK: - Single-read cached workflow parser

    private struct Sig: Equatable {
        let dev: dev_t, ino: UInt64, mSec: Int, mNsec: Int, cSec: Int, cNsec: Int, size: off_t
        static func of(_ path: String) -> Sig? {
            var s = stat(); return stat(path, &s) == 0 ? Sig(dev: s.st_dev, ino: s.st_ino, mSec: s.st_mtimespec.tv_sec, mNsec: s.st_mtimespec.tv_nsec, cSec: s.st_ctimespec.tv_sec, cNsec: s.st_ctimespec.tv_nsec, size: s.st_size) : nil
        }
    }
    private struct Entry { let wSig: Sig?, iSig: Sig?, params: [String: Any]?, services: NSArray? }
    private static let cacheLock = NSLock()
    private static var cache: [String: Entry] = [:]
    static var plistReadCount = 0

    static func invalidateCache(for url: URL? = nil) {
        cacheLock.lock(); defer { cacheLock.unlock() }
        if let url { cache.removeValue(forKey: url.path) } else { cache.removeAll() }
    }

    private static func cached(_ workflow: URL) -> Entry? {
        let wPath = workflow.appendingPathComponent("Contents/document.wflow").path, iPath = workflow.appendingPathComponent("Contents/Info.plist").path
        let wSig = Sig.of(wPath), iSig = Sig.of(iPath), key = workflow.path
        cacheLock.lock()
        if let hit = cache[key], hit.wSig == wSig, hit.iSig == iSig { cacheLock.unlock(); return hit }
        cacheLock.unlock()
        func plist(_ path: String) -> [String: Any]? {
            cacheLock.lock(); plistReadCount += 1; cacheLock.unlock()
            return (try? Data(contentsOf: URL(fileURLWithPath: path))).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
        }
        let params: [String: Any]? = wSig.flatMap { _ in
            guard let actions = plist(wPath)?["actions"] as? [[String: Any]], actions.count == 1,
                  let inner = actions[0]["action"] as? [String: Any], (inner["Disabled"] as? Bool) != true,
                  let ap = inner["ActionParameters"] as? [String: Any], ap["COMMAND_STRING"] is String else { return nil }
            return ap
        }
        let services = iSig.flatMap { _ in (plist(iPath)?["NSServices"] as? NSArray).flatMap { $0.count > 0 ? $0 : nil } }
        let entry = Entry(wSig: wSig, iSig: iSig, params: params, services: services)
        cacheLock.lock(); if cache.count >= 64 { cache.removeAll() }; cache[key] = entry; cacheLock.unlock()
        return entry
    }
}

public struct LegacyCleanup {
    public static let offeredTrashKey = "OfferedLegacyAppTrash"
    public let quickAction: QuickAction, legacyApp: URL
    let defaults: UserDefaults

    public init(quickAction: QuickAction, legacyApp: URL = URL(fileURLWithPath: "/Applications/Unquarantine.app", isDirectory: true),
                defaults: UserDefaults = .standard) {
        self.quickAction = quickAction; self.legacyApp = legacyApp; self.defaults = defaults
    }

    @discardableResult
    public func replaceLegacyQuickAction() throws -> Bool {
        quickAction.trashLeftovers()
        guard quickAction.state == .legacy else { return false }
        try quickAction.install(replacing: .legacy); return true
    }

    public var legacyAppPresent: Bool { FileManager.default.fileExists(atPath: legacyApp.appendingPathComponent("Contents/Resources/Scripts/main.scpt").path) }
    public var shouldOfferTrash: Bool { legacyAppPresent && !defaults.bool(forKey: Self.offeredTrashKey) }
    public func recordTrashOffered() { defaults.set(true, forKey: Self.offeredTrashKey) }
    public var legacyAppIdentity: String? { legacyAppPresent ? AdminRemoval.identity(of: legacyApp) : nil }

    public static func trashOfferText(for state: QuickAction.State, strings: Strings = .app) -> String {
        switch state {
        case .installed: strings("EasyUnquarantine replaces it. Its Quick Action has already been replaced.")
        case .legacy: strings("EasyUnquarantine replaces it. Its Quick Action is still installed; replace it in Settings.")
        case .notInstalled, .other: strings("EasyUnquarantine replaces it.")
        }
    }

    public func moveLegacyAppToTrash(offered identity: String?) throws {
        guard let identity, legacyAppPresent, AdminRemoval.identity(of: legacyApp) == identity else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: legacyApp.path])
        }
        try FileManager.default.trashItem(at: legacyApp, resultingItemURL: nil)
    }
}
