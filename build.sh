#!/bin/zsh
# Builds and installs both pieces:
#   /Applications/Unquarantine.app                     (drag-and-drop app)
#   ~/Library/Services/Remove Quarantine.workflow      (Finder right-click > Quick Actions)
set -e
cd "${0:A:h}"

osacompile -o /Applications/Unquarantine.app Unquarantine.applescript

W=~/Library/Services/"Remove Quarantine.workflow"
rm -rf "$W"
mkdir -p "$W/Contents"
cp workflow/Info.plist workflow/document.wflow "$W/Contents/"
plutil -replace actions.0.action.ActionParameters.COMMAND_STRING -string "$(cat quickaction.zsh)" "$W/Contents/document.wflow"
plutil -convert xml1 "$W/Contents/document.wflow"
/System/Library/CoreServices/pbs -flush 2>/dev/null || true
echo "Installed Unquarantine.app and the 'Remove Quarantine' Quick Action."
