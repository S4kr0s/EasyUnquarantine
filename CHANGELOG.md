# Changelog

All notable changes to EasyUnquarantine are listed here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

## [1.1.0] - 2026-12-17

### Changed
- Cached Quick Action status and file icons, switched admin lookup to single-pass, hardened crash safety, and streamlined the codebase.
- Updated `EasyKit` to 1.0.1 for lower idle CPU, smaller memory footprint, and deferred updater startup.

## [1.0.0] - 2026-11-30

First public release: free and open source under GPL-3.0. The AppleScript droplet is now a Swift app.

### Added
- A window to drop apps, files or folders on, or to pick them with Choose…. Dropped on the Dock icon or sent by the Quick Action, the app removes quarantine, reports and quits.
- Items you don't own are retried with one administrator prompt. File names never become part of the command that runs as root (see SECURITY.md).
- A one-time warning before the first removal: removing quarantine skips Gatekeeper's check for that item.
- The Remove Quarantine Quick Action is offered on first launch and can be installed or removed in Settings.
- German interface, next to English.
- Check for Updates… in the menu and Automatically check for updates in Settings (Sparkle). Updates are signed and checked with an EdDSA key.
- About EasyUnquarantine with the version, the license, the source code link and acknowledgements.
- Signed with a Developer ID and notarized by Apple.

### Changed
- Needs macOS 15 or later on Apple Silicon.
- New bundle identifier `de.sakros.EasyUnquarantine`. The first launch replaces the old AppleScript Quick Action and offers to move the old `Unquarantine.app` to the Trash. Nothing else carries over, and nothing needs to: the old droplet kept no preferences and had no login item. macOS asks once more for notifications, and the administrator prompt still appears each time it is needed (the password is never stored).
