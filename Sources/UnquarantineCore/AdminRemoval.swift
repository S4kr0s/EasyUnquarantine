import CryptoKit
import Darwin
import Foundation

/// The admin retry: one system password prompt for every item this user can't change.
///
/// No file name ever reaches a shell parser. The batch goes into a request file of
/// `path\0device:inode\0` pairs; the privileged script is constant except for the request
/// path (as base64), its size and its SHA-256 (as hex). Running as root, it hard-links the request into a fresh
/// root-owned folder in /private/tmp without following a symlink (`ln -P`), requires that link to be a regular
/// file (its type can't change after that), copies at most that size from it, checks the copy's hash and feeds
/// the pairs to `xargs -0`, which hands each path to a constant per-item script as `$1`.
///
/// Per item, root checks that the path still leads to the object the user chose (lstat
/// device and inode, before and after), removes the attribute with `find -P` and `xattr -s`
/// (symlinks never followed), verifies with a second walk whose exit status counts, and
/// prints `ok`, `clean` (nothing in it was quarantined) or `fail`, one line per item in order, then `end`.
///
/// Accepted residual race (see SECURITY.md): a process of the same user that swaps an
/// intermediate folder during the root walk, after the identity check, can get the attribute
/// removed from an item it points at. Nothing else is changed and nothing is run.
public struct AdminRemoval {
    public struct Tools: Sendable {
        public var stat = "/usr/bin/stat"
        public var find = "/usr/bin/find"
        public var xattr = "/usr/bin/xattr"
        /// Root-owned and sticky, so the user can't move root's folder inside it away.
        public var tempParent = "/private/tmp"
        public init() {}
    }

    public enum ScriptError: Error, Equatable {
        case cancelled
        case failed(code: Int, message: String)
    }

    /// Runs AppleScript source and returns its string result. The real one is `NSAppleScriptRunner`.
    public typealias Runner = (_ source: String) -> Result<String, ScriptError>

    public var tools = Tools()
    public var privileged = true
    /// Shown in the password dialog.
    public var prompt: String

    public init(prompt: String) { self.prompt = prompt }

    /// `lstat` identity of an item as `/usr/bin/stat -f %d:%i` prints it.
    public static func identity(of url: URL) -> String? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return "\(UInt32(bitPattern: info.st_dev)):\(info.st_ino)"
    }

    /// The request file's bytes: `path\0identity\0` per item.
    public static func request(for items: [(path: String, identity: String)]) -> Data {
        var data = Data()
        for item in items {
            data.append(contentsOf: Array(item.path.utf8)); data.append(0)
            data.append(contentsOf: Array(item.identity.utf8)); data.append(0)
        }
        return data
    }

    static let base64Pattern = #/^[A-Za-z0-9+\/=]*$/#
    static let hexPattern = #/^[0-9a-f]{64}$/#

    /// The shell script root runs. Constant apart from `requestBase64` and `sha256`, which are checked here.
    public func shellScript(requestPath: String, sha256: String, size: Int) -> String {
        let requestBase64 = Data(requestPath.utf8).base64EncodedString()
        precondition(requestBase64.wholeMatch(of: Self.base64Pattern) != nil)
        precondition(sha256.wholeMatch(of: Self.hexPattern) != nil)
        precondition(size > 0)
        for tool in [tools.stat, tools.find, tools.xattr, tools.tempParent] {
            precondition(!tool.contains("'") && !tool.contains("\"") && !tool.contains("\\") && !tool.contains("$"),
                         "tool paths are part of the constant script")
        }
        let s = tools.stat, f = tools.find, x = tools.xattr
        // Only files, folders and symlinks: xattr opens what it changes, and opening a FIFO blocks and a device
        // can have side effects. Other kinds keep their attribute; Gatekeeper never checks them.
        let kinds = "\\( -type f -o -type d -o -type l \\)"
        let perItem = [
            "[ \"$(\(s) -f %d:%i \"$1\")\" = \"$2\" ]",
            "had=$(\(f) -P \"$1\" \(kinds) -xattrname \(quarantineAttribute) -print -quit)",
            // Its status doesn't count: two hard links to one file make the second removal fail after the
            // first succeeded. The verification walk below decides.
            "{ \(f) -P \"$1\" \(kinds) -xattrname \(quarantineAttribute) -exec \(x) -s -d \(quarantineAttribute) {} + ; true; }",
            "out=$(\(f) -P \"$1\" \(kinds) -xattrname \(quarantineAttribute) -print -quit)",
            "[ -z \"$out\" ]",
            // A FIFO, socket or device that keeps its attribute: not done, so not reported as clean.
            "skipped=$(\(f) -P \"$1\" ! \(kinds) -xattrname \(quarantineAttribute) -print -quit)",
            "[ -z \"$skipped\" ]",
            "[ \"$(\(s) -f %d:%i \"$1\")\" = \"$2\" ]",
        ].joined(separator: " && ") + " && { [ -n \"$had\" ] && echo ok || echo clean; } || echo fail"
        return """
        req=$(printf %s '\(requestBase64)' | /usr/bin/base64 -D)
        d=$(/usr/bin/mktemp -d '\(tools.tempParent)/eunq.XXXXXXXX') || exit 1
        if /bin/ln -P "$req" "$d/link" && [ ! -L "$d/link" ] && [ -f "$d/link" ] && /usr/bin/head -c \(size) "$d/link" > "$d/request" && [ "$(\(s) -f %z "$d/request")" = '\(size)' ] && h=$(/usr/bin/shasum -a 256 "$d/request") && [ "${h%% *}" = '\(sha256)' ]; then
        /usr/bin/xargs -0 -n2 /bin/sh -c '\(perItem)' _ < "$d/request"
        else
        echo reject
        fi
        /bin/rm -rf "$d"
        echo end
        exit 0
        """
    }

    /// AppleScript source for `NSAppleScript`. Only the constant script and the prompt are quoted into it.
    public func appleScript(shellScript: String) -> String {
        func quoted(_ text: String) -> String {
            "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        var source = "do shell script \(quoted(shellScript))"
        if privileged { source += " with prompt \(quoted(prompt)) with administrator privileges" }
        return source
    }

    /// Runs the retry for `items` (all of them should be `.needsAdmin`), one outcome per item, in order.
    /// `identities` are the items' `identity(of:)` taken when they were chosen, before anything was changed,
    /// so an item replaced since then is rejected rather than changed.
    public func run(_ items: [URL], identities: [String?], runner: Runner) -> [ItemOutcome] {
        precondition(items.count == identities.count)
        guard !items.isEmpty else { return [] }
        var pairs: [(path: String, identity: String)] = []
        var slots: [Int?] = []
        var outcomes = [ItemOutcome](repeating: .failed(ENOENT), count: items.count)
        for (url, identity) in zip(items, identities) {
            if let identity {
                slots.append(pairs.count)
                pairs.append((url.path, identity))
            } else {
                slots.append(nil)
            }
        }
        guard !pairs.isEmpty else { return outcomes }

        let data = Self.request(for: pairs)
        // Next to root's folder, so root can hard-link the request (a TMPDIR on another volume couldn't be).
        let folder = URL(fileURLWithPath: tools.tempParent).appendingPathComponent("EasyUnquarantine-\(UUID().uuidString)")
        let requestURL = folder.appendingPathComponent("request")
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            guard FileManager.default.createFile(atPath: requestURL.path, contents: data,
                                                 attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            return outcomes.map { _ in .failed(EIO) }
        }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let script = appleScript(shellScript: shellScript(requestPath: requestURL.path, sha256: hash, size: data.count))

        let lines: [String]
        switch runner(script) {
        case .failure(.cancelled):
            return items.map { _ in .cancelled }
        case .failure(.failed):
            return items.map { _ in .failed(0) }
        case .success(let output):
            lines = Self.lines(output)
        }
        guard lines.last == "end", lines.count == pairs.count + 1,
              lines.dropLast().allSatisfy({ ["ok", "clean", "fail"].contains($0) }) else {
            return items.map { _ in .failed(0) }
        }
        for (index, slot) in slots.enumerated() {
            guard let slot else { continue }
            switch lines[slot] {
            case "ok": outcomes[index] = .removed
            case "clean": outcomes[index] = .notQuarantined
            default: outcomes[index] = .failed(0)
            }
        }
        return outcomes
    }

    /// `do shell script` turns line endings into `\r` and drops the last one.
    static func lines(_ output: String) -> [String] {
        output.split(omittingEmptySubsequences: true, whereSeparator: { $0 == "\r" || $0 == "\n" || $0 == "\r\n" }).map(String.init)
    }
}

/// Runs AppleScript in this process with `NSAppleScript`. Call it on the main thread.
public enum NSAppleScriptRunner {
    public static func run(_ source: String) -> Result<String, AdminRemoval.ScriptError> {
        guard let script = NSAppleScript(source: source) else { return .failure(.failed(code: 0, message: "invalid script")) }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        if let error {
            let code = (error[NSAppleScript.errorNumber] as? Int) ?? 0
            if code == -128 { return .failure(.cancelled) }
            return .failure(.failed(code: code, message: (error[NSAppleScript.errorMessage] as? String) ?? ""))
        }
        return .success(result.stringValue ?? "")
    }
}
