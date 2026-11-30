# EasyUnquarantine

SwiftPM macOS app (Apple Silicon, macOS 15+) on EasyKit 1.0.0. Removes `com.apple.quarantine` from dropped
or chosen items, retries items the user doesn't own with one admin prompt, and installs a Finder Quick Action.

- `Sources/UnquarantineCore`: everything testable, no UI (removal, the root script in `AdminRemoval`, summary
  text, first-run warning, notification policy, Quick Action install and legacy cleanup).
- `Sources/EasyUnquarantine`: AppKit/SwiftUI app. Launched only with files (Dock drop, Quick Action) it is a
  droplet: process, report, quit.
- `Resources/`: `en.lproj`/`de.lproj` strings (English text is the key) and the Quick Action template. build.sh
  copies them into the bundle; there is no `Bundle.module`.

## Build and test
- `swift test`: unit tests, all against temp folders. The admin script runs unprivileged through NSAppleScript.
- `Tests/BuildScriptTests.sh`: build.sh with stubs; `REAL_BUILD=1` also does a real build and checks arm64.
- `./build.sh [--install]`: `build/EasyUnquarantine.app`; `--install` replaces /Applications/EasyUnquarantine.app
  and opens it. Its first launch replaces an old AppleScript "Remove Quarantine" workflow in ~/Library/Services.

## Rules
- Never build a shell string from file names. The root script is constant; paths go through the hashed
  request file (see SECURITY.md, including the accepted residual race).
- Every UI string goes through `String(localized:)` (app) or `strings(…)` (core); `LocalizationTests` fails on
  a key missing from a language.
