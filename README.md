# EasyUnquarantine

Removes macOS's `com.apple.quarantine` flag (the "can't be opened / unidentified developer" block) without the
terminal. Requires macOS 15 or later on Apple Silicon.

- **Drop** apps, files or folders on the window or the Dock icon, or click **Choose…**. Launched only for
  items (a drop on the app icon, the Quick Action), it removes quarantine, reports and quits.
- **Remove Quarantine** Quick Action: right-click items in Finder > Quick Actions > Remove Quarantine. Offered
  on first launch; install or remove it in Settings.

Items you don't own are retried with one administrator prompt. The result shows as a notification, or as an
alert when notifications are off or something failed.

Only use this on apps you trust. Removing quarantine means Gatekeeper no longer checks that item (its
signature and notarization) when it is opened. The app warns about this once. See [SECURITY.md](SECURITY.md)
for how the admin retry is kept safe.

Privacy: no telemetry or analytics. The only network contact is the update check (Sparkle): it reads
`appcast.xml` from github.com and downloads updates from GitHub's release asset hosts
(`objects.githubusercontent.com`, `release-assets.githubusercontent.com`). Turn off automatic checks in Settings.

Replacing the old AppleScript version: the first launch replaces its Quick Action automatically and offers to
move `/Applications/Unquarantine.app` to the Trash.

## Build
- `./build.sh` builds `build/EasyUnquarantine.app`; `./build.sh --install` replaces
  `/Applications/EasyUnquarantine.app` and opens it.
- `swift test` runs the unit tests; `Tests/BuildScriptTests.sh` tests build.sh and
  `Tests/ReleaseScriptTests.sh` the release scripts.
- `./build.sh --release` makes the signed, notarized release zip and appcast; pushing a `v*` tag runs it in
  `.github/workflows/release.yml`.

## Files
- `Sources/UnquarantineCore`: removal, admin retry, summaries, Quick Action install (all unit-tested)
- `Sources/EasyUnquarantine`: the app (AppKit/SwiftUI, on [EasyKit](https://github.com/S4kr0s/EasyKit))
- `Resources/`: English and German strings, the Quick Action template
- `build.sh`: builds, signs and optionally installs the app; `scripts/`: release helpers
