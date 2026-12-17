import CryptoKit
import Darwin
import Foundation

/// Single-prompt root retry for items the user cannot modify. Runs a single `find` pass per item
/// (falling back to a verification walk only on non-zero exit, e.g., hard links).
public struct AdminRemoval: Sendable {
    public struct Tools: Sendable {
        public var stat = "/usr/bin/stat", find = "/usr/bin/find", xattr = "/usr/bin/xattr", tempParent = "/private/tmp"
        public init() {}
    }

    public enum ScriptError: Error, Equatable { case cancelled, failed(code: Int, message: String) }
    public typealias Runner = (_ source: String) -> Result<String, ScriptError>

    public var tools = Tools()
    public var privileged = true
    public var prompt: String

    public init(prompt: String) { self.prompt = prompt }

    public static func identity(of url: URL) -> String? {
        var info = stat()
        return lstat(url.path, &info) == 0 ? QuarantineRemover.identity(from: info) : nil
    }

    public static func request(for items: [(path: String, identity: String)]) -> Data {
        var data = Data()
        for item in items {
            data.append(contentsOf: item.path.utf8); data.append(0)
            data.append(contentsOf: item.identity.utf8); data.append(0)
        }
        return data
    }

    static let base64Pattern = #/^[A-Za-z0-9+\/=]*$/#
    static let hexPattern = #/^[0-9a-f]{64}$/#

    public func shellScript(requestPath: String, sha256: String, size: Int) -> String {
        let requestBase64 = Data(requestPath.utf8).base64EncodedString()
        let safe = { (p: String) in !p.isEmpty && !p.contains { "'\"\\$`\n\r;|&<>()".contains($0) } }
        guard requestBase64.wholeMatch(of: Self.base64Pattern) != nil,
              sha256.wholeMatch(of: Self.hexPattern) != nil, size > 0,
              [tools.stat, tools.find, tools.xattr, tools.tempParent].allSatisfy(safe) else {
            return "echo reject\necho end\nexit 0"
        }
        let s = tools.stat, f = tools.find, x = tools.xattr, qa = quarantineAttribute
        let loop = """
        d=$1; shift
        while [ $# -ge 2 ]; do
        p=$1; id=$2; shift 2; ok=0; : > "$d/h"
        if [ "$("\(s)" -f %d:%i "$p" 2>/dev/null)" = "$id" ]; then
        "\(f)" -P "$p" -xattrname \(qa) \\( \\( -type f -o -type d -o -type l \\) -print -exec "\(x)" -s -d \(qa) {} + -o -exec /usr/bin/false {} + \\) > "$d/h" 2>/dev/null
        if [ $? -eq 0 ] || { out=$("\(f)" -P "$p" -xattrname \(qa) -print -quit 2>/dev/null) && [ -z "$out" ]; }; then
        [ "$("\(s)" -f %d:%i "$p" 2>/dev/null)" = "$id" ] && ok=1
        fi
        fi
        if [ $ok -eq 1 ]; then [ -s "$d/h" ] && echo ok || echo clean; else echo fail; fi
        done
        """
        return """
        req=$(printf %s '\(requestBase64)' | /usr/bin/base64 -D)
        d=$(/usr/bin/mktemp -d '\(tools.tempParent)/eunq.XXXXXXXX') || exit 1
        if /bin/ln -P "$req" "$d/link" && [ ! -L "$d/link" ] && [ -f "$d/link" ] && /usr/bin/head -c \(size) "$d/link" > "$d/request" && [ "$(\(s) -f %z "$d/request")" = '\(size)' ] && h=$(/usr/bin/shasum -a 256 "$d/request") && [ "${h%% *}" = '\(sha256)' ]; then
        /usr/bin/xargs -0 -n 50 /bin/sh -c '\(loop)' _ "$d" < "$d/request"
        else
        echo reject
        fi
        /bin/rm -rf "$d"
        echo end
        exit 0
        """
    }

    public func appleScript(shellScript: String) -> String {
        let q = { (t: String) in "\"" + t.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
        return "do shell script \(q(shellScript))" + (privileged ? " with prompt \(q(prompt)) with administrator privileges" : "")
    }

    public func run(_ items: [URL], identities: [String?], runner: Runner) -> [ItemOutcome] {
        guard items.count == identities.count else { return items.map { _ in .failed(EINVAL) } }
        guard !items.isEmpty else { return [] }
        var pairs: [(path: String, identity: String)] = [], slots: [Int?] = []
        var outcomes = [ItemOutcome](repeating: .failed(ENOENT), count: items.count)
        for (url, identity) in zip(items, identities) {
            if let identity { slots.append(pairs.count); pairs.append((url.path, identity)) } else { slots.append(nil) }
        }
        guard !pairs.isEmpty else { return outcomes }

        let data = Self.request(for: pairs)
        let folder = URL(fileURLWithPath: tools.tempParent).appendingPathComponent("EasyUnquarantine-\(UUID().uuidString)")
        let requestURL = folder.appendingPathComponent("request")
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard FileManager.default.createFile(atPath: requestURL.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
        } catch { return outcomes.map { _ in .failed(EIO) } }

        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let script = appleScript(shellScript: shellScript(requestPath: requestURL.path, sha256: hash, size: data.count))
        let lines: [String]
        switch runner(script) {
        case .failure(.cancelled): return items.map { _ in .cancelled }
        case .failure(.failed): return items.map { _ in .failed(0) }
        case .success(let output): lines = Self.lines(output)
        }
        guard lines.last == "end", lines.count == pairs.count + 1,
              lines.dropLast().allSatisfy({ $0 == "ok" || $0 == "clean" || $0 == "fail" }) else {
            return items.map { _ in .failed(0) }
        }
        for (index, slot) in slots.enumerated() {
            guard let slot else { continue }
            outcomes[index] = switch lines[slot] {
            case "ok": .removed
            case "clean": .notQuarantined
            default: .failed(0)
            }
        }
        return outcomes
    }

    static func lines(_ output: String) -> [String] {
        output.split(omittingEmptySubsequences: true, whereSeparator: { $0 == "\r" || $0 == "\n" || $0 == "\r\n" }).map(String.init)
    }
}

public enum NSAppleScriptRunner {
    public static func run(_ source: String) -> Result<String, AdminRemoval.ScriptError> {
        guard let script = NSAppleScript(source: source) else { return .failure(.failed(code: 0, message: "invalid script")) }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        if let error {
            let code = (error[NSAppleScript.errorNumber] as? Int) ?? 0
            return code == -128 ? .failure(.cancelled) : .failure(.failed(code: code, message: (error[NSAppleScript.errorMessage] as? String) ?? ""))
        }
        return .success(result.stringValue ?? "")
    }
}
