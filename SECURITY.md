# Security

EasyUnquarantine removes `com.apple.quarantine` from the items you choose, so Gatekeeper no longer checks
them when they are opened. Use it only on apps and files you trust. The app warns about this once before
the first removal.

## How removal works

1. As you: the app clears the attribute from each item and everything inside it. Everything below the chosen
   item is reached from its folder's open file descriptor (`openat` with `O_NOFOLLOW`, then `fremovexattr`), not
   by path, so a link inside a folder, or a subfolder swapped for a link during the walk, can't make it change a
   file outside the folder. A link loses its own attribute; its target keeps its own. A file you can't open
   (no read access) goes to the admin retry, and device files are left alone.
2. Items you don't own (for example an app another user installed in /Applications) are retried with one
   standard macOS administrator prompt (`do shell script … with administrator privileges`).
   - The shell script that runs as root is a constant. File names never become part of it: the selected
     paths go into a request file, NUL separated, and the script only receives that file's location (base64
     encoded) and its SHA-256 hash. Root hard-links the request into a new root-owned folder
     without following a symbolic link (`ln -P`), requires a regular file, copies at most the expected size
     from it and checks the copy's hash before reading it, so a request changed after you approved it is rejected.
   - Each item carries the identity (`device:inode`) it had when you chose it. Root checks it with `stat`
     (without following links) before any change and again afterwards, and rejects the item if the path
     now points to something else.
   - Root uses only system tools: `/usr/bin/find -P` (never follows links) and `/usr/bin/xattr -s -d`
     (acts on a link itself, not its target).
   - The walks touch only regular files, folders and symbolic links. `xattr` opens the file it changes,
     which blocks on a named pipe and could have side effects on a device file, so those keep their
     attribute. Gatekeeper never checks them.
3. A summary notification (or an alert) lists what was removed and what failed.

## Known limitation: a folder swapped during the admin walk

`find` and `xattr` running as root work with paths, not with open file descriptors. A process that runs as
you and can write into a folder you chose could, while the root walk is running (after the identity check),
replace a subfolder with a link or another folder. The walk could then clear `com.apple.quarantine` from an
item you didn't choose.

This was accepted on purpose (decision inbox-3222, instead of a privileged helper staged in /tmp, which would
add more attack surface than it removes):

- It changes nothing but that one attribute, and runs nothing.
- It needs malware that already runs as you, at the right moment. Such a process could already show its own
  fake password prompt.

## Reporting a problem

Report security problems privately through GitHub's private vulnerability reporting:
https://github.com/S4kr0s/EasyUnquarantine/security/advisories/new. Please don't open a public issue for them.
Other bugs go to the issue tracker.
