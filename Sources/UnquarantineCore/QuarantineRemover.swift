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
        return removeReporting(url, expected: identity, beforeLstat: { _ in })
    }

    static func remove(_ url: URL, beforeLstat: (String) -> Void) -> ItemOutcome {
        removeReporting(url, beforeLstat: beforeLstat).outcome
    }

    static func removeReporting(_ url: URL, beforeLstat: (String) -> Void) -> (outcome: ItemOutcome, removedSome: Bool) {
        removeReporting(url, expected: nil, beforeLstat: beforeLstat)
    }

    /// `beforeLstat` runs between reading a folder entry and looking at it (tests change entries there).
    ///
    /// The chosen item is opened once without following a symlink, checked against `expected` (its identity when
    /// chosen) on that descriptor, and changed through it. Below it, every entry is reached from its folder's
    /// descriptor (`openat`), not by its path: an item or folder swapped meanwhile can't lead elsewhere.
    /// `beforeOpen` runs between looking at the chosen item and opening it (tests replace it there);
    /// `beforeLook` before looking at it (tests lock it away there).
    static func removeReporting(_ url: URL, expected: String?, beforeLstat: (String) -> Void,
                                beforeLook: () -> Void = {},
                                beforeOpen: () -> Void = {}) -> (outcome: ItemOutcome, removedSome: Bool) {
        let path = url.path
        beforeLook()
        var info = stat()
        guard lstat(path, &info) == 0 else {
            // Locked away since its identity was checked (a folder above lost its permissions): the admin retry,
            // which checks the identity again, as root.
            if expected != nil, errno == EACCES || errno == EPERM { return (.needsAdmin, false) }
            return (.failed(errno), false)
        }

        var sawQuarantine = false
        var needsAdmin = false
        var failure: Int32?

        func handle(_ result: AttributeResult) {
            switch result {
            case .removed: sawQuarantine = true
            case .absent: break
            case .denied: needsAdmin = true
            case .error(let code): failure = failure ?? code
            }
        }
        func error(_ code: Int32) {
            if code == EACCES || code == EPERM { needsAdmin = true } else { failure = failure ?? code }
        }

        guard let flags = openFlags(info.st_mode) else {
            // A device or socket chosen by itself: left alone, like inside a folder.
            if let expected, AdminRemoval.identity(of: url) != expected { return (.failed(ESTALE), false) }
            if getxattr(path, quarantineAttribute, nil, 0, 0, XATTR_NOFOLLOW) >= 0 { return (.failed(ENOTSUP), false) }
            // Only a missing attribute means not quarantined; one that can't be read is a failure, not a pass.
            return errno == ENOATTR ? (.notQuarantined, false) : (.failed(errno), false)
        }
        if (info.st_mode & S_IFMT) == S_IFDIR { raiseDescriptorLimit() }
        beforeOpen()
        let fd = openEntry(info.st_mode, flags) { open(path, $0) }
        guard fd >= 0 else {
            error(errno)
            return (needsAdmin ? .needsAdmin : .failed(failure ?? EIO), false)
        }
        var opened = stat()
        guard fstat(fd, &opened) == 0, expected == nil || expected == "\(UInt32(bitPattern: opened.st_dev)):\(opened.st_ino)" else {
            close(fd)
            return (.failed(ESTALE), false)
        }
        handle(result(fremovexattr(fd, quarantineAttribute, 0)))
        if (opened.st_mode & S_IFMT) == S_IFDIR {
            walk(folder: fd, path: path, beforeLstat: beforeLstat, handle: handle, error: error)
        } else {
            close(fd)
        }

        if needsAdmin { return (.needsAdmin, sawQuarantine) }
        if let failure { return (.failed(failure), sawQuarantine) }
        return (sawQuarantine ? .removed : .notQuarantined, sawQuarantine)
    }

    enum AttributeResult: Equatable { case removed, absent, denied, error(Int32) }

    /// How to open an entry of this type without following a symlink, or nil for one never opened (devices, sockets).
    /// O_EVTONLY: no read access asked for; O_SYMLINK opens a link itself; O_NONBLOCK: a FIFO never waits;
    /// O_NOCTTY: a terminal device swapped in after the type was read never becomes the controlling terminal.
    static func openFlags(_ mode: mode_t) -> Int32? {
        switch mode & S_IFMT {
        case S_IFDIR: O_RDONLY | O_DIRECTORY | O_NOFOLLOW
        case S_IFLNK: O_EVTONLY | O_SYMLINK
        case S_IFCHR, S_IFBLK, S_IFSOCK: nil
        default: O_EVTONLY | O_NOFOLLOW | O_NONBLOCK | O_NOCTTY
        }
    }

    /// Opens with `flags`. O_EVTONLY still needs read permission: a regular file the user may only write (mode
    /// 0200) opens for writing instead (never truncated), as removing the attribute by path needed only that.
    static func openEntry(_ mode: mode_t, _ flags: Int32, _ open: (Int32) -> Int32) -> Int32 {
        let fd = open(flags)
        guard fd < 0, errno == EACCES, (mode & S_IFMT) == S_IFREG else { return fd }
        let writable = open(O_WRONLY | O_NOFOLLOW | O_NONBLOCK | O_NOCTTY)
        if writable < 0 { errno = EACCES }
        return writable
    }

    /// The walk keeps one descriptor open per folder level; a GUI app starts with a soft limit of 256, less than the
    /// deepest tree `PATH_MAX` allows. Raised before each walk, as far as the hard limit and `OPEN_MAX` go.
    static func raiseDescriptorLimit() {
        var limit = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &limit) == 0 else { return }
        let wanted = min(limit.rlim_max, rlim_t(OPEN_MAX))
        if limit.rlim_cur < wanted {
            limit.rlim_cur = wanted
            setrlimit(RLIMIT_NOFILE, &limit)
        }
    }

    private static func result(_ status: Int32) -> AttributeResult {
        if status == 0 { return .removed }
        switch errno {
        case ENOATTR: return .absent
        case EACCES, EPERM: return .denied
        case let code: return .error(code)
        }
    }

    /// Removes the attribute from every entry below the folder open at `folder` (closed when done), depth first.
    /// Names are read and the folder's listing closed before descending, so one descriptor is open per level.
    private static func walk(folder: Int32, path: String, beforeLstat: (String) -> Void,
                             handle: (AttributeResult) -> Void, error: (Int32) -> Void) {
        defer { close(folder) }
        let listing = dup(folder)
        guard listing >= 0, let dir = fdopendir(listing) else {
            let code = errno
            if listing >= 0 { close(listing) }
            return error(code)
        }
        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(dir) else {
                if errno != 0 { error(errno) }
                break
            }
            let name = withUnsafeBytes(of: entry.pointee.d_name) { raw in
                String(decoding: raw.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
            }
            if name != "." && name != ".." { names.append(name) }
        }
        closedir(dir)

        for name in names {
            let child = path.hasSuffix("/") ? path + name : path + "/" + name
            beforeLstat(child)
            var info = stat()
            guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { error(errno); continue }
            guard let flags = openFlags(info.st_mode) else {
                // A device can't be opened without side effects, a socket can't be opened at all; the admin retry
                // leaves them alone too (Gatekeeper never checks them). Only one that carries the attribute is
                // reported as not done (a read by path: at worst a wrong report, nothing is changed).
                if getxattr(child, quarantineAttribute, nil, 0, 0, XATTR_NOFOLLOW) >= 0 { error(ENOTSUP) }
                else if errno != ENOATTR { error(errno) }
                continue
            }
            let fd = openEntry(info.st_mode, flags) { openat(folder, name, $0) }
            guard fd >= 0 else { error(errno); continue }
            handle(result(fremovexattr(fd, quarantineAttribute, 0)))
            if (info.st_mode & S_IFMT) == S_IFDIR {
                walk(folder: fd, path: child, beforeLstat: beforeLstat, handle: handle, error: error)
            } else {
                close(fd)
            }
        }
    }
}
