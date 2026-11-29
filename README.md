# EasyUnquarantine

Removes macOS's `com.apple.quarantine` flag (the "can't be opened / unidentified developer" block) without the terminal.

- **Unquarantine.app** (`/Applications`): drop apps or files on it, or double-click it to pick them.
- **Remove Quarantine** Quick Action: right-click items in Finder > Quick Actions > Remove Quarantine.

Both retry with an admin password prompt for items you don't own, and show a notification with the result.

Only use this on apps you trust: it bypasses Gatekeeper's check for those items.

## Files
- `Unquarantine.applescript`: source of the droplet app
- `quickaction.zsh`: shell script run by the Quick Action
- `workflow/`: Quick Action template (`Info.plist`, `document.wflow`)
- `build.sh`: rebuilds and installs both
