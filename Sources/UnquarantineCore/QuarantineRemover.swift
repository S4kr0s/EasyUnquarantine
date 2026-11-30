import Darwin
import Foundation

/// The extended attribute macOS sets on downloaded items. Gatekeeper checks items that carry it.
public let quarantineAttribute = "com.apple.quarantine"

/// What happened to one chosen item (a file, folder or bundle with everything inside it).
public enum ItemOutcome: Equatable, Sendable {
    /// The item or something inside it was quarantined, and now nothing is.
    case removed
    /// Nothing in the item was quarantined.
    case notQuarantined
    /// Some entry could not be changed or read with this user's rights; the admin retry may succeed.
    case needsAdmin
    /// The user cancelled the admin prompt.
    case cancelled
    /// Removal failed for another reason (errno, or 0 when only the admin pass reported a failure).
    case failed(Int32)

    public var succeeded: Bool { self == .removed || self == .notQuarantined }

    /// The admin retry's outcome for an item whose first pass (as the user) needed it. Root finding nothing
    /// left to remove still means removed when the first pass had cleared part of the item.
    public static func afterRetry(_ retry: ItemOutcome, firstPassRemovedSome: Bool) -> ItemOutcome {
        retry == .notQuarantined && firstPassRemovedSome ? .removed : retry
    }
}

/// Removes the quarantine attribute with this process's rights. Symlinks are never followed:
/// a link inside a folder loses its own attribute, its target keeps its own.
public enum QuarantineRemover {
    public static func remove(_ url: URL) -> ItemOutcome { removeReporting(url).outcome }

    /// Also says whether anything was removed, which matters when the outcome is `.needsAdmin`.
    public static func removeReporting(_ url: URL) -> (outcome: ItemOutcome, removedSome: Bool) {
        removeReporting(url, beforeLstat: { _ in })
    }

    /// As `removeReporting(_:)`, only if the path still names the object it named when chosen (`identity`, from
    /// `AdminRemoval.identity(of:)`); a replaced item is left alone and fails. With no identity (the item couldn't
    /// be looked at when chosen) it fails with the reason it can't be looked at now: there is no object to hand
    /// the admin retry, which only ever changes the object the user chose. One that can no longer be looked at for
    /// lack of rights needs the admin retry.
    public static func removeReporting(_ url: URL, identity: String?) -> (outcome: ItemOutcome, removedSome: Bool) {
        guard let identity else {
            var info = stat()
            return (.failed(lstat(url.path, &info) == 0 ? ESTALE : errno), false)
        }
        guard let current = AdminRemoval.identity(of: url) else {
            // Chosen, then locked away (a folder above it lost its permissions): only root can look now, and the
            // admin retry checks it is still the chosen object.
            return (errno == EACCES || errno == EPERM ? .needsAdmin : .failed(errno), false)
        }
        guard current == identity else { return (.failed(ESTALE), false) }
        return removeReporting(url)
    }

    static func remove(_ url: URL, beforeLstat: (String) -> Void) -> ItemOutcome {
        removeReporting(url, beforeLstat: beforeLstat).outcome
    }

    /// `beforeLstat` runs between reading a folder entry and looking at it (tests remove entries there).
    static func removeReporting(_ url: URL, beforeLstat: (String) -> Void) -> (outcome: ItemOutcome, removedSome: Bool) {
        let path = url.path
        var info = stat()
        guard lstat(path, &info) == 0 else { return (.failed(errno), false) }

        var sawQuarantine = false
        var needsAdmin = false
        var failure: Int32?

        func handle(_ entry: String) {
            switch removeAttribute(at: entry) {
            case .removed: sawQuarantine = true
            case .absent: break
            case .denied: needsAdmin = true
            case .error(let code): failure = failure ?? code
            }
        }

        handle(path)
        if (info.st_mode & S_IFMT) == S_IFDIR {
            for result in walk(path, beforeLstat: beforeLstat) {
                switch result {
                case .entry(let entry): handle(entry)
                case .error(let code):
                    if code == EACCES || code == EPERM { needsAdmin = true } else { failure = failure ?? code }
                }
            }
        }

        if needsAdmin { return (.needsAdmin, sawQuarantine) }
        if let failure { return (.failed(failure), sawQuarantine) }
        return (sawQuarantine ? .removed : .notQuarantined, sawQuarantine)
    }

    enum AttributeResult: Equatable { case removed, absent, denied, error(Int32) }

    static func removeAttribute(at path: String) -> AttributeResult {
        if removexattr(path, quarantineAttribute, XATTR_NOFOLLOW) == 0 { return .removed }
        switch errno {
        case ENOATTR: return .absent
        case EACCES, EPERM: return .denied
        case let code: return .error(code)
        }
    }

    enum WalkResult { case entry(String), error(Int32) }

    /// Every entry below `root` (not `root` itself), without following symlinks. Unreadable
    /// folders and entries that vanish mid-walk are reported as errors, never skipped silently.
    static func walk(_ root: String, beforeLstat: (String) -> Void = { _ in }) -> [WalkResult] {
        var results: [WalkResult] = []
        var pending = [root]
        while let folder = pending.popLast() {
            guard let dir = opendir(folder) else { results.append(.error(errno)); continue }
            defer { closedir(dir) }
            while true {
                errno = 0
                guard let entry = readdir(dir) else {
                    if errno != 0 { results.append(.error(errno)) }
                    break
                }
                let name = withUnsafeBytes(of: entry.pointee.d_name) { raw in
                    String(decoding: raw.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
                }
                if name == "." || name == ".." { continue }
                let child = folder.hasSuffix("/") ? folder + name : folder + "/" + name
                beforeLstat(child)
                var info = stat()
                guard lstat(child, &info) == 0 else { results.append(.error(errno)); continue }
                results.append(.entry(child))
                if (info.st_mode & S_IFMT) == S_IFDIR { pending.append(child) }
            }
        }
        return results
    }
}
