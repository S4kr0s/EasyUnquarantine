# EUNQ-2: make EasyUnquarantine release-ready for a free 1.0.0

The model is EasyMove (EMOV-2, merged): the same release build, scripts, workflows and repo files, changed for this app. The build keeps EasyUnquarantine's own pieces: `--install` with its inode checks, the Quick Action template, and the droplet launch.

## App
- [ ] Package.swift: add the `EasyUpdater` product (EasyKit stays `from: "1.0.0"`, and Package.resolved pins 1.x).
- [ ] AppDelegate gets the `AppUpdater`, but creates it only on an interactive launch. A droplet launch (process, report, quit) never starts Sparkle, so Sparkle's "check automatically?" question can't appear during a Finder drop. Reopening the app after a droplet launch (`applicationShouldHandleReopen`) starts it. The decision lives in a small core type (`UpdaterLaunch`: starts on an interactive finish of launch or on a reopen, never during a droplet run, at most once) with unit tests for drop-only, normal launch, and drop-then-reopen; the app creates the updater through a factory so a test double counts creations.
- [ ] App menu: "Check for Updates…" (`updater.makeMenuItem()`) under About. It is disabled in development builds without SUFeedURL/SUPublicEDKey. About keeps EasyKit's `AboutWindow`/`AboutView`; it gains THIRD_PARTY_NOTICES as the acknowledgements, as EasyMove does.
- [ ] Settings: an "Updates" section with EasyUpdater's `UpdateSettings` (automatic-check toggle, version, Check for Updates) under the Quick Action tile.
- [ ] Bundle ID stays `de.sakros.EasyUnquarantine`. The old AppleScript droplet was built by `osacompile` (ID `com.apple.ScriptEditor.id.Unquarantine`). It stored no preferences and had no login item, so there is nothing to migrate. EUNQ-1 already handles the old app and the old Quick Action. The PR says what a user grants again: notifications (asked on first use) and the admin password prompt (asked per run, nothing stored).
- [ ] Every new string goes through `String(localized:)`, with German in `de.lproj`. EasyUpdater's own strings come from EasyKit.

## Version and build
- [ ] A `VERSION` file holding `1.0.0`. build.sh reads it into CFBundleShortVersionString. CFBundleVersion is `git rev-list --count HEAD` (inbox-3232), with BUILD_NUMBER kept as an override.
- [ ] `build.sh --release [--require-notarization]`, ported from EasyMove:
  - release_identity picks the Developer ID Application identity by name (DEVELOPER_ID) or the single one present, and fails on zero or several. It never takes the first match.
  - The Sparkle public key comes from SPARKLE_PUBLIC_KEY or a committed `sparkle_public_key`. The private key is probed with sign_update plus `scripts/verify-ed25519.swift`.
  - Builds with `--force-resolved-versions`, plus the .build/checkouts checks.
  - Stamps SUFeedURL (`https://github.com/S4kr0s/EasyUnquarantine/releases/latest/download/appcast.xml`), SUPublicEDKey and `EasyUnquarantineSourceCommit` into Info.plist.
  - EasyKit's `embed-sparkle.sh` signs Sparkle inside out (XPC services, Autoupdate, Updater.app, framework). The app is then signed with `--options runtime --timestamp`.
  - notarytool (NOTARY_PROFILE or NOTARY_KEY/KEY_ID/ISSUER), stapler, spctl.
  - Notarization: `--require-notarization` (what the workflow passes) fails without notary credentials. Without that flag and without credentials, a local run stops after signing with a loud warning, writes no appcast, and prints `notarized: no`; `publish-release.sh` refuses any zip whose app fails `stapler validate` and `spctl`, so an unstapled build can never be published.
  - `ditto` zip `EasyUnquarantine-$VERSION.zip`, then `generate_appcast --maximum-deltas 0` with the release download prefix, then `scripts/check-appcast.sh`.
  - Development builds also embed Sparkle (ad hoc or with a development identity), so a local update test works.
  - LICENSE and THIRD_PARTY_NOTICES.md are copied into the bundle.
- [ ] scripts/: check-appcast.sh, publish-release.sh, release-check.sh, release-notes.sh and verify-ed25519.swift, adapted from EasyMove (names, feed, the commit key).
- [ ] Tests/ReleaseScriptTests.sh: release-mode tests with stubs, as in EasyMove:
  - identity by name, and refusal on zero or two identities
  - a missing key, or a key that doesn't match, fails
  - signing order inside out, with `--timestamp`
  - the order notarize, staple, spctl
  - the appcast prefix
  - the publish and release-check scripts
  - the packaged app's Info.plist holds the exact SUFeedURL, SUPublicEDKey and EasyUnquarantineSourceCommit (= HEAD), read back from the built bundle
  - publish-release.sh is handed exactly `build/release/EasyUnquarantine-1.0.0.zip` and `build/release/appcast.xml` (stubbed `gh` records its arguments), refuses a missing asset, an unstapled app, a commit that isn't the tag's, and a build number not above the latest release
  - `--release --require-notarization` without notary credentials fails before packaging; plain `--release` without them stops after signing, prints `notarized: no`, and leaves no zip and no appcast in build/release, run with a stale appcast.xml and zip already there (they are removed at the start)
  - the appcast names exactly `EasyUnquarantine-1.0.0.zip`, carries `sparkle:shortVersionString` 1.0.0 and `sparkle:version` = the build number, its length matches the zip, and its `edSignature` verifies against that zip with the public key (`verify-ed25519.swift`); publish-release.sh rejects an appcast whose enclosure or signature belongs to a different zip
  - first release: the stubbed `gh` reports no release at all; publish-release.sh proceeds and uploads both assets
  - the EasyKit preflight step is a script (`scripts/check-dependencies.sh`) tested with a stubbed `git ls-remote` that succeeds (passes) and fails (exits non-zero with the "EasyKit must be public" message); the workflow test asserts the release job `needs: preflight`, so a failed check keeps it from running
  - release-check.sh rejects a tag that differs from VERSION (`v1.0.1` against 1.0.0) and a missing CHANGELOG section; a workflow test parses release.yml and asserts the preflight job runs release-check.sh, the release job `needs: preflight`, every `secrets.*` is used only in the job with `environment: release`, `on.push.tags == ["v*"]` and `fetch-depth: 0`

  BuildScriptTests.sh gains checks that the VERSION and commit-count stamping work, and keeps (re-run after the build.sh changes) its existing `--install` cases: replacing an existing target, and refusing when the target was replaced between the checks (the inode checks).

## GitHub
- [ ] `.github/workflows/release.yml`, adapted from EasyMove's (which comes from EasyLauncher's build.yml):
  - runs only on `v*` tags
  - a preflight job checks the tag against VERSION, and that EasyKit resolves without a token (`git ls-remote https://github.com/S4kr0s/EasyKit`), failing with a clear message while it is private. As in EasyMove, the precondition is that EasyKit is public before the first tag; Philipp makes it public (I never change visibility). No token is added: the release job keeps every secret in `release`, and `--force-resolved-versions` then resolves the pinned revision on a clean checkout. The PR lists this precondition.
  - every secret lives in the protected `release` environment
  - checks out with `fetch-depth: 0`
  - runs `./build.sh --release --require-notarization`
  - `scripts/publish-release.sh` publishes the release with the zip and `appcast.xml`
- [ ] `ci.yml`: swift build, swift test, both script tests. It is skipped while the repo is private.
- [ ] `dependabot.yml` for Swift packages and Actions.
- [ ] Issue templates: the bug report asks for macOS version, app version and Mac model.
- [ ] No `FUNDING.yml` yet: Philipp's decision inbox-3063 keeps it out until he sends the Sponsors/Ko-fi handles (a file with placeholder handles would show a broken Sponsor button). The PR lists it as waiting on the handles.

## Repo files
- [ ] LICENSE (GPL-3.0 text) and THIRD_PARTY_NOTICES.md (Sparkle's MIT license and the notices it bundles, plus EasyKit).
- [ ] CHANGELOG.md (1.0.0) and CONTRIBUTING.md.
- [ ] SECURITY.md: keep the admin-pass section and add the private-vulnerability-reporting route.
- [ ] CLAUDE.md: build and test facts only (including how to build and test a release: `./build.sh --release`, the script tests), plus the tix block. `AGENTS.md` becomes a symlink to it.
- [ ] Delete `docs/plan/` (the EUNQ-1 internal plan). The repo has no VISION.md, MEMORY.md or report folders. Leftover bundles: inventory first (`ls build/`, `mdfind kMDItemCFBundleIdentifier` for `com.apple.ScriptEditor.id.Unquarantine` and `de.sakros.*Unquarantine*`, /Applications); today only /Applications/EasyUnquarantine.app exists and build/ is empty. Any copy under an old name found then is removed (Trash), and a final check repeats the inventory.
- [ ] README: Philipp's Antigravity draft doesn't exist yet, so the README text stays as it is and the PR says so. Two exceptions:
  - The README prompt's images are copied into `docs/images/`, unchanged, ready for the draft.
  - The current README gains only the facts criteria 12 and 13 need: a privacy line listing every network contact (only the Sparkle update check against GitHub; no telemetry) and a plain sentence that removing quarantine skips Gatekeeper's check for that item.
- [ ] Also fixed: the unit tests leave `UnquarantineTests-<UUID>.plist` defaults files in ~/Library/Preferences (over 100 exist). Each test removes its suite's persistent domain on teardown.

## Verify
- [ ] verify 1: `swift build` with zero warnings, `swift test` (all green, now including the defaults cleanup), `Tests/BuildScriptTests.sh` and `Tests/ReleaseScriptTests.sh` green, and `REAL_BUILD=1 Tests/BuildScriptTests.sh` green.
- [ ] verify 2: e2e, hardened runtime. `./build.sh --install` (hardened runtime, embedded Sparkle), then:
  - The admin prompt appears for a root-owned quarantined item. I never type the password: I cancel once and check the failure report, then ask Philipp (`tix ask`, with a default to defer this one check) to authorize one run on a root-owned quarantined temp item, and check with `xattr -p com.apple.quarantine` that the attribute is gone. The PR records the result, or that it waits for Philipp.
  - The notification after a drop appears.
  - Settings installs and removes the Quick Action, and Finder lists it.
  - The Quick Action runs from Finder on a quarantined temp file.
  - `codesign -dv` shows `flags=0x10000(runtime)`, and Sparkle sits under Contents/Frameworks, signed.

  The PR lists each check.
- [ ] verify 2b: e2e, updates. On a dev build stamped with a local feed (`SPARKLE_FEED_URL=http://127.0.0.1:<port>/appcast.xml ALLOW_LOCAL_FEED=1 SPARKLE_PUBLIC_KEY=<test key>`), the menu item and the Settings button each start a check (the local server logs the appcast request); without feed and key both are disabled; turning the automatic-check toggle off, quitting and relaunching shows it still off (`defaults read de.sakros.EasyUnquarantine SUEnableAutomaticChecks` = 0); with fresh Sparkle preferences (export the domain to a backup plist, `defaults delete de.sakros.EasyUnquarantine <key>` for each SU* key only, and `defaults import` the backup afterwards, so other settings stay untouched), a Finder drop on a configured build makes no appcast request and shows no Sparkle prompt; then reopening the app (Dock click while the droplet still runs, and a fresh launch after it quit) gives working update controls (menu item and Settings button each reach the local server).
- [ ] verify 3: e2e, locales. Launch with `-AppleLanguages "(de)"`, `"(en)"`, `"(fr)"` and `"(ja)"`. Screenshot the main window, the app/File/Window menus, Settings (including Updates), About and its Acknowledgements, the first-run warning, the drop result notification and report window, and the admin-retry failure message. German shows everywhere. fr and ja fall back to English with no raw keys. Ending `LocalizationTests` green.
- [ ] verify 4: a release dry run without secrets. `./build.sh --release` with no identity fails clearly. With a stub identity (the test hooks), the full pipeline order is exercised in ReleaseScriptTests. Real signing, notarization and the Sparkle key are Philipp's secrets and are not run.
- [ ] verify 4b: final state. Repeat the bundle inventory: no copy under an old name remains, /Applications/EasyUnquarantine.app is the tested build (left in place, recorded in the PR) and launches, its Quick Action works.
- [ ] verify 5: grep shows no telemetry or analytics calls. Sparkle's system profile stays off (EasyUpdater). The README privacy line names every host of the update flow: the appcast at github.com (redirected to GitHub's release asset host objects.githubusercontent.com / release-assets.githubusercontent.com) and the zip download from the same hosts; checked by following the redirects of a representative public GitHub release asset with `curl -sIL` (the repo is private and has no release yet); the PR records which hosts were verified and that the final URL check waits for the first release.

## PR
- [ ] Push the branch and open a PR to S4kr0s/EasyUnquarantine for Philipp. The body lists: every verify result (each permission check under hardened runtime, update checks, locale checks), what users re-grant (notifications, admin prompt; nothing migrated because the droplet stored nothing), that the README text waits for Philipp's Antigravity draft (images already in docs/images), the secrets Philipp must add (Developer ID cert, notary API key, Sparkle keys, `release` environment), and an "Also fixed" section. Then `tix done EUNQ-2 --pr <url>`; merge when the review passes.
