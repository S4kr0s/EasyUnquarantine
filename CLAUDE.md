# EasyUnquarantine

SwiftPM macOS app (Apple Silicon, macOS 15+) on EasyKit 1.0.0. Removes `com.apple.quarantine` from dropped
or chosen items, retries items the user doesn't own with one admin prompt, and installs a Finder Quick Action.

- `Sources/UnquarantineCore`: everything testable, no UI (removal, the root script in `AdminRemoval`, summary
  text, first-run warning, notification policy, Quick Action install and legacy cleanup).
- `Sources/EasyUnquarantine`: AppKit/SwiftUI app. Launched only with files (Dock drop, Quick Action) it is a
  droplet: process, show the result, and quit only once it is visible.
- `Resources/`: `en.lproj`/`de.lproj` strings (English text is the key) and the Quick Action template. build.sh
  copies them into the bundle; there is no `Bundle.module`.

## Build and test
- `swift test`: unit tests, all against temp folders. The admin script runs unprivileged through NSAppleScript.
- `Tests/BuildScriptTests.sh`: build.sh with stubs; `REAL_BUILD=1` also does a real build and checks arm64.
- `Tests/ReleaseScriptTests.sh`: `build.sh --release` and `scripts/` with stubbed Apple and Sparkle tools.
- `./build.sh [--install]`: `build/EasyUnquarantine.app`; `--install` replaces /Applications/EasyUnquarantine.app
  and opens it. Its first launch replaces an old AppleScript "Remove Quarantine" workflow in ~/Library/Services.
- `./build.sh --release` is the Developer ID build; its header lists the environment it reads. Without notary
  credentials it signs, warns and stops before the zip; that's expected locally.
- Version: `VERSION` holds the marketing version; CFBundleVersion is the commit count (`git rev-list --count
  HEAD`), so CI checks out with `fetch-depth: 0`.
- Updates: EasyKit's `EasyUpdater` (Sparkle). It starts only once the window or Settings opens, never for a
  droplet run (`UpdaterLaunch`). Local feed test: `SPARKLE_FEED_URL`, `SPARKLE_PUBLIC_KEY`, `ALLOW_LOCAL_FEED=1`.
- Releases: push tag `v<VERSION>`; `.github/workflows/release.yml` checks the tag and that every package
  resolves without a token (`scripts/check-dependencies.sh`), then builds in the protected `release`
  environment and publishes the zip and `appcast.xml`. Only Philipp pushes tags.
- Language checks: `build/EasyUnquarantine.app/Contents/MacOS/EasyUnquarantine -AppleLanguages "(de)"`.
- Contribution rules (admin script, UI strings): CONTRIBUTING.md.

## Plans and reviews
- A plan covers only what an acceptance criterion needs. List extra features as follow-ups in the PR (in a tix run: `tix suggest`).
- Each user-visible behaviour needs a check for its negative path (cancel, disabled setting, first launch) and one for each locale (en, de).
- Check droplet runs (Dock drop, Quick Action) as well as window launches: the result is visible before quit, and the reopen and update controls work in both launch modes.
- Shell tests: stubs record each argument separately (no joining), and at least one test runs the real command. A flag split into two arguments must make a test fail.
- File replacement and GitHub publish steps: use one atomic primitive (rename, create-if-absent). Otherwise, state the remaining race as a known limit in the plan before the first review.
- Checks only Philipp can run (admin prompt, notifications, Finder Quick Action) go in the PR's manual checklist. Record a result only if you observed it; mark everything else "not run".
- If three review rounds each find new edge cases in the same area, stop. Merge or defer, list the known limits in the PR, and do not start another review round.

<!-- tix:agents:begin -->
tix holds this repo's tickets. Use it only when Philipp mentions tix or a ticket, or in a tix run (`TIX_RUN` or `TIX_BATCH` set, or a folder under `~/Projects/.tix-wt`); otherwise work on a branch with a PR to main. In a tix run, run `tix claim <id>`; it prints your steps. Coordinators: `tix procedure coordinator --project EUNQ`.
<!-- tix:agents:end -->
