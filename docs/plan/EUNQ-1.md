# EUNQ-1 plan: EasyUnquarantine as a Swift app on EasyKit 1.0.0

Today: `Unquarantine.applescript` (droplet; `xattr -dr` per item, admin retry via `do shell script … with administrator privileges`, one prompt per failing item, notification or caution dialog) and `quickaction.zsh` + `workflow/` (Finder Quick Action "Remove Quarantine", same logic in zsh), installed by `build.sh`.

## Layout (modelled on EasyMove's release branch)
- [ ] `Package.swift`: swift-tools 6.0, macOS 15, `defaultLocalization` not used (resources are copied by build.sh), EasyKit `from: "1.0.0"`. Targets `UnquarantineCore` (no UI, tested), `EasyUnquarantine` (app), `UnquarantineCoreTests`.
- [ ] `Info.plist`: `de.sakros.EasyUnquarantine`, `CFBundleLocalizations` en/de, `LSMinimumSystemVersion` 15.0, `CFBundleDocumentTypes` for `public.item` + `public.folder` with `LSHandlerRank None` (drops on the app and Dock icon and `open -b` work; never a default handler), `NSAppleEventsUsageDescription` not needed (no events to other apps).
- [ ] `Resources/{en,de}.lproj/Localizable.strings` copied into `Contents/Resources` by build.sh (no `Bundle.module`, which points at the build folder). English text is the key; a test checks every key exists in both. (German is filled in here already because the strings are written now; EUNQ-2 does the full pass.)

## Core (`UnquarantineCore`)
- [ ] `QuarantineRemover.remove(_ url:)` in-process: `removexattr(path, "com.apple.quarantine", XATTR_NOFOLLOW)` on the item and, for a folder or bundle, every descendant (`FileManager.enumerator` with an `errorHandler`, symlinks not followed). Result per item: `removed`, `notQuarantined`, `needsAdmin`, `failed(errno)`. A traversal error counts: EACCES/EPERM while listing a subtree or removing an entry → `needsAdmin` (the root pass can read it); any other traversal or removal error (ENOENT, EIO, …) → `failed`. Measured: `chflags uchg` file → EPERM, 0444 file I own → EACCES.
- [ ] `AdminRemoval`: one system admin prompt for all `needsAdmin` items. The batch is bound to the authorized script itself, so there is no request file that could be swapped while the prompt is open: the paths are joined with NUL and base64-encoded, and the script is constant text plus that one base64 literal, checked against `^[A-Za-z0-9+/=]*$` before use. No character of any file name reaches the shell parser (base64 has no quotes, spaces or `$`). The constant part:
  `printf %s '<b64>' | /usr/bin/base64 -D | /usr/bin/xargs -0 -n1 /bin/sh -c '<per-item>' _`
  with `<per-item>`, using only `"$1"`: `/usr/bin/find -P "$1" -xattrname com.apple.quarantine -exec /usr/bin/xattr -s -d com.apple.quarantine {} + && [ -z "$(/usr/bin/find -P "$1" -xattrname com.apple.quarantine -print -quit)" ] && echo ok || echo fail`.
  So an absent attribute is success, entries the first pass cleared are skipped, symlinks are never followed (`find -P`, `xattr -s`), traversal or removal errors make that item `fail`, and root (which can read every entry) reports one line per item in input order. That output is the result; the app does not re-inspect afterwards. Run via `NSAppleScript` `do shell script … with administrator privileges` (the standard system dialog; a Standard Additions command in-process, no Apple Events to other apps). Error -128 → all cancelled; other errors → all failed with the message. Accepted risk, stated in the code: a process running as the same user could swap a parent folder of a chosen item while the prompt is open; the worst outcome is that root removes the quarantine attribute from some other file the attacker points at (nothing else is changed, nothing is executed), and such a process could already show its own fake password prompt.
  - Rejected: a 0600 request file (root reads it after the prompt, so it can be substituted), `AuthorizationExecuteWithPrivileges` (deprecated, unavailable in Swift), running our own binary as root (a user-writable binary would run as root), an SMAppService privileged daemon (Login Items approval and a helper target, too heavy).
- [ ] `FirstRunWarning`: state in UserDefaults; `Continue` records it and allows removal, `Cancel` leaves everything untouched and asks again next time.
- [ ] `ResultSummary`: localized title/body for a batch (counts, first names, "and N more"), failure list.

## App (`EasyUnquarantine`)
- [ ] Regular Dock app with one window built from EasyKit surfaces (`Panel`, `Tile`, `StatusChip`, tokens): drop zone, "Choose…" (NSOpenPanel, multiple, files, folders, packages), list of the last results with status chips.
- [ ] `application(_:open:)` handles drops on the app/Dock icon and Quick Action input. If the app was launched only to open files (no window shown by the user), it processes, notifies and quits ("droplet mode"); if it is already running, it shows the results in the window.
- [ ] One-time warning before the first removal, also in droplet mode: "Only remove quarantine from apps you trust: it skips Gatekeeper's check for these items." (Continue / Cancel, "don't show again" is implied: shown once, stored in UserDefaults).
- [ ] Result reporting: success via `UNUserNotificationCenter` (authorization requested on first use; the delegate's `willPresent` returns `.banner` so it shows while the app is in front). If authorization is denied or `add` reports an error, an alert shows the summary instead. Failures always get an alert with the list. Droplet mode quits after `add`'s completion handler reports success plus a 1 s grace, or after the alert is dismissed; it never quits before the user has seen a result. Normal mode also updates the window list.
- [ ] Settings window (SwiftUI `Settings` scene, EasyKit tiles): Quick Action status with Install / Remove. App menu: About (`AboutWindow.menuItem`, GPL-3.0, repo link; EasyKit's About already contains its Copy Diagnostics button, no extra menu item). (Updater and Check for Updates are EUNQ-2.)
- [ ] Quick Action: `Resources/Remove Quarantine.workflow` bundled; its shell body is constant: `exec /usr/bin/open -b de.sakros.EasyUnquarantine "$@"`, so prompt, notification and language live in the app. Install = copy into `~/Library/Services/` (replacing the AppleScript build's workflow of the same name) + `/System/Library/CoreServices/pbs -flush`; Remove = delete it. Offered once on first launch (Install / Not now) and always in Settings.
- [ ] `build.sh [--install]`: `swift build -c release --arch arm64`, assemble `build/EasyUnquarantine.app` (binary, Info.plist, `.lproj`, workflow, icon), Apple Silicon only (a project decision, PLAN §2), so `arm64` and `LSArchitecturePriority`/`LSRequiresNativeExecution` aren't needed; the build test checks `lipo -archs` = arm64 and `LSMinimumSystemVersion` 15.0. Sign with the Apple Development identity (else ad-hoc) with `--options runtime`, `--install` copies to /Applications and opens it. (`--release`, VERSION and Sparkle are EUNQ-2.)
- [ ] Only after the built Swift app has passed the parity checks below (drop, Dock, Choose…, admin retry approved and cancelled, Quick Action in Finder): delete `Unquarantine.applescript`, `quickaction.zsh`, `workflow/`; update README (files, macOS 15 and Apple Silicon requirement) and CLAUDE.md build facts.

## Tests
`swift test` (fixtures in a temp dir, quarantine set with `setxattr`):
1. Names: spaces, `'`, `"`, `$(touch pwned)`, backtick, `;`, backslash, newline, leading `-`, `Grüße`, `日本語`, emoji, NFC and NFD `é` → removed, other xattrs untouched, no `pwned` file.
2. Folder and `.app`-shaped bundle → all descendants cleared.
3. Symlink to an outside quarantined file → target keeps its flag.
4. Not quarantined → `notQuarantined`; mixed batch; missing path → `failed(ENOENT)`.
5. 200 items; 5,000-file folder under a time bound.
6. Needs-admin without a password: `chflags uchg` file and a 0555 folder I own → `needsAdmin` (cleanup restores flags).
7. Admin script: built for every name in (1), its text outside the base64 literal is identical for any input, the literal matches `^[A-Za-z0-9+/=]*$` and contains no name. The exact script also runs **unprivileged** through `/bin/sh` (the same runner minus `with administrator privileges`) on fixtures with those names, a partly cleared folder, a symlink to an outside quarantined file, an item without quarantine and a missing path: quarantine is gone where it should be, the symlink target keeps it, and the reported ok/fail lines match item by item. A 0444 file I own shows `fail` unprivileged (proves the failure path). Result parsing for -128 and other errors.
7b. Traversal: a folder containing a quarantined file inside a 0000 subfolder → `needsAdmin` (not `removed`); a vanished entry during enumeration → `failed`.
7c. `FirstRunWarning`: Cancel → no removal, quarantine still present, asked again; Continue → removed, not asked on the next launch (fresh `UserDefaults` suite).
8. Summary text (0/1/many, failures, truncation) in en and de; every `String(localized:)` key present in en and de.
9. `Tests/BuildScriptTests.sh`: build.sh assembles the bundle with strings, workflow and plist keys.
Each new test is shown failing once by breaking the code.

Manual on the built app (each listed with its result in the PR): drop on window / Finder icon / Dock icon, Choose…, `open -a`, droplet cold launch (warning first, notification, quit); while the app is open, a Finder drop, a Dock drop and the Quick Action each update its window and the app stays open; Quick Action install → use in Finder on files, folders, an .app, many items → remove; real admin prompt on a root-owned quarantined copy (cancel and approve; one prompt for many items); `-AppleLanguages (de)/(en)/(fr)/(ja)`; app works with `.build` moved away.

## Questions (asked via tix ask with defaults)
- Answered (inbox-3216): no GitHub remote, so after the review passes, merge into the local `main` (no push, no remote); the report says Philipp gets the code when the repo is published. Final step: confirm `main` contains the branch and name the branch in the handoff.
- Answered (inbox-3217): launched only for files → process, notify, quit; opened normally → stays open.

## Verify
verify 1: e2e swift test (QuarantineRemoverTests) + manual drop/Dock/Choose… on build/EasyUnquarantine.app
verify 2: e2e swift test (AdminRemovalTests: constant script, base64 literal only, the exact script run unprivileged on special names with per-item results)
verify 3: e2e Quick Action install/remove from Settings, then Finder > Quick Actions > Remove Quarantine on a quarantined file
verify 4: e2e swift test (FirstRunWarningTests: cancel keeps quarantine, continue removes and suppresses) + fresh defaults on the built app
verify 5: e2e ./build.sh --install builds and launches /Applications/EasyUnquarantine.app; AppleScript files gone
