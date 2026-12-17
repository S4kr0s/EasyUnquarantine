import CryptoKit
import Darwin
import Foundation
import XCTest
@testable import UnquarantineCore

/// The admin retry's exact script, run without privileges through NSAppleScript (no password prompt).
final class AdminRemovalTests: FixtureTestCase {
    private var temp: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        temp = try folder("tmp", quarantined: false)
    }

    /// The real script minus `with administrator privileges`, with its temp folder in the fixture.
    private var unprivileged: AdminRemoval {
        var admin = AdminRemoval(prompt: "test")
        admin.privileged = false
        admin.tools.tempParent = temp.path
        return admin
    }

    private func run(_ items: [URL], identities: [String?]? = nil, admin: AdminRemoval? = nil,
                     before: (String) -> Void = { _ in }) -> [ItemOutcome] {
        (admin ?? unprivileged).run(items, identities: identities ?? items.map(AdminRemoval.identity)) { source in
            before(source)
            return NSAppleScriptRunner.run(source)
        }
    }

    // 7. The script is constant: only the hash and the base64 request path change, and no name gets in.
    func testScriptIsConstant() throws {
        let admin = AdminRemoval(prompt: "p")
        let a = admin.shellScript(requestPath: "/private/var/folders/x/request", sha256: String(repeating: "a", count: 64), size: 4096)
        for name in Self.awkwardNames {
            let request = AdminRemoval.request(for: [(root.appendingPathComponent(name).path, "1:2")])
            let hash = SHA256.hash(data: request).map { String(format: "%02x", $0) }.joined()
            let path = "/private/var/folders/\(UUID().uuidString)/request"
            let b = admin.shellScript(requestPath: path, sha256: hash, size: 4096)
            let base64 = Data(path.utf8).base64EncodedString()
            XCTAssertNotNil(base64.wholeMatch(of: AdminRemoval.base64Pattern))
            XCTAssertNotNil(hash.wholeMatch(of: AdminRemoval.hexPattern))
            XCTAssertFalse(b.contains(root.appendingPathComponent(name).path), name)
            func normalized(_ script: String, _ b64: String, _ hex: String) -> String {
                script.replacingOccurrences(of: b64, with: "B64").replacingOccurrences(of: hex, with: "HEX")
            }
            XCTAssertEqual(normalized(b, base64, hash),
                           normalized(a, Data("/private/var/folders/x/request".utf8).base64EncodedString(),
                                      String(repeating: "a", count: 64)))
        }
        let source = admin.appleScript(shellScript: a)
        XCTAssertTrue(source.hasPrefix("do shell script \""))
        XCTAssertTrue(source.hasSuffix(" with prompt \"p\" with administrator privileges"))
    }

    // 7. The exact script, run unprivileged, on awkward names and the hard cases; one line per item, in order.
    func testScriptRemovesPerItem() throws {
        var items = try Self.awkwardNames.map { try file($0) }
        let partly = try folder("partly")
        let cleared = try file("cleared", in: partly, quarantined: false)
        let still = try file("still", in: partly)
        let outside = try file("outside")
        let link = partly.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        try quarantine(link)
        let fifo = root.appendingPathComponent("fifo")
        XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
        try quarantine(fifo)
        let clean = try file("clean", quarantined: false)
        let readOnly = try file("read-only")
        chmod(readOnly, 0o444)
        let missing = root.appendingPathComponent("missing")
        // Two hard links to one quarantined file: the second removal fails, but nothing is left quarantined.
        let linked = try folder("hard links")
        let first = try file("first", in: linked)
        try FileManager.default.linkItem(at: first, to: linked.appendingPathComponent("second"))
        items += [partly, fifo, clean, readOnly, missing, linked]

        let outcomes = run(items)
        XCTAssertEqual(outcomes.count, items.count)
        // APFS treats the NFD "café" as the NFC one: the same file, already cleared as the earlier item. (Swift
        // compares names by canonical equivalence, so find it by its scalars.)
        let nfd = Self.awkwardNames.firstIndex { Array($0.unicodeScalars) == Array("cafe\u{301}".unicodeScalars) }!
        for (index, (url, outcome)) in zip(items, outcomes).enumerated() {
            if index == nfd { XCTAssertEqual(outcome, .notQuarantined); continue }
            switch url {
            case readOnly: XCTAssertEqual(outcome, .failed(0), "a 0444 file fails without root")
            case missing: XCTAssertEqual(outcome, .failed(ENOENT))
            case clean: XCTAssertEqual(outcome, .notQuarantined, "nothing was removed, so it isn't reported as removed")
            // Root never opens a FIFO, so its attribute stays and the item isn't done.
            case fifo: XCTAssertEqual(outcome, .failed(0))
            default: XCTAssertEqual(outcome, .removed, url.lastPathComponent)
            }
        }
        XCTAssertTrue(isQuarantined(fifo), "root never opens a FIFO, so its attribute stays (Gatekeeper ignores it)")
        for url in items where url != readOnly && url != missing && url != fifo { XCTAssertFalse(isQuarantined(url), url.path) }
        XCTAssertFalse(isQuarantined(still))
        XCTAssertFalse(isQuarantined(cleared))
        XCTAssertFalse(isQuarantined(link))
        XCTAssertTrue(isQuarantined(outside), "symlinks are never followed")
        XCTAssertTrue(isQuarantined(readOnly))
        XCTAssertFalse(pwned)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: temp.path), [], "root's folder is removed")
    }

    // 7. A request changed after hashing is rejected and nothing is touched.
    func testChangedRequestIsRejected() throws {
        let target = try file("target")
        let request = root.appendingPathComponent("request")
        let data = AdminRemoval.request(for: [(target.path, AdminRemoval.identity(of: target)!)])
        try data.write(to: request)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        // Same size, one byte changed, so only the hash can catch it.
        var changed = data
        changed[changed.startIndex] ^= 0x01
        try changed.write(to: request)
        let source = unprivileged.appleScript(shellScript: unprivileged.shellScript(requestPath: request.path, sha256: hash, size: data.count))
        let output = try NSAppleScriptRunner.run(source).get()
        XCTAssertEqual(AdminRemoval.lines(output), ["reject", "end"])
        XCTAssertTrue(isQuarantined(target))

        // A request replaced by a link to a device: root copies the link itself, never reads the device, and rejects.
        try FileManager.default.removeItem(at: request)
        try FileManager.default.createSymbolicLink(atPath: request.path, withDestinationPath: "/dev/zero")
        let endless = try NSAppleScriptRunner.run(source).get()
        XCTAssertEqual(AdminRemoval.lines(endless), ["reject", "end"])
        XCTAssertTrue(isQuarantined(target))
        XCTAssertEqual(unprivileged.run([target], identities: [AdminRemoval.identity(of: target)]) { _ in .success("reject\rend") }, [.failed(0)])
    }

    // 7. A thousand long paths in one call: the batch never goes into the command line.
    func testThousandLongPaths() throws {
        var deep: URL = root
        while deep.path.utf8.count < 840 {
            deep = try folder(String(repeating: "d", count: 200), in: deep, quarantined: false)
        }
        let items = try (0..<1_000).map { try file(String(format: "item-%04d-", $0) + String(repeating: "x", count: 40), in: deep) }
        XCTAssertGreaterThan(items[0].path.utf8.count, 880)
        let outcomes = run(items)
        XCTAssertEqual(outcomes, Array(repeating: .removed, count: 1_000))
        XCTAssertFalse(items.contains(where: isQuarantined))
    }

    // 7. Parsing what NSAppleScript returns.
    func testParsing() throws {
        let a = try file("a"), b = try file("b")
        XCTAssertEqual(AdminRemoval.lines("ok\rfail\rend"), ["ok", "fail", "end"])
        XCTAssertEqual(AdminRemoval.lines("ok\nend\n"), ["ok", "end"])
        let admin = unprivileged
        let ids = [a, b].map(AdminRemoval.identity)
        XCTAssertEqual(admin.run([a, b], identities: ids) { _ in .success("ok\rfail\rend") }, [.removed, .failed(0)])
        XCTAssertEqual(admin.run([a, b], identities: ids) { _ in .success("clean\rok\rend") }, [.notQuarantined, .removed])
        XCTAssertEqual(admin.run([a, b], identities: ids) { _ in .success("ok\rok") }, [.failed(0), .failed(0)], "no end")
        XCTAssertEqual(admin.run([a, b], identities: ids) { _ in .success("ok\rend") }, [.failed(0), .failed(0)], "a line missing")
        XCTAssertEqual(admin.run([a, b], identities: ids) { _ in .success("ok\rmaybe\rend") }, [.failed(0), .failed(0)])
        XCTAssertEqual(admin.run([a, b], identities: ids) { _ in .failure(.cancelled) }, [.cancelled, .cancelled])
        XCTAssertEqual(admin.run([a, b], identities: ids) { _ in .failure(.failed(code: 1, message: "boom")) }, [.failed(0), .failed(0)])
        XCTAssertEqual(admin.run([], identities: []) { _ in XCTFail("not run"); return .success("") }, [])
    }

    // 7a. The script only acts on the objects the user chose: a swapped folder or item is refused.
    func testIdentityBinding() throws {
        let d = try folder("d", quarantined: false)
        let x = try file("x", in: d)
        let moved = root.appendingPathComponent("moved")
        var replacement: URL!
        let outcomes = run([x]) { _ in
            try! FileManager.default.moveItem(at: d, to: moved)
            let newD = try! self.folder("d", quarantined: false)
            replacement = try! self.file("x", in: newD)
        }
        XCTAssertEqual(outcomes, [.failed(0)])
        XCTAssertTrue(isQuarantined(replacement), "the replacement keeps its quarantine")
        XCTAssertTrue(isQuarantined(moved.appendingPathComponent("x")))

        let y = try file("y")
        let outcomes2 = run([y]) { _ in
            try! FileManager.default.removeItem(at: y)
            try! self.file("y")
        }
        XCTAssertEqual(outcomes2, [.failed(0)])
        XCTAssertTrue(isQuarantined(y))
    }

    // 7. The identity is the one taken when the item was chosen: an item replaced before the retry starts
    // (after the first pass) is rejected too.
    func testItemReplacedBeforeRetryIsRejected() throws {
        let z = try file("z")
        let chosen = AdminRemoval.identity(of: z)
        try FileManager.default.removeItem(at: z)
        try file("z")
        XCTAssertEqual(run([z], identities: [chosen]), [.failed(0)])
        XCTAssertTrue(isQuarantined(z), "the replacement keeps its quarantine")
        XCTAssertEqual(run([z], identities: [nil]), [.failed(ENOENT)], "an item gone when chosen is not retried")
    }

    // 7a. A verification walk that fails counts, even when it prints nothing.
    func testFailingVerificationWalk() throws {
        let stub = root.appendingPathComponent("find-stub")
        let counter = root.appendingPathComponent("count")
        try """
        #!/bin/sh
        n=$(/bin/cat '\(counter.path)' 2>/dev/null || echo 0)
        echo $((n + 1)) > '\(counter.path)'
        if [ "$n" -eq 0 ]; then /usr/bin/find "$@"; exit 1; fi
        exit 1
        """.write(to: stub, atomically: true, encoding: .utf8)
        chmod(stub, 0o755)
        let target = try file("target")
        var admin = unprivileged
        admin.tools.find = stub.path
        XCTAssertEqual(run([target], admin: admin), [.failed(0)])
        XCTAssertFalse(isQuarantined(target), "the first walk ran")
    }

    func testIdentityMatchesStat() throws {
        let target = try file("target")
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/stat")
        task.arguments = ["-f", "%d:%i", target.path]
        let pipe = Pipe()
        task.standardOutput = pipe
        try task.run()
        task.waitUntilExit()
        let printed = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(AdminRemoval.identity(of: target), printed)
    }

    func testSinglePassFindOnQuarantinedAndCleanFolders() throws {
        let counter = root.appendingPathComponent("find-count")
        let stub = root.appendingPathComponent("find-counter")
        try """
        #!/bin/sh
        n=$(/bin/cat '\(counter.path)' 2>/dev/null || echo 0)
        echo $((n + 1)) > '\(counter.path)'
        exec /usr/bin/find "$@"
        """.write(to: stub, atomically: true, encoding: .utf8)
        chmod(stub, 0o755)

        let dirty = try folder("dirty-bundle")
        for i in 0..<20 { try file("f\(i)", in: dirty) }
        let clean = try folder("clean-bundle", quarantined: false)
        for i in 0..<20 { try file("c\(i)", in: clean, quarantined: false) }

        var admin = unprivileged
        admin.tools.find = stub.path
        XCTAssertEqual(run([dirty, clean], admin: admin), [.removed, .notQuarantined])
        XCTAssertFalse(isQuarantined(dirty))
        XCTAssertFalse(isQuarantined(dirty.appendingPathComponent("f19")))
        let invocations = Int(try String(contentsOf: counter, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))
        XCTAssertEqual(invocations, 2, "exactly 1 find walk per item (2 items -> 2 walks, down from 8)")
    }

    func testMismatchedCountsAndUnsafeToolPathsFailClosedWithoutTrapping() throws {
        let a = try file("a"), b = try file("b")
        XCTAssertEqual(unprivileged.run([a, b], identities: [AdminRemoval.identity(of: a)]) { _ in
            XCTFail("should not run"); return .success("")
        }, [.failed(EINVAL), .failed(EINVAL)])

        var unsafe = unprivileged
        unsafe.tools.find = "/usr/bin/find; touch /tmp/bad"
        let rejected = unsafe.shellScript(requestPath: "/tmp/req", sha256: String(repeating: "a", count: 64), size: 10)
        XCTAssertEqual(rejected, "echo reject\necho end\nexit 0")
        XCTAssertEqual(unprivileged.shellScript(requestPath: "/tmp/req", sha256: "not-hex", size: 10), "echo reject\necho end\nexit 0")
        XCTAssertEqual(unprivileged.shellScript(requestPath: "/tmp/req", sha256: String(repeating: "a", count: 64), size: 0), "echo reject\necho end\nexit 0")
    }
}
