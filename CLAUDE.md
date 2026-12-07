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
- A plan covers only what an acceptance criterion needs. Send extra features to `tix suggest`.
- Each user-visible behaviour needs a check for its negative path (cancel, disabled setting, first launch) and one for each locale (en, de).
- Check droplet runs (Dock drop, Quick Action) as well as window launches: the result is visible before quit, and the reopen and update controls work in both launch modes.
- Shell tests: stubs record each argument separately (no joining), and at least one test runs the real command. A flag split into two arguments must make a test fail.
- File replacement and GitHub publish steps: use one atomic primitive (rename, create-if-absent). Otherwise, state the remaining race as a known limit in the plan before the first review.
- Checks only Philipp can run (admin prompt, notifications, Finder Quick Action) go in the PR's manual checklist. Record a result only if you observed it; mark everything else "not run".
- If three review rounds each find new edge cases in the same area, stop. Merge or defer, list the known limits in the PR, and do not ask for another grant.

## Tickets (tix)
Work is tracked in tix. Your ticket id is in your prompt.
- Start: `tix claim <id>`. Never work on a ticket you have not claimed.
- Plan gate: if `tix claim` says so, post your plan (Markdown checklist) with `tix plan <id> -f plan.md` before editing code and wait for approval (`tix plan <id> --wait` keeps waiting).
- Stuck on a question for Philipp: `tix status <id> "needs input" -m "<question>"`, then stop.
- Questions or information for Philipp go through `tix ask <id> "<question>"` (it waits for his answer; `--fyi` when none is needed), never only in the chat. For a decision between options add `--choice key:Label` per option and `--default key --timeout 3m`, so you never stall. When it says Philipp is in quiet hours, use a default or `--fyi` and keep going. Use "needs input" only when you cannot go on at all.
- Scope: finish the job properly. Fix the bugs and gaps you find in the code your ticket touches, and make nearby improvements that clearly help the product, as long as together they add less than about 30 minutes or 20% to the diff; list them in the PR under "Also fixed".
- Bug in another area, or bigger than that: `tix bug <id> "<short title>" -b "<what, where>"`.
- Idea you did not do: `tix suggest "<short title>" -b "<details>"`. Do not create tickets otherwise.
- Bugs and suggestions: keep the title short (one line, at most 80 characters) and put the details in the body (`-b`, or after a newline in the text).
- Acceptance criteria: before `tix done`, tick each one you met with `tix check <id> <n> -m "<evidence>"` (`tix check <id>` lists them).
- Finished: push, open a PR, `tix done <id> --pr <url>`. If it prints review findings, fix them, push, answer each blocking finding by its number (`tix respond <id> <n> fixed -m "<commit, evidence>"`, or `disputed -m "<reason, evidence>"`, or `asked <inbox-id>` after a `tix ask` about it), and run `tix done` again.
- Handoff: add `--handoff "## Done … ## Left … ## Gotchas … ## Commands that worked …"` to `tix done` or `tix release` (or run `tix handoff <id> -f <file>`), so the next run starts where you stopped.
- Philipp may message you from the dashboard: it arrives on your next `tix` call (on stderr, `Philipp (message): …`). Run `tix answers` at milestones (after planning, before a big refactor, before `tix done`) to pick up his answers and messages, and follow them.
- Other live runs in this project: `tix peers` (tickets, branches, areas they touch). Avoid duplicate work and edits to the same files.
- Durable project knowledge future agents need (general, not about this ticket): propose it with `tix note --project <K> "<note>"`.
- Cloud runs only: at each milestone `tix progress <id> "<one line, e.g. 3/5 tests pass>"`; before finishing, `tix usage <id> --in <n> --out <n>`.
