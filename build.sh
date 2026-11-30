#!/bin/zsh
# Builds build/EasyUnquarantine.app (Apple Silicon, macOS 15 or later).
#
#   ./build.sh             development build, signed with your Apple Development identity if you have one
#   ./build.sh --install   the same, then installs and launches /Applications/EasyUnquarantine.app
#
# Test hooks: CODESIGN_IDENTITIES (replaces `security find-identity` output), EASYUNQUARANTINE_PREBUILT_BINARY
# (skips `swift build`), BUILD_NUMBER (CFBundleVersion instead of the commit count), CODESIGN (replaces codesign),
# INSTALL_DIR (instead of /Applications), PKILL and OPEN (replace pkill and open for --install).
set -euo pipefail
cd "${0:A:h}"

die() { print -u2 "build.sh: $*"; exit 1; }

INSTALL=0
for arg in "$@"; do
    case $arg in
        --install) INSTALL=1 ;;
        *) die "unknown option $arg" ;;
    esac
done

# --- Version -----------------------------------------------------------------
VERSION=0.0.0
if [[ -n ${BUILD_NUMBER:-} ]]; then
    BUILD=$BUILD_NUMBER
else
    BUILD=$(git rev-list --count HEAD 2>/dev/null) || die "no git history for the build number; set BUILD_NUMBER"
fi
[[ $BUILD =~ '^[0-9]+$' ]] || die "build number must be a whole number, got '$BUILD'"

# --- Tools and signing identity -----------------------------------------------
CODESIGN_CMD=(${CODESIGN:-codesign})
identities() { print -r -- "${CODESIGN_IDENTITIES-$(security find-identity -v -p codesigning)}"; }
# Apple Development first; a Mac with only a Developer ID signs with that rather than ad hoc. Prints the
# certificate's hash and name; codesign gets the hash, because two certificates can share a name (renewal).
dev_identity() {
    local all=$(identities)
    local line=$(print -r -- "$all" | grep '"Apple Development: ' | head -1 || true)
    [[ -n $line ]] || line=$(print -r -- "$all" | grep '"Developer ID Application: ' | head -1 || true)
    [[ -n $line ]] || return 0
    print -r -- "$(print -r -- "$line" | awk '{print $2}') $(print -r -- "$line" | sed 's/.*"\(.*\)".*/\1/')"
}
IDENTITY_LINE=$(dev_identity)
IDENTITY=${IDENTITY_LINE%% *}
IDENTITY_NAME=${IDENTITY_LINE#* }

# --- Compile and assemble ------------------------------------------------------
APP=build/EasyUnquarantine.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

if [[ -n ${EASYUNQUARANTINE_PREBUILT_BINARY:-} ]]; then
    cp "$EASYUNQUARANTINE_PREBUILT_BINARY" "$APP/Contents/MacOS/EasyUnquarantine"
else
    swift build -c release --arch arm64 --product EasyUnquarantine
    BIN_DIR=$(swift build -c release --arch arm64 --show-bin-path)
    cp "$BIN_DIR/EasyUnquarantine" "$APP/Contents/MacOS/EasyUnquarantine"
fi

# The UI text, the icon and the Quick Action template. (No Bundle.module: it would point at the build folder.)
cp -R Resources/*.lproj Resources/AppIcon.icns "Resources/Remove Quarantine.workflow" "$APP/Contents/Resources/"

PLIST=$APP/Contents/Info.plist
cp Info.plist "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" -c "Set :CFBundleVersion $BUILD" "$PLIST"

# --- Sign ------------------------------------------------------------------------
"${CODESIGN_CMD[@]}" --force --options runtime --sign "${IDENTITY:--}" "$APP"
echo "Built $APP $VERSION ($BUILD), signed with: ${${IDENTITY:+$IDENTITY_NAME}:-ad-hoc}"

if (( INSTALL )); then
    DEST=${INSTALL_DIR:-/Applications}
    TARGET=$DEST/EasyUnquarantine.app
    # Copy next to the old app first, so a failed copy leaves the installed app as it was. A fresh folder per
    # install: two installs at once never share it.
    STAGE=$(mktemp -d "$DEST/.EasyUnquarantine.app.installing.XXXXXX") || die "couldn't make a folder in $DEST; the installed app is unchanged"
    STAGED=$STAGE/EasyUnquarantine.app
    ditto "$APP" "$STAGED" || { rm -rf "$STAGE"; die "couldn't copy the app into $DEST; the installed app is unchanged"; }
    ${=PKILL:-pkill} -x EasyUnquarantine || true
    # Move the old app aside whole before deleting it, so a file that can't be deleted never leaves half an app.
    # A fresh folder each time: an earlier one that couldn't be deleted never blocks an install.
    OLD=$(mktemp -d "$DEST/.EasyUnquarantine.app.old.XXXXXX") || { rm -rf "$STAGE"; die "couldn't make a folder in $DEST; the installed app is unchanged"; }
    # Puts the old app back, only into an empty place (mv into an existing app would nest it inside).
    # (-L too: a relative symlink moved aside dangles there but is still the old app.)
    # If another install's app appears there between the check and mv, mv nests the old app in it: by the old
    # app's inode, take it back out (and only it) into $OLD.
    OLD_INODE=
    restore() {
        [[ -e $TARGET || -L $TARGET ]] || [[ ! -e $OLD/EasyUnquarantine.app && ! -L $OLD/EasyUnquarantine.app ]] || {
            mv "$OLD/EasyUnquarantine.app" "$TARGET"
            if [[ $(stat -f %i "$TARGET" 2>/dev/null) != "$OLD_INODE" && $(stat -f %i "$TARGET/EasyUnquarantine.app" 2>/dev/null) == "$OLD_INODE" ]]; then
                mv "$TARGET/EasyUnquarantine.app" "$OLD/"
            fi
        }
    }
    # Interrupted between the two moves, put the old app back.
    trap 'restore; exit 130' INT TERM HUP
    if [[ -e $TARGET || -L $TARGET ]]; then
        mv "$TARGET" "$OLD/" || { rm -rf "$STAGE"; die "couldn't move the installed app aside; it is unchanged"; }
        OLD_INODE=$(stat -f %i "$OLD/EasyUnquarantine.app")
    fi
    # The new app's inode tells where mv put it (the target, or nested in another install's app).
    INODE=$(stat -f %i "$STAGED")
    if [[ -e $TARGET || -L $TARGET ]] || ! mv "$STAGED" "$TARGET"; then
        restore; rm -rf "$STAGE"
        die "couldn't move the new app into place (another install got there first?); the old app is in $OLD if it isn't back"
    fi
    # mv moves into a folder that appeared at the target after the check (another install): take ours back out,
    # and only ours (another install's app nested in ours is theirs to take out).
    if [[ $(stat -f %i "$TARGET" 2>/dev/null) != "$INODE" ]]; then
        [[ $(stat -f %i "$TARGET/EasyUnquarantine.app" 2>/dev/null) == "$INODE" ]] && mv "$TARGET/EasyUnquarantine.app" "$STAGE/" 2>/dev/null
        rm -rf "$STAGE"
        die "another install put its app in $TARGET first; the old app is in $OLD"
    fi
    rmdir "$STAGE" 2>/dev/null
    trap - INT TERM HUP
    rm -rf "$OLD" 2>/dev/null || echo "warning: couldn't delete the old app at $OLD" >&2
    # The old app may still be quitting after pkill (LaunchServices error -600): try once more.
    ${=OPEN:-open} "$TARGET" || { sleep 1; ${=OPEN:-open} "$TARGET"; }
    echo "Installed and launched $TARGET"
fi
