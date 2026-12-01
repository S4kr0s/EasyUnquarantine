![EasyUnquarantine banner](docs/images/banner.jpg)

# EasyUnquarantine

Remove macOS's quarantine flag from downloaded apps and files without opening Terminal.

When you download an app outside the Mac App Store, macOS attaches a `com.apple.quarantine` extended attribute so Gatekeeper checks it on first launch. For unsigned open-source tools or apps from developers you already trust, that usually means opening Terminal and typing `xattr -dr com.apple.quarantine ...`. EasyUnquarantine turns that into a drag-and-drop or a right-click in Finder.

> **Only use this on apps you trust.** Quarantine is how macOS triggers Gatekeeper's security check on downloaded files. Removing it tells macOS to skip that check for those items, so only do it for software from developers or sources you know. EasyUnquarantine warns about this once before the first removal; see [SECURITY.md](SECURITY.md) for how the removal and administrator retry work.

![Three downloaded demo apps in Finder before removing quarantine](docs/images/1-quarantined.jpg)
*Downloaded apps in Finder before removing the quarantine attribute.*

## What it does

- **Drop to unquarantine:** drop apps, files, or folders onto the EasyUnquarantine window or Dock icon, or click **Choose…** (`⌘O`).
- **Droplet mode:** when launched only for items (dropped on the app icon or triggered from Finder), it removes quarantine, reports the result, and quits.
- **Finder Quick Action:** right-click items in Finder → **Quick Actions** → **Remove Quarantine** (offered on first launch; install or remove anytime in Settings).
- **One admin prompt when needed:** items your account doesn't own (such as apps another user installed in `/Applications`) are retried together with a single macOS administrator prompt.
- **Clear feedback:** shows a notification with what was removed, or an alert dialog if notifications are off or anything failed, and keeps recent results in the main window.
- **English and German:** follows your macOS language setting.

![Dropping apps onto EasyUnquarantine with the result notification](docs/images/3-drop.jpg)
*Drop one or more apps, files, or folders onto the app icon (or open the window and drop them there).*

![Downloads folder in list view after running the Remove Quarantine Quick Action](docs/images/2-removed.jpg)
*Or run **Quick Actions → Remove Quarantine** directly from Finder's context menu.*

## Download & install

1. Download `EasyUnquarantine-1.0.0.zip` from the [latest release](https://github.com/S4kr0s/EasyUnquarantine/releases/latest).
2. Unzip it and drag **EasyUnquarantine.app** into `/Applications`.
3. Open **EasyUnquarantine**. The app is signed with an Apple Developer ID and notarized by Apple, so it opens without Gatekeeper warnings.

On first launch, EasyUnquarantine offers to install the **Remove Quarantine** Quick Action for Finder. You can install or remove it later in **EasyUnquarantine → Settings…** (`⌘,`).

### Permissions

- **Notifications (optional):** macOS asks once so EasyUnquarantine can display a result banner after clearing quarantine. If you turn notifications off, EasyUnquarantine shows an alert dialog instead.
- **Administrator password (only when needed):** macOS prompts for an administrator password only if you try to unquarantine items your account cannot modify. The password is handled by macOS and never stored.

### Upgrading from the old AppleScript version

If you used the earlier `Unquarantine.app` AppleScript droplet, EasyUnquarantine's first launch replaces its Quick Action automatically and offers to move `/Applications/Unquarantine.app` to the Trash.

## Requirements

- macOS 15 (Sequoia) or later
- Apple Silicon Mac

## Updates

Updates are built in via [Sparkle](https://sparkle-project.org). EasyUnquarantine checks GitHub Releases automatically (you can turn automatic checks off in Settings) and includes **EasyUnquarantine → Check for Updates…** in the menu bar. Releases are signed and verified with an EdDSA key.

## FAQ

**I don't see "Remove Quarantine" in Finder's Quick Actions menu.**
Open EasyUnquarantine, open **Settings…** (`⌘,`), and click **Install** under *Finder Quick Action*. If another workflow with the same name already exists in `~/Library/Services`, EasyUnquarantine leaves it alone until you click **Replace** in Settings.

**Why did I get an alert dialog instead of a notification?**
EasyUnquarantine falls back to an alert dialog when notifications are disabled or set to *None* in System Settings, or whenever any item in a batch fails so you don't miss an error.

**Why did it ask for my administrator password?**
EasyUnquarantine first tries to clear the attribute as your regular user. It only shows one administrator prompt if an item isn't writable by your account (for example, an app installed in `/Applications` by another user). See [SECURITY.md](SECURITY.md) for how the privileged step avoids shell injection and symlink tricks.

**Does it follow symbolic links inside folders?**
No. When you drop a folder or app bundle, EasyUnquarantine clears `com.apple.quarantine` on files, folders, and symlinks inside it without following symlinks to targets outside the folder.

## Building from source

Requires macOS 15 or later on Apple Silicon and Swift 6 (Xcode).

```zsh
./build.sh            # builds build/EasyUnquarantine.app
./build.sh --install  # replaces /Applications/EasyUnquarantine.app and opens it
```

Run the test suite:

```zsh
swift test
./Tests/BuildScriptTests.sh
```

Repository layout:

- `Sources/UnquarantineCore` — removal, admin retry, summaries, and Quick Action management (unit-tested)
- `Sources/EasyUnquarantine` — the AppKit/SwiftUI app (built on [EasyKit](https://github.com/S4kr0s/EasyKit))
- `Resources/` — English and German localizations and the Quick Action workflow template
- `build.sh` — builds, signs, and optionally installs or packages the app

## Privacy

No telemetry, no accounts, no analytics. The only network traffic is the Sparkle update check, which reads `appcast.xml` from `github.com` and downloads updates from GitHub's release asset hosts (`objects.githubusercontent.com`, `release-assets.githubusercontent.com`); you can disable automatic checks in Settings. Links in the About window open in your browser only when you click them.

## Credits, support & license

Made by Sakros — [sakros.de](https://sakros.de).

Built with [EasyKit](https://github.com/S4kr0s/EasyKit) and [Sparkle](https://sparkle-project.org); see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for third-party licenses.

<!-- Support: add GitHub Sponsors and Ko-fi links here once they exist. -->

Licensed under the [GNU General Public License v3.0](LICENSE).

---

Part of the **Easy apps** by Sakros: [EasyMove](https://github.com/S4kr0s/EasyMove) · [EasyVolume](https://github.com/S4kr0s/EasyVolume) · [EasyDisplaySwitcher](https://github.com/S4kr0s/EasyDisplaySwitcher) · [EasyVirtualAudio](https://github.com/S4kr0s/EasyVirtualAudio) · [EasyMacDSP](https://github.com/S4kr0s/EasyMacDSP) · [EasyUnquarantine](https://github.com/S4kr0s/EasyUnquarantine) · [EasyLauncher](https://github.com/S4kr0s/EasyLauncher) · [EasyKit](https://github.com/S4kr0s/EasyKit)
