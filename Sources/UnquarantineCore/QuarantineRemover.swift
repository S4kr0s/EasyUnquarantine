import Darwin
import Foundation

public let quarantineAttribute = "com.apple.quarantine"

public enum ItemOutcome: Equatable, Sendable {
    case removed, notQuarantined, needsAdmin, cancelled, failed(Int32)
    public var succeeded: Bool { self == .removed || self == .notQuarantined }
    public static func afterRetry(_ retry: ItemOutcome, firstPassRemovedSome: Bool) -> ItemOutcome { retry == .notQuarantined && firstPassRemovedSome ? .removed : retry }
}

public enum QuarantineRemover {
    private static let limitLock = NSLock(); private static var limitRaised = false
    public static func remove(_ url: URL) -> ItemOutcome { removeReporting(url).outcome }
    public static func removeReporting(_ url: URL) -> (outcome: ItemOutcome, removedSome: Bool) { removeReporting(url, expected: nil, beforeLstat: { _ in }) }
    public static func removeReporting(_ url: URL, identity: String?) -> (outcome: ItemOutcome, removedSome: Bool) {
        guard let identity else { var info = stat(); return (.failed(lstat(url.path, &info) == 0 ? ESTALE : errno), false) }
        return removeReporting(url, expected: identity, beforeLstat: { _ in })
    }
    static func remove(_ url: URL, beforeLstat: (String) -> Void) -> ItemOutcome { removeReporting(url, expected: nil, beforeLstat: beforeLstat).outcome }

    static func removeReporting(_ url: URL, expected: String?, beforeLstat: (String) -> Void,
                                beforeLook: () -> Void = {}, beforeOpen: () -> Void = {}) -> (outcome: ItemOutcome, removedSome: Bool) {
        let path = url.path; beforeLook(); var info = stat()
        guard lstat(path, &info) == 0 else { return (expected != nil && (errno == EACCES || errno == EPERM) ? .needsAdmin : .failed(errno), false) }
        if let expected, identity(from: info) != expected { return (.failed(ESTALE), false) }

        var sawQuarantine = false, needsAdmin = false, failure: Int32?
        func recordError(_ c: Int32) { if c == EACCES || c == EPERM { needsAdmin = true } else { failure = failure ?? c } }
        func clearAttr(_ fd: Int32) { if fremovexattr(fd, quarantineAttribute, 0) == 0 { sawQuarantine = true } else if errno != ENOATTR { recordError(errno) } }

        guard let flags = openFlags(info.st_mode) else {
            if getxattr(path, quarantineAttribute, nil, 0, 0, XATTR_NOFOLLOW) >= 0 { return (.failed(ENOTSUP), false) }
            return errno == ENOATTR ? (.notQuarantined, false) : (.failed(errno), false)
        }
        if (info.st_mode & S_IFMT) == S_IFDIR { raiseDescriptorLimit() }
        beforeOpen(); let fd = openEntry(info.st_mode, flags) { open(path, $0) }
        guard fd >= 0 else { recordError(errno); return (needsAdmin ? .needsAdmin : .failed(failure ?? EIO), false) }
        var opened = stat()
        guard fstat(fd, &opened) == 0, expected == nil || expected == identity(from: opened) else { close(fd); return (.failed(ESTALE), false) }
        clearAttr(fd)
        if (opened.st_mode & S_IFMT) == S_IFDIR { walk(rootFD: fd, rootPath: path, beforeLstat: beforeLstat, clearAttr: clearAttr, error: recordError) } else { close(fd) }
        if needsAdmin { return (.needsAdmin, sawQuarantine) }
        if let failure { return (.failed(failure), sawQuarantine) }
        return (sawQuarantine ? .removed : .notQuarantined, sawQuarantine)
    }

    static func identity(from info: stat) -> String { "\(UInt32(bitPattern: info.st_dev)):\(info.st_ino)" }
    static func openFlags(_ mode: mode_t) -> Int32? {
        switch mode & S_IFMT {
        case S_IFDIR: O_RDONLY | O_DIRECTORY | O_NOFOLLOW; case S_IFLNK: O_EVTONLY | O_SYMLINK
        case S_IFCHR, S_IFBLK, S_IFSOCK: nil; default: O_EVTONLY | O_NOFOLLOW | O_NONBLOCK | O_NOCTTY
        }
    }
    static func openEntry(_ mode: mode_t, _ flags: Int32, _ open: (Int32) -> Int32) -> Int32 {
        let fd = open(flags); guard fd < 0, errno == EACCES, (mode & S_IFMT) == S_IFREG else { return fd }
        let w = open(O_WRONLY | O_NOFOLLOW | O_NONBLOCK | O_NOCTTY); if w < 0 { errno = EACCES }; return w
    }
    static func raiseDescriptorLimit(force: Bool = false) {
        limitLock.lock(); if limitRaised && !force { limitLock.unlock(); return }; limitRaised = true; limitLock.unlock()
        var lim = rlimit(); guard getrlimit(RLIMIT_NOFILE, &lim) == 0 else { return }
        let want = min(lim.rlim_max, rlim_t(OPEN_MAX)); if lim.rlim_cur < want { lim.rlim_cur = want; setrlimit(RLIMIT_NOFILE, &lim) }
    }
    private static func withEMFILERetry(_ body: () -> Int32) -> Int32 {
        let fd = body(); guard fd < 0, errno == EMFILE else { return fd }; raiseDescriptorLimit(force: true); return body()
    }
    private static func readNames(of fd: Int32, error: (Int32) -> Void) -> [String]? {
        let listing = withEMFILERetry { dup(fd) }
        guard listing >= 0, let dir = fdopendir(listing) else { let c = errno; if listing >= 0 { close(listing) }; error(c); return nil }
        defer { closedir(dir) }; var names: [String] = []
        while true {
            errno = 0; guard let entry = readdir(dir) else { if errno != 0 { error(errno) }; break }
            let name = withUnsafeBytes(of: entry.pointee.d_name) { String(decoding: $0.prefix(min(Int(entry.pointee.d_namlen), $0.count)), as: UTF8.self) }
            if name != "." && name != ".." { names.append(name) }
        }
        return names
    }
    private static func walk(rootFD: Int32, rootPath: String, beforeLstat: (String) -> Void, clearAttr: (Int32) -> Void, error: (Int32) -> Void) {
        struct Frame { let fd: Int32; let path: String; let names: [String]; var index = 0 }
        guard let rootNames = readNames(of: rootFD, error: error) else { close(rootFD); return }
        var stack = [Frame(fd: rootFD, path: rootPath, names: rootNames)]; defer { stack.forEach { close($0.fd) } }
        while !stack.isEmpty {
            let top = stack.count - 1; if stack[top].index >= stack[top].names.count { close(stack.removeLast().fd); continue }
            let name = stack[top].names[stack[top].index]; stack[top].index += 1
            let folder = stack[top].fd, p = stack[top].path, child = p.hasSuffix("/") ? p + name : p + "/" + name; beforeLstat(child)
            var info = stat(); guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { error(errno); continue }
            guard let flags = openFlags(info.st_mode) else {
                if getxattr(child, quarantineAttribute, nil, 0, 0, XATTR_NOFOLLOW) >= 0 { error(ENOTSUP) } else if errno != ENOATTR { error(errno) }; continue
            }
            let fd = withEMFILERetry { openEntry(info.st_mode, flags) { openat(folder, name, $0) } }; guard fd >= 0 else { error(errno); continue }
            clearAttr(fd)
            if (info.st_mode & S_IFMT) == S_IFDIR, let sub = readNames(of: fd, error: error) { stack.append(Frame(fd: fd, path: child, names: sub)) } else { close(fd) }
        }
    }
}
