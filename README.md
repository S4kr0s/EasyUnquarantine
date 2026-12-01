![EasyUnquarantine](docs/images/banner.jpg)

# EasyUnquarantine

Remove the macOS quarantine flag from downloaded apps and files without opening Terminal.

When you download an app outside the Mac App Store, macOS adds a `com.apple.quarantine` attribute so
Gatekeeper checks it on first launch. For unsigned open-source tools, or apps from developers you
already trust, getting past that usually means typing `xattr -dr com.apple.quarantine …` in Terminal.
EasyUnquarantine turns that into a drag and drop, or a right-click in Finder.

> **Only use this on apps you trust.** Quarantine is what makes macOS run Gatekeeper's check on a
> download. Removing it tells macOS to skip that check, so do it only for software from people and
> places you know. EasyUnquarantine warns about this once, before the first removal. [SECURITY.md](SECURITY.md)
> explains how the removal and the administrator retry work.

![The EasyUnquarantine window with the drop area and a Recent list of three apps marked Removed](docs/images/1-drop.jpg)

## Features

- **Drop to unquarantine**: drop apps, files or folders on the window or the Dock icon, or click
  **Choose…** (⌘O).
- **Droplet mode**: opened only to handle items (dropped on the app icon, or from Finder), it removes
  the flag, reports the result and quits.
- **Finder Quick Action**: select items in Finder, right-click, **Quick Actions → Remove Quarantine**.
  Offered on first launch; install or remove it any time in Settings.
- **One admin prompt when needed**: items your account can't change (for example an app another user
  put in `/Applications`) are retried together, with one administrator prompt.
- **Clear results**: a notification says what was removed, or an alert when notifications are off or
  something failed. The window keeps a Recent list (Removed, Not quarantined, Needs an administrator,
  Cancelled, Failed).

![The one-time warning "Only remove quarantine from apps you trust" with Continue and Cancel](docs/images/2-warning.jpg)
*Before the first removal, EasyUnquarantine asks once whether you trust what you dropped.*

![EasyUnquarantine Settings with the Finder Quick Action tile and the Updates section](docs/images/3-settings.jpg)
*Settings: install, remove or replace the Finder Quick Action, and updates.*

## Download & install

1. Download `EasyUnquarantine-<version>.zip` from the [latest release](https://github.com/S4kr0s/EasyUnquarantine/releases/latest).
2. Unzip it, move **EasyUnquarantine.app** to `/Applications` and open it. It is signed with an Apple
   Developer ID and notarized, so macOS opens it without warnings.
3. **First launch:**
   - EasyUnquarantine asks **"Add Remove Quarantine to Finder?"**. **Install** adds the Quick Action
     to `~/Library/Services`; **Not Now** skips it (Settings has the button later).
   - If you used the older AppleScript `Unquarantine.app`, its Quick Action is replaced automatically,
     and EasyUnquarantine offers to move the old app to the Trash.
   - The first time a result is reported, macOS asks whether EasyUnquarantine may send
     **notifications**. If you say no, it shows an alert instead.
   - macOS asks for an **administrator password** only when an item isn't writable by your account.
     macOS handles the password; EasyUnquarantine never sees or stores it.

### Requirements

- macOS 15 Sequoia or later, Apple Silicon
- English and German

### Updates

EasyUnquarantine updates itself with [Sparkle](https://sparkle-project.org). On the second launch it
asks once whether to check for updates automatically. **Check for Updates…** is in the
**EasyUnquarantine** menu; automatic checks can be turned off in **Settings…** (⌘,). Droplet runs never
check for updates.

### Uninstall

Remove the Quick Action in **Settings…** first (or delete `~/Library/Services/Remove Quarantine.workflow`),
then move the app to the Trash.

## Privacy

EasyUnquarantine has no accounts, analytics or telemetry. It only changes the `com.apple.quarantine`
attribute on the items you give it.

It contacts only these servers:

| Server | When | Why |
| --- | --- | --- |
| `github.com` | Update check (can be turned off) | Reads `appcast.xml` from the latest release |
| `release-assets.githubusercontent.com` | When you install an update | Downloads the update |

Update checks send no system profile or identifier. Builds from source have no update feed and make
no network connections. Links in the About window open in your browser only when you click them.

## FAQ

### "Remove Quarantine" isn't in Finder's Quick Actions menu.

Open **Settings…** (⌘,) and click **Install** under *Finder Quick Action*. If another workflow with the
same name is already in `~/Library/Services`, EasyUnquarantine leaves it alone until you click
**Replace**.

### Why did I get an alert instead of a notification?

EasyUnquarantine shows an alert when notifications are off for it, and whenever an item in a batch
failed, so you don't miss an error.

### Why did it ask for my administrator password?

It first tries as your normal user. It asks once, for all of them together, only when items aren't
writable by your account. [SECURITY.md](SECURITY.md) explains how the privileged step avoids shell
injection and symlink tricks.

### Does it follow symbolic links inside folders?

No. For a dropped folder or app, it clears the attribute on the files, folders and links inside it,
without following links to anything outside.

## Build from source

You need Xcode 26 or later (Swift 6).

```sh
swift build                    # development build
swift test                     # unit tests
./build.sh                     # builds build/EasyUnquarantine.app
./build.sh --install           # replaces /Applications/EasyUnquarantine.app and opens it
./build.sh --release           # Developer ID build: notarized zip and appcast.xml
Tests/BuildScriptTests.sh      # build script tests
Tests/ReleaseScriptTests.sh    # release script tests
```

The comment at the top of `build.sh` lists the environment variables for release builds. Without
notary credentials, `--release` signs, warns and stops before the zip.

- `Sources/UnquarantineCore`: removal, admin retry, summaries and Quick Action management (unit-tested)
- `Sources/EasyUnquarantine`: the AppKit/SwiftUI app
- `Resources/`: English and German text and the Quick Action template

## Contributing

Bug reports, ideas and pull requests are welcome. Open an
[issue](https://github.com/S4kr0s/EasyUnquarantine/issues) or read [CONTRIBUTING.md](CONTRIBUTING.md)
first (it has rules for the admin script and UI text). For security issues see [SECURITY.md](SECURITY.md).
Reviews of the privileged removal step are especially welcome.

## Credits & license

Made by **Sakros** ([sakros.de](https://sakros.de)).
Built with [EasyKit](https://github.com/S4kr0s/EasyKit) and [Sparkle](https://sparkle-project.org); see
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

<!-- Support: add GitHub Sponsors and Ko-fi links here once they exist. -->

Licensed under the [GNU General Public License v3.0](LICENSE).

---

Part of the **Easy apps** by Sakros:
[EasyMove](https://github.com/S4kr0s/EasyMove) · [EasyVolume](https://github.com/S4kr0s/EasyVolume) · [EasyDisplaySwitcher](https://github.com/S4kr0s/EasyDisplaySwitcher) · [EasyVirtualAudio](https://github.com/S4kr0s/EasyVirtualAudio) · [EasyMacDSP](https://github.com/S4kr0s/EasyMacDSP) · [EasyUnquarantine](https://github.com/S4kr0s/EasyUnquarantine) · [EasyLauncher](https://github.com/S4kr0s/EasyLauncher) · [EasyKit](https://github.com/S4kr0s/EasyKit)
