import Darwin
import Foundation
import XCTest
@testable import UnquarantineCore

final class QuarantineRemoverTests: FixtureTestCase {
    // 1. Awkward names are removed; other attributes stay; nothing is ever run.
    func testAwkwardNames() throws {
        for name in Self.awkwardNames {
            let url = try file(name)
            setAttribute("com.example.keep", on: url)
            XCTAssertEqual(QuarantineRemover.remove(url), .removed, name)
            XCTAssertFalse(isQuarantined(url), name)
            XCTAssertTrue(hasAttribute("com.example.keep", url), name)
        }
        XCTAssertFalse(pwned)
    }

    // 2. A folder and an .app-shaped bundle are cleared all the way down.
    func testFolderAndBundle() throws {
        let app = try folder("Thing.app")
        let macOS = try folder("Contents/MacOS", in: app)
        let contents = app.appendingPathComponent("Contents")
        try quarantine(contents)
        let binary = try file("Thing", in: macOS)
        let plist = try file("Info.plist", in: contents)
        let plain = try folder("plain", quarantined: false)
        let deep = try file("deep", in: try folder("a/b/c", in: plain))

        XCTAssertEqual(QuarantineRemover.remove(app), .removed)
        for url in [app, contents, macOS, binary, plist] { XCTAssertFalse(isQuarantined(url), url.path) }
        XCTAssertEqual(QuarantineRemover.remove(plain), .removed)
        XCTAssertFalse(isQuarantined(deep))
    }

    // 3. A symlink loses its own flag; its target outside keeps its own.
    func testSymlinkTargetKeepsQuarantine() throws {
        let outside = try file("outside")
        let box = try folder("box", quarantined: false)
        let link = box.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        try quarantine(link)
        let folderLink = box.appendingPathComponent("folder link")
        let outsideFolder = try folder("outside folder")
        try FileManager.default.createSymbolicLink(at: folderLink, withDestinationURL: outsideFolder)

        XCTAssertEqual(QuarantineRemover.remove(box), .removed)
        XCTAssertFalse(isQuarantined(link))
        XCTAssertTrue(isQuarantined(outside))
        XCTAssertTrue(isQuarantined(outsideFolder))
        XCTAssertEqual(QuarantineRemover.remove(link), .notQuarantined)
        XCTAssertTrue(isQuarantined(outside))
    }

    // 4. Not quarantined, missing, mixed.
    func testOutcomes() throws {
        let clean = try file("clean", quarantined: false)
        let dirty = try file("dirty")
        let missing = root.appendingPathComponent("missing")
        XCTAssertEqual(QuarantineRemover.remove(clean), .notQuarantined)
        XCTAssertEqual(QuarantineRemover.remove(dirty), .removed)
        XCTAssertEqual(QuarantineRemover.remove(dirty), .notQuarantined)
        XCTAssertEqual(QuarantineRemover.remove(missing), .failed(ENOENT))
        XCTAssertTrue(ItemOutcome.removed.succeeded)
        XCTAssertTrue(ItemOutcome.notQuarantined.succeeded)
        XCTAssertFalse(ItemOutcome.needsAdmin.succeeded)
        XCTAssertFalse(ItemOutcome.cancelled.succeeded)
        XCTAssertFalse(ItemOutcome.failed(EIO).succeeded)
    }

    // 5. Many items, and a big folder, in reasonable time.
    func testManyItemsAndBigFolder() throws {
        let items = try (0..<200).map { try file("item \($0)") }
        let big = try folder("big", quarantined: false)
        for index in 0..<5_000 { try file("f\(index)", in: big) }

        let start = Date()
        XCTAssertTrue(items.map(QuarantineRemover.remove).allSatisfy { $0 == .removed })
        XCTAssertEqual(QuarantineRemover.remove(big), .removed)
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
        XCTAssertFalse(items.contains(where: isQuarantined))
        XCTAssertFalse(isQuarantined(big.appendingPathComponent("f4999")))
    }

    // 6. What this user can't change asks for the admin retry, without a password prompt.
    func testNeedsAdmin() throws {
        let locked = try file("locked")
        XCTAssertEqual(chflags(locked.path, UInt32(UF_IMMUTABLE)), 0)
        XCTAssertEqual(QuarantineRemover.remove(locked), .needsAdmin)
        XCTAssertTrue(isQuarantined(locked))

        let readOnly = try folder("read-only")
        chmod(readOnly, 0o555)
        XCTAssertEqual(QuarantineRemover.remove(readOnly), .needsAdmin)
        XCTAssertTrue(isQuarantined(readOnly))

        let readOnlyFile = try file("read-only file")
        chmod(readOnlyFile, 0o444)
        XCTAssertEqual(QuarantineRemover.remove(readOnlyFile), .needsAdmin)
    }

    // The first pass changes only the object that was chosen: a path replaced since then is left alone.
    func testFirstPassChecksIdentity() throws {
        let chosen = try file("chosen")
        let identity = AdminRemoval.identity(of: chosen)
        try FileManager.default.removeItem(at: chosen)
        let replacement = try file("chosen")
        XCTAssertEqual(QuarantineRemover.removeReporting(replacement, identity: identity).outcome, .failed(ESTALE))
        XCTAssertTrue(isQuarantined(replacement))
        XCTAssertEqual(QuarantineRemover.removeReporting(replacement, identity: nil).outcome, .failed(ESTALE), "appeared since")
        try FileManager.default.removeItem(at: replacement)
        XCTAssertEqual(QuarantineRemover.removeReporting(replacement, identity: nil).outcome, .failed(ENOENT))
        let replacementAgain = try file("chosen")
        XCTAssertEqual(QuarantineRemover.removeReporting(replacementAgain, identity: AdminRemoval.identity(of: replacementAgain)).outcome, .removed)

        // An item that can't be looked at when chosen reports why, not that it's missing.
        let locked = try folder("locked", quarantined: false)
        let inside = try file("inside", in: locked)
        chmod(locked, 0o000)
        defer { chmod(locked, 0o755) }
        XCTAssertNil(AdminRemoval.identity(of: inside))
        XCTAssertEqual(QuarantineRemover.removeReporting(inside, identity: nil).outcome, .failed(EACCES))
    }

    // Chosen while readable, then its folder lost its permissions: the admin retry gets it, not a stale failure.
    func testItemLockedAwayAfterChoosingNeedsAdmin() throws {
        let parent = try folder("parent", quarantined: false)
        let inside = try file("inside", in: parent)
        let identity = AdminRemoval.identity(of: inside)
        XCTAssertNotNil(identity)
        chmod(parent, 0o000)
        defer { chmod(parent, 0o755) }
        XCTAssertEqual(QuarantineRemover.removeReporting(inside, identity: identity).outcome, .needsAdmin)
        chmod(parent, 0o755)
        // Locked away after the identity check, right before the item is looked at again.
        XCTAssertEqual(QuarantineRemover.removeReporting(inside, expected: identity, beforeLstat: { _ in },
                                                         beforeLook: { self.chmod(parent, 0o000) }).outcome, .needsAdmin)
    }

    // 7b. An unreadable subfolder is never reported as done; a vanished entry is a failure.
    func testTraversalErrors() throws {
        let outer = try folder("outer", quarantined: false)
        try file("visible", in: outer)
        let hidden = try folder("hidden", in: outer, quarantined: false)
        let inner = try file("inner", in: hidden)
        chmod(hidden, 0o000)
        XCTAssertEqual(QuarantineRemover.remove(outer), .needsAdmin)
        chmod(hidden, 0o755)
        XCTAssertTrue(isQuarantined(inner))

        // The first pass clears a file next to an unreadable clean folder; root then finds nothing left.
        let mixed = try folder("mixed", quarantined: false)
        let cleared = try file("cleared", in: mixed)
        let empty = try folder("empty", in: mixed, quarantined: false)
        chmod(empty, 0o000)
        let first = QuarantineRemover.removeReporting(mixed)
        chmod(empty, 0o755)
        XCTAssertEqual(first.outcome, .needsAdmin)
        XCTAssertTrue(first.removedSome)
        XCTAssertFalse(isQuarantined(cleared))
        XCTAssertEqual(ItemOutcome.afterRetry(.notQuarantined, firstPassRemovedSome: true), .removed)
        XCTAssertEqual(ItemOutcome.afterRetry(.notQuarantined, firstPassRemovedSome: false), .notQuarantined)
        XCTAssertEqual(ItemOutcome.afterRetry(.cancelled, firstPassRemovedSome: true), .cancelled)

        let shaky = try folder("shaky", quarantined: false)
        let doomed = try file("doomed", in: shaky)
        let outcome = QuarantineRemover.remove(shaky, beforeLstat: { path in
            if path == doomed.path { unlink(path) }
        })
        XCTAssertEqual(outcome, .failed(ENOENT))
    }

    // A subfolder swapped for a symlink during the walk never leads outside the chosen item: entries are reached
    // from the folder descriptor, not by path.
    func testSwappedSubfolderIsNotFollowed() throws {
        let outside = try folder("outside", quarantined: false)
        let outsideA = try file("a", in: outside), outsideB = try file("b", in: outside)
        let chosen = try folder("chosen", quarantined: false)
        let sub = try folder("sub", in: chosen)
        try file("a", in: sub); try file("b", in: sub)
        let moved = root.appendingPathComponent("moved")
        var swapped = false
        let outcome = QuarantineRemover.remove(chosen, beforeLstat: { path in
            guard !swapped, path.hasPrefix(sub.path + "/") else { return }
            swapped = true
            XCTAssertEqual(rename(sub.path, moved.path), 0)
            XCTAssertEqual(symlink(outside.path, sub.path), 0)
        })
        XCTAssertTrue(swapped)
        XCTAssertEqual(outcome, .removed)
        XCTAssertTrue(isQuarantined(outsideA), "never reached through the symlink")
        XCTAssertTrue(isQuarantined(outsideB))
        XCTAssertFalse(isQuarantined(moved.appendingPathComponent("a")), "the chosen folder's own entries, wherever they went")
        XCTAssertFalse(isQuarantined(moved.appendingPathComponent("b")))
    }

    // A FIFO inside is changed without waiting for a writer; a file the user can't read goes to the admin retry.
    func testFIFOAndUnreadableFileInside() throws {
        let chosen = try folder("special", quarantined: false)
        let fifo = chosen.appendingPathComponent("fifo")
        XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
        try quarantine(fifo)
        XCTAssertEqual(QuarantineRemover.remove(chosen), .removed)
        XCTAssertFalse(isQuarantined(fifo))
        let locked = try file("locked", in: chosen)
        chmod(locked, 0o000)
        defer { chmod(locked, 0o644) }
        XCTAssertEqual(QuarantineRemover.remove(chosen), .needsAdmin)
    }

    // A tree deeper than the default 256 descriptors, still within PATH_MAX, is walked to the bottom.
    func testDeepTree() throws {
        let top = try folder("deep", quarantined: false)
        var path = top.path
        for _ in 0..<300 { path += "/d" }
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        let bottom = URL(fileURLWithPath: path).appendingPathComponent("f")
        FileManager.default.createFile(atPath: bottom.path, contents: Data())
        try quarantine(bottom)
        var limit = rlimit()
        getrlimit(RLIMIT_NOFILE, &limit)
        let saved = limit
        limit.rlim_cur = 256
        setrlimit(RLIMIT_NOFILE, &limit)
        defer { var restore = saved; setrlimit(RLIMIT_NOFILE, &restore) }
        XCTAssertEqual(QuarantineRemover.remove(top), .removed)
        XCTAssertFalse(isQuarantined(bottom))
    }

    // A socket inside can't be opened: without the attribute it doesn't make the item fail.
    func testSocketInside() throws {
        // A short folder: the test folder is too deep for a socket path (`sun_path`).
        let chosen = URL(fileURLWithPath: "/tmp/eunq-\(getpid())-sockets", isDirectory: true)
        try? FileManager.default.removeItem(at: chosen)
        try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: chosen) }
        let cleared = try file("f", in: chosen)
        let fd = try boundSocket(chosen.appendingPathComponent("s").path)
        defer { close(fd) }
        XCTAssertEqual(QuarantineRemover.remove(chosen), .removed)
        XCTAssertFalse(isQuarantined(cleared))
    }

    // The chosen item replaced after it was looked at, right before it is opened: the check on the descriptor
    // catches it and nothing changes.
    func testChosenItemReplacedAfterTheCheckIsLeftAlone() throws {
        let chosen = try file("swapped")
        let identity = AdminRemoval.identity(of: chosen)
        var replacement: URL?
        let outcome = QuarantineRemover.removeReporting(chosen, expected: identity, beforeLstat: { _ in }, beforeOpen: {
            try? FileManager.default.removeItem(at: chosen)
            replacement = try? self.file("swapped")
        }).outcome
        XCTAssertEqual(outcome, .failed(ESTALE))
        let swapped = try XCTUnwrap(replacement)
        XCTAssertNotEqual(AdminRemoval.identity(of: swapped), identity)
        XCTAssertTrue(isQuarantined(swapped))
        XCTAssertEqual(QuarantineRemover.removeReporting(swapped, expected: AdminRemoval.identity(of: swapped),
                                                         beforeLstat: { _ in }).outcome, .removed)
    }

    // A file of the user's they may only write (mode 0200) is cleared without the admin retry, chosen or inside.
    func testWriteOnlyFile() throws {
        let chosen = try file("write-only")
        chmod(chosen, 0o200)
        XCTAssertEqual(QuarantineRemover.remove(chosen), .removed)
        let top = try folder("with write-only", quarantined: false)
        let inside = try file("w", in: top)
        chmod(inside, 0o200)
        XCTAssertEqual(QuarantineRemover.remove(top), .removed)
        chmod(chosen, 0o644); chmod(inside, 0o644)
        XCTAssertFalse(isQuarantined(chosen))
        XCTAssertFalse(isQuarantined(inside))
    }

    // A socket whose attributes can't be read may be quarantined: a failure, never "not quarantined". (Sockets
    // here don't take the attribute, so this one is unreadable without it.)
    func testUnreadableSocket() throws {
        // A short path: a socket path longer than `sun_path` is cut short by bind.
        let socketPath = "/tmp/eunq-\(getpid())-socket"
        unlink(socketPath)
        let fd = try boundSocket(socketPath)
        defer { close(fd); unlink(socketPath) }
        let chosen = URL(fileURLWithPath: socketPath)
        XCTAssertEqual(QuarantineRemover.remove(chosen), .notQuarantined, "readable, no attribute")
        chmod(chosen, 0)
        defer { chmod(chosen, 0o755) }
        // The case needs a socket whose attributes the owner can't read. If they can be read here (another file
        // system, or running as root), the test can't prove anything: that is a failure, not a skip.
        let readable = getxattr(socketPath, quarantineAttribute, nil, 0, 0, XATTR_NOFOLLOW)
        let readError = errno
        guard !(readable < 0 && readError == ENOATTR) else {
            XCTFail("precondition: the owner (uid \(geteuid())) can read the attributes of a mode-0 socket here "
                    + "(getxattr: \(readable), errno \(readError)), so an unreadable socket can't be made")
            return
        }
        XCTAssertEqual(QuarantineRemover.remove(chosen), .failed(EACCES))
    }

    /// A Unix socket bound at `path`, which must fit `sun_path` (bind would cut a longer one short).
    func boundSocket(_ path: String) throws -> Int32 {
        var address = sockaddr_un()
        // A path that doesn't fit is a mistake in the test, never a reason to skip it.
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else {
            XCTFail("socket path too long for sun_path (\(path.utf8.count) bytes): \(path)")
            throw SocketPathTooLong()
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (i, byte) in path.utf8.enumerated() { raw[i] = byte }
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        XCTAssertEqual(bound, 0)
        var info = stat()
        XCTAssertTrue(lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFSOCK, "socket at \(path)")
        return fd
    }
}

private struct SocketPathTooLong: Error {}
