import Darwin
import Foundation
import XCTest
@testable import UnquarantineCore

/// A fresh folder per test, removed afterwards (permissions and flags are restored first).
class FixtureTestCase: XCTestCase {
    var root: URL!
    private var defaultsSuite: String?

    /// A throwaway defaults domain. Its name is a path inside the test's folder, so cfprefsd keeps its plist
    /// there and it goes with the folder (a plain suite name leaves an empty plist in ~/Library/Preferences
    /// for every test, even after removePersistentDomain).
    func makeDefaults() -> UserDefaults {
        let suite = root.appendingPathComponent("defaults-\(UUID().uuidString)").path
        defaultsSuite = suite
        return UserDefaults(suiteName: suite)!
    }

    /// Opens the same domain again, as a later launch would.
    func reopenDefaults() -> UserDefaults {
        UserDefaults(suiteName: defaultsSuite!)!
    }

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("UnquarantineTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        // The real path (/private/var/…), as stat and find print it. resolvingSymlinksInPath drops /private.
        guard let real = realpath(base.path, nil) else { throw POSIXError(.ENOENT) }
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
    }

    override func tearDownWithError() throws {
        if let defaultsSuite {
            UserDefaults.standard.removePersistentDomain(forName: defaultsSuite)
            self.defaultsSuite = nil
        }
        guard let root else { return }
        let unlock = Process()
        unlock.executableURL = URL(fileURLWithPath: "/bin/sh")
        unlock.arguments = ["-c", "/usr/bin/chflags -R nouchg \"$1\"; /bin/chmod -R u+rwx \"$1\"", "_", root.path]
        unlock.standardError = FileHandle.nullDevice
        try unlock.run()
        unlock.waitUntilExit()
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    func file(_ name: String, in folder: URL? = nil, quarantined: Bool = true) throws -> URL {
        let url = (folder ?? root).appendingPathComponent(name)
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: Data("x".utf8)), "create \(name)")
        if quarantined { try quarantine(url) }
        return url
    }

    @discardableResult
    func folder(_ name: String, in parent: URL? = nil, quarantined: Bool = true) throws -> URL {
        let url = (parent ?? root).appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        if quarantined { try quarantine(url) }
        return url
    }

    func quarantine(_ url: URL) throws {
        let value = Array("0083;00000000;Safari;".utf8)
        guard setxattr(url.path, quarantineAttribute, value, value.count, 0, XATTR_NOFOLLOW) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    func setAttribute(_ name: String, on url: URL) {
        let value = Array("keep".utf8)
        XCTAssertEqual(setxattr(url.path, name, value, value.count, 0, XATTR_NOFOLLOW), 0)
    }

    func hasAttribute(_ name: String, _ url: URL) -> Bool {
        getxattr(url.path, name, nil, 0, 0, XATTR_NOFOLLOW) >= 0
    }

    func isQuarantined(_ url: URL) -> Bool { hasAttribute(quarantineAttribute, url) }

    func chmod(_ url: URL, _ mode: mode_t) { XCTAssertEqual(Darwin.chmod(url.path, mode), 0) }

    /// Where the injection names below would leave their marker if a shell ever ran them. A shell's working
    /// folder is "/" under `do shell script`, so the names `cd` to the home folder first (a name can't hold "/").
    static let pwnedMarker = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".eunq-pwned")
    /// Never deleted by the tests: if a run leaves it, every later run fails until someone looks.
    var pwned: Bool { FileManager.default.fileExists(atPath: Self.pwnedMarker.path) }

    /// Every file name test 1 covers: shell metacharacters, newline, leading dash, non-ASCII, NFC and NFD.
    static let awkwardNames: [String] = [
        "with space", "it's", "say \"hi\"", "$(cd; touch .eunq-pwned)", "`cd; touch .eunq-pwned`", "a; cd; touch .eunq-pwned", "back\\slash",
        "new\nline", "-rf", "--", "Grüße", "日本語", "🍏 apple", "caf\u{E9}", "cafe\u{301}", "*", "?", "a'b\"c$d`e",
        "%@ %d %n",
    ]
}
